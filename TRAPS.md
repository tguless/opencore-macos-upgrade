# OpenCore macOS Upgrade — Hard-Won Technical Traps

Read these six traps before altering the scripts or improvising manual commands. Every one of these caused real failures on legacy Intel Macs before being solved permanently in `scripts/`.

---

## Trap 1: `"Installation cannot proceed because the installer is damaged"` in Recovery

**Wrong command:**
```bash
# NEVER DO THIS:
pkgutil --expand-full InstallAssistant.pkg expanded/
cp expanded/SharedSupport.dmg "/Applications/Install macOS Sequoia.app/Contents/SharedSupport/SharedSupport.dmg"
```

**Root cause:**
Apple's `InstallAssistant.pkg` (~15.6 GB) is a **hybrid XAR + UDIF** file. When `/usr/sbin/installer -pkg InstallAssistant.pkg -target /` runs, PackageKit's `LinkSharedSupport` postinstall mutation copies the **entire signed `.pkg` file** (including the ~15 MB outer Apple Software Update XAR signature header) directly to `Contents/SharedSupport/SharedSupport.dmg`. Running `file SharedSupport.dmg` on a genuine install therefore prints `xar archive` — **that is normal and required**. Unpacking with `pkgutil --expand-full` strips the 15 MB XAR signature envelope, causing macOS Recovery to reject the USB installer as `"damaged"`.

**Correct method (enforced in `2-build-usb-installer.sh`):**
1. Verify all 10 MB chunks of `InstallAssistant.pkg` against `InstallAssistant.pkg.integrityDataV1` (`CNKL` chunklist).
2. Install `/Applications/Install macOS <Name>.app` strictly via `sudo /usr/sbin/installer -pkg InstallAssistant.pkg -target /`.
3. Verify `pkgutil --check-signature ".../Contents/SharedSupport/SharedSupport.dmg"` reports `Status: signed Apple Software` both before and **after** writing to USB (`hdiutil verify` on the USB stick).

---

## Trap 2: `createinstallmedia` says `"does not appear to be a valid OS installer application"`

**Two triggers:**
1. `/Volumes/Shared Support` (or `Shared Support 1`) is already mounted from an earlier `hdiutil attach` inspection.
2. Apple's `createinstallmedia` has a known path-validation bug when invoked directly from `/Applications` on several macOS builds (documented in OCLP's `create_macos_installer.py`).

**Fix (enforced in `2-build-usb-installer.sh`):**
1. Force-detach all `/Volumes/Shared Support*` mounts first.
2. APFS-clone (`cp -cR`, zero extra disk space, ~1 second) `/Applications/Install macOS <Name>.app` into `/private/tmp/oclp-ia/` and invoke `createinstallmedia` from `/private/tmp/oclp-ia/Install macOS <Name>.app/Contents/Resources/createinstallmedia`.

---

## Trap 3: `/usr/bin/python3` hangs or fails on older macOS without Xcode CLT

On stock Catalina / Big Sur / Monterey / fresh installs without Xcode Command Line Tools, `/usr/bin/python3` is a stub shim that pops a GUI `"xcode-select: note: no developer tools were found"` dialog and exits `1`. Meanwhile, BSD `/usr/bin/sort` lacks GNU `-V`, and BSD `xargs -I{}` caps replacements at 255 bytes.

**Fix:**
All four scripts use **zero Python** and **zero GNU-isms** — only stock `/bin/zsh`, `/usr/bin/curl`, `/usr/bin/perl` (with core XS `Digest::SHA` running at 500+ MB/s for chunklist verification), `/usr/bin/plutil`, `/usr/sbin/pkgutil`, and OCLP's self-contained PyInstaller binary (`/Library/Application Support/Dortania/OpenCore-Patcher.app/Contents/MacOS/OpenCore-Patcher`).

---

## Trap 4: OCLP CLI `--build` defaults to SIP ENABLED (`0x00000000`), blocking Root Patches!

**Symptom:**
After booting the upgraded macOS from an EFI generated with `OpenCore-Patcher --build`, `csrutil status` says `enabled.` and `OpenCore-Patcher --patch_sys_vol` / `--auto_patch` refuses with `- Cannot run patching`.

**Root cause:**
In OCLP's GUI, `sip_status` defaults to allowing root volume patching (`csr-active-config = 0x03080000` / `0x803`). In OCLP's **CLI** (`arguments.py`), `--build` leaves SIP fully enabled (`0x00000000`) **unless `--disable_sip` is explicitly passed**! Additionally, OCLP's compiled PyInstaller binary deletes its temporary `Build-Folder/OpenCore-Build` ~18 seconds after `--build` finishes when unmounting `payloads.dmg`.

**Fix (enforced in `1-stage-opencore-upgrade.sh`, `3-finish-post-install.sh`, and `4-patch-macos.sh`):**
- Always invoke `OpenCore-Patcher --build --disable_sip` (without `--model`, so live host PCIe paths for GPU/Wi-Fi are probed).
- Set `TMPDIR` to a staging directory and copy `OpenCore-Build` out as soon as `Validating generated config` appears in the build log, verifying `csr-active-config` equals `0x03080000` (`AwgAAA==`).

---

## Trap 5: Headless / Hands-Free Internal SSD Boot (`EFI/BOOT/BOOTx64.efi` Fallback)

When SIP NVRAM protections are active, `bless --setBoot` from inside macOS can return `0xe00002bc` / `0xe00002e2`, leaving Apple's old NVRAM `efi-boot-device` pointing to the unpatched APFS Preboot `boot.efi`.

**Fix (enforced in `3-finish-post-install.sh` and `4-patch-macos.sh`):**
Always copy OpenCore's `System/Library/CoreServices/boot.efi` shim to **both**:
- `/Volumes/EFI/System/Library/CoreServices/boot.efi`
- `/Volumes/EFI/EFI/BOOT/BOOTx64.efi`

Even if NVRAM wasn't updated via `Option`/`Ctrl`+`Enter`, Apple's UEFI firmware automatically falls back to `disk0s1/EFI/BOOT/BOOTx64.efi` and boots Sequoia hands-free without any USB stick attached. (Holding `Option`/`Alt` once and pressing `Ctrl` + `Enter` on `EFI Boot` updates NVRAM so it skips the 2-second fallback delay too.)

---

## Trap 6: macOS Sequoia Re-Enables Auto-Updates & Marks `macOS Tahoe 26.x` as `Recommended: YES`

**Two dangers on a freshly installed Sequoia system:**
1. The Sequoia installer resets `AutomaticDownload = 1` and `AutomaticallyInstallMacOSUpdates = 1` in `/Library/Preferences/com.apple.SoftwareUpdate.plist`. Background update staging on Sequoia breaks OCLP root patches on reboot.
2. `softwareupdate --list` advertises **`macOS Tahoe 26.x`** with `Recommended: YES`! Running `softwareupdate -ia` or `softwareupdate -ir` will attempt to install Tahoe `26.x`, which dropped legacy Intel support completely.

**Fix (enforced in `3-finish-post-install.sh` and `4-patch-macos.sh`):**
1. Disable `AutomaticDownload`, `AutomaticallyInstallMacOSUpdates`, and `AutoUpdate` while keeping `ConfigDataInstall = true` and `CriticalUpdateInstall = true` (XProtect malware definitions).
2. Never run `softwareupdate -ia` / `-ir`. `4-patch-macos.sh` parses `softwareupdate --list`, explicitly blocks any major OS outside the current `15.*` (or `14.*`) train, verifies Dortania's exact-build `MetallibSupportPkg` is published and pre-installed on local SSD *before* rebooting, and arms a **self-removing one-shot LaunchDaemon** (which `rm -f`s its own plist on line 1 so it can never boot-loop) to run `--patch_sys_vol` automatically after the OS update reboot.

---

## Trap 7: Target Mac Running Linux / Windows (Model-Specific USB EFI, Hidden `ext4` Partitions & Fusion Drives)

**Three gotchas when converting a Linux/Windows Intel Mac back to patched macOS (or reusing a USB stick across Macs):**
1. **USB OpenCore EFI is model-specific:** An EFI built for `Macmini7,1` (Intel Haswell iGPU) lacks discrete GPU patches/AMFI flags required by e.g. `iMac14,2` (NVIDIA Kepler `CSLVFixup.kext` + AMFI configuration + `Mac-27ADBB7B4CEE8E61` board ID). Always re-target the USB stick's 2 MB EFI partition via `scripts/5-swap-usb-model-efi.sh --model <ModelID>` (or `1-stage-opencore-upgrade.sh --model <ModelID>`). Once macOS is installed on the target Mac, `3-finish-post-install.sh` runs *without* `--model` so internal `disk0s1` gets live host-probed PCIe device paths.
2. **Recovery Disk Utility hides Linux `ext4` / swap partitions by default:** In default *Show Only Volumes* mode, Disk Utility cannot erase a Linux-partitioned disk cleanly. Always select **View → Show All Devices** first and erase the **top-level physical internal disk** as `APFS` + `GUID Partition Map`.
3. **Split factory Fusion Drives (`121 GB Apple SSD` blade + `1 TB`/`3 TB` HDD on 27" iMacs / Mac minis):** Linux installs often split a factory Fusion Drive into two separate disks. Never install APFS macOS onto the spinning HDD alone while an Apple blade SSD sits unused — either format and install onto the **Apple SSD** directly (fastest/most reliable) or run `diskutil resetFusion` in Recovery's **Utilities → Terminal** to bond them back into a single Fusion APFS container before installing.
