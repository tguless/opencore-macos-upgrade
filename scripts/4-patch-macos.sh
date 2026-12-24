#!/bin/zsh
# 4-patch-macos.sh (install as ~/patch.sh)
# Safe single-command updater for any OCLP-patched Intel Mac on Sequoia 15.x or Sonoma 14.x:
#   ~/patch.sh --check        # Dry-run check (no sudo needed)
#   sudo ~/patch.sh           # Update OCLP, Safari/CLT, minor macOS dot updates, & root patches
#   sudo ~/patch.sh --force   # Proceed with OS dot update even if MetallibSupportPkg isn't out yet

set -euo pipefail

MODE="apply"
FORCE_NO_METALLIB=0
for arg in "$@"; do
  case "$arg" in
    --check|-n) MODE="check" ;;
    --force)    FORCE_NO_METALLIB=1 ;;
    --help|-h)
      echo "Usage:"
      echo "  ~/patch.sh --check        # Check OCLP + macOS minor update status (no sudo needed)"
      echo "  sudo ~/patch.sh           # Safely apply OCLP + minor macOS updates + root patches"
      echo "  sudo ~/patch.sh --force   # Proceed even if matching MetallibSupportPkg is not published yet"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (use --help)"
      exit 1
      ;;
  esac
done

if [[ "$MODE" == "apply" && $EUID -ne 0 ]]; then
  echo "Please run with sudo to apply updates (or use --check without sudo):"
  echo "  sudo ~/patch.sh"
  exit 1
fi

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)
[[ -z "$REAL_HOME" ]] && REAL_HOME="$HOME"

LOG_FILE="$REAL_HOME/patch.log"
OCLP_APP="/Library/Application Support/Dortania/OpenCore-Patcher.app"
OCLP_BIN="$OCLP_APP/Contents/MacOS/OpenCore-Patcher"
POST_PLIST="/Library/LaunchDaemons/local.oclp.post-update-patch.plist"
POST_SCRIPT="/usr/local/libexec/oclp-post-update-patch.zsh"
HOST_MODEL=$(sysctl -n hw.model)

log() {
  local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  echo "$msg"
  if [[ -w "$LOG_FILE" || $EUID -eq 0 ]]; then
    echo "$msg" >> "$LOG_FILE"
    [[ $EUID -eq 0 ]] && chown "${REAL_USER}:staff" "$LOG_FILE" 2>/dev/null || true
  fi
}

rebuild_internal_opencore() {
  log "Rebuilding OpenCore EFI (--build --disable_sip) for $HOST_MODEL ..."
  local cap_tmp="/tmp/oclp-rebuild-$$"
  local efi_out="/tmp/oclp-efi-out-$$"
  rm -rf "$cap_tmp" "$efi_out"
  mkdir -p "$cap_tmp"

  TMPDIR="$cap_tmp" "$OCLP_BIN" --build --disable_sip >"/tmp/oclp-rebuild-$$.log" 2>&1 &
  local bpid=$!
  local found=""
  for i in {1..45}; do
    found=$(find "$cap_tmp" -path "*/OpenCore-Build/EFI/OC/config.plist" 2>/dev/null | head -1 || true)
    if [[ -n "$found" ]] && grep -q "Validating generated config" "/tmp/oclp-rebuild-$$.log" 2>/dev/null; then
      cp -R "${found%/EFI/OC/config.plist}" "$efi_out"
      break
    fi
    sleep 1
  done
  wait "$bpid" || true
  rm -rf "$cap_tmp" "/tmp/oclp-rebuild-$$.log"

  if [[ ! -f "$efi_out/EFI/OC/OpenCore.efi" || ! -f "$efi_out/EFI/OC/config.plist" ]]; then
    log "ERROR: Failed to capture rebuilt OpenCore EFI."
    rm -rf "$efi_out"
    return 1
  fi

  log "Writing updated OpenCore EFI to internal SSD (/dev/disk0s1) ..."
  diskutil mount /dev/disk0s1 >/dev/null
  local efi_mnt
  efi_mnt=$(diskutil info /dev/disk0s1 | awk -F": *" '/Mount Point/ {print $2}')
  if [[ -z "$efi_mnt" || ! -d "$efi_mnt" ]]; then
    log "ERROR: Could not mount /dev/disk0s1."
    rm -rf "$efi_out"
    return 1
  fi

  rm -rf "$efi_mnt/EFI/OC" "$efi_mnt/EFI/BOOT" "$efi_mnt/System"
  mkdir -p "$efi_mnt/EFI/BOOT"
  cp -R "$efi_out/EFI/OC" "$efi_mnt/EFI/OC"
  cp -R "$efi_out/System" "$efi_mnt/System"
  cp "$efi_out/System/Library/CoreServices/boot.efi" "$efi_mnt/EFI/BOOT/BOOTx64.efi"
  sync
  diskutil unmount /dev/disk0s1 >/dev/null
  rm -rf "$efi_out"
  log "Internal SSD OpenCore EFI updated successfully."
}

install_post_update_hook() {
  mkdir -p /usr/local/libexec
  cat <<HOOK > "$POST_SCRIPT"
#!/bin/zsh
# Self-removing one-shot post-OS-update OCLP root patcher (never boot-loops)
rm -f /Library/LaunchDaemons/local.oclp.post-update-patch.plist

LOG="$LOG_FILE"
OCLP_BIN="/Library/Application Support/Dortania/OpenCore-Patcher.app/Contents/MacOS/OpenCore-Patcher"

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] [post-update-hook] Booted after macOS update (\$(sw_vers -productVersion) / \$(sw_vers -buildVersion))." >> "\$LOG"
chown "${REAL_USER}:staff" "\$LOG" 2>/dev/null || true

for i in {1..30}; do
  ifconfig en0 2>/dev/null | grep -q "status: active" && break
  sleep 2
done

if diskutil apfs listSnapshots / | grep -q "com.apple.bless\\."; then
  echo "[\$(date '+%Y-%m-%d %H:%M:%S')] [post-update-hook] Root volume already patched; nothing to do." >> "\$LOG"
  exit 0
fi

echo "[\$(date '+%Y-%m-%d %H:%M:%S')] [post-update-hook] Applying OCLP root patches (--patch_sys_vol) ..." >> "\$LOG"
PATCH_TMP="/tmp/oclp-post-patch-\$\$.log"
if "\$OCLP_BIN" --patch_sys_vol > "\$PATCH_TMP" 2>&1 && grep -q "Patching complete" "\$PATCH_TMP"; then
  cat "\$PATCH_TMP" >> "\$LOG"
  rm -f "\$PATCH_TMP"
  echo "[\$(date '+%Y-%m-%d %H:%M:%S')] [post-update-hook] Root patches complete! Rebooting in 1 minute to activate Metal + Wi-Fi." >> "\$LOG"
  /sbin/shutdown -r +1 "OCLP root patches applied; finishing reboot"
else
  cat "\$PATCH_TMP" >> "\$LOG" 2>/dev/null || true
  rm -f "\$PATCH_TMP"
  echo "[\$(date '+%Y-%m-%d %H:%M:%S')] [post-update-hook] WARNING: Automatic root patch did not complete cleanly. Run: sudo ~/patch.sh" >> "\$LOG"
fi
HOOK
  chmod 755 "$POST_SCRIPT"
  chown root:wheel "$POST_SCRIPT"

  cat <<'PLIST' > "$POST_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.oclp.post-update-patch</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string>
    <string>/usr/local/libexec/oclp-post-update-patch.zsh</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
PLIST
  chmod 644 "$POST_PLIST"
  chown root:wheel "$POST_PLIST"
}

CUR_VER=$(sw_vers -productVersion)
CUR_BUILD=$(sw_vers -buildVersion)
CUR_MAJOR="${CUR_VER%%.*}"
case "$CUR_MAJOR" in
  15) OS_FAMILY="macOS Sequoia 15." ;;
  14) OS_FAMILY="macOS Sonoma 14." ;;
  13) OS_FAMILY="macOS Ventura 13." ;;
  *)
    echo "ERROR: Unsupported current macOS major version '$CUR_MAJOR' ($CUR_VER)."
    exit 1
    ;;
esac

echo "=================================================================="
log "macOS + OCLP Patch Manager (mode: $MODE, host: $HOST_MODEL)"
INSTALLED_OCLP=$(defaults read "$OCLP_APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "unknown")
GPU_INFO=$(system_profiler SPDisplaysDataType 2>/dev/null | awk -F": " '/VRAM|Metal Support/ {printf "%s=%s ", $1, $2}' | sed 's/  */ /g')
ROOT_PATCHED=0
if diskutil apfs listSnapshots / | grep -q "com.apple.bless\."; then
  ROOT_PATCHED=1
fi

log "Current OS:   macOS $CUR_VER ($CUR_BUILD)"
log "Current OCLP: $INSTALLED_OCLP"
log "Root patches: $([[ $ROOT_PATCHED -eq 1 ]] && echo "ACTIVE ($GPU_INFO)" || echo "MISSING (unpatched snapshot)")"

# 1. Keep automatic background OS staging disabled (prevents Tahoe 26+ staging or breaking root patches)
if [[ "$MODE" == "apply" ]]; then
  defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
  defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
  defaults write /Library/Preferences/com.apple.commerce AutoUpdate -bool false
  defaults write /Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall -bool true
  defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool true
fi

# 2. Check Dortania GitHub for OpenCore Legacy Patcher updates
NEED_REPATCH=0
log "Checking Dortania GitHub for OpenCore Legacy Patcher updates ..."
if LATEST_JSON=$(curl -fsSL --max-time 15 https://api.github.com/repos/dortania/OpenCore-Legacy-Patcher/releases/latest 2>/dev/null); then
  LATEST_OCLP=$(printf "%s" "$LATEST_JSON" | perl -ne 'print $1 if /"tag_name"\s*:\s*"([^"]+)"/')
  OCLP_PKG_URL=$(printf "%s" "$LATEST_JSON" | perl -ne 'print "$1\n" if /"browser_download_url"\s*:\s*"([^"]*OpenCore-Patcher\.pkg)"/' | head -1)
  if [[ -n "$LATEST_OCLP" && "$LATEST_OCLP" != "$INSTALLED_OCLP" ]]; then
    log "Newer OCLP available: $INSTALLED_OCLP -> $LATEST_OCLP"
    if [[ "$MODE" == "apply" && -n "$OCLP_PKG_URL" ]]; then
      TMP_OCLP="/tmp/OpenCore-Patcher-$LATEST_OCLP.pkg"
      log "Downloading $OCLP_PKG_URL ..."
      curl -fL --retry 3 -o "$TMP_OCLP" "$OCLP_PKG_URL"
      pkgutil --check-signature "$TMP_OCLP" >/dev/null
      log "Installing OpenCore-Patcher $LATEST_OCLP ..."
      /usr/sbin/installer -pkg "$TMP_OCLP" -target /
      rm -f "$TMP_OCLP"
      rebuild_internal_opencore
      NEED_REPATCH=1
    fi
  else
    log "OCLP $INSTALLED_OCLP is up to date."
  fi
else
  log "WARNING: Could not reach GitHub to check OCLP release; continuing with installed OCLP $INSTALLED_OCLP."
fi

# 3. Recover immediately if root volume is currently unpatched
if [[ $ROOT_PATCHED -eq 0 ]]; then
  if [[ "$MODE" == "check" ]]; then
    log "ACTION NEEDED: Root volume is currently unpatched. Run: sudo ~/patch.sh"
    exit 0
  fi
  log "Root volume is unpatched — running OCLP --patch_sys_vol now ..."
  "$OCLP_BIN" --patch_sys_vol
  log "Root patching finished. Rebooting in 5 seconds to activate Metal GPU + Wi-Fi ..."
  sleep 5
  /sbin/reboot
  exit 0
fi

# 4. Query Apple Software Update catalog (strictly whitelisting current major OS train + safe updates)
log "Checking Apple Software Update catalog (takes ~20-30s) ..."
SU_OUT=$(/usr/sbin/softwareupdate --list 2>&1 || true)

typeset -a SAFE_NON_OS_LABELS
typeset -a ALLOWED_OS_LABELS
typeset -a BLOCKED_OS_LABELS

while IFS= read -r line; do
  if [[ "$line" == "* Label: "* ]]; then
    lbl="${line#\* Label: }"
    case "$lbl" in
      "${OS_FAMILY}"*)
        ALLOWED_OS_LABELS+=("$lbl")
        ;;
      "macOS "*)
        BLOCKED_OS_LABELS+=("$lbl")
        ;;
      Safari*|"Command Line Tools"*|XProtect*|MRTConfigData*)
        SAFE_NON_OS_LABELS+=("$lbl")
        ;;
      *)
        log "Note: Unrecognized update label skipped for safety: $lbl"
        ;;
    esac
  fi
done <<< "$SU_OUT"

for b in "${BLOCKED_OS_LABELS[@]}"; do
  log "[BLOCKED MAJOR OS] Ignoring incompatible OS upgrade: $b"
done

for s in "${SAFE_NON_OS_LABELS[@]}"; do
  log "[SAFE STANDALONE UPDATE] Found: $s"
  if [[ "$MODE" == "apply" ]]; then
    log "Installing standalone update: $s ..."
    caffeinate -dims /usr/sbin/softwareupdate --install "$s"
  fi
done

if (( ${#ALLOWED_OS_LABELS[@]} == 0 )); then
  log "No new ${OS_FAMILY}x OS updates available."
  if [[ "$MODE" == "apply" ]]; then
    if [[ $NEED_REPATCH -eq 1 ]] || ! diskutil apfs listSnapshots / | grep -q "com.apple.bless\."; then
      log "Refreshing OCLP root patches (--patch_sys_vol) ..."
      "$OCLP_BIN" --patch_sys_vol
      log "Root patches refreshed. Rebooting in 5 seconds ..."
      sleep 5
      /sbin/reboot
      exit 0
    fi
  fi
  log "Done — system is clean and up to date."
  echo "=================================================================="
  exit 0
fi

OS_LABEL="${ALLOWED_OS_LABELS[-1]}"
TARGET_VER=$(printf "%s" "$OS_LABEL" | perl -ne 'print $1 if /macOS \S+ ([0-9.]+)-([A-Z0-9]+)/')
TARGET_BUILD=$(printf "%s" "$OS_LABEL" | perl -ne 'print $2 if /macOS \S+ ([0-9.]+)-([A-Z0-9]+)/')
log "[OS UPDATE FOUND] $OS_LABEL (version=${TARGET_VER:-?}, build=${TARGET_BUILD:-?})"

# 5. For Sequoia 15.x, verify matching MetallibSupportPkg exists on Dortania GitHub before OS reboot
META_URL=""
if [[ "$CUR_MAJOR" == "15" && -n "$TARGET_VER" && -n "$TARGET_BUILD" ]]; then
  if META_JSON=$(curl -fsSL --max-time 15 "https://api.github.com/repos/dortania/MetallibSupportPkg/releases?per_page=25" 2>/dev/null); then
    META_URL=$(printf "%s" "$META_JSON" | perl -ne "print \"\$1\n\" if /\"browser_download_url\"\s*:\s*\"([^\"]*MetallibSupportPkg-\Q$TARGET_VER-$TARGET_BUILD\E\.pkg)\"/" | head -1)
  fi

  if [[ -n "$META_URL" ]]; then
    log "Matching MetallibSupportPkg confirmed: $META_URL"
  else
    log "WARNING: Dortania has not published MetallibSupportPkg for $TARGET_VER ($TARGET_BUILD) yet."
    if [[ "$MODE" == "apply" && $FORCE_NO_METALLIB -eq 0 ]]; then
      log "Holding off on $OS_LABEL so Metal 3802 GPUs keep full GPU acceleration."
      log "Re-run 'sudo ~/patch.sh' in a few hours (or pass --force to install anyway)."
      exit 0
    fi
  fi
fi

if [[ "$MODE" == "check" ]]; then
  log "Dry-run complete. Run 'sudo ~/patch.sh' to install $OS_LABEL."
  echo "=================================================================="
  exit 0
fi

if [[ -n "$META_URL" && ! -d "/Library/Application Support/Dortania/MetallibSupportPkg/$TARGET_VER-$TARGET_BUILD" ]]; then
  TMP_META="/tmp/MetallibSupportPkg-$TARGET_VER-$TARGET_BUILD.pkg"
  log "Pre-downloading MetallibSupportPkg ($TARGET_VER-$TARGET_BUILD) ..."
  curl -fL --retry 3 -o "$TMP_META" "$META_URL"
  pkgutil --check-signature "$TMP_META" >/dev/null
  log "Pre-installing MetallibSupportPkg ($TARGET_VER-$TARGET_BUILD) ..."
  /usr/sbin/installer -pkg "$TMP_META" -target /
  rm -f "$TMP_META"
fi

log "Preparing OCLP for macOS update (--prepare_for_update) ..."
"$OCLP_BIN" --prepare_for_update || true

log "Arming one-shot post-reboot root patcher ($POST_PLIST) ..."
install_post_update_hook

log "Starting Apple Software Update for: $OS_LABEL (downloads ~13-15 GB and reboots automatically) ..."
echo "=================================================================="
caffeinate -dims /usr/sbin/softwareupdate --install "$OS_LABEL" --restart
