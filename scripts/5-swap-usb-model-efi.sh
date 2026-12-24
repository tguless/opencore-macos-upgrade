#!/bin/zsh
# 5-swap-usb-model-efi.sh
# Re-targets an existing OpenCore + macOS USB installer stick to a different Intel Mac
# model in ~10 seconds by rebuilding ONLY the 2 MB EFI partition (--build --model <ModelID>
# --disable_sip), leaving the 16 GB verified macOS installer partition untouched.
#
# Ideal when reusing one USB stick across multiple Macs, or when the target Mac currently
# runs Linux (Kubuntu/Ubuntu), Windows, or has a blank/dead drive.

set -euo pipefail

TARGET_MODEL=""
USB_DISK=""
NO_EJECT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model|-m)
      TARGET_MODEL="${2:-}"
      shift 2
      ;;
    --usb)
      USB_DISK="${2:-}"
      shift 2
      ;;
    --no-eject)
      NO_EJECT=1
      shift
      ;;
    --help|-h)
      echo "Usage:"
      echo "  sudo zsh 5-swap-usb-model-efi.sh --model <ModelID> [--usb /dev/diskN] [--no-eject]"
      echo ""
      echo "Example (27-inch Late 2013 iMac A1419 EMC 2639):"
      echo "  sudo zsh 5-swap-usb-model-efi.sh --model iMac14,2"
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)"
      exit 1
      ;;
  esac
done

if [[ -z "$TARGET_MODEL" ]]; then
  echo "ERROR: --model <ModelID> is required (e.g. --model iMac14,2 or --model MacBookPro11,5)."
  exit 1
fi

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo:"
  echo "  sudo zsh $0 --model $TARGET_MODEL"
  exit 1
fi

OCLP_APP="/Library/Application Support/Dortania/OpenCore-Patcher.app"
OCLP_BIN="$OCLP_APP/Contents/MacOS/OpenCore-Patcher"
if [[ ! -x "$OCLP_BIN" ]]; then
  echo "ERROR: OpenCore-Patcher not found at '$OCLP_BIN'. Install OpenCore-Patcher.pkg on this Mac first."
  exit 1
fi

# 1. Locate external USB installer stick safely
if [[ -z "$USB_DISK" ]]; then
  typeset -a EXT_DISKS
  while IFS= read -r d; do
    [[ -n "$d" ]] && EXT_DISKS+=("$d")
  done < <(diskutil list external physical | awk '/^\/dev\/disk[0-9]+/ {print $1}')

  if (( ${#EXT_DISKS[@]} == 0 )); then
    echo "ERROR: No external physical USB disk detected. Plug in your OpenCore macOS USB stick first."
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

diskutil mount "${USB_DISK}s2" >/dev/null 2>&1 || true
INSTALLER_MNT=$(diskutil info "${USB_DISK}s2" | awk -F": *" '/Mount Point/ {print $2}')
if [[ -z "$INSTALLER_MNT" ]] || ! ls -d "$INSTALLER_MNT/Install macOS "*.app >/dev/null 2>&1; then
  echo "ERROR: ${USB_DISK}s2 does not contain an 'Install macOS *.app' bundle."
  echo "Use 2-build-usb-installer.sh first to create a full macOS installer USB."
  exit 1
fi

# 2. Build OpenCore EFI for TARGET_MODEL with root-patching SIP (0x803)
echo "[1/2] Building OpenCore EFI for model '$TARGET_MODEL' (--build --model $TARGET_MODEL --disable_sip) ..."
CAP_TMP="/tmp/oclp-swap-cap-$$"
EFI_OUT="/tmp/oclp-swap-efi-$$"
BUILD_LOG="/tmp/oclp-swap-$$.log"
rm -rf "$CAP_TMP" "$EFI_OUT" "$BUILD_LOG"
mkdir -p "$CAP_TMP"

TMPDIR="$CAP_TMP" "$OCLP_BIN" --build --model "$TARGET_MODEL" --disable_sip >"$BUILD_LOG" 2>&1 &
BPID=$!
for i in {1..45}; do
  FOUND=$(find "$CAP_TMP" -path "*/OpenCore-Build/EFI/OC/config.plist" 2>/dev/null | head -1 || true)
  if [[ -n "$FOUND" ]] && grep -q "Validating generated config" "$BUILD_LOG" 2>/dev/null; then
    cp -R "${FOUND%/EFI/OC/config.plist}" "$EFI_OUT"
    break
  fi
  sleep 1
done
wait "$BPID" || true
rm -rf "$CAP_TMP"

if [[ ! -f "$EFI_OUT/EFI/OC/OpenCore.efi" || ! -f "$EFI_OUT/EFI/OC/config.plist" ]]; then
  echo "ERROR: Failed to build OpenCore EFI for '$TARGET_MODEL' (check model identifier spelling)."
  cat "$BUILD_LOG" || true
  rm -rf "$EFI_OUT" "$BUILD_LOG"
  exit 1
fi
rm -f "$BUILD_LOG"

CSR_B64=$(plutil -extract NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.csr-active-config raw "$EFI_OUT/EFI/OC/config.plist")
if [[ "$CSR_B64" != "AwgAAA==" ]]; then
  echo "ERROR: Unexpected csr-active-config '$CSR_B64' (expected AwgAAA== / 0x803)."
  rm -rf "$EFI_OUT"
  exit 1
fi

# 3. Replace ONLY the 2 MB EFI partition on the USB stick
echo "[2/2] Updating ${USB_DISK}s1 EFI partition for $TARGET_MODEL ..."
diskutil mount "${USB_DISK}s1" >/dev/null
EFI_MNT=$(diskutil info "${USB_DISK}s1" | awk -F": *" '/Mount Point/ {print $2}')
if [[ -z "$EFI_MNT" || ! -d "$EFI_MNT" ]]; then
  echo "ERROR: Could not mount ${USB_DISK}s1"
  rm -rf "$EFI_OUT"
  exit 1
fi

rm -rf "$EFI_MNT/EFI/OC" "$EFI_MNT/EFI/BOOT" "$EFI_MNT/System"
mkdir -p "$EFI_MNT/EFI/BOOT"
cp -R "$EFI_OUT/EFI/OC" "$EFI_MNT/EFI/OC"
cp -R "$EFI_OUT/System" "$EFI_MNT/System"
cp "$EFI_OUT/System/Library/CoreServices/boot.efi" "$EFI_MNT/EFI/BOOT/BOOTx64.efi"
bless --mount "$EFI_MNT" --file "$EFI_MNT/EFI/BOOT/BOOTx64.efi" 2>/dev/null || true
sync
diskutil unmount "${USB_DISK}s1" >/dev/null
rm -rf "$EFI_OUT"

if [[ $NO_EJECT -eq 0 ]]; then
  diskutil eject "$USB_DISK" >/dev/null || true
fi

echo ""
echo "=================================================================="
echo "USB EFI UPDATED FOR $TARGET_MODEL!"
echo "1. Plug the USB stick into the $TARGET_MODEL Mac."
echo "2. Power on holding Option (Alt) -> EFI Boot -> Install macOS."
echo "3. If wiping Linux/Windows: Disk Utility -> View -> Show All Devices"
echo "   -> Erase top-level internal drive as APFS + GUID Partition Map."
echo "=================================================================="
