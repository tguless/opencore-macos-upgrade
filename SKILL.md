---
name: opencore-macos-upgrade
description: >-
  Upgrade unsupported legacy Intel Macs (2008–2019 Mac mini, iMac, MacBook Pro,
  MacBook Air, Mac Pro) off EOL macOS releases to a security-supported macOS
  (Sequoia 15.x or Sonoma 14.x) using OpenCore Legacy Patcher (OCLP), build
  verified USB installers, apply Metal/Wi-Fi root patches, block incompatible
  macOS Tahoe 26+ auto-upgrades, and automate ongoing minor updates via patch.sh.
  Use when upgrading an older Mac with OpenCore/OCLP, troubleshooting
  createinstallmedia or "installer is damaged" errors, applying OCLP root
  patches, or maintaining a patched Mac.
---

# OpenCore Legacy Patcher — Full macOS Upgrade & Maintenance

End-to-end workflow and scripts for upgrading an EOL Intel Mac to a security-supported macOS release (**macOS Sequoia `15.x`** default, or **Sonoma `14.x`** via `--macos 14`) using **OpenCore Legacy Patcher (OCLP)**, then keeping it safely patched.

## OS Ceiling Warning (Critical)

- **Maximum OCLP-supported OS:** **macOS Sequoia `15.x`**.
- **Never install macOS Tahoe `26.x`+** on OCLP Macs — Apple dropped non-T2 / legacy Intel support, yet `softwareupdate` still advertises Tahoe `26.x` with `Recommended: YES`. Always disable automatic OS updates and use `scripts/4-patch-macos.sh` for ongoing updates.

## Supporting Files

| File | Role | Run as |
|------|------|--------|
| `scripts/1-stage-opencore-upgrade.sh` | Audits Mac readiness, downloads latest OCLP + Apple `InstallAssistant.pkg`, verifies all SHA-256 chunks against Apple `.integrityDataV1`, fetches `AutoPkg-Assets.pkg` + `MetallibSupportPkg.pkg`, and builds host-probed OpenCore EFI (`--disable_sip`). | Normal user (+ `sudo` once to install OCLP pkg) |
| `scripts/2-build-usb-installer.sh` | Safely erases external USB (`>=28 GB`, refuses internal disks), installs genuine signed `Install macOS.app` via `/usr/sbin/installer`, APFS-clones to `/private/tmp`, runs `createinstallmedia`, injects OCLP/Metal pkgs, verifies USB read-back CRC + Apple signature, and writes OpenCore to USB EFI. | `sudo` |
| `scripts/3-finish-post-install.sh` | Two-pass post-upgrade script: **Pass 1** locks down auto-updates, installs `MetallibSupportPkg`, and installs OpenCore (`0x803` SIP + `BOOTx64.efi` fallback) onto internal SSD `disk0s1`. **Pass 2** (after unplugging USB & rebooting) runs `--patch_sys_vol` for Metal GPU + Wi-Fi. | `sudo` |
| `scripts/4-patch-macos.sh` | Installed to `~/patch.sh` for ongoing single-command updates (`--check` dry-run without `sudo`, or `sudo ~/patch.sh` to apply OCLP + Safari/CLT + Sequoia `15.x` dot updates across reboots). | `--check` (user) / `sudo` (apply) |
| `scripts/5-swap-usb-model-efi.sh` | Re-targets an **existing** OpenCore macOS USB stick to another Mac model (`--model <ModelID>`, e.g. `iMac14,2`) in ~10s by replacing only the 2 MB USB EFI partition — leaving the 16 GB verified installer untouched. | `sudo` |
| [TRAPS.md](TRAPS.md) | Deep root-cause notes on all 7 Apple/OCLP pitfalls solved by these scripts. | Read before improvising |
| [README.md](README.md) | Standalone human quick-start guide (for sharing the zipped folder). | Human reference |

**Read [TRAPS.md](TRAPS.md)** before modifying any installer, `createinstallmedia`, OpenCore CLI `--build`, or `softwareupdate` command.

---

## End-to-End Upgrade Workflow

Copy and track this checklist:

```text
Upgrade Progress:
- [ ] Step 0: Pre-flight check (Intel Mac, >=45 GB free disk, >=32 GB USB stick, wired Ethernet handy)
- [ ] Step 1: Stage downloads, verify chunklist, install OCLP, and build host EFI (1-stage-opencore-upgrade.sh)
- [ ] Step 2: Build & verify bootable OpenCore + macOS USB stick (2-build-usb-installer.sh)
- [ ] Step 3: Boot USB via Option/Alt -> EFI Boot -> Install macOS onto internal disk (DO NOT erase)
- [ ] Step 4: Internal SSD OpenCore + auto-update lockdown + Root Patches (3-finish-post-install.sh Pass 1 & 2)
- [ ] Step 5: Install ~/patch.sh and verify GPU Metal, Wi-Fi, SSH, and ~/patch.sh --check
```

### Step 0: Pre-Flight Requirements

1. **Hardware:** OCLP-supported Intel Mac (check `sysctl -n hw.model` against [Dortania Supported Models](https://dortania.github.io/OpenCore-Legacy-Patcher/MODELS.html); requires `x86_64`, Penryn 2008 through 2019 Intel Macs; Sequoia works best on 2012+ Metal-capable Macs with ≥8 GB RAM and SSD).
2. **Disk space:** ≥45 GB free on internal APFS Data volume (`df -h /`).
3. **USB flash drive:** ≥32 GB (`>=28 GB` usable; USB 3.0 takes ~8–12 min, USB 2.0 takes ~30–40 min). Everything on the USB stick will be erased.
4. **Network:** Connect **wired Gigabit Ethernet** if possible — Broadcom legacy Wi-Fi cards will be inactive on first Sequoia boot until Step 4 applies OCLP Root Patches.
5. **Backups:** Time Machine or copy critical app state before starting. **Do NOT erase the internal APFS volume** during OS installation; installing directly onto the existing volume upgrades in place with all apps, users, and data intact.

### Step 1: Stage & Verify Everything on the Target Mac

Copy `scripts/` to `~/oclp-scripts/` on the target Mac (locally or via `scp -r`), then run:

```bash
# Default: latest macOS Sequoia 15.x (pass --macos 14 for Sonoma 14.x)
zsh ~/oclp-scripts/1-stage-opencore-upgrade.sh
```

Then install the downloaded notarized OCLP package once and re-run with `--build-efi-only` (or let Step 1 prompt for `sudo` if interactive):

```bash
sudo installer -pkg ~/macos-oclp-upgrade/OpenCore-Patcher.pkg -target /
zsh ~/oclp-scripts/1-stage-opencore-upgrade.sh --build-efi-only
```

What Step 1 guarantees:
- Uses **only native macOS `zsh` + `curl` + `perl` (`Digest::SHA`)** — never calls `/usr/bin/python3` (which hangs on older Macs without Xcode Command Line Tools).
- Queries Apple's live `swscan.apple.com` catalog for the newest `15.x` (or `14.x`) `InstallAssistant.pkg` and verifies **every 10 MB SHA-256 chunk** against Apple's `.integrityDataV1` (`CNKL` chunklist).
- Builds OpenCore EFI **directly on the target Mac** (`--build --disable_sip`) so real PCIe device paths AND root-patching SIP (`0x03080000` / `0x803`) are embedded.

### Step 2: Build & Verify the USB Installer

Plug in the ≥32 GB USB flash drive and run:

```bash
# Auto-detects if exactly one external physical USB disk is attached, or pass --usb /dev/diskN
sudo zsh ~/oclp-scripts/2-build-usb-installer.sh
```

Wait until it prints **`READY TO REBOOT`**. Do not interrupt during `createinstallmedia` or `hdiutil verify`.

### Step 3: Boot from USB & Upgrade macOS In-Place

1. Reboot the Mac while holding **`Option`** (**`Alt`** on a Windows keyboard) immediately at power-on.
2. **First boot picker (Apple firmware):** Select **`EFI Boot`** (the OpenCore icon).
3. **Second boot picker (OpenCore):** Select **`Install macOS Sequoia`** (or Sonoma).
4. In macOS Recovery, click **Install macOS** and choose your existing internal disk (e.g., `Macintosh HD` / `MacSSD`). **Do NOT open Disk Utility to erase the internal drive.**
5. The Mac will reboot 3–4 times automatically over ~35–50 minutes (OpenCore handles the intermediate installer stages automatically as long as the USB stick remains plugged in).

### Step 4: Internal SSD Boot, Auto-Update Lockdown & Root Patches

Once logged into the upgraded macOS desktop (via screen or SSH over wired Ethernet):

```bash
# Pass 1: Disables auto-updates (blocks Tahoe 26), installs Metallib, writes OpenCore to internal disk0s1
sudo zsh ~/oclp-scripts/3-finish-post-install.sh
```

Then:
1. **Unplug the USB flash drive** and **reboot** the Mac (`sudo reboot`).
   *(Note: on the very first unplug reboot, Apple firmware may briefly flash the `support.apple.com/mac/startup` 🚫 icon for ~2 seconds while trying the old NVRAM entry, then automatically fall back to `disk0s1/EFI/BOOT/BOOTx64.efi` and boot OpenCore + macOS normally! To skip that flash permanently, hold `Option`/`Alt` once at boot and press **`Ctrl` + `Enter`** on `EFI Boot`.)*
2. After rebooting onto internal SSD OpenCore, run **Pass 2** to apply GPU Metal + Wi-Fi root patches:

```bash
# Pass 2: Detects SIP 0x803 is active and runs OpenCore-Patcher --patch_sys_vol
sudo zsh ~/oclp-scripts/3-finish-post-install.sh
sudo reboot
```

### Step 5: Install `~/patch.sh` & Verify Post-Upgrade Health

```bash
cp ~/oclp-scripts/4-patch-macos.sh ~/patch.sh
chmod +x ~/patch.sh
ln -sf ~/patch.sh ~/Desktop/patch.sh

# Dry-run verification (no sudo required):
~/patch.sh --check
```

Confirm all four indicators:
- `sw_vers` shows `15.x.y` (or `14.x.y`).
- `system_profiler SPDisplaysDataType | grep -E "VRAM|Metal"` shows full GPU VRAM (e.g. `1536 MB`) and `Metal Support: Metal 2` / `Metal 3` (NOT `31 MB` / `7 MB`).
- Both Ethernet and Wi-Fi interfaces report `status: active`.
- `~/patch.sh --check` shows `Root patches: ACTIVE` and `[BLOCKED MAJOR OS]` on any `macOS Tahoe 26.*` listing.

Once satisfied, reclaim ~34 GB of staging space:

```bash
sudo rm -rf ~/macos-oclp-upgrade "/Applications/Install macOS Sequoia.app" "/Applications/Install macOS Sonoma.app"
```

---

## Cross-Mac / Non-macOS Target Workflow (Linux, Windows, Blank Drive, or Reusing USB)

Use this workflow when the target Intel Mac currently runs **Linux (Kubuntu/Ubuntu)**, **Windows**, or won't boot macOS — so you cannot SSH into macOS on it yet and must prepare the USB stick on a **helper Mac** (Intel *or* Apple Silicon).

### 1. Identify the Target Mac's `ModelIdentifier`
- **From Linux on the target Mac (if booted):** `cat /sys/class/dmi/id/product_name` (prints e.g. `iMac14,2`).
- **From physical case markings (`Axxxx` + `EMC xxxx` on foot/bottom):** Look up the exact `ModelIdentifier` on EveryMac or [Dortania Models](https://dortania.github.io/OpenCore-Legacy-Patcher/MODELS.html) (for example, `iMac A1419 EMC 2639 Late 2013` → **`iMac14,2`**; `Mac mini A1347 EMC 2840 Late 2014` → **`Macmini7,1`**). Never reuse another model's EFI blindly — GPU kexts/AMFI rules (such as NVIDIA Kepler `CSLVFixup.kext` on `iMac14,2`) and SMBIOS board IDs differ per model.

### 2. Prepare or Re-Target the USB Stick on Any Helper Mac
- **Already have a verified OpenCore macOS USB stick from an earlier Mac? (~10 seconds):**
  Plug the existing USB stick into your helper Mac and swap *only* its 2 MB EFI partition:
  ```bash
  sudo zsh ~/oclp-scripts/5-swap-usb-model-efi.sh --model iMac14,2
  ```
- **Starting with a blank USB stick on a helper Mac (Intel or Apple Silicon):**
  ```bash
  zsh ~/oclp-scripts/1-stage-opencore-upgrade.sh --model iMac14,2
  sudo installer -pkg ~/macos-oclp-upgrade/OpenCore-Patcher.pkg -target /
  zsh ~/oclp-scripts/1-stage-opencore-upgrade.sh --model iMac14,2 --build-efi-only
  sudo zsh ~/oclp-scripts/2-build-usb-installer.sh
  ```

### 3. Boot Past GRUB / Windows & Wipe the Non-macOS Drive Cleanly
1. Plug the USB stick into the target Mac, power on, and immediately hold **`Option`** (**`Alt`** on a Windows keyboard) — Apple's Startup Manager bypasses Linux GRUB / Windows Boot Manager completely.
2. Select **`EFI Boot`** (OpenCore) → **`Install macOS Sequoia`** (or Sonoma).
3. In macOS Recovery, open **Disk Utility** *before* clicking Install:
   - Click **View → Show All Devices** (top-left of Disk Utility — mandatory so the physical disk above Linux `ext4`/swap/NTFS partitions is visible).
   - **Single internal SSD / drive:** Select the top-level internal physical disk → **Erase** → Name: `Macintosh HD`, Format: **`APFS`**, Scheme: **`GUID Partition Map`**.
   - **Dual internal drives (factory Fusion Drive, e.g. `121 GB Apple SSD` blade + `1 TB`/`3 TB` HDD on 27" iMacs / Mac minis):** Either erase both as `GUID Partition Map` and install onto the **Apple SSD** (fastest), *or* open **Utilities → Terminal** and run `diskutil resetFusion` (type `Yes`) to bond them into a single Fusion APFS container.
4. Quit Disk Utility → click **Install macOS** → choose `Macintosh HD`. Leave the USB stick plugged in across all 3–4 automatic reboots.

### 4. Finish Post-Install on the Newly Installed Mac
Once at the macOS desktop, either toggle **System Settings → General → Sharing → Remote Login** on to finish over SSH, or run **Step 4** (`3-finish-post-install.sh` Pass 1 & Pass 2) and **Step 5** (`4-patch-macos.sh`) directly on the Mac. Notice `3-finish-post-install.sh` rebuilds OpenCore **without** `--model`, replacing the generic USB `--model` EFI with live host-probed PCIe device paths on internal `disk0s1`.

---

## Ongoing Maintenance (`~/patch.sh`)

- **Check status anytime (no `sudo`):** `~/patch.sh --check`
- **Apply updates (single command across both reboots):** `sudo ~/patch.sh`
  - Updates OCLP + internal `disk0s1` EFI first if Dortania published a new release.
  - Whitelists `macOS Sequoia 15.*` (or `Sonoma 14.*`) + `Safari*` / `Command Line Tools*` while blocking `macOS Tahoe 26.*`+.
  - Confirms Dortania's exact-build `MetallibSupportPkg` is available (and pre-installs it to local SSD) *before* starting an OS update, then arms a self-removing one-shot LaunchDaemon that automatically re-applies `--patch_sys_vol` after the OS update reboot.

---

## Quick Symptom → Action

| Symptom | Cause | Fix |
|---------|-------|-----|
| `"Installation cannot proceed because the installer is damaged"` in Recovery | `InstallAssistant.pkg` unpacked with `pkgutil --expand-full` instead of `/usr/sbin/installer`, stripping Apple's 15 MB XAR signature from `SharedSupport.dmg` (or wrong Mac clock) | Check `date`; rebuild USB with `scripts/2-build-usb-installer.sh` (uses `/usr/sbin/installer -pkg`) |
| `createinstallmedia: does not appear to be a valid OS installer` | Stale `/Volumes/Shared Support` mount or `/Applications` validation bug | `2-build-usb-installer.sh` detaches `/Volumes/Shared Support*` and APFS-clones to `/private/tmp/oclp-ia/` |
| `Cannot run patching` in OCLP after upgrade | OpenCore CLI `--build` was run without `--disable_sip` (`csr-active-config = 0x0`) | Run `3-finish-post-install.sh` Pass 1 (`--build --disable_sip` → `0x803`), reboot, then run Pass 2 |
| Sluggish 4K UI, `VRAM: 31 MB`, `photolibraryd` / `WindowServer` high CPU, Wi-Fi dead | Root volume unpatched after OS install/update (plus 1st-hour Spotlight/Photos migration) | Run `3-finish-post-install.sh` Pass 2 (or `sudo ~/patch.sh`) and reboot |
| Can't find `sshd` toggle in Sequoia UI | Apple moved *Sharing* inside *General* | **System Settings → General → Sharing → Remote Login** (or `nc -zv localhost 22`) |
| Brief 🚫 `support.apple.com/mac/startup` screen then boots fine | Old NVRAM entry tries native Apple `boot.efi` first, then falls back to `disk0s1/EFI/BOOT/BOOTx64.efi` | Hold `Option`/`Alt` once at power-on, then hold **`Ctrl` + `Enter`** on `EFI Boot` |
