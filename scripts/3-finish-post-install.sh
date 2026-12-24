#!/bin/zsh
# 3-finish-post-install.sh
# Run with sudo AFTER upgrading macOS via the USB installer:
#   - Pass 1 (while booted from USB OpenCore or before SIP 0x803 is active):
#       1. Disables automatic macOS OS update downloads/staging (blocks incompatible Tahoe 26+
#          and prevents background staging from breaking root patches; keeps XProtect enabled)
#       2. Installs OpenCore-Patcher.pkg + pre-downloaded MetallibSupportPkg.pkg
#       3. Builds fresh host-probed OpenCore EFI (--build --disable_sip -> 0x803) and installs
#          it onto internal SSD /dev/disk0s1 (including EFI/BOOT/BOOTx64.efi UEFI fallback)
#   - Pass 2 (after unplugging USB and rebooting onto internal SSD OpenCore):
#       1. Blesses /dev/disk0s1 as primary boot device if allowed
#       2. Runs OpenCore-Patcher --patch_sys_vol to activate Metal GPU + Broadcom Wi-Fi

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo:"
  echo "  sudo zsh $0"
  exit 1
fi

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)
[[ -z "$REAL_HOME" ]] && REAL_HOME="$HOME"
STAGE_DIR="${STAGE_DIR:-$REAL_HOME/macos-oclp-upgrade}"
OCLP_APP="/Library/Application Support/Dortania/OpenCore-Patcher.app"
OCLP_BIN="$OCLP_APP/Contents/MacOS/OpenCore-Patcher"

CUR_VER=$(sw_vers -productVersion)
CUR_BUILD=$(sw_vers -buildVersion)
HOST_MODEL=$(sysctl -n hw.model)

echo "=== Finishing macOS $CUR_VER ($CUR_BUILD) + OpenCore Post-Install ($HOST_MODEL) ==="

# 1. Lock down automatic background OS downloads/installs (keep XProtect definitions active)
echo "[1] Disabling automatic macOS OS downloads/upgrades (keeping XProtect active) ..."
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
defaults write /Library/Preferences/com.apple.commerce AutoUpdate -bool false
defaults write /Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall -bool true
defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool true

# 2. Install staged OpenCore-Patcher.pkg + MetallibSupportPkg.pkg if present
if [[ -f "$STAGE_DIR/OpenCore-Patcher.pkg" ]]; then
  echo "[2] Ensuring OpenCore-Patcher.pkg is installed ..."
  /usr/sbin/installer -pkg "$STAGE_DIR/OpenCore-Patcher.pkg" -target / >/dev/null
fi

if [[ ! -x "$OCLP_BIN" ]]; then
  echo "ERROR: $OCLP_BIN not found. Install OpenCore-Patcher.pkg first."
  exit 1
fi

if [[ -f "$STAGE_DIR/MetallibSupportPkg.pkg" && ! -d "/Library/Application Support/Dortania/MetallibSupportPkg/$CUR_VER-$CUR_BUILD" ]]; then
  echo "[2b] Installing pre-staged MetallibSupportPkg ($CUR_VER-$CUR_BUILD) ..."
  /usr/sbin/installer -pkg "$STAGE_DIR/MetallibSupportPkg.pkg" -target /
fi

# 3. Check whether internal SSD /dev/disk0s1 already booted us with SIP 0x803 (%03%08%00%00)
BOOT_PATH=$(nvram 4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:boot-path 2>/dev/null || true)
CSR_NOW=$(nvram 7C436110-AB2A-4BBB-A880-FE41995C9F82:csr-active-config 2>/dev/null | awk '{print $2}' || true)
DISK0S1_UUID=$(diskutil info /dev/disk0s1 | awk -F": *" '/Disk \/ Partition UUID:/ {print $2}')

NEED_INTERNAL_EFI=0
if [[ "$CSR_NOW" != "%03%08%00%00" ]] || [[ -n "$DISK0S1_UUID" && "$BOOT_PATH" != *"$DISK0S1_UUID"* ]]; then
  NEED_INTERNAL_EFI=1
fi

if [[ $NEED_INTERNAL_EFI -eq 1 ]]; then
  echo "[3] Building fresh OpenCore EFI (--build --disable_sip) and installing to /dev/disk0s1 ..."
  CAP_TMP="/tmp/oclp-post-cap-$$"
  EFI_OUT="/tmp/oclp-post-efi-$$"
  rm -rf "$CAP_TMP" "$EFI_OUT"
  mkdir -p "$CAP_TMP"

  TMPDIR="$CAP_TMP" "$OCLP_BIN" --build --disable_sip >"/tmp/oclp-post-$$.log" 2>&1 &
  BPID=$!
  for i in {1..45}; do
    FOUND=$(find "$CAP_TMP" -path "*/OpenCore-Build/EFI/OC/config.plist" 2>/dev/null | head -1 || true)
    if [[ -n "$FOUND" ]] && grep -q "Validating generated config" "/tmp/oclp-post-$$.log" 2>/dev/null; then
      cp -R "${FOUND%/EFI/OC/config.plist}" "$EFI_OUT"
      break
    fi
    sleep 1
  done
  wait "$BPID" || true
  rm -rf "$CAP_TMP" "/tmp/oclp-post-$$.log"

  if [[ ! -f "$EFI_OUT/EFI/OC/OpenCore.efi" || ! -f "$EFI_OUT/EFI/OC/config.plist" ]]; then
    echo "ERROR: Could not build OpenCore EFI."
    rm -rf "$EFI_OUT"
    exit 1
  fi

  diskutil mount /dev/disk0s1 >/dev/null
  EFI_MNT=$(diskutil info /dev/disk0s1 | awk -F": *" '/Mount Point/ {print $2}')
  rm -rf "$EFI_MNT/EFI/OC" "$EFI_MNT/EFI/BOOT" "$EFI_MNT/System"
  mkdir -p "$EFI_MNT/EFI/BOOT"
  cp -R "$EFI_OUT/EFI/OC" "$EFI_MNT/EFI/OC"
  cp -R "$EFI_OUT/System" "$EFI_MNT/System"
  cp "$EFI_OUT/System/Library/CoreServices/boot.efi" "$EFI_MNT/EFI/BOOT/BOOTx64.efi"
  bless --mount "$EFI_MNT" --file "$EFI_MNT/EFI/BOOT/BOOTx64.efi" --setBoot 2>/dev/null || \
    bless --mount "$EFI_MNT" --file "$EFI_MNT/EFI/BOOT/BOOTx64.efi" 2>/dev/null || true
  sync
  diskutil unmount /dev/disk0s1 >/dev/null
  rm -rf "$EFI_OUT"
fi

if [[ "$CSR_NOW" != "%03%08%00%00" ]]; then
  echo ""
  echo "=================================================================="
  echo "PASS 1 COMPLETE — OpenCore is installed on internal SSD (disk0s1)!"
  echo "Next:"
  echo "  1. Unplug the USB installer flash drive."
  echo "  2. Reboot holding Option (Alt), then hold Ctrl + Enter on 'EFI Boot'"
  echo "     (holding Ctrl permanently saves internal OpenCore as default boot;"
  echo "      even without Option, UEFI fallback boots internal OpenCore automatically)."
  echo "  3. After login, run this exact same command once more for Pass 2:"
  echo "       sudo zsh $0"
  echo "=================================================================="
  exit 0
fi

# Pass 2: Try blessing disk0s1 in NVRAM and apply Post-Install Root Patches
diskutil mount /dev/disk0s1 >/dev/null
EFI_MNT=$(diskutil info /dev/disk0s1 | awk -F": *" '/Mount Point/ {print $2}')
bless --mount "$EFI_MNT" --file "$EFI_MNT/EFI/BOOT/BOOTx64.efi" --setBoot 2>/dev/null || true
sync
diskutil unmount /dev/disk0s1 >/dev/null

echo "[4] Applying OCLP Post-Install Root Patches (--patch_sys_vol) ..."
"$OCLP_BIN" --patch_sys_vol

echo ""
echo "=================================================================="
echo "ALL DONE! Run: sudo reboot"
echo "After reboot, Metal GPU acceleration + Wi-Fi root patches are live."
echo "=================================================================="
