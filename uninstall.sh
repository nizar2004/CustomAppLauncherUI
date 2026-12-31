#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -Eeuo pipefail

readonly PLASMA_VERSION="6.8.4"
readonly PATCH_SHA256="0405d0e086c9d05cb60684327717a8c69bb9a832f5371d593b49dbbc955646ec"
readonly KICKOFF_PLUGIN="org.kde.plasma.kickoff.so"
readonly MARKER_SUFFIX=".kickoff-glass-install"
readonly BACKUP_SUFFIX=".kickoff-glass-backup"
readonly LOCK_SUFFIX=".kickoff-glass.lock"

plugin_path=""
backup_path=""
marker_path=""
lock_path=""
restore_stage=""
current_stage=""
lock_created=0
restored=0

warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cleanup() {
    local status=$?

    if [[ "$restored" == 1 && -n "$current_stage" ]] \
        && sudo test -f "$current_stage"; then
        warn "Rollback did not finish cleanly; putting the patched plugin back."
        if sudo mv -fT -- "$current_stage" "$plugin_path"; then
            current_stage=""
            if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 ]]; then
                systemctl --user restart plasma-plasmashell.service >/dev/null 2>&1 || true
            fi
        else
            warn "Could not restore the patched plugin; backup files were kept."
        fi
    fi
    if [[ -n "$restore_stage" ]]; then
        sudo rm -f -- "$restore_stage" 2>/dev/null || true
    fi
    if [[ -n "$current_stage" ]]; then
        sudo rm -f -- "$current_stage" 2>/dev/null || true
    fi
    if [[ "$lock_created" == 1 ]]; then
        sudo rmdir -- "$lock_path" 2>/dev/null || warn "Could not remove install lock: $lock_path"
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

manifest_value() {
    sudo awk -v key="$1" '
        $1 == key {
            if (++found != 1) exit 2
            value = $2
        }
        END {
            if (found != 1) exit 1
            print value
        }
    ' "$marker_path"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'EOF'
Usage: uninstall.sh

Verifies and restores the original Kickoff plugin backup created by
install.sh. Run as your normal logged-in Plasma user.

Set KICKOFF_GLASS_NO_RESTART=1 to skip the automatic Plasma restart.
EOF
    exit 0
fi
[[ $# == 0 ]] || die "Unexpected argument: $1 (use --help)"
(( EUID != 0 )) || die "Run this as your normal Plasma user, not as root."

for command_name in pacman plasmashell sha256sum sudo; do
    command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done
[[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 || "${KICKOFF_GLASS_NO_RESTART:-0}" == 1 ]] \
    || die "KICKOFF_GLASS_NO_RESTART must be 0 or 1."
if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 0 ]]; then
    command -v systemctl >/dev/null 2>&1 || die "systemctl is required to restart Plasma. Set KICKOFF_GLASS_NO_RESTART=1 to restart it manually."
    systemctl --user is-active --quiet plasma-plasmashell.service \
        || die "Run this from an active KDE Plasma session, or set KICKOFF_GLASS_NO_RESTART=1 and restart Plasma manually."
fi

pacman -Q plasma-desktop >/dev/null 2>&1 \
    || die "plasma-desktop is not installed from pacman."
actual_version="$(plasmashell --version | awk '$1 == "plasmashell" { print $2; exit }')"
[[ "$actual_version" == "$PLASMA_VERSION" ]] \
    || die "This rollback targets Plasma $PLASMA_VERSION only; detected '${actual_version:-unknown}'. Do not restore an older plugin over a newer Plasma install."
find_plugin

backup_path="${plugin_path}${BACKUP_SUFFIX}"
marker_path="${plugin_path}${MARKER_SUFFIX}"
lock_path="${plugin_path}${LOCK_SUFFIX}"
[[ -f "$backup_path" && ! -L "$backup_path" && -f "$marker_path" && ! -L "$marker_path" ]] \
    || die "No valid Kickoff Glass backup and manifest were found for $plugin_path."

sudo -v
sudo mkdir -- "$lock_path" \
    || die "Could not acquire the install lock. Another operation may be running, or a stale lock needs manual inspection: $lock_path"
lock_created=1
trap cleanup EXIT

[[ "$(manifest_value format)" == 1 ]] \
    || die "Unsupported or invalid install manifest."
[[ "$(manifest_value plasma_version)" == "$PLASMA_VERSION" ]] \
    || die "Manifest does not describe a Plasma $PLASMA_VERSION installation."
expected_patched="$(manifest_value patched_sha256)"
expected_backup="$(manifest_value backup_sha256)"
expected_patch="$(manifest_value patch_sha256)"
[[ "$expected_patch" == "$PATCH_SHA256" ]] \
    || die "Manifest does not match the published patch."
[[ "$expected_patched" =~ ^[[:xdigit:]]{64}$ && "$expected_backup" =~ ^[[:xdigit:]]{64}$ ]] \
    || die "Invalid plugin checksum in install manifest."

actual_patched="$(sudo sha256sum -- "$plugin_path" | awk '{ print $1 }')"
actual_backup="$(sudo sha256sum -- "$backup_path" | awk '{ print $1 }')"
[[ "$actual_patched" == "$expected_patched" ]] \
    || die "Installed Kickoff plugin changed since installation; refusing to overwrite it."
[[ "$actual_backup" == "$expected_backup" ]] \
    || die "Original plugin backup changed since installation; refusing to restore it."

parent_dir="$(dirname -- "$plugin_path")"
restore_stage="$(sudo mktemp --tmpdir="$parent_dir" .kickoff-glass-restore.XXXXXXXX)"
current_stage="$(sudo mktemp --tmpdir="$parent_dir" .kickoff-glass-current.XXXXXXXX)"
sudo cp -p -- "$backup_path" "$restore_stage"
sudo cp -p -- "$plugin_path" "$current_stage"

restored=1
sudo mv -fT -- "$restore_stage" "$plugin_path"
restore_stage=""

if [[ "${KICKOFF_GLASS_NO_RESTART:-0}" == 1 ]]; then
    warn "Plasma restart skipped. Log out and back in, or restart plasma-plasmashell.service manually."
else
    printf '==> Restarting Plasma\n'
    systemctl --user restart plasma-plasmashell.service
    sleep 3
    systemctl --user is-active --quiet plasma-plasmashell.service \
        || die "Plasma did not become active; the patched plugin will be restored."
fi

if ! sudo rm -f -- "$marker_path" "$backup_path"; then
    warn "The original plugin was restored, but one or more backup files could not be removed."
fi
restored=0
sudo rm -f -- "$current_stage"
current_stage=""
if sudo rmdir -- "$lock_path"; then
    lock_created=0
else
    warn "Could not remove install lock: $lock_path"
fi
trap - EXIT
printf 'Original Kickoff plugin restored.\n'
