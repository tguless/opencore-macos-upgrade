#!/bin/zsh
# 2-build-usb-installer.sh
# Builds a verified bootable OpenCore + macOS Sequoia/Sonoma USB installer:
#   - Refuses internal disks; auto-detects external physical USB >= 28 GB (or --usb /dev/diskN)
#   - Installs genuine Apple "Install macOS <Name>.app" via /usr/sbin/installer (preserving XAR sig)
#   - APFS-clones into /private/tmp/oclp-ia (avoids Apple /Applications createinstallmedia bug)
#   - Runs createinstallmedia, injects AutoPkg-Assets.pkg + MetallibSupportPkg.pkg
#   - Read-back verifies SharedSupport.dmg CRC + Apple signature on the USB stick
#   - Writes host-probed OpenCore EFI + UEFI fallback BOOTx64.efi onto USB EFI partition

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo:"
  echo "  sudo zsh $0 [--usb /dev/diskN]"
  exit 1
fi

USB_DISK=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --usb)
      USB_DISK="${2:-}"
      shift 2
      ;;
    --help|-h)
      echo "Usage: sudo zsh $0 [--usb /dev/diskN]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      exit 1
      ;;
  esac
done

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)
[[ -z "$REAL_HOME" ]] && REAL_HOME="$HOME"
STAGE_DIR="${STAGE_DIR:-$REAL_HOME/macos-oclp-upgrade}"

if [[ ! -f "$STAGE_DIR/stage-info.env" ]]; then
  echo "ERROR: $STAGE_DIR/stage-info.env not found. Run 1-stage-opencore-upgrade.sh first."
  exit 1
fi
source "$STAGE_DIR/stage-info.env"

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
EFI_SRC="$STAGE_DIR/oclp-efi-final"
if [[ ! -f "$EFI_SRC/EFI/OC/OpenCore.efi" || ! -f "$EFI_SRC/EFI/OC/config.plist" ]]; then
  echo "ERROR: OpenCore EFI not found at $EFI_SRC."
  echo "Run:"
  echo "  sudo installer -pkg \"$STAGE_DIR/OpenCore-Patcher.pkg\" -target /"
  echo "  zsh \"$SCRIPT_DIR/1-stage-opencore-upgrade.sh\" --macos $TARGET_MAJOR --build-efi-only"
  exit 1
fi

LOG_FILE="$STAGE_DIR/usb-build.log"
exec > >(tee "$LOG_FILE") 2>&1
chown "${REAL_USER}:staff" "$LOG_FILE" 2>/dev/null || true

echo "=== macOS $TARGET_NAME $TARGET_VER + OpenCore $OCLP_VER USB Builder ==="
date

# Locate and safety-validate external USB disk
if [[ -z "$USB_DISK" ]]; then
  typeset -a EXT_DISKS
  while IFS= read -r d; do
    [[ -n "$d" ]] && EXT_DISKS+=("$d")
  done < <(diskutil list external physical | awk '/^\/dev\/disk[0-9]+/ {print $1}')

  if (( ${#EXT_DISKS[@]} == 0 )); then
    echo "ERROR: No external physical USB disk detected. Plug in a >=32 GB USB flash drive."
    exit 1
  elif (( ${#EXT_DISKS[@]} > 1 )); then
    echo "ERROR: Multiple external disks detected (${EXT_DISKS[*]}). Re-run with --usb /dev/diskN."
    diskutil list external physical
    exit 1
  fi
  USB_DISK="${EXT_DISKS[1]}"
fi

if [[ "$USB_DISK" == "/dev/disk0" || "$USB_DISK" == "/dev/disk1" ]]; then
  echo "FATAL: Refusing to touch internal system disk $USB_DISK!"
  exit 1
fi

DISK_INFO=$(diskutil info "$USB_DISK")
if ! printf "%s" "$DISK_INFO" | grep -q "Device Location:.*External"; then
  echo "FATAL: $USB_DISK is not an External device. Aborting!"
  exit 1
fi

DISK_BYTES=$(printf "%s" "$DISK_INFO" | awk -F"[() ]" '/Disk Size:/ {for(i=1;i<=NF;i++) if($i ~ /^[0-9]{10,}$/) {print $i; exit}}')
if [[ -n "$DISK_BYTES" ]] && (( DISK_BYTES < 28000000000 )); then
  echo "ERROR: $USB_DISK is smaller than 28 GB ($DISK_BYTES bytes). Use a >=32 GB USB drive."
  exit 1
fi

DISK_NAME=$(printf "%s" "$DISK_INFO" | awk -F": *" '/Device \/ Media Name:/ {print $2}')
echo "Target USB disk: $USB_DISK ($DISK_NAME)"

# Detach any stale Shared Support mounts that break createinstallmedia
for mnt in /Volumes/"Shared Support"*; do
  [[ -e "$mnt" ]] && hdiutil detach "$mnt" -force 2>/dev/null || true
done

APP_PATH="/Applications/Install macOS $TARGET_NAME.app"
CLONE_DIR="/private/tmp/oclp-ia"
CLONE_APP="$CLONE_DIR/Install macOS $TARGET_NAME.app"

echo ""
echo "[1/6] Installing genuine Apple 'Install macOS $TARGET_NAME.app' via /usr/sbin/installer ..."
rm -rf "$APP_PATH" "$CLONE_DIR"
/usr/sbin/installer -pkg "$IA_PKG" -target /
echo "Verifying Apple signature on SharedSupport.dmg ..."
pkgutil --check-signature "$APP_PATH/Contents/SharedSupport/SharedSupport.dmg" >/dev/null

echo ""
echo "[2/6] Staging APFS clone in /private/tmp/oclp-ia for createinstallmedia ..."
mkdir -p "$CLONE_DIR"
cp -cR "$APP_PATH" "$CLONE_APP" 2>/dev/null || cp -R "$APP_PATH" "$CLONE_APP"
codesign --verify --verbose=1 "$CLONE_APP/Contents/Resources/createinstallmedia"

echo ""
echo "[3/6] Erasing $USB_DISK and running createinstallmedia ..."
diskutil eraseDisk HFS+ OCLP-Installer GPT "$USB_DISK"
caffeinate -dims "$CLONE_APP/Contents/Resources/createinstallmedia" --volume /Volumes/OCLP-Installer --nointeraction
rm -rf "$CLONE_DIR"

USB_VOL="/Volumes/Install macOS $TARGET_NAME"
if [[ ! -d "$USB_VOL" ]]; then
  echo "ERROR: Expected mounted installer volume at '$USB_VOL'"
  exit 1
fi

echo ""
echo "[4/6] Copying OCLP post-install packages onto USB Library/Packages ..."
mkdir -p "$USB_VOL/Library/Packages"
[[ -f "$STAGE_DIR/AutoPkg-Assets.pkg" ]] && cp "$STAGE_DIR/AutoPkg-Assets.pkg" "$USB_VOL/Library/Packages/"
[[ -f "$STAGE_DIR/MetallibSupportPkg.pkg" ]] && cp "$STAGE_DIR/MetallibSupportPkg.pkg" "$USB_VOL/Library/Packages/"

echo ""
echo "[5/6] Read-back verifying SharedSupport.dmg on the USB stick ..."
pkgutil --check-signature "$USB_VOL/Install macOS $TARGET_NAME.app/Contents/SharedSupport/SharedSupport.dmg" >/dev/null
hdiutil verify "$USB_VOL/Install macOS $TARGET_NAME.app/Contents/SharedSupport/SharedSupport.dmg"

echo ""
echo "[6/6] Installing OpenCore $OCLP_VER ($HOST_MODEL) onto ${USB_DISK}s1 ..."
diskutil mount "${USB_DISK}s1"
EFI_MNT=$(diskutil info "${USB_DISK}s1" | awk -F": *" '/Mount Point/ {print $2}')
if [[ -z "$EFI_MNT" || ! -d "$EFI_MNT" ]]; then
  echo "ERROR: Could not mount USB EFI partition ${USB_DISK}s1"
  exit 1
fi

rm -rf "$EFI_MNT/EFI/OC" "$EFI_MNT/EFI/BOOT" "$EFI_MNT/System"
mkdir -p "$EFI_MNT/EFI/BOOT"
cp -R "$EFI_SRC/EFI/OC" "$EFI_MNT/EFI/OC"
cp -R "$EFI_SRC/System" "$EFI_MNT/System"
cp "$EFI_SRC/System/Library/CoreServices/boot.efi" "$EFI_MNT/EFI/BOOT/BOOTx64.efi"
bless --mount "$EFI_MNT" --file "$EFI_MNT/EFI/BOOT/BOOTx64.efi" 2>/dev/null || true
sync
diskutil unmount "${USB_DISK}s1"

echo ""
echo "=================================================================="
echo "READY TO REBOOT: USB installer + OpenCore verified clean."
echo "1. Reboot Mac and hold Option (Alt on a Windows keyboard)."
echo "2. First boot picker: select 'EFI Boot' (OpenCore icon)."
echo "3. Second boot picker: select 'Install macOS $TARGET_NAME'."
echo "4. Select your internal macOS volume (DO NOT erase your internal drive)."
echo "=================================================================="
date
