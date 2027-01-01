**English** | [中文](README.md)

# Xiaomi 13 (`fuxi`)

[UniXNU](https://unixnu.com/) device repository (format 2) for the Xiaomi 13 (`fuxi`, SM8550 / Snapdragon 8 Gen 2): board DTS, peripherals, component selection, partitions and packaging. The phone runs iOS 27.0.1 (`24A446`, arm64e) of the iPhone 17 (`iPhone18,3` / `V57AP`).

| Related repository | Content |
| --- | --- |
| [Kerfand/UniXNU](https://github.com/Kerfand/UniXNU) | Build tool and shared components; local changes are in [upstream-patches/](upstream-patches/) |
| [Kerfand/uefi-fuxi](https://github.com/Kerfand/uefi-fuxi) | UEFI firmware (with 10 GiB high + low DRAM memory map expansion) |
| [Kerfand/NativeMetal (branch `fuxi-ios27`)](https://github.com/Kerfand/NativeMetal/tree/fuxi-ios27) | iOS 27 port of the GPU driver |
| [UniXNU-sm8550-common](https://github.com/UniXNU/UniXNU-sm8550-common) | Shared SM8550 support, pinned in [feeds.toml](feeds.toml) |

## Recent updates · baseband merge and upstream sync

This branch merges the experimental iOS 27 baseband port from `yigezhong011-ops` (FuxiModem + COACHZ bridge + IPA v5.5 + GNSS QMI LOC); baseband and GNSS default ON in code (`fuxi-modem=0`, `fuxi-gnss=0` disable them), `kernel_args` stays at 997 bytes, and baseband is not yet device-verified here. It also adds the built-in **Fuxi Installer** (`FuxiInstaller.app`) and the UniXNU AppSync adapter: any IPA, signed or unsigned, can be previewed and installed with one tap like an Android package installer. The latest Kerfand sync (rounds 707-715) adds Lock Screen Passcode (`FuxiPasscode.m`), 2D Face Unlock via the front OV32C camera (`FuxiFaceID.m`/`FuxiFaceUnlockd.m`), Rootless `/var/jb` support (Procursus/Sileo/ElleKit/OpenSSH, `FuxiJbBoot.m`/`jbsetup.c`/`fuxi-rootless-jb.patch`), boot-time Wi-Fi auto-join of the strongest saved AP (`FuxiWifiAutoJoin.m`), the Amap Metal `vertexAttributes` fix, camera 30× rear zoom and YCbCr 540/543 viewfinder color fixes, plus performance tuning patches. It also merges upstream Kerfand updates: 12 GB units use the stable 9.90 GiB high-memory layout (`owned_memory_outside_reserved` excludes the low segment to avoid Gunyah watchdog resets), NativeMetal `24d1597` (RenderBox widget fix, shader-cache validation), `fuxi_cpu_tune=73`, UFS 4.0 zero-copy DMA with 8-way pipelining (2488.9 MB/s sequential write), Control Center widget fix, 120Hz performance and platform sleep, 67W MiPPS fast charging, and QcomDwc3 UCSI / ArmCpu platform-sleep driver patches. Rounds 605–620 brought up the GPS chain and fixed Bluetooth, the flashlight, the Files app and auto-brightness. The latest Kerfand sync (`c8fe78d`/`792576b`/`692724a`) fixes App Store FAT/Universal re-signing via `fuxi-ldid` (supports `-I` identifier), adds SM8550 DPU INTF_1 hardware VSync, full AKS keybag callbacks with `f08daaa` PAC hooks, and fixes OpenGL ES (`AppleMetalGLRenderer`) `yInvert` mirroring and the `canGenerateMipmapLevels` GPU mipmap crash.

| Area | Changes |
| --- | --- |
| Baseband and data path | Adds `coachz_baseband` / `coachz_bb_pdp` (22 IOKit services impersonating the Mav25 baseband), `fuxi_modem.c` (PAS/GLINK/QRTR), `fuxi_ipa.c` (IPA v5.5/GSI data path), `FuxiModemProbe.cpp` (MPSS bring-up), plus `FuxiModemRmtfs` / `FuxiModemTftp` / `FuxiModemFirmware` / `FuxiModemStubs` / `ModemGlink` / `modem_qrtr`; removes the old `package/gnss/` subset. |
| System integration | `board.toml` gains the `/baseband` ADT node and four CommCenter text fixups, and the profile gains `/product/baseband-chipset=mav25`; `HidInputProbe` starts `native_fuxi_modem_probe` by default and `BootWatchdogPolicy` keeps `com.apple.CommCenter` while baseband is on; the default hide list of `fuxi-vmm-present-proc-filter.patch` adds CommCenter / abm-helper / MobileGestaltHelper and related helpers; a new `fuxi-baseband-fw-mount.patch` union-mounts `/private/var/ngpu/baseband-fw/standalone` over `/usr/standalone/firmware`. |
| Positioning (GPS) | The QMI LOC client and `FuxiGnss` service are folded into the new `fuxi_modem.c` / `FuxiModemProbe.cpp`: `STANDALONE` mode, UTC injection and 1 Hz position/satellite reports; `FuxiGnss` feeds `locationd` via `fuxi-sensord` and `CoreLocation`, and `locationd` disables automatic cohort merging to avoid the FPAC crash. |
| Wireless, flashlight and system apps | Fixed Bluetooth inquiry/BLE coexistence scheduling to raise discovery counts; the flashlight works end to end from the Lock Screen and Control Center; the Files app crash from bindfs `FINode(/)` resolution is fixed by `fuxi-union-one-volume.patch`; auto-brightness uses ALS metadata and forwards `DisplayBrightness` notifications. |
| Memory, performance, storage and charging (upstream sync) | `owned_memory_size=0x280000000` with `owned_memory_outside_reserved` keeping `0x80000000:0x80000000` and `0x880000000:0x4000`, for a stable 9.90 GiB high-memory layout; NativeMetal updated to `24d1597` (RenderBox widget/glass SYSMEM fixes, shader-cache fix), `fuxi_cpu_tune=73` (light-load frequency scaling), UFS 4.0 zero-copy DMA and 8-way pipelining (3500.6 MB/s sequential read, 2488.9 MB/s sequential write), `BootWatchdogPolicy` keeps `siriactionsd` for Control Center widgets; 120Hz policy, platform sleep, 67W MiPPS fast charging, QcomDwc3 UCSI / ArmCpu platform-sleep driver patches; GNSS stops while the screen is off and logs less often. |
| App installer (FuxiInstaller) | Merges the UniXNU AppSync adapter (`fuxi-appsync-user-trust.patch`, `fuxi-appsync-runtime.patch`, `scripts/build-appsync.py`): injects `UniXNUAppSync.dylib` into `installd` / `MobileInstallationHelperService` / `SpringBoard`, enables native ad-hoc signing for unsigned, fakesigned or expired IPAs with on-device `ldid` code/resource-signature repair, and trusts their CDHash for the boot through kernel `appsync_trust_user_code`. Adds the built-in `FuxiInstaller.app` (`installer/FuxiInstaller.m`): document picker, open-in from Files, local IPA list and installed-app management; shows icon/version/architectures/signature/encryption/permissions and installs with one tap through `LSApplicationWorkspace`, then opens the app. Like baseband, `appsync` defaults ON in code (`appsync=0` disables). |
| Build and CI | `build-fuxi-touch-hid-27.py` compiles the full baseband archive into `libFuxiTouchHid.a`; the `package` workflow applies `upstream-patches/` first, extends UniXNU `devicetree.py` to emit the `baseband` node, re-pins DarwinBoot `f4fda813` / RamBlock `847e7207` after fetch, then packages `images-ios-27.0.1-24A446-v57ap`. The GPU addon step passes `--appsync`: it extracts the 24A446 `installd` / helper / `SpringBoard` from the OS DMG to build AppSync and adds `applications/FuxiInstaller.app` to the addon (mounted over `/Applications`). |

### App installer (FuxiInstaller)

The Home Screen shows a **Fuxi 安装器** icon (the addon's `applications/FuxiInstaller.app` is union-mounted over `/Applications`). Open it to:

- Tap **选择 IPA** in the top-right (or the button on the page), share an IPA from Files to Fuxi Installer, or drop IPAs into Files → On My iPhone → Fuxi 安装器; the list refreshes automatically.
- The preview page shows the icon, name, bundle ID, version, size, minimum OS, CPU architectures, signature status (unsigned / partial / complete), FairPlay encryption state, and the Info.plist privacy permissions and background modes.
- **一键安装** hands the package to `LSApplicationWorkspace` / `MobileInstallation`; AppSync inside `installd` ad-hoc signs unsigned or damaged bundles on device (valid signatures are left untouched) and `SpringBoard` accepts their trust state. **打开应用** launches the app after installation.
- The **已安装** tab lists user apps (icon, name, version, bundle ID): tap to open, swipe left to uninstall.
- Disable AppSync with boot-arg `appsync=0` (currently ON by default; `kernel_args` stays at 997 bytes). A decrypted App Store IPA installs without re-signing; FairPlay-encrypted apps still need to be decrypted first.

For serial diagnostics, keep `qcom-usb-debug=1` in [board.toml](board.toml). For Apple USB, replace that argument with `usb=1` and rebuild the payload and boot image. Apple USB disables serial screenshots, touch commands and remote reboot.

| Component | Revision | Component | Revision |
| --- | --- | --- | --- |
| ArmCpu | `1e2da726` | Ath12kWifi | `b5c542ab` |
| QcaBluetooth | `f61266ce` | XnuPrelink | `6f4a567b` |
| DarwinBoot | `f4fda813` | RamBlock | `847e7207` |
| ShengUfs | `31f953f4` | ShengHidInput | `d2830921` |
| UniXNU-sm8550-common | `507be685` | GopFramebuffer | `46de7847` |

## Status

| Feature | State | Notes |
| --- | --- | --- |
| Touch | ✅ | Tap, drag, multi-touch |
| Buttons | ✅ | Power, volume up, volume down |
| Sound | ✅ | Playback and volume |
| Storage | ✅ | User data survives a restart (128G); UFS 4.0 (HS-G5 2-Lane) zero-copy DMA + 8-way pipeline, benchmarked at `3500.6 MB/s` seq read, `2488.9 MB/s` seq write, `209.1 MB/s (53.5K IOPS)` 4K random write. |
| Battery | ✅ | Level and charging state |
| Charging | ✅ | Fast charging: PD/PPS, MiPPS |
| Brightness | ✅ | Working normally, brightness control, automatic brightness |
| Haptics | ✅ | Vibration feels like the stock Xiaomi firmware. |
| Bluetooth | ✅ | Scanning works; paired with Xiaomi earbuds and plays music normally. |
| Memory | ✅ | Operating correctly; 12 GB of physical RAM with 9.90 GiB available and stable (high-memory DRAM; UEFI has enabled 10 GiB of high-memory plus available low-memory segments). |
| Microphone | ✅ | Voice Memos records audio. |
| Flashlight | ✅ | Works; turns on normally from the Lock Screen. |
| Sensors | ✅ | Auto-rotation, compass, and auto-brightness work. |
| Hardware video decoding | ✅ | Hardware-accelerated video playback works. |
| Face Unlock | ✅ | Works via 2D front OV32C camera (`FuxiFaceID.m` + `FuxiFaceUnlockd.m` + Vision faceprints), with native "Face ID & Passcode" live color circular enrollment preview and centered Lock Screen padlock icon; unlock speed and enrollment flow still being optimized. |
| Apple ID, App Store and APNs | ✅ | Apple ID sign-in, App Store downloads, app unpacking/re-signing (`fuxi-ldid` supports `-I` identifier & FAT/Universal frameworks) and push notifications work. |
| App installer | ⚠️ | Built-in Fuxi Installer + AppSync merged and wired into the build; previews and installs unsigned/enterprise/decrypted IPAs, opens and uninstalls user apps; not yet device-verified |
| Wi-Fi | ✅ | Normal internet usage, connected to 5G Wi-Fi (972.80 Mbps down, 60.25 Mbps up); auto-scans saved networks and joins the strongest AP on boot (`FuxiWifiAutoJoin.m`). |
| USB | ✅ | Serial mode supports logging, rebooting, screenshots and simulated touch input. Apple USB mode connects to 3uTools. |
| CPU | ✅ | SM8550 3-cluster EPSS dynamic governor, AMP Edge scheduling, SpringBoard main-thread Prime X3 priority, and light-load efficiency tuning (`fuxi_cpu_tune=73`). |
| GPU | ✅ | SM8550 DPU INTF_1 hardware VSync + `backboardd` GMEM + upstream NativeMetal `24d1597` + PR #83/#92; fixed OpenGL ES `yInvert` landscape mirroring / mipmap crash (Minecraft verified), Metal `vertexAttributes` reflection (Amap 3D rendering verified), and `MTLPixelFormatRGB8_420_2P` (`540`/`543`) YCbCr channel packing (Camera viewfinder & video playback colors verified), up to 120 Hz, and automatic boot shader-cache integrity check. |
| GPS | ✅ | Working properly, positioning functional; satellite connectivity pending testing |
| Weather app | ⚠️ | Froze or crashed after switching to NativeMetal (upstream has Weather/GLES fix records); pending re-test in this repository. |
| Rootless Root / JB (`/var/jb`) | ✅ | Full Rootless root environment: Procursus (`dpkg`/`apt`), Sileo (with `giveMeRoot`), ElleKit tweak injection (`libfuxi-tweaks.dylib`), `su`/`sudo`/`setuid`, and OpenSSH. |
| Camera | ⚠️ | All four cameras save HEIC photos; rear zoom extended to 30×; fixed viewfinder/video pink-cyan tint and telephoto/front orientation; 1080p/4K video recording still WIP. See [camera status](#camera-status). |
| Thermals & Power | ⚠️ | Pending optimization |
| Double-tap to Wake | ❌ |  |
| Lift to Wake | ❌ |  |
| Baseband / SIM | ⚠️ | Merged the experimental iOS 27 baseband port from `yigezhong011-ops` (FuxiModem + COACHZ bridge + IPA v5.5 + GNSS QMI LOC). Baseband and GNSS default ON (`fuxi-modem=0`, `fuxi-gnss=0` disable them); not yet device-verified in this repository. The `Mav25` `Info.plist` / `Options.plist` must be supplied by the addon under `/private/var/ngpu/baseband-fw/standalone`; the current addon does not carry them, so the ABM firmware path is unverified. |

✅ works · ⚠️ works in part · ❌ does not work

Other known issues: no randomized Wi-Fi MAC, so Settings shows a privacy warning; occasional frame drops in some scenarios; high power draw / thermals; 1080p/4K 30/60fps video recording is still WIP.

## Changelog

### 2026-12-23
- **Lock Screen Passcode support**: Ported `package/jb/FuxiPasscode.m` (inspired by `melvincarroz/ios-hyper`) into `SpringBoard` and `Preferences`, providing software PBKDF2-HMAC-SHA512 passcode storage, Settings setup/change/removal, Lock Screen verification, and `nopin=1` boot-arg recovery.
- **2D Face Unlock support**: Added `package/jb/FuxiFaceID.m` and `package/jb/FuxiFaceUnlockd.m`, adapting front-camera capture to Xiaomi 13 `AppleCamera` (OV32C RAW10), redirecting Vision CPU faceprint weights via `NSBundle`, persisting `MobileGestalt` `PearlIDCapability`, adding an independent BGGR RAW10 live color circular enrollment preview, and centering the Lock Screen padlock icon (`SBUIProudLockIconView`).
- **Camera viewfinder & video playback color fix**: Exported `patches/adreno740/fuxi-nm-v2-ycbcr-540-codes.patch` to pack `MTLPixelFormatRGB8_420_2P` (`540`/`543`) as raw `(R=Cr, G=Y, B=Cb, A=1)` codes in `NativeAdrenoMetalV2`, eliminating the pink/cyan tint in Camera viewfinder and Photos video playback.
- **Rear 30× zoom, orientation & ISP pipeline**: Added `camera/FuxiIspPipeline.h` and `package/jb/FuxiCamAppZoom.m` (with `jbsetup.c` always syncing `kern.fuxi_tweak_procs` on boot) to enable verified 0.5×–30× rear zoom; fixed telephoto (>3.2×) and front OV32C vertical flip, front buffer pool starvation, and VCM CDAF focus; updated `QcomIris` encoder and V57 camera plist sanitization.
- **Performance tuning, Wi-Fi auto-join & Rootless JB (round707-715)**: tuned `fuxi-perf-strip-dev-overhead.patch` / `fuxi-edge-prime-cpu.patch`; `FuxiWifiAutoJoin.m` scans and joins the strongest saved network on boot; `FuxiJbBoot.m`/`jbsetup.c` with `fuxi-rootless-jb.patch` provide the `/var/jb` Rootless environment (Procursus/Sileo, ElleKit tweak injection, OpenSSH); added `FuxiUicache.m` and the Amap Metal `vertexAttributes` patch.

### Camera status

On a Xiaomi 13 running iOS 27.0.1, the rear ultrawide (0.5×), main, telephoto and front cameras each saved HEIC photos. The ultrawide produced the most natural-looking images. Orientation and color still vary by camera, and autofocus is unfinished.

In one 1080p recording test, the camera delivered about 7.7 fps. Neither 1080p nor 4K has been verified at 30 or 60 fps.

The [camera HAL](camera/FuxiIspCapture.m) and [sensor driver](package/FuxiCamSensorProbe.cpp) are available as source. To build the HAL separately, run the following from the device repository with the iPhoneOS SDK installed. This command does not install the HAL on the phone.

```sh
python3 scripts/build-camera-hal.py ../out/fuxi-camera ios27
```

## Build

A full build needs **macOS + Xcode**. General guides: [requirements](https://unixnu.com/guide/requirements), [building and booting](https://unixnu.com/building).

> These commands come from the build this port uses every day; the patch script of step 2 and the check of step 3 were run on their own. **The whole sequence has not been run end to end on a clean Mac yet**; please open an issue if a step fails.

### 1. Tools and inputs

```bash
brew install python@3.12 git cmake ninja unifdef llvm lld mtools dtc openssl@3 meson bison blacktop/tap/ipsw
brew install --cask android-platform-tools
brew install rustup && rustup toolchain install 1.98.0 --profile minimal --component rust-src
```

You also need the following (none of it is in this repository; do not commit it):

| Input | Source |
| --- | --- |
| `iPhone18,3_27.0.1_24A446_Restore.ipsw` | Apple restore image; point `UNIXNU_IPSW` at the local file |
| `a740_zap.mbn` | The TrustZone-signed GPU ZAP of the Xiaomi 13 stock firmware (signed per device), given by `FUXI_A740_ZAP_MBN`; this repository unit is checked against SHA-256 `d7b9ec43…` |
| Platform seed | Any hexadecimal number of your own, given by `UNIXNU_UNIQUE_CHIP_ID`; keep it the same from then on |

```bash
export UNIXNU_IPSW=~/Downloads/iPhone18,3_27.0.1_24A446_Restore.ipsw
export FUXI_A740_ZAP_MBN=~/firmware/a740_zap.mbn
export UNIXNU_UNIQUE_CHIP_ID=12345678
export OS=ios-27.0.1-24A446-v57ap
export CMAKE_POLICY_VERSION_MINIMUM=3.5
```

### 2. Get the sources and apply the patches

```bash
mkdir -p ~/unixnu && cd ~/unixnu
git clone https://github.com/Kerfand/UniXNU.git
git clone https://github.com/Kerfand/UniXNU-fuxi.git
git clone --recurse-submodules https://github.com/Kerfand/uefi-fuxi.git
UniXNU-fuxi/scripts/apply-upstream-patches.sh
ln -sfn ../../../UniXNU-fuxi/os-profiles/$OS UniXNU/profiles/os/$OS
# Let devicetree.py emit the /baseband node configured in board.toml (same as CI; on Linux use sed -i without '')
sed -i '' "s/for name in ('defaults', 'options', 'product', 'buttons'):/for name in ('defaults', 'options', 'product', 'buttons', 'baseband'):/" \
  UniXNU/scripts/unixnu/devicetree.py
```

The script pins DarwinBoot and RamBlock directly. Other patched components use the revision in each patch header. Build NativeMetal separately using the [driver instructions](scripts/nativemetal/).

> Note: `unixnu fetch` and the `deps` step of `scripts/package.sh` run `git submodule update` again, resetting the clean DarwinBoot / RamBlock submodules to the UniXNU gitlinks (`59fcf5d` / `00a6e5dd`); the firmware step then fails to apply `patches/darwinboot/01-entry-poc-clean.patch` at `Entry.S:27`. CI re-checks out `f4fda813` / `847e7207` after fetch and leaves one local line in each submodule README so `deps` skips submodules with modified tracked files. Locally, follow the `re-pin DarwinBoot and RamBlock after fetch` step in [`.github/workflows/package.yml`](.github/workflows/package.yml).

> Baseband firmware: the 24A446 rootfs has no `/usr/standalone/firmware/Baseband/Mav25`; `fuxi-baseband-fw-mount.patch` union-mounts `/private/var/ngpu/baseband-fw/standalone` over `/usr/standalone/firmware`. Put the `Mav25` `Info.plist` / `Options.plist` extracted from the Apple firmware (local only, never commit) into the addon at `/private/var/ngpu/baseband-fw/standalone/Baseband/Mav25/`; `build-fuxi-gpu-addon.py` does not write that directory yet, and ABM's firmware lookup fails without it.

### 3. Select the configuration and check it

```bash
cd ~/unixnu/UniXNU
./unixnu defconfig fuxi_defconfig -D ../UniXNU-fuxi
./unixnu fetch -D ../UniXNU-fuxi
../UniXNU-fuxi/scripts/package.sh --os $OS --check --no-deps
```

### 4. Trust cache, Data seed and system image

```bash
cd ~/unixnu/UniXNU-fuxi && mkdir -p ../work
static=$(python3 ../UniXNU/unixnu ipsw fetch --os $OS -D . StaticTrustCache | tail -n 1)
systemos=$(python3 ../UniXNU/unixnu ipsw fetch --os $OS -D . "Cryptex1,SystemTrustCache" | tail -n 1)
python3 ../UniXNU/scripts/bundle-ipsw-trust.py ../work/apple-trust.bundle "$static" "$systemos"

# The 119 GiB Data seed; a new seed has a new volume UUID, which goes into the defconfig
python3 scripts/prepare-fuxi-data-seed.py --os $OS --gib 119 --reuse --skip-setup \
  --output ../work/fuxi-data.dbr --update-defconfig configs/fuxi_defconfig

# The system image (about 16 GB) and its hash tables
python3 scripts/prepare-fuxi-root-policies.py --os $OS --build-tables --keep-dmg
R=../UniXNU/out/fuxi/$OS/fuxi/fuxi-root
python3 ../UniXNU/unixnu build userdata -D . --os $OS \
  --object OS.vroot=$R/OS.vroot --object SystemOS.vroot=$R/SystemOS.vroot
```

### 5. Build the GPU and user-space add-on, then the boot image

```bash
python3 scripts/build-fuxi-gpu-addon.py --unixnu ../UniXNU --apple-trust ../work/apple-trust.bundle \
  --output-addon ../work/gpuaddon.bin --output-trust ../work/owner-trust.bundle --target ios27 --wifi

scripts/package.sh --os $OS --uefi ../uefi-fuxi --edk2 ../uefi-fuxi/Mu_Basecore \
  --owner-trust-cache ../work/owner-trust.bundle --gpu-addon ../work/gpuaddon.bin \
  --data-ramdisk ../work/fuxi-data.dbr
```

The output is in `UniXNU/out/fuxi/$OS/fuxi/`:

- `userdata/userdata-root.img`: the system image, used for the first installation only
- `boot/boot.img`: the boot image, used for every start

This is the base image with the `metal2vulkan` GPU driver (`gpu-nm` defaults to 0 in `GpuPowerProbe` to match `NativeAdrenoMetal.bundle`). CI `package.yml` also attempts to build and pack **NativeMetal** as `NativeAdrenoMetalNM.bundle` (falls back to m2v-only cleanly if that build fails): when both bundles are present, boot-arg `gpu-nm=1` switches to the native AIR->ir3/PM4 NativeMetal driver (different Liquid Glass material pipeline from m2v), while default `gpu-nm=0` stays on m2v. CI also injects `CA_DISABLE_ASYNCHRONOUS=1` into `backboardd` by default (`ca-disable-async=0` disables it) to fix QuartzCore `ogl-context.cpp` `push_surface` (`found != slist->end ()`) aborts caused by asynchronous layers drawn in a non-linking fallback context (resprings and launchd critical-crash reboots). Sensor service and Apple ID components are added separately: [scripts/nativemetal/](scripts/nativemetal/), [scripts/pack-sensord.sh](scripts/pack-sensord.sh).

### When only the kernel changed

```bash
cd ~/unixnu/UniXNU && python3 unixnu build kernel -D ../UniXNU-fuxi --os $OS -j 8     # about 10-15 minutes
O=out/fuxi/$OS/fuxi; cp $O/kernel/kernel.macho $O/payload/stage/EFI/UniXNU/Payloads/
python3 ../UniXNU-fuxi/scripts/repack-bootimg-v4-payload.py --boot OLD_WORKING_BOOT.img \
  --stage $O/payload/stage --output new-boot.img
```

## Boot

### First installation

> ⚠️ **The current configuration keeps the iOS system and its data in the Android `userdata` partition. The first installation erases all Android data on the phone: back it up first.**
> To keep Android, first create a separate `unixnu` partition with the experimental [dual-system partition guide](https://unixnu.com/porting/dual-system-partition), write the image there and add the boot argument `vermeer-root-partition=unixnu`.

1. Unlock the bootloader (this erases the data as well).
2. Power off, hold **volume down + power** to enter fastboot, connect the phone and check that it is listed:
   ```bash
   fastboot devices
   ```
3. Write the system image. This is the only step that flashes anything, and it is done once:
   ```bash
   fastboot flash userdata ~/unixnu/UniXNU/out/fuxi/$OS/fuxi/userdata/userdata-root.img
   fastboot reboot bootloader
   ```
4. Start the phone as described below.

### Every start

```bash
fastboot boot ~/unixnu/UniXNU/out/fuxi/$OS/fuxi/boot/boot.img
```

On Windows: `fastboot.exe boot "C:\path\boot.img"`.

- The image is only loaded into memory. **Do not `fastboot flash boot`**; a restart returns to the stock boot image or to fastboot.
- The boot menu starts iOS after 3 seconds. With the UEFI that has the key driver, **volume** moves and **power** selects.
- **Install and boot** in the menu erases the iOS user data and starts over; do not pick it for a normal start.
- If the kernel hangs, the watchdog returns the phone to fastboot after about 20 seconds; run the command again.

### Logs and control

```bash
cd ~/unixnu/UniXNU-fuxi/scripts
python3 fuxi-serial.py ~/fuxi.log &                             # append the USB serial log to a file
python3 fuxi-ctl.py --log ~/fuxi.log status                     # status
python3 fuxi-ctl.py --log ~/fuxi.log shot --out screen.png      # screenshot
python3 fuxi-ctl.py --log ~/fuxi.log reboot-fastboot            # back to fastboot
```

### GitHub Actions

[`.github/workflows/package.yml`](.github/workflows/package.yml) runs the same flow on `macos-26` and uploads `boot.img`, `payload.img`, `kernel.macho` and more (kept for 7 days). Configure the repository secrets `UNIXNU_UNIQUE_CHIP_ID` (platform seed) and `FUXI_A740_ZAP_MBN_B64` (Base64 of this phone's `a740_zap.mbn`), then trigger it manually with `workflow_dispatch`. The workflow also patches UniXNU `scripts/unixnu/devicetree.py` to emit the `/baseband` node; the baseband `Mav25` `Info.plist` / `Options.plist` are not in the repository, so CI artifacts do not include that firmware folder.

## Documentation

- [porting.toml](porting.toml): porting record, one area per hardware block
- [AGENTS.md](AGENTS.md): read before working on the port
- UniXNU guides: [device repository](https://unixnu.com/porting/device-repository) · [porting steps](https://unixnu.com/porting/steps) · [boot image](https://unixnu.com/guide/boot) · [repository rules](https://unixnu.com/contributing/repository)

Commit subjects use the prefixes `feat(<area>)`, `fix(<area>)`, `docs`, `build(<area>)` and `chore`. Do not commit images, firmware, Apple binaries, certificates or a phone's calibration files.
