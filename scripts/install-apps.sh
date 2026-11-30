#!/usr/bin/env bash
#
# Install the command-line tools this config relies on.
#
# Usage: install-apps.sh [--machine desktop|server|container] [--nala | --no-nala]
#                        [--build prebuilt|cargo]
#
#   Run by chezmoi (.chezmoiscripts/run_onchange_after_10-install-apps.sh.tmpl)
#   with the machine type and appsBuild from chezmoi data. Without --machine
#   the type is guessed: Termux (desktop), container markers, then plasmashell
#   (desktop), else server.
#
#   Tiers installed per machine type:
#     core     every machine
#     extra    server and desktop (APPS_FORCE_EXTRA=1 adds it in containers)
#     desktop  desktop only
#
#   On apt systems the batch uses apt-get. --nala (or APPS_NALA=1; the older
#   APPS_FORCE_NALA=1 works too) installs nala if needed and uses it for
#   parallel downloads, falling back to apt-get if it fails. --no-nala wins
#   over the environment.
#
#   The tools come from apps/apps.tsv, the app manifest shared with the portable
#   build (apps/lib.sh reads it; the file documents the columns). Each row in a
#   selected tier is installed from its package-manager package; a tool with no
#   package, or whose package fails, is downloaded from its GitHub release with
#   eget (release, file and assets columns; Linux only). A pipx:SPEC build with
#   no package or release is installed with `pipx install SPEC`, and a
#   script:OWNER/REPO:PATH build (x11docker) by downloading that script at the
#   repo's latest release tag with curl. A static: build is for the portable
#   bundles only: with no package it is skipped.
#
#   eget authenticates with EGET_GITHUB_TOKEN from the environment, then
#   ~/.config/secrets/env, then `gh auth token`.
#
#   --build (or APPS_BUILD) picks where the Rust tools come from:
#     prebuilt  packages, then eget releases (the default)
#     cargo     the same first, so every tool works even if a build fails;
#               then each `crate:` build in the manifest is rebuilt with
#               `cargo install --locked` for this CPU (target-cpu=native, fat LTO, one codegen unit)
#               into ~/.cargo/bin, which comes before the system dirs in PATH.
#               rustup is installed if needed (--no-modify-path: zshenv.d
#               adds ~/.cargo/bin). Copies in ~/.local/bin, which would shadow
#               the build, move to ~/.local/share/install-apps/replaced/;
#               package-manager copies stay. A failed build keeps the
#               prebuilt copy and is reported without failing the run.
#               Re-runs only rebuild crates with newer versions.
#
#   Termux (TERMUX_VERSION set, or PREFIX under com.termux) uses pkg and the
#   manifest's termux column, without sudo. It adds root-repo and upgrades
#   every package first (Termux is rolling), installs what zssh's bundle
#   builder needs (openssh, python, golang) with the rest, and builds eget
#   with go: prebuilt Go and musl binaries can't resolve DNS on Android,
#   which has no /etc/resolv.conf. Rows without a Termux package are skipped,
#   release downloads included; --build cargo builds their crate: natively
#   with the rust package.
#
#   DRY_RUN=1 prints the commands instead of running them.

set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../apps/lib.sh"
apps_load || exit 1

# Compilers and pkg-config for --build cargo, per package manager.
declare -A BUILD_DEPS=(
    [apt]="build-essential pkg-config"
    [pacman]="base-devel"
    [dnf]="gcc make pkgconf-pkg-config"
    [brew]=""
    [termux]="rust pkg-config"
)

# Installed with the manifest's packages on Termux: zssh's bundle builder
# needs ssh, python3 (for tomllib) and go (for eget).
TERMUX_BASE=(openssh python golang)

run() {
    if [[ -n ${DRY_RUN:-} ]]; then
        echo "+ $*"
    else
        "$@"
    fi
}

is_termux() {
    [[ -n ${TERMUX_VERSION:-} || ${PREFIX:-} == */com.termux/* ]]
}

is_container() {
    [[ -f /.dockerenv || -f /run/.containerenv \
        || -n ${REMOTE_CONTAINERS:-} || -n ${CODESPACES:-} ]]
}

detect_machine() {
    if is_termux; then
        echo desktop
    elif is_container; then
        echo container
    elif command -v plasmashell >/dev/null 2>&1; then
        echo desktop
    else
        echo server
    fi
}

detect_pkg_manager() {
    local pm
    if is_termux && command -v pkg >/dev/null 2>&1; then
        echo termux
        return 0
    fi
    for pm in pacman apt-get dnf brew; do
        if command -v "$pm" >/dev/null 2>&1; then
            echo "${pm%-get}"
            return 0
        fi
    done
    return 1
}

# ensure_eget: put eget on PATH, downloading it to ~/.local/bin when missing.
ensure_eget() {
    command -v eget >/dev/null 2>&1 && return 0
    if [[ -x $HOME/.local/bin/eget ]]; then
        PATH="$HOME/.local/bin:$PATH"
        return 0
    fi
    if ! command -v curl >/dev/null 2>&1; then
        echo "Error: eget is missing and curl is unavailable to fetch it." >&2
        return 1
    fi

    echo "Installing eget to $HOME/.local/bin..."
    [[ -n ${DRY_RUN:-} ]] && { echo "+ curl https://zyedidia.github.io/eget.sh | sh"; return 0; }
    local tmp
    tmp="$(mktemp -d)"
    if curl -fsSL https://zyedidia.github.io/eget.sh -o "$tmp/eget.sh" \
        && (cd "$tmp" && bash eget.sh) && [[ -x $tmp/eget ]]; then
        mkdir -p "$HOME/.local/bin"
        mv "$tmp/eget" "$HOME/.local/bin/eget"
        rm -rf "$tmp"
        PATH="$HOME/.local/bin:$PATH"
        return 0
    fi
    rm -rf "$tmp"
    echo "Error: failed to install eget." >&2
    return 1
}

# ensure_eget_go: build eget with go into ~/.local/bin unless it is on PATH.
# A Go binary built on Termux uses Android's resolver.
ensure_eget_go() {
    command -v eget >/dev/null 2>&1 && return 0
    [[ -x $HOME/.local/bin/eget ]] && return 0
    echo "Building eget with go (for zssh)..."
    run env GOBIN="$HOME/.local/bin" go install github.com/zyedidia/eget@latest
}

# install_release NAME: download NAME's release binary to ~/.local/bin, from
# the manifest's release, file and assets columns.
install_release() {
    local name=$1 arch
    if command -v "$name" >/dev/null 2>&1; then
        echo "$name is already installed, skipping eget."
        return 0
    fi
    if [[ $(uname -s) != Linux ]]; then
        echo "Error: $name needs a release download, which works on Linux only." >&2
        return 1
    fi
    ensure_eget || return 1
    arch="$(normalize_arch "$(uname -m)")" || return 1

    run mkdir -p "$HOME/.local/bin"
    if ! run fetch_release "$name" "$(app "$name" release)" "$(app "$name" file)" \
        "$(app "$name" assets)" "$arch" "$HOME/.local/bin/$name"; then
        echo "Error: no usable $arch release asset for $name." >&2
        return 1
    fi
}

# install_script NAME: download the script in NAME's script:OWNER/REPO:PATH
# build, at the repo's latest release tag, to ~/.local/bin/NAME.
install_script() {
    local name=$1 spec repo file url tag out tmp
    spec="$(app "$name" build)"
    spec=${spec#script:}
    repo=${spec%%:*} file=${spec#*:}
    if command -v "$name" >/dev/null 2>&1; then
        echo "$name is already installed, skipping the download."
        return 0
    fi
    if [[ $(uname -s) != Linux ]]; then
        echo "$name: Linux only; skipping."
        return 0
    fi
    out="$HOME/.local/bin/$name"
    if [[ -n ${DRY_RUN:-} ]]; then
        echo "+ curl https://raw.githubusercontent.com/$repo/<latest release>/$file -o $out"
        return 0
    fi
    if ! command -v curl >/dev/null 2>&1; then
        echo "Error: $name needs curl to download it." >&2
        return 1
    fi
    # releases/latest redirects to releases/tag/TAG.
    url="$(curl -fsSL --max-time 30 -o /dev/null -w '%{url_effective}' \
        "https://github.com/$repo/releases/latest")" || url=""
    tag=${url##*/releases/tag/}
    if [[ -z $url || $tag == "$url" || -z $tag ]]; then
        echo "Error: no latest release for $repo." >&2
        return 1
    fi
    tmp="$(mktemp)"
    if ! curl -fsSL --max-time 60 -o "$tmp" "https://raw.githubusercontent.com/$repo/$tag/$file" ||
        [[ $(head -c2 "$tmp") != '#!' ]]; then
        rm -f "$tmp"
        echo "Error: $repo $tag has no script $file." >&2
        return 1
    fi
    mkdir -p "$HOME/.local/bin"
    chmod 755 "$tmp"
    mv -f "$tmp" "$out"
    echo "$name $tag installed to $out."
}

# install_pipx NAME: `pipx install` the spec in NAME's pipx: build.
install_pipx() {
    local name=$1 spec
    spec="$(app "$name" build)"
    spec=${spec#pipx:}
    if command -v "$name" >/dev/null 2>&1; then
        echo "$name is already installed, skipping pipx."
        return 0
    fi
    if [[ -z ${DRY_RUN:-} ]] && ! command -v pipx >/dev/null 2>&1; then
        echo "Error: $name needs pipx, which is not installed." >&2
        return 1
    fi
    run pipx install "$spec"
}

# ensure_rustup: put cargo on PATH, from ~/.cargo/bin, a rustup without a
# default toolchain, or a fresh rustup install (minimal profile). PATH and
# the shell config are left alone: the yupps-zsh plugin's
# zshenv.d/10-toolchains.zsh adds ~/.cargo/bin.
ensure_rustup() {
    local cargo_bin="${CARGO_HOME:-$HOME/.cargo}/bin"
    PATH="$cargo_bin:$PATH"
    command -v cargo >/dev/null 2>&1 && return 0
    if command -v rustup >/dev/null 2>&1; then
        run rustup default stable
        return
    fi
    if ! command -v curl >/dev/null 2>&1; then
        echo "Error: cargo is missing and curl is unavailable to fetch rustup." >&2
        return 1
    fi

    echo "Installing rustup (stable, minimal profile)..."
    [[ -n ${DRY_RUN:-} ]] && {
        echo "+ curl https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal"
        return 0
    }
    local tmp
    tmp="$(mktemp)"
    if curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs -o "$tmp" \
        && sh "$tmp" -y --no-modify-path --profile minimal \
        && command -v cargo >/dev/null 2>&1; then
        rm -f "$tmp"
        return 0
    fi
    rm -f "$tmp"
    echo "Error: failed to install rustup." >&2
    return 1
}

# retire_local_copy BINARY: move ~/.local/bin/BINARY (an eget download that
# comes first in PATH) out of the way of the cargo build, keeping it.
retire_local_copy() {
    local copy="$HOME/.local/bin/$1" keep="$HOME/.local/share/install-apps/replaced"
    [[ -e $copy || -L $copy ]] || return 0
    [[ $copy -ef ${CARGO_HOME:-$HOME/.cargo}/bin/$1 ]] && return 0
    echo "Moving $copy to $keep/ (the cargo build replaces it)."
    run mkdir -p "$keep"
    run mv -f "$copy" "$keep/$1"
}

# install_cargo "CRATE[:BIN[:ARGS]]": build the crate for this CPU into
# ~/.cargo/bin. A shared target dir keeps dependencies between crates and
# runs. Any RUSTFLAGS already set are kept.
#
# cargo skips a crate already at the latest version whatever the flags, so
# BUILT_RECORD lists the crates built with exactly these settings; anything
# else (a plain `cargo install`, other RUSTFLAGS) is rebuilt once with --force.
BUILT_RECORD="$HOME/.local/share/install-apps/cargo-built"
install_cargo() {
    local crate bin cargs rustflags settings line force=--force
    local -a args=()
    IFS=: read -r crate bin cargs <<<"$1"
    bin=${bin:-$crate}
    [[ -n $cargs ]] && IFS=, read -r -a args <<<"$cargs"
    rustflags="${RUSTFLAGS:+$RUSTFLAGS }-C target-cpu=native"
    settings="$crate RUSTFLAGS=$rustflags LTO=fat CGU=1"
    [[ -n $cargs ]] && settings+=" ARGS=$cargs"
    if [[ -r $BUILT_RECORD ]]; then
        while IFS= read -r line; do
            [[ $line == "$settings" ]] && force="" && break
        done <"$BUILT_RECORD"
    fi

    echo "Building $crate for this CPU..."
    run env RUSTFLAGS="$rustflags" \
        CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        CARGO_TARGET_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/install-apps/cargo-target" \
        cargo install --locked $force "${args[@]}" "$crate" || return 1
    if [[ -n $force && -z ${DRY_RUN:-} ]]; then
        mkdir -p "${BUILT_RECORD%/*}"
        echo "$settings" >>"$BUILT_RECORD"
    fi
    retire_local_copy "$bin"
}

# setup_nala [SUDO...] - make sure nala is installed.
# Succeeds when nala can be used.
setup_nala() {
    if ! command -v nala >/dev/null 2>&1; then
        echo "Installing nala for parallel downloads..."
        # A dry run never installs nala, so carry on as if it had.
        if ! run "$@" apt-get install -y --no-install-recommends nala \
            || { [[ -z ${DRY_RUN:-} ]] && ! command -v nala >/dev/null 2>&1; }; then
            echo "nala is unavailable, using apt-get." >&2
            return 1
        fi
    fi
}

main() {
    local machine="" nala=0 build=${APPS_BUILD:-prebuilt}
    [[ -n ${APPS_NALA:-}${APPS_FORCE_NALA:-} ]] && nala=1
    local usage="Usage: $0 [--machine desktop|server|container] [--nala | --no-nala] [--build prebuilt|cargo]"
    while (( $# )); do
        case "$1" in
            --machine)
                machine="${2:-}"
                shift
                ;;
            --machine=*) machine="${1#--machine=}" ;;
            --nala) nala=1 ;;
            --no-nala) nala=0 ;;
            --build)
                build="${2:-}"
                shift
                ;;
            --build=*) build="${1#--build=}" ;;
            *)
                echo "$usage" >&2
                return 2
                ;;
        esac
        shift
    done
    if [[ $build != prebuilt && $build != cargo ]]; then
        echo "Error: unknown build '$build' (expected prebuilt or cargo)." >&2
        return 2
    fi

    [[ -n $machine ]] || machine="$(detect_machine)"
    local -A tiers=([core]=1)
    case "$machine" in
        desktop)   tiers[extra]=1; tiers[desktop]=1 ;;
        server)    tiers[extra]=1 ;;
        container) [[ -n ${APPS_FORCE_EXTRA:-} ]] && tiers[extra]=1 ;;
        *)
            echo "Error: unknown machine type '$machine' (expected desktop, server or container)." >&2
            return 2
            ;;
    esac
    echo "Machine: $machine (tiers: ${!tiers[*]})"
    [[ $build == cargo ]] && echo "Build: cargo (Rust tools rebuilt for this CPU after the prebuilt install)"

    local pm
    if ! pm="$(detect_pkg_manager)"; then
        echo "Error: No supported package manager was found." >&2
        return 1
    fi

    local -a sudo=()
    if [[ $pm != brew && $pm != termux && $EUID -ne 0 ]]; then
        if ! command -v sudo >/dev/null 2>&1; then
            echo "Error: Root privileges are required, but sudo is unavailable." >&2
            return 1
        fi
        # Without a terminal a password prompt would hang; fail fast instead.
        if [[ -t 0 ]]; then
            sudo=(sudo)
        else
            sudo=(sudo -n)
        fi
    fi

    local -a install
    case "$pm" in
        apt)
            install=(apt-get install -y --no-install-recommends)
            export DEBIAN_FRONTEND=noninteractive
            ;;
        pacman) install=(pacman -S --needed --noconfirm) ;;
        dnf)    install=(dnf install -y) ;;
        brew)   install=(brew install) ;;
        termux) install=(pkg install -y) ;;
    esac
    echo "Package manager: $pm"

    local name pkg release spec
    local -a fields pkgs=() releases=() pipxs=() scripts=() failed=() crates=() cargo_failed=()
    local -A fallback=()
    for name in "${APPS_NAMES[@]}"; do
        [[ -n ${tiers[$(app "$name" tier)]:-} ]] || continue
        pkg="$(app "$name" "$pm")"
        release="$(app "$name" release)"
        spec="$(app "$name" build)"
        [[ $spec == crate:* ]] && crates+=("${spec#crate:}")
        if [[ $pm == termux && $pkg == - ]]; then
            # Release binaries don't run on Android; a cargo build does.
            if ! [[ $build == cargo && $spec == crate:* ]] && ! command -v "$name" >/dev/null 2>&1; then
                echo "$name: no Termux package; skipping."
            fi
            continue
        fi
        if [[ $pkg != - ]]; then
            pkgs+=("$pkg")
            [[ $release != - && $pm != termux ]] && fallback[$pkg]="$name"
        elif [[ $release != - ]]; then
            releases+=("$name")
        elif [[ $spec == pipx:* ]]; then
            pipxs+=("$name")
        elif [[ $spec == script:* ]]; then
            scripts+=("$name")
        elif [[ $spec == crate:* ]]; then
            # Only a cargo build makes it; --build cargo does that below.
            if [[ $build == prebuilt ]] && ! command -v "$name" >/dev/null 2>&1; then
                echo "$name: built only with --build cargo (no package or release); skipping."
            fi
        elif [[ $spec == static:* || $spec == - ]]; then
            # Static builds are for portable bundles only; "-" rows are
            # packaged elsewhere only.
            command -v "$name" >/dev/null 2>&1 || echo "$name: no $pm package; skipping."
        else
            failed+=("$name")
        fi
    done
    if [[ $build == cargo && -n ${BUILD_DEPS[$pm]} ]]; then
        read -r -a fields <<<"${BUILD_DEPS[$pm]}"
        pkgs+=("${fields[@]}")
    fi

    if [[ $pm == termux ]]; then
        # root-repo (tcpdump, ethtool) is listed only after an update. Termux
        # is rolling: installing onto stale packages is a partial upgrade it
        # doesn't support, so upgrade first, keeping changed config files.
        run "${install[@]}" root-repo || failed+=(root-repo)
        run apt-get update || true
        run apt-get full-upgrade -y -o Dpkg::Options::=--force-confdef \
            -o Dpkg::Options::=--force-confold || echo "Warning: pkg upgrade failed." >&2
        pkgs=("${TERMUX_BASE[@]}" "${pkgs[@]}")
    fi

    if [[ $pm == apt ]]; then
        run "${sudo[@]}" apt-get update
        if (( nala )) && setup_nala "${sudo[@]}"; then
            install=(nala install -y --no-install-recommends)
        fi
    fi

    if ! run "${sudo[@]}" "${install[@]}" "${pkgs[@]}"; then
        # Retry with apt-get: its exit codes are reliable per package.
        if [[ ${install[0]} == nala ]]; then
            echo "nala failed, retrying with apt-get..."
            install=(apt-get install -y --no-install-recommends)
        fi
        echo "Batch install failed, retrying one package at a time..."
        for pkg in "${pkgs[@]}"; do
            if run "${sudo[@]}" "${install[@]}" "$pkg"; then
                continue
            elif [[ -n ${fallback[$pkg]:-} ]]; then
                releases+=("${fallback[$pkg]}")
            else
                failed+=("$pkg")
            fi
        done
    fi

    if [[ $pm == termux ]]; then
        ensure_eget_go || failed+=(eget)
    fi

    for name in "${releases[@]}"; do
        install_release "$name" || failed+=("$name")
    done

    for name in "${scripts[@]}"; do
        install_script "$name" || failed+=("$name")
    done

    for name in "${pipxs[@]}"; do
        install_pipx "$name" || failed+=("$name")
    done

    if [[ $build == cargo ]] && (( ${#crates[@]} )); then
        if ensure_rustup; then
            for spec in "${crates[@]}"; do
                install_cargo "$spec" || cargo_failed+=("${spec%%:*}")
            done
        else
            cargo_failed=("${crates[@]%%:*}")
        fi
        if (( ${#cargo_failed[@]} )); then
            echo "Warning: cargo build failed, keeping the prebuilt copy: ${cargo_failed[*]}" >&2
        fi
    fi

    if (( ${#failed[@]} )); then
        echo "Failed to install: ${failed[*]}" >&2
        return 1
    fi
    echo "Apps installed."
}

main "$@"
