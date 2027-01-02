# FuxiInstaller fails with OSStatus error -4 on iOS 27: legacy install API retired (2027-01-02)

Test device: fuxi 8+256, RAM-booted `boot_wifi_fix3.img` (CI 96c94ae + wifi-prebuilt
bundle). FuxiInstaller opened from /Applications, parsed `PiliPlus_ios_2.2.2+5765.ipa`
(previously imported by the user into Files / the app), and showed the preview page with
the blue "一键安装" button. There was no panic when the attempt was captured.

## Symptom

Tapping "一键安装" sets the red error row under "安装" and shows an alert "安装失败" whose
message is `操作无法完成。（OSStatus 错误 -4。）` (NSOSStatusErrorDomain code -4 =
`unimpErr`). The IPA preview is otherwise fine:

- `Payload/Runner.app/Info.plist`: CFBundleIdentifier `com.example.piliplus`,
  CFBundleDisplayName `PiliPlus`, short version 2.2.2 (5765), MinimumOSVersion 15.0.
- Main executable `Payload/Runner.app/Runner`: thin arm64 Mach-O (cputype `0x0100000c`),
  `LC_ENCRYPTION_INFO_64` cryptid = 0 (not FairPlay-encrypted), so the -4 is not an
  encrypted-app or CPU-architecture rejection.

## Root cause

`FuxiInstaller.m` -> `FXPInstallIPA()` called the legacy entry point
`-[LSApplicationWorkspace installApplication:withOptions:error:]`. On iOS 26+ that
selector is unsupported and returns `OSStatus -4` (`unimpErr`); the supported selector is
the completion-block variant:

```
-[LSApplicationWorkspace installApplication:(NSURL *)url
                                withOptions:(NSDictionary *)options
                                      error:(NSError **)error
                                 usingBlock:(void (^)(NSDictionary *progress))block
```

Evidence: the `LSApplicationWorkspace` selector exists in iOS 26 CoreServices dyld-cache
diffs (blacktop/ipsw-diffs `iOS/26_0_.../CoreServices.md`), and current community
implementations choose it on new iOS versions and only fall back to the legacy call when it
is absent:

- `px86-dev/Encore-Lite` `tweak/app/Install.m` (install + uninstall `usingBlock:` variants)
- `brunostjohn/ios-on-switch-lmao` `apps/installer/native/SwitchInstallation.mm` (passes
  `@{@"ApplicationType": @"User"}`, exactly what FuxiInstaller uses)
- `TurkArsivciES/BaklavaStore` `BSInstaller.m` (same new selector with progress block)
- ReProvision Reborn v0.8.4-rootless.28 changelog (YouRepo):
  "Added iOS 26 installation method, fixing OSStatus error -4 and the unsupported legacy
  installation API."

The upstream `unixnu-appinst` helper (`UniXNU/scripts/appsync/appinst.m`) also still calls
the legacy selector; the same change is needed there if the CLI is to install on iOS 26+.

## Fix

`installer/FuxiInstaller.m`:

- `FXPInstallIPA()` now resolves both selectors. If
  `installApplication:withOptions:error:usingBlock:` is available it calls it through
  `objc_msgSend` with options `@{@"ApplicationType": @"User"}` and a no-op
  `void (^)(NSDictionary *)` progress block, taking the BOOL result and NSError exactly as
  before; otherwise it falls back to the legacy selector (older iOS). If neither exists it
  reports the same "missing LSApplicationWorkspace install interface" error as before.
- `FXPUninstallApplication()` likewise prefers
  `uninstallApplication:withOptions:error:usingBlock:` (options
  `@{@"ApplicationType": @"User"}`, nil block) and falls back to the legacy selector.

Verification status: code compiles with the existing Xcode flags (`-fobjc-arc -fblocks`,
`objc/message.h` already imported). It still has to be built by package CI (`package.yml`
step "gpu addon and owner trust" rebuilds FuxiInstaller.app and packs it into the addon)
and re-tested on device: tap 一键安装 on the rebuilt image, expect AppSync/ldid repair and
"安装完成" (or at least a non--4 error).

## First device retest (package CI run 53264646054, commit e628d27)

Package CI succeeded and produced `images-ios-27.0.1-24A446-v57ap` (artifact 18453293591;
`fuxi/boot/boot.img` sha256 `922576e368b16a9f2caa605579dd6d3cd9c40f7afa4aeae171e20b635a6f877e`).
The payload's `FuxiInstaller` executable was decompressed from the payload archive; it is
215,616 bytes, sha256 `3ed9222b04a44ee2c14b0d6ead568e40f8c45f6c444309c20e595d2178f44c33`
(matches `gpuaddon.json`'s `installer_app.executable_sha256`) and contains both
`installApplication:withOptions:error:usingBlock:` and
`uninstallApplication:withOptions:error:usingBlock:`.

The image RAM-booted, Wi-Fi connected (mount stage 5 status 0, status-bar Wi-Fi icon, clock
synced), FuxiInstaller opened and parsed the same imported `PiliPlus.ipa`. Tapping 一键安装
again showed the "安装失败" alert and the red error row under "安装". A pixel comparison of the
red row at native 180x400 screenshot resolution against the earlier run shows the identical
glyph pattern, i.e. the message is still
`安装失败：操作无法完成。（OSStatus 错误 -4。）`.

So merely selecting `installApplication:withOptions:error:usingBlock:` was not sufficient with
our option dictionary. Re-checking working iOS 26 install callers shows that the new entry
point is given the modern option set, not the old `ApplicationType` key:

- `iamjhe08/Sevenfold` `Shared/Apps/SFApplicationSigning.m`:
  `@{ @"CFBundleIdentifier": bundleID, @"AllowInstallLocalProvisioned": @YES }`
  (it also tries `IXAppInstallCoordinator -installApplication:options:completion:` with
  `MIInstallOptions` `installTargetType=1`, `allowLocalProvisioned=YES`, `developerInstall=YES`,
  `userInitiated=YES`, `bundleIdentifier` as a fallback route).
- `px86-dev/Encore-Lite`: adds `CFBundleIdentifier`, `AllowInstallLocalProvisioned=@YES` and
  `iTunesMetadata` (binary plist).
- `IllyaGIF/Onegram` `OGPackageInstaller.m`: passes `CFBundleIdentifier` with the usingBlock
  call (it also falls back through the legacy selector).

`AllowInstallLocalProvisioned` matters here because AppSync/ldid re-signs the IPA ad hoc; the
old `ApplicationType: User`-only dictionary was carried over from the legacy call shape.

## Second fix (options)

`installer/FuxiInstaller.m`:

- `FXPInstallIPA(NSString *ipaPath, NSString *bundleID, NSError **error)` now takes the parsed
  `CFBundleIdentifier` (from `FXPAppInfo.bundleIdentifier`, already shown in the preview) and
  rejects a package without one before copying.
- Both the usingBlock and legacy call paths now use
  `@{@"CFBundleIdentifier": bundleID, @"AllowInstallLocalProvisioned": @YES}`.
  The progress block, return-value handling and error propagation are unchanged.
- `installTapped` passes `info.bundleIdentifier` into `FXPInstallIPA`.

## Second device retest (package CI run 53273131413, commit 25601af)

Package CI succeeded (31/31 steps, artifact 18457973036, `boot.img` sha256
`355e74c46011e2079f470a1e21d29b664e81c47d87492f12bfcd03f79c3edaa7`). The payload's
`FuxiInstaller` executable was decompressed: 215,680 bytes, sha256
`88f4bbcfc7d87865a58c8c106ec68000321e109fb3bb41d91e281061120f6c41` (matches `gpuaddon.json`),
and contains `AllowInstallLocalProvisioned`, `CFBundleIdentifier` and the usingBlock selectors.

The image booted to the lock screen/home screen with Wi-Fi available. FuxiInstaller parsed
`PiliPlus.ipa` again and 一键安装 was tapped. After dismissing a system low-battery alert,
the install failure alert was visible. Pixel comparison at native 180x400 against the e628d27
failure screenshot: the alert message region (8,170)-(172,225) and the red error row region
(8,300)-(178,345) both have max pixel difference 0 (byte-identical after same dimming); only the
status-bar clock/battery pixels differ. So the result is still the identical
`安装失败……OSStatus 错误 -4` even with the modern option set.

Conclusion: choosing `installApplication:withOptions:error:usingBlock:` plus
`CFBundleIdentifier/AllowInstallLocalProvisioned` is still refused with `-4` on this iOS 27
device (either the selector is not effectively available on the workspace instance or
LaunchServices refuses this route). Need another install route.

## Third fix (InstallCoordination route fallback)

`iamjhe08/Sevenfold` `Shared/Apps/SFApplicationSigning.m` documents that on iOS 26+ several
install routes are tried in order because which one works depends on the device state:
route 1 is LSApplicationWorkspace usingBlock (which failed here), route 2 is
`IXAppInstallCoordinator -installApplication:options:completion:` with `MIInstallOptions`.

`installer/FuxiInstaller.m` now adds `FXPInstallViaCoordinator(NSURL *, NSString *bundleID,
NSError **)` after the LSApplicationWorkspace usingBlock attempt fails:

- `dlopen` MobileInstallation + InstallCoordination; resolve `MIInstallOptions`,
  `IXAppInstallCoordinator` and `installApplication:options:completion:`.
- Build options via KVC exactly as Sevenfold: `installTargetType = @1`,
  `allowLocalProvisioned = @YES`, `developerInstall = @YES`, `userInitiated = @YES`,
  `bundleIdentifier = bundleID`.
- Invoke the coordinator through `objc_msgSend` with completion block `^(id identity,
  NSError *error)`, wait on a dispatch semaphore (max 180 s), treat nil `NSError` as success.
- If all routes fail, the reported NSError is the coordinator error (or workspace error) with a
  temporary `[IX] ` prefix so the next screenshot can identify which route was tried.

Device retest pending package CI for this commit.

## Reproduction notes

Serial console capture during the failing attempt is flooded by fuxi-logdump FXLOG relay
(`locationd`/`audiomxd` XPC error loop, thousands of "critical lines throttled"), so the
installd/AppSync NSLog messages do not survive on the serial port. The app itself shows
the NSError localizedDescription, which is where `OSStatus 错误 -4` comes from.
