# CI 96c94ae image: Wi-Fi addon gap, 4K re-sign and device verification (2027-01-02)

Test device: fuxi 8+256 (SM8550), RAM-booted `boot.img` sha256
`f30f657e99e0ca1b8ee8fcd9902498373b84a72a1d4730894a0331b084094b69`
(`images-ios-27.0.1-24A446-v57ap`, 4K-page build).

## Symptom

The new CI image booted to SpringBoard, but Wi-Fi never came up:

- boot serial log:
  - `wifi: launchd cache mount stage 1 status 2`
  - `wifi: service executable mount stage 1 status 2`
  - `[wifi-error] 120232 3 wifi: Data firmware unavailable at /private/var/ngpu/firmware/ath12k/WCN7850/hw2.0`
- Settings Wi-Fi showed the toggle but no networks; Safari reported not connected.

## Cause

The `package` workflow calls `scripts/build-fuxi-gpu-addon.py` with `--appsync --nativemetal`
only (`.github/workflows/package.yml`, "gpu addon and owner trust") and this fork has no
`scripts/build-wifi-userspace.py` or `drivers/Ath12kWifi` submodule. The resulting 70-entry
NGPUADD2 addon contains only NativeAdrenoMetal, FuxiInstaller.app and appsync. It has no
`wifi-bin/`, `daemons/`, `xpc/`, `etc/wifi/` or `firmware/ath12k/WCN7850/hw2.0/` entries, so
`WifiProbe`'s firmware lookup times out after 120 s and the userspace side (wpa_supplicant,
launchd cache overlay, wifi daemons) is absent.

Upstream `UniXNU/UniXNU-fuxi` nightly build (run 53254374931, artifact 18447719396,
`images-ios-27.0.1-24A446-v57ap-16k-12gb`) carries these pieces in its 136-entry addon.

## Fix applied to the RAM-boot test image

1. Extracted the upstream addon (payload.img offset 939008, count 136, total 54,601,424) and
   merged the wifi subset into our boot.img FAT file
   `EFI/UniXNU/Payloads/kernel.macho.gpuaddon` (grew 18,016,936 -> 22,397,648 bytes; cluster
   chain extended 8,798 -> 10,937):
   - `wifi-bin/unixnu-wpa_supplicant` (755)
   - `wifi-bin/fuxi-logdump` (755)
   - `etc/wifi/wpa_supplicant.conf`
   - `daemons/org.unixnu.wifi.supplicant.plist`
   - `daemons/org.unixnu.fuxi.logdump.plist`
   - `firmware/ath12k/WCN7850/hw2.0/{amss.bin,board-2.bin,m3.bin}`
   - `xpc/launchd.plist`, `xpc/launchd.plist.sig`
2. Upstream binaries are 16K-page ad-hoc signed (CodeDirectory pageSize 16384); our kernel
   requires 4K page signatures (our FuxiInstaller/appsync binaries are pageSize 4096). Both
   Mach-Os were re-signed ad-hoc with `rcodesign` 0.29.0, SHA-256, pageSize 4096, flags 0x2,
   keeping the original identifiers and entitlements:
   - `unixnu-wpa_supplicant`: ident `org.unixnu.wifi.supplicant`, entitlement
     `com.apple.private.security.no-container`; new cdhash
     `1d2a4540a650b55fc3ce536b392eb443f2962c11`
   - `fuxi-logdump`: ident `org.unixnu.fuxi.logdump`, original logging/no-container/
     platform-application entitlements; new cdhash
     `7f69fd5523a247ad22f4fee901a9dfdb7f31952e`
3. Patched `EFI/UniXNU/Payloads/kernel.macho.trustcache` (bundle of 3 v2 modules; owner/app
   module at offset 95008, uuid `c115ff58ded05378af6a0a6cc79f22c6`, entries sorted):
   - added `3b61990e47e86c17032e97e298dcd6195c33128d` (`launchd_cache_loader`, executed from
     the owner-overlaid `/usr/libexec`; upstream records this as `launchd_cache.cdhash`)
   - added the two re-signed wifi cdhashes above
   - owner module 11 -> 14 entries, trustcache 95,296 -> 95,368 bytes (directory size updated)

Intermediate failure: the first attempt (boot_wifi_fix2.img) panicked with
`launchd_cache_loader[24] ... cdhash 3b61990e47e86c17032e97e298dcd6195c33128d is not in trust cache`
because the inserted launchd_cache_loader cdhash had a one-nibble typo
(`...17052e...` instead of `...17032e...`). Fixing the hash removed the panic.

## Verification (boot_wifi_fix3.img)

- sha256: `ac4aed2058c81fe0ea5150ad279285329f234d1ef8d6259fc165d497c0c816bf`
  (RAM boot via `fastboot boot`, `qcom-usb-debug=1` unchanged)
- boot serial log (`wifi_fix3_boot.log`, 790,617 bytes):
  - `wifi: launchd cache mount stage 5 status 0`
  - `wifi: service executable mount stage 5 status 0`
  - no `[wifi-error]` / `Data firmware unavailable` at the previous 120 s mark
  - `ifnet_attach: ... interface en0 ...` and `wfid`/`org.unixnu.wifi.supplicant` start
    (`AMFI: [non-fatal] unable to accelerate context: org.unixnu.wifi.supplicant`)
  - `launchd_cache_loader` boot task completes without abort/panic
- Settings -> Wi-Fi: toggle ON, scan list populated (802, CWCC-wifi, H3ST_0A46, HUAWEI-AX3,
  HUAWEI-AX3_5G, ...). Joined open network `802` (blue check mark); status bar shows the
  Wi-Fi icon; clock synchronised from 9:07 to 10:50.
- Safari loaded `cn.bing.com` and rendered the Bing home page, confirming association, DHCP,
  DNS and HTTP/HTTPS traffic.
- Non-fatal noise: upstream `xpc/launchd.plist` also references `org.unixnu.sapd`,
  `org.unixnu.fuxi.cellular`, `org.unixnu.fuxi.dropbear`; their binaries are not in our
  addon, so launchd logs `Missing executable detected` for them. They are unrelated to Wi-Fi.

## Artifacts / scripts (outside repo)

`D:\code\_ios27\make_wifi_fix_img.py`, `patch_trustcache.py`, `tools/.../rcodesign.exe`,
`wifi_merge/up/`, `boot_wifi_fix3.img`, `wifi_fix3_boot.log`.

## Repository integration (CI)

`wifi-prebuilt/` now carries the device-verified bundle (11,158,000 bytes, 10 files + manifest
with sizes/SHA-256): the two 4K re-signed Mach-Os under `bin/`, `etc/wifi/wpa_supplicant.conf`,
both wifi launchd jobs under `daemons/`, `firmware/{amss.bin,board-2.bin,m3.bin}`, and
`xpc/launchd.plist` + `.sig`. `scripts/build-fuxi-gpu-addon.py` gained `--wifi-prebuilt DIR`:
it verifies the manifest, stages the five addon prefixes (`wifi-bin`, `etc/wifi`, `daemons`,
`firmware/ath12k/WCN7850/hw2.0`, `xpc`), and then the existing `mod.addon_hashes()` call
derives the owner-trust CDHashes for both wifi-bin Mach-Os and for the detached launchd cache
(`3b61990e47e86c17032e97e298dcd6195c33128d`) automatically. `.github/workflows/package.yml`
passes `--wifi-prebuilt wifi-prebuilt` in the "gpu addon and owner trust" step. The `--wifi`
source-build path is still tried first when requested; the prebuilt path is used because this
fork lacks `scripts/build-wifi-userspace.py` and the Ath12kWifi component checkout.

CI verification of the rebuilt artifact is pending; the manual image above used the identical
files and entries (the prebuilt `bin/` files are byte-identical to the re-signed binaries
staged into `boot_wifi_fix3.img`).
