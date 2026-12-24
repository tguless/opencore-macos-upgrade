# OpenCore macOS Upgrade Toolkit (Sequoia 15.x / Sonoma 14.x)

Turnkey scripts and runbook for upgrading an older Intel Mac (2008–2019 Mac mini, iMac, MacBook Pro, MacBook Air, Mac Pro) off an end-of-life macOS release onto a security-supported macOS (**Sequoia `15.x`** by default, or **Sonoma `14.x`**) using **OpenCore Legacy Patcher (OCLP)** — without erasing your data — plus a single-command `patch.sh` updater for ongoing security patches.

> **Install / Clone**
> ```bash
> # Clone to run directly in Terminal:
> git clone https://github.com/tguless/opencore-macos-upgrade.git ~/opencore-macos-upgrade
>
> # Or install directly as a Cursor / Claude Code skill:
> git clone https://github.com/tguless/opencore-macos-upgrade.git ~/.cursor/skills/opencore-macos-upgrade
> ```
> Ask your agent: *"Help me upgrade my Mac with OpenCore."* It will read `SKILL.md` and `TRAPS.md` automatically.

---

## Before You Start

1. **Check Mac compatibility:** Intel Mac supported by [OpenCore Legacy Patcher](https://dortania.github.io/OpenCore-Legacy-Patcher/MODELS.html) (2012+ Metal-capable Intel Macs with **8 GB+ RAM** and an **SSD** are ideal for Sequoia `15.x`).
2. **What You Need:**
   - **32 GB+ USB flash drive** (all contents on the USB stick will be erased).
   - **45 GB+ free space** on your Mac's internal drive.
   - **Wired Ethernet cable** (recommended — older Broadcom Wi-Fi cards stay offline on the first boot after upgrading until Step 4 applies the OCLP root patch).
   - A backup of anything critical (the upgrade installs **in-place** over your existing macOS volume and keeps your user account, apps, and files intact).
3. **Important OS Limit:** **macOS Sequoia `15.x`** is the newest macOS supported by OpenCore Legacy Patcher. **Do not upgrade to macOS Tahoe `26.x`** (Apple removed legacy Intel support in Tahoe 26; Step 4 & `patch.sh` automatically block Tahoe 26 for you).

---

## Step-by-Step Guide (Run in Terminal on the Target Mac)

Assume you unzipped this folder to `~/opencore-macos-upgrade`.

### Step 1 — Download, Verify & Stage Everything
Runs as your normal user (no Xcode Command Line Tools needed):

```bash
zsh ~/opencore-macos-upgrade/scripts/1-stage-opencore-upgrade.sh
```
*(Want macOS Sonoma `14.x` instead of Sequoia `15.x`? Add `--macos 14`.)*

When it finishes downloading, install OpenCore-Patcher once and build your Mac's tailored EFI:

```bash
sudo installer -pkg ~/macos-oclp-upgrade/OpenCore-Patcher.pkg -target /
zsh ~/opencore-macos-upgrade/scripts/1-stage-opencore-upgrade.sh --build-efi-only
```

---

### Step 2 — Build & Verify the Bootable USB Stick
Plug in your **32 GB+ USB flash drive** and run:

```bash
sudo zsh ~/opencore-macos-upgrade/scripts/2-build-usb-installer.sh
```
*(Takes ~10–15 min on USB 3.0, or ~30–40 min on USB 2.0. Wait until it prints **`READY TO REBOOT`**.)*

---

### Step 3 — Boot from the USB Stick & Upgrade macOS
1. Reboot the Mac and immediately hold **`Option`** (**`Alt`** on a Windows keyboard).
2. **First menu:** Choose **`EFI Boot`** (OpenCore icon).
3. **Second menu:** Choose **`Install macOS Sequoia`** (or Sonoma).
4. In the macOS Recovery window, click **Install macOS** and select your internal drive (e.g. `Macintosh HD`). **Do NOT erase your internal drive in Disk Utility** — installing directly onto it upgrades in place with all your files and apps intact.
5. Leave the USB stick plugged in while the Mac reboots 3–4 times automatically (~35–50 minutes total).

---

### Step 4 — Move OpenCore to Internal SSD & Apply GPU/Wi-Fi Patches
Once logged into your upgraded desktop:

1. **Pass 1** (locks down auto-updates so macOS never stages Tahoe 26, installs Metal shader support, and writes OpenCore onto your internal SSD's EFI partition):
   ```bash
   sudo zsh ~/opencore-macos-upgrade/scripts/3-finish-post-install.sh
   ```
2. **Unplug the USB flash drive**, reboot holding **`Option`** (**`Alt`**), and hold **`Ctrl` + press `Enter`** on **`EFI Boot`** *(holding `Ctrl` saves internal OpenCore as your permanent default startup disk so future reboots are 100% hands-free)*.
3. **Pass 2** (applies OCLP Post-Install Root Patches for full Metal GPU acceleration + Broadcom Wi-Fi):
   ```bash
   sudo zsh ~/opencore-macos-upgrade/scripts/3-finish-post-install.sh
   sudo reboot
   ```

---

### Step 5 — Install `~/patch.sh` for Easy Future Updates & Clean Up

```bash
cp ~/opencore-macos-upgrade/scripts/4-patch-macos.sh ~/patch.sh
chmod +x ~/patch.sh
ln -sf ~/patch.sh ~/Desktop/patch.sh

# Check status anytime (no sudo needed):
~/patch.sh --check
```

Whenever you want to install future Sequoia `15.8.x` security updates + Safari updates + OCLP updates with a single command:

```bash
sudo ~/patch.sh
```

Once you've verified graphics acceleration, Wi-Fi, and apps are working great, reclaim ~34 GB of installer files:

```bash
sudo rm -rf ~/macos-oclp-upgrade "/Applications/Install macOS Sequoia.app" "/Applications/Install macOS Sonoma.app"
```

---

## Installing Over Linux / Windows (or Reusing Your USB Stick on a Second Mac)

If the target Intel Mac currently has **Linux (Kubuntu/Ubuntu)**, **Windows**, or an unbootable drive, build or re-target the USB installer on **any working helper Mac** (Intel or Apple Silicon) using the target Mac's Apple `ModelIdentifier` (for example, 27-inch Late 2013 iMac `A1419 EMC 2639` = **`iMac14,2`**):

### Option A — Reuse an existing OpenCore macOS USB stick (~10 seconds)
Swaps only the 2 MB OpenCore EFI partition without rewriting the 16 GB macOS installer:

```bash
sudo zsh ~/opencore-macos-upgrade/scripts/5-swap-usb-model-efi.sh --model iMac14,2
```

### Option B — Build a fresh USB stick on a helper Mac
```bash
zsh ~/opencore-macos-upgrade/scripts/1-stage-opencore-upgrade.sh --model iMac14,2
sudo installer -pkg ~/macos-oclp-upgrade/OpenCore-Patcher.pkg -target /
zsh ~/opencore-macos-upgrade/scripts/1-stage-opencore-upgrade.sh --model iMac14,2 --build-efi-only
sudo zsh ~/opencore-macos-upgrade/scripts/2-build-usb-installer.sh
```

### Wiping Linux / Windows in macOS Recovery
1. Plug the USB stick into the target Mac, power on holding **`Option`** (**`Alt`** on a Windows keyboard) to bypass GRUB/Windows, and pick **`EFI Boot`** → **`Install macOS Sequoia`**.
2. Open **Disk Utility** → click **View → Show All Devices** (required so the top-level physical drive above Linux `ext4` partitions appears).
3. Erase the top-level internal physical drive as **`APFS`** + **`GUID Partition Map`** *(on 27" iMacs / Mac minis with a dual-drive factory **Fusion Drive** — `121 GB Apple SSD` + `1 TB`/`3 TB` HDD — either install onto the Apple SSD or run `diskutil resetFusion` in **Utilities → Terminal** first)*.
4. Quit Disk Utility, install macOS onto the newly formatted drive, then run **Step 4** (`3-finish-post-install.sh`) and **Step 5** (`4-patch-macos.sh`) once macOS reaches the desktop (or turn on **System Settings → General → Sharing → Remote Login** to finish remotely over SSH).
