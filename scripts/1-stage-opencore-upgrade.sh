#!/bin/zsh
# 1-stage-opencore-upgrade.sh
# Audits an Intel Mac, downloads OpenCore Legacy Patcher + Apple's latest full macOS
# installer (Sequoia 15.x default, or Sonoma 14.x via --macos 14), verifies all
# SHA-256 chunks against Apple's .integrityDataV1 chunklist (zero Python/Xcode needed),
# fetches AutoPkg-Assets.pkg + matching MetallibSupportPkg.pkg, and builds a host-probed
# OpenCore EFI with root-patching SIP (0x803) enabled.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
TARGET_MAJOR="15"
TARGET_MODEL=""
BUILD_EFI_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --macos)
      TARGET_MAJOR="${2:-15}"
      shift 2
      ;;
    --model)
      TARGET_MODEL="${2:-}"
      shift 2
      ;;
    --build-efi-only)
      BUILD_EFI_ONLY=1
      shift
      ;;
    --help|-h)
      echo "Usage:"
      echo "  zsh 1-stage-opencore-upgrade.sh [--macos 15|14] [--model ModelID] [--build-efi-only]"
      echo ""
      echo "Examples:"
      echo "  zsh 1-stage-opencore-upgrade.sh                         # Stage for this Intel Mac"
      echo "  zsh 1-stage-opencore-upgrade.sh --model iMac14,2        # Stage on a helper Mac for an iMac14,2 (e.g. running Linux)"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1 (use --help)"
      exit 1
      ;;
  esac
done

case "$TARGET_MAJOR" in
  15) TARGET_NAME="Sequoia" ;;
  14) TARGET_NAME="Sonoma" ;;
  *)
    echo "ERROR: Unsupported --macos '$TARGET_MAJOR'. OCLP supports up to macOS 15 (Sequoia); macOS 26+ (Tahoe) dropped legacy Intel support."
    exit 1
    ;;
esac

ARCH=$(uname -m)
if [[ -z "$TARGET_MODEL" && "$ARCH" != "x86_64" ]]; then
  echo "ERROR: Host is $ARCH. OpenCore Legacy Patcher targets Intel (x86_64) Macs."
  echo "If building a USB installer on this Mac for another Intel Mac, pass --model <ModelID> (e.g. --model iMac14,2)."
  exit 1
fi

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)
[[ -z "$REAL_HOME" ]] && REAL_HOME="$HOME"
STAGE_DIR="${STAGE_DIR:-$REAL_HOME/macos-oclp-upgrade}"
OCLP_APP="/Library/Application Support/Dortania/OpenCore-Patcher.app"
OCLP_BIN="$OCLP_APP/Contents/MacOS/OpenCore-Patcher"

mkdir -p "$STAGE_DIR"

DETECTED_HOST=$(sysctl -n hw.model)
HOST_MODEL="${TARGET_MODEL:-$DETECTED_HOST}"
CUR_OS=$(sw_vers -productVersion)
FREE_GB=$(df -g "$REAL_HOME" | awk 'NR==2 {print $4}')

echo "=== OpenCore macOS $TARGET_NAME ($TARGET_MAJOR.x) Stager ==="
if [[ -n "$TARGET_MODEL" ]]; then
  echo "Target model:  $HOST_MODEL (staging on helper Mac $DETECTED_HOST running macOS $CUR_OS)"
else
  echo "Host model:    $HOST_MODEL (currently running macOS $CUR_OS)"
fi
echo "Staging dir:   $STAGE_DIR (${FREE_GB} GB free)"

build_host_efi() {
  local model_arg_str=""
  typeset -a model_flags
  if [[ -n "$TARGET_MODEL" ]]; then
    model_flags=(--model "$TARGET_MODEL")
    model_arg_str=" --model $TARGET_MODEL"
  fi

  if [[ ! -x "$OCLP_BIN" ]]; then
    echo ""
    echo "ACTION REQUIRED: Install OpenCore-Patcher.pkg once with sudo, then build EFI:"
    echo "  sudo installer -pkg \"$STAGE_DIR/OpenCore-Patcher.pkg\" -target /"
    echo "  zsh \"$0\" --macos $TARGET_MAJOR${model_arg_str} --build-efi-only"
    return 0
  fi

  echo ""
  echo "[EFI] Building OpenCore EFI (--build${model_arg_str} --disable_sip) for $HOST_MODEL ..."
  local cap_tmp="$STAGE_DIR/oclp-cap-tmp"
  local efi_out="$STAGE_DIR/oclp-efi-final"
  rm -rf "$cap_tmp" "$efi_out"
  mkdir -p "$cap_tmp"

  TMPDIR="$cap_tmp" "$OCLP_BIN" --build "${model_flags[@]}" --disable_sip >"$STAGE_DIR/oclp-build.log" 2>&1 &
  local bpid=$!
  local found=""
  for i in {1..45}; do
    found=$(find "$cap_tmp" -path "*/OpenCore-Build/EFI/OC/config.plist" 2>/dev/null | head -1 || true)
    if [[ -n "$found" ]] && grep -q "Validating generated config" "$STAGE_DIR/oclp-build.log" 2>/dev/null; then
      cp -R "${found%/EFI/OC/config.plist}" "$efi_out"
      break
    fi
    sleep 1
  done
  wait "$bpid" || true
  rm -rf "$cap_tmp"

  if [[ ! -f "$efi_out/EFI/OC/OpenCore.efi" || ! -f "$efi_out/EFI/OC/config.plist" ]]; then
    echo "ERROR: Failed to capture OpenCore EFI build. Check $STAGE_DIR/oclp-build.log"
    exit 1
  fi

  local csr_b64
  csr_b64=$(plutil -extract NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.csr-active-config raw "$efi_out/EFI/OC/config.plist")
  if [[ "$csr_b64" != "AwgAAA==" ]]; then
    echo "ERROR: Expected csr-active-config AwgAAA== (0x803), got '$csr_b64'"
    exit 1
  fi

  echo "[EFI] Verified OpenCore EFI at $efi_out (SIP csr-active-config = 0x803 OK)."
  echo ""
  echo "=================================================================="
  echo "STAGING COMPLETE! Next step — plug in a >=32 GB USB stick and run:"
  echo "  sudo zsh \"$SCRIPT_DIR/2-build-usb-installer.sh\""
  echo "=================================================================="
}

if [[ $BUILD_EFI_ONLY -eq 1 ]]; then
  build_host_efi
  exit 0
fi

if (( FREE_GB < 40 )); then
  echo "ERROR: At least 40 GB free disk space is recommended (found ${FREE_GB} GB)."
  exit 1
fi

# 1. Fetch latest OpenCore Legacy Patcher release + AutoPkg-Assets.pkg
echo ""
echo "[1/4] Resolving latest OpenCore Legacy Patcher release from Dortania GitHub ..."
OCLP_JSON=$(curl -fsSL https://api.github.com/repos/dortania/OpenCore-Legacy-Patcher/releases/latest)
OCLP_VER=$(printf "%s" "$OCLP_JSON" | perl -ne 'print $1 if /"tag_name"\s*:\s*"([^"]+)"/')
OCLP_URL=$(printf "%s" "$OCLP_JSON" | perl -ne 'print "$1\n" if /"browser_download_url"\s*:\s*"([^"]*OpenCore-Patcher\.pkg)"/' | head -1)
AUTOPKG_URL=$(printf "%s" "$OCLP_JSON" | perl -ne 'print "$1\n" if /"browser_download_url"\s*:\s*"([^"]*AutoPkg-Assets\.pkg)"/' | head -1)

echo "  Latest OCLP: $OCLP_VER"
if [[ ! -f "$STAGE_DIR/OpenCore-Patcher.pkg" ]]; then
  echo "  Downloading OpenCore-Patcher.pkg ..."
  curl -fL --retry 3 -C - -o "$STAGE_DIR/OpenCore-Patcher.pkg" "$OCLP_URL"
fi
pkgutil --check-signature "$STAGE_DIR/OpenCore-Patcher.pkg" >/dev/null
echo "  Verified Apple Developer signature on OpenCore-Patcher.pkg."

if [[ -n "$AUTOPKG_URL" && ! -f "$STAGE_DIR/AutoPkg-Assets.pkg" ]]; then
  echo "  Downloading AutoPkg-Assets.pkg ..."
  curl -fL --retry 3 -C - -o "$STAGE_DIR/AutoPkg-Assets.pkg" "$AUTOPKG_URL"
fi

# 2. Query Apple's live Software Update catalog for newest macOS $TARGET_MAJOR.x InstallAssistant.pkg
echo ""
echo "[2/4] Querying Apple Software Update catalog for latest macOS $TARGET_NAME ($TARGET_MAJOR.x) ..."
CATALOG_URL=""
for prefix in \
  "index-28-27-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog" \
  "index-27-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog" \
  "index-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog" \
  "index-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog"
do
  try_url="https://swscan.apple.com/content/catalogs/others/$prefix"
  if curl -fsSLI --max-time 8 "$try_url" >/dev/null 2>&1; then
    CATALOG_URL="$try_url"
    break
  fi
done

if [[ -z "$CATALOG_URL" ]]; then
  echo "ERROR: Could not reach swscan.apple.com catalog."
  exit 1
fi

RESOLVED=$(curl -fsSL --compressed "$CATALOG_URL" | perl -0777 -ne '
  my $want = "'"$TARGET_MAJOR"'.";
  my @matches;
  while (m{<key>(\d{3}-\d{5})</key>\s*<dict>(.*?)\n            </dict>}gs) {
    my $body = $2;
    next unless $body =~ m{(https?://[^\s<]+/InstallAssistant\.pkg)<};
    my $pkg = $1;
    my ($dist) = $body =~ m{(https?://[^\s<]+\.English\.dist)<};
    next unless $dist;
    my $d = `curl -fsSL --max-time 6 "$dist" 2>/dev/null`;
    my ($ver) = $d =~ m{<key>VERSION</key>\s*<string>([^<]+)</string>};
    my ($bld) = $d =~ m{<key>BUILD</key>\s*<string>([^<]+)</string>};
    if (defined($ver) && index($ver, $want) == 0) {
      push @matches, "$ver|$bld|$pkg|$pkg.integrityDataV1";
    }
  }
  sub vkey { join "", map { sprintf "%06d", $_ } split /\./, ($_[0] =~ /^([^|]+)/)[0] }
  @matches = sort { vkey($a) cmp vkey($b) } @matches;
  print "$matches[-1]\n" if @matches;
')

if [[ -z "$RESOLVED" ]]; then
  echo "ERROR: Could not find macOS $TARGET_MAJOR.x InstallAssistant.pkg in Apple catalog."
  exit 1
fi

IFS="|" read -r TARGET_VER TARGET_BUILD IA_URL IA_CHK_URL <<< "$RESOLVED"
IA_PKG="$STAGE_DIR/InstallAssistant-$TARGET_VER.pkg"
IA_CHK="$IA_PKG.integrityDataV1"

echo "  Found official Apple installer: macOS $TARGET_NAME $TARGET_VER ($TARGET_BUILD)"
curl -fsSL -o "$IA_CHK" "$IA_CHK_URL"
echo "  Downloading InstallAssistant-$TARGET_VER.pkg (~14-16 GB, resumable) ..."
caffeinate -dims curl -fL --retry 5 -C - -o "$IA_PKG" "$IA_URL"

# 3. Verify Apple signature + all 10 MB SHA-256 chunks against .integrityDataV1
echo ""
echo "[3/4] Verifying InstallAssistant-$TARGET_VER.pkg against Apple chunklist ..."
pkgutil --check-signature "$IA_PKG" >/dev/null
perl -MDigest::SHA=sha256 -e '
  my ($target, $chk) = @ARGV;
  open my $cf, "<:raw", $chk or die "open $chk: $!";
  local $/; my $cdata = <$cf>; close $cf;
  my ($magic, $hdr_sz, $v, $cm, $sm, $pad, $cnt_lo, $cnt_hi, $off_lo, $off_hi) = unpack("a4VCCCCVVVV", $cdata);
  die "Invalid chunklist header\n" unless $magic eq "CNKL";
  my $count = $cnt_lo + ($cnt_hi * 4294967296);
  my $pos   = $off_lo + ($off_hi * 4294967296);
  open my $tf, "<:raw", $target or die "open $target: $!";
  for (my $i = 0; $i < $count; $i++) {
    my ($csz, $exp) = unpack("Va32", substr($cdata, $pos + $i * 36, 36));
    my $buf = "";
    my $got = read($tf, $buf, $csz);
    die "Short read at chunk $i\n" unless defined($got) && $got == $csz;
    die sprintf("SHA-256 mismatch at chunk %d/%d\n", $i + 1, $count) unless sha256($buf) eq $exp;
    if (($i + 1) % 250 == 0 || $i + 1 == $count) {
      printf "  Verified %d / %d chunks ...\n", $i + 1, $count;
    }
  }
  my $extra = read($tf, my $tail, 1);
  die "Unexpected trailing bytes\n" if $extra;
  close $tf;
' "$IA_PKG" "$IA_CHK"
echo "  All chunks + Apple Software Update signature verified OK."

# 4. Pre-download matching Dortania MetallibSupportPkg (for Sequoia 15.x Metal 3802 GPUs)
echo ""
echo "[4/4] Checking Dortania MetallibSupportPkg for $TARGET_VER ($TARGET_BUILD) ..."
if [[ "$TARGET_MAJOR" == "15" ]]; then
  META_JSON=$(curl -fsSL "https://api.github.com/repos/dortania/MetallibSupportPkg/releases?per_page=25" || true)
  META_URL=$(printf "%s" "$META_JSON" | perl -ne "print \"\$1\n\" if /\"browser_download_url\"\s*:\s*\"([^\"]*MetallibSupportPkg-\Q$TARGET_VER-$TARGET_BUILD\E\.pkg)\"/" | head -1)
  if [[ -n "$META_URL" ]]; then
    if [[ ! -f "$STAGE_DIR/MetallibSupportPkg.pkg" ]]; then
      echo "  Downloading MetallibSupportPkg-$TARGET_VER-$TARGET_BUILD.pkg ..."
      curl -fL --retry 3 -C - -o "$STAGE_DIR/MetallibSupportPkg.pkg" "$META_URL"
    fi
    pkgutil --check-signature "$STAGE_DIR/MetallibSupportPkg.pkg" >/dev/null
    echo "  Verified MetallibSupportPkg.pkg ($TARGET_VER-$TARGET_BUILD)."
  else
    echo "  Note: Exact MetallibSupportPkg for $TARGET_VER-$TARGET_BUILD not found on GitHub; OCLP will fetch if needed."
  fi
fi

cat <<EOF > "$STAGE_DIR/stage-info.env"
TARGET_MAJOR="$TARGET_MAJOR"
TARGET_NAME="$TARGET_NAME"
TARGET_VER="$TARGET_VER"
TARGET_BUILD="$TARGET_BUILD"
HOST_MODEL="$HOST_MODEL"
OCLP_VER="$OCLP_VER"
IA_PKG="$IA_PKG"
EOF

build_host_efi
