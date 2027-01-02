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

## Reproduction notes

Serial console capture during the failing attempt is flooded by fuxi-logdump FXLOG relay
(`locationd`/`audiomxd` XPC error loop, thousands of "critical lines throttled"), so the
installd/AppSync NSLog messages do not survive on the serial port. The app itself shows
the NSError localizedDescription, which is where `OSStatus 错误 -4` comes from.
