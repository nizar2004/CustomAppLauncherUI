#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -Eeuo pipefail

readonly PLASMA_VERSION="6.8.4"
readonly PLASMA_SOURCE_TAG="v6.8.4"
readonly REPOSITORY_REF="v1.0.0"
readonly PATCH_PATH="patches/plasma-6.8.4-kickoff-glass.patch"
readonly PATCH_SHA256="0405d0e086c9d05cb60684327717a8c69bb9a832f5371d593b49dbbc955646ec"
readonly RAW_BASE="https://raw.githubusercontent.com/nizar2004/CustomAppLauncherUI/${REPOSITORY_REF}"
readonly KICKOFF_PLUGIN="org.kde.plasma.kickoff.so"
readonly MARKER_SUFFIX=".kickoff-glass-install"
readonly BACKUP_SUFFIX=".kickoff-glass-backup"
readonly LOCK_SUFFIX=".kickoff-glass.lock"
readonly BUILD_PACKAGES=(
    cmake
    extra-cmake-modules
    intltool
    kdoctools
    kde-cli-tools
    kirigami-addons
    ninja
    polkit-qt6
    qt6-5compat
    qt6-declarative
    wayland-protocols
)

workdir=""
plugin_path=""
backup_path=""
marker_path=""
lock_path=""
plugin_stage=""
backup_stage=""
marker_stage=""
backup_created=0
plugin_replaced=0
lock_created=0

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cleanup() {
    local status=$?

    if [[ "$plugin_replaced" == 1 && -n "$backup_path" ]] \
        && sudo test -f "$backup_path"; then
        warn "Installation did not finish cleanly; restoring the original Kickoff plugin."
        if sudo mv -fT -- "$backup_path" "$plugin_path"; then
            sudo rm -f -- "$marker_path" || warn "Could not remove install manifest: $marker_path"
            if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 ]]; then
                systemctl --user restart plasma-plasmashell.service >/dev/null 2>&1 || true
            fi
            backup_created=0
        else
            warn "Automatic restore failed. The original plugin remains at: $backup_path"
        fi
    elif [[ "$backup_created" == 1 && -n "$backup_path" ]] \
        && ! sudo test -e "$plugin_path" && sudo test -f "$backup_path"; then
        warn "The plugin path is missing; restoring its original backup."
        sudo mv -fT -- "$backup_path" "$plugin_path" || warn "Restore failed; original remains at: $backup_path"
    elif [[ "$backup_created" == 1 && -n "$backup_path" ]]; then
        sudo rm -f -- "$backup_path" || warn "Could not remove incomplete backup: $backup_path"
    fi

    for staged_path in "$plugin_stage" "$backup_stage" "$marker_stage"; do
        if [[ -n "$staged_path" ]]; then
            sudo rm -f -- "$staged_path" 2>/dev/null || true
        fi
    done
    if [[ "$lock_created" == 1 ]]; then
        sudo rmdir -- "$lock_path" 2>/dev/null || warn "Could not remove install lock: $lock_path"
    fi
    if [[ -n "$workdir" && -d "$workdir" ]]; then
        rm -rf -- "$workdir"
    fi
    return "$status"
}

find_plugin() {
    local -a matches=()
    mapfile -t matches < <(pacman -Ql plasma-desktop | awk -v name="$KICKOFF_PLUGIN" 'substr($2, length($2) - length(name) + 1) == "/" name { print $2 }')
    if (( ${#matches[@]} != 1 )); then
        die "Expected one Kickoff plugin owned by plasma-desktop; found ${#matches[@]}."
    fi
    plugin_path="${matches[0]}"
    [[ -f "$plugin_path" && ! -L "$plugin_path" ]] \
        || die "Kickoff plugin is missing or is a symlink: $plugin_path"
}

install_build_dependencies() {
    local package
    local -a missing=()

    for package in "${BUILD_PACKAGES[@]}"; do
        if ! pacman -Q "$package" >/dev/null 2>&1; then
            missing+=("$package")
        fi
    done
    if ! command -v cc >/dev/null 2>&1 || ! command -v c++ >/dev/null 2>&1 \
        || ! command -v make >/dev/null 2>&1; then
        missing+=(base-devel)
    fi

    if (( ${#missing[@]} == 0 )); then
        log "Build dependencies are already installed"
        return
    fi
    log "Installing missing build dependencies with pacman"
    sudo pacman -S --needed --noconfirm "${missing[@]}"
}

check_plasma_version() {
    local actual
    actual="$(plasmashell --version | awk '$1 == "plasmashell" { print $2; exit }')"
    [[ "$actual" == "$PLASMA_VERSION" ]] \
        || die "This patch supports Plasma $PLASMA_VERSION only; detected '${actual:-unknown}'. No system files were changed."
}

check_session_service() {
    if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 1 ]]; then
        return
    fi
    [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 ]] \
        || die "KICKOFF_GLASS_NO_RESTART must be 0 or 1."
    command -v systemctl >/dev/null 2>&1 || die "systemctl is required to restart Plasma. Set KICKOFF_GLASS_NO_RESTART=1 to restart it manually."
    systemctl --user is-active --quiet plasma-plasmashell.service \
        || die "Run this from an active KDE Plasma session, or set KICKOFF_GLASS_NO_RESTART=1 and restart Plasma manually."
}

load_patch() {
    local script_path="${BASH_SOURCE[0]:-}"
    local script_dir=""
    local local_patch=""
    local downloaded_patch="$workdir/kickoff-glass.patch"
    local actual_hash

    if [[ -n "$script_path" && -f "$script_path" ]]; then
        script_dir="$(cd -- "$(dirname -- "$script_path")" && pwd -P)"
        local_patch="$script_dir/$PATCH_PATH"
    fi

    if [[ -n "$local_patch" && -f "$local_patch" ]]; then
        cp -- "$local_patch" "$downloaded_patch"
    else
        log "Downloading the Plasma $PLASMA_VERSION patch from pinned repository ref $REPOSITORY_REF"
        curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 \
            "$RAW_BASE/$PATCH_PATH" --output "$downloaded_patch"
    fi

    actual_hash="$(sha256sum -- "$downloaded_patch" | awk '{ print $1 }')"
    [[ "$actual_hash" == "$PATCH_SHA256" ]] \
        || die "Patch checksum mismatch; refusing to build or install."
}

rollback_on_exit() {
    local status=$?
    cleanup
    exit "$status"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'EOF'
Usage: install.sh

Builds and installs the Plasma 6.8.4 Kickoff patch on Arch-family systems
where plasma-desktop owns the native Kickoff plugin. Missing build packages
are installed with pacman/sudo. Run as your normal logged-in Plasma user.

Set JOBS=N to choose the build parallelism (1-32).
Set KICKOFF_GLASS_NO_RESTART=1 to skip the automatic Plasma restart.
EOF
    exit 0
fi
[[ $# == 0 ]] || die "Unexpected argument: $1 (use --help)"
(( EUID != 0 )) || die "Run this as your normal Plasma user, not as root."

for command_name in curl git pacman plasmashell sha256sum sudo; do
    command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done

JOBS="${JOBS:-2}"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] && (( JOBS <= 32 )) \
    || die "JOBS must be an integer from 1 through 32."
[[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 || "${KICKOFF_GLASS_NO_RESTART:-0}" == 1 ]] \
    || die "KICKOFF_GLASS_NO_RESTART must be 0 or 1."

pacman -Q plasma-desktop >/dev/null 2>&1 \
    || die "plasma-desktop is not installed from pacman; only Arch-family package installs are supported."
check_plasma_version
check_session_service
find_plugin

backup_path="${plugin_path}${BACKUP_SUFFIX}"
marker_path="${plugin_path}${MARKER_SUFFIX}"
lock_path="${plugin_path}${LOCK_SUFFIX}"
[[ ! -e "$backup_path" && ! -L "$backup_path" && ! -e "$marker_path" && ! -L "$marker_path" ]] \
    || die "A Kickoff Glass backup or install marker already exists; use uninstall.sh before reinstalling."

workdir="$(mktemp -d "${TMPDIR:-/tmp}/kickoff-glass.XXXXXXXX")"
trap rollback_on_exit EXIT
load_patch
sudo -v
sudo mkdir -- "$lock_path" \
    || die "Could not acquire the install lock. Another operation may be running, or a stale lock needs manual inspection: $lock_path"
lock_created=1
[[ ! -e "$backup_path" && ! -L "$backup_path" && ! -e "$marker_path" && ! -L "$marker_path" ]] \
    || die "A backup or marker appeared during installation; use uninstall.sh before reinstalling."

log "Fetching KDE Plasma Desktop source tag $PLASMA_SOURCE_TAG"
git clone --depth 1 --branch "$PLASMA_SOURCE_TAG" \
    https://invent.kde.org/plasma/plasma-desktop.git "$workdir/plasma-desktop"

log "Checking the patch against the matching KDE source"
git -C "$workdir/plasma-desktop" apply --check "$workdir/kickoff-glass.patch"
git -C "$workdir/plasma-desktop" apply "$workdir/kickoff-glass.patch"
git -C "$workdir/plasma-desktop" diff --check

install_build_dependencies

log "Configuring KDE Plasma Desktop"
cmake -S "$workdir/plasma-desktop" -B "$workdir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DBUILD_TESTING=OFF

log "Building only org.kde.plasma.kickoff (JOBS=$JOBS)"
cmake --build "$workdir/build" --target org.kde.plasma.kickoff -j"$JOBS"
built_plugin="$workdir/build/bin/plasma/applets/$KICKOFF_PLUGIN"
[[ -s "$built_plugin" && ! -L "$built_plugin" ]] \
    || die "Build did not produce a regular Kickoff plugin at $built_plugin"

parent_dir="$(dirname -- "$plugin_path")"
plugin_mode="$(stat -c '%a' -- "$plugin_path")"
backup_hash="$(sudo sha256sum -- "$plugin_path" | awk '{ print $1 }')"
patched_hash="$(sha256sum -- "$built_plugin" | awk '{ print $1 }')"
plugin_stage="$(sudo mktemp --tmpdir="$parent_dir" .kickoff-glass-new.XXXXXXXX)"
backup_stage="$(sudo mktemp --tmpdir="$parent_dir" .kickoff-glass-backup.XXXXXXXX)"
marker_stage="$(sudo mktemp --tmpdir="$parent_dir" .kickoff-glass-manifest.XXXXXXXX)"

sudo install -o root -g root -m "$plugin_mode" -- "$built_plugin" "$plugin_stage"
sudo cp -a -- "$plugin_path" "$backup_stage"
{
    printf 'format 1\n'
    printf 'plasma_version %s\n' "$PLASMA_VERSION"
    printf 'patch_sha256 %s\n' "$PATCH_SHA256"
    printf 'patched_sha256 %s\n' "$patched_hash"
    printf 'backup_sha256 %s\n' "$backup_hash"
} > "$workdir/manifest"
sudo install -o root -g root -m 0644 -- "$workdir/manifest" "$marker_stage"

[[ ! -e "$backup_path" && ! -L "$backup_path" && ! -e "$marker_path" && ! -L "$marker_path" ]] \
    || die "A backup or marker appeared during installation; refusing to overwrite it."

backup_created=1
sudo mv -T -- "$backup_stage" "$backup_path"
backup_stage=""
plugin_replaced=1
sudo mv -fT -- "$plugin_stage" "$plugin_path"
plugin_stage=""
sudo mv -T -- "$marker_stage" "$marker_path"
marker_stage=""

if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 1 ]]; then
    warn "Plasma restart skipped. Log out and back in, or restart plasma-plasmashell.service manually."
else
    log "Restarting Plasma"
    systemctl --user restart plasma-plasmashell.service
    sleep 3
    systemctl --user is-active --quiet plasma-plasmashell.service \
        || die "Plasma did not become active; the original plugin will be restored."
fi

sudo rmdir -- "$lock_path"
lock_created=0
backup_created=0
plugin_replaced=0
trap - EXIT
rm -rf -- "$workdir"
workdir=""
printf 'Kickoff Glass installed. Original plugin backup: %s\n' "$backup_path"
printf 'Rollback with the versioned uninstall command in the README.\n'
