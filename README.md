# Custom Kickoff Launcher for Plasma

This repository contains a glass-style patch for KDE's native Kickoff launcher. It is tested against **KDE Plasma 6.8.4 on Arch-family systems**; it is not a universal KDE or all-Plasma-version installer. The patch changes the existing `org.kde.plasma.kickoff` plugin.

## Compatibility and requirements

- Arch Linux or an Arch derivative using `pacman`, with the `plasma-desktop` package owning Kickoff.
- Plasma **6.8.4** exactly. The installer refuses other versions before modifying system files.
- Run as a normal user from a logged-in Plasma session. The default flow uses `sudo` to install missing build packages, replace the system plugin, and restart `plasma-plasmashell.service`.
- Internet access to GitHub and KDE Invent; `curl`, `git`, `pacman`, `plasmashell`, and `sudo` must be available. The installer installs the remaining build dependencies with `pacman`.

The installer builds only `org.kde.plasma.kickoff` from KDE's `v6.8.4` source tag. A Plasma package upgrade can replace the custom plugin. Do not run this on a different Plasma version; a matching patch must be provided first.

## Install

The published bootstrap and patch use the versioned `v1.0.0` repository ref. The patch is also checked against a built-in SHA-256 digest. For review before execution:

```bash
curl -fsSLo kickoff-glass-install.sh \
  https://raw.githubusercontent.com/nizar2004/CustomAppLauncherUI/v1.0.0/install.sh
sed -n '1,320p' kickoff-glass-install.sh
bash kickoff-glass-install.sh
```

Or, after reviewing the tagged script:

```bash
curl -fsSL https://raw.githubusercontent.com/nizar2004/CustomAppLauncherUI/v1.0.0/install.sh | bash
```

The script makes a checksum-recorded backup next to the installed plugin and refuses to replace an existing backup or an unexpected plugin. Set `JOBS=4` to choose build parallelism (allowed range: 1-32). Set `KICKOFF_GLASS_NO_RESTART=1` to skip the automatic Plasma restart; log out and back in or restart `plasma-plasmashell.service` manually.

## Roll back

The uninstaller checks hashes for both the installed plugin and its original backup. It refuses to overwrite a plugin or backup that changed after installation.

```bash
curl -fsSLo kickoff-glass-uninstall.sh \
  https://raw.githubusercontent.com/nizar2004/CustomAppLauncherUI/v1.0.0/uninstall.sh
sed -n '1,220p' kickoff-glass-uninstall.sh
bash kickoff-glass-uninstall.sh
```

During installation, the original plugin is backed up as `org.kde.plasma.kickoff.so.kickoff-glass-backup`. A successful rollback removes that backup and its manifest. Rollback is limited to Plasma 6.8.4; if Plasma has been upgraded, do not restore this older plugin over the newer installation.

## Contents and license

- `patches/plasma-6.8.4-kickoff-glass.patch` — version-specific source patch.
- `install.sh` / `uninstall.sh` — build/install and verified rollback scripts.

The patch and scripts are distributed under **GPL-2.0-or-later**, consistent with the KDE source files they modify.
