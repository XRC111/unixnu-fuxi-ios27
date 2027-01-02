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

## Third device retest (package CI run 53299517801, commit b181fa5)

Package CI run 53299517801 succeeded (artifact 18467852031,
`images-ios-27.0.1-24A446-v57ap`, `fuxi/boot/boot.img` size 204,484,608 B, sha256
`7499a327ecd8db7550501a59ca8080bb6a259f10c850d66b90e894f693f82730`). RAM-booted via
`fastboot boot` (image kept `qcom-usb-debug=1`; serial on COM4). Device booted with Wi-Fi
(stage 5 status 0), AppSync runtime mount `installd/helper/SpringBoard = 5/0`,
`CA_DISABLE_ASYNCHRONOUS=1` for backboardd, unlocked to SpringBoard home screen with no panic.

Fuxi 安装器 opened, imported `PiliPlus.ipa` (25.4 MB, `com.example.piliplus`), and 一键安装 was tapped.
The failure is no longer the bare `-4` text: both the alert and the red row now show
`[IX] Failed to create temporary staging directory for installation.` This proves the
LSApplicationWorkspace call failed first and `FXPInstallViaCoordinator` ran and returned an NSError.

## Static source findings (iOS 26.1 decompiled CoreServices / InstallCoordination)

1. `-[LSApplicationWorkspace installApplication:withOptions:error:usingBlock:]` is itself a
   hardcoded stub on iOS 26+ (iPhone18-3_26.1 `CoreServices.framework/LSApplicationWorkspace.mm`
   lines 2727-2740): it logs a fault, sets `*error = _LSMakeNSErrorImpl(NSOSStatusErrorDomain, -4, ...)`
   and `return 0` unconditionally. So route 1 (`LSApplicationWorkspace`) cannot succeed on iOS 26+
   regardless of options or block variant; the earlier option-key theory was wrong.
2. `+[IXAppInstallCoordinator(IXSimpleInstaller) installApplication:options:completion:]`
   calls `installApplication:consumeSource:options:completion:` with `consumeSource=YES`.
   For a file URL (`.ipa`), `_beginInstallForURL:...` calls
   `_temporaryStagingLocationForInstallLocation:withSandboxExtensionHandle:error:`
   (`IXAppInstallCoordinator.mm` lines 13951-14026, 14203-14220):
   - XPC via `IXServerConnection` (`initWithMachServiceName:@"com.apple.installcoordinationd"`) to
     `_remote_stagingLocationForInstallLocation:completion:` -> `(URL, sandboxExtension, NSError)`.
   - Client-side `consumeSandboxExtension:`, then `createDirectoryAtURL:withIntermediateDirectories:0`
     and `extractZipArchiveAtURL:toURL:`.
   - Any failure on that path produces `IXErrorDomain` code 1
     `"Failed to create temporary staging directory for installation"` at line 382 with the real
     error stored in `NSUnderlyingErrorKey` (`v30`), which `localizedDescription` hid.
   - `IXGlobalConfiguration` staging root lives under `container_system_group_path_for_identifier(
     "systemgroup.com.apple.installcoordinationd")` + `PromiseStaging`.

## Fourth change (surface underlying error + runtime diagnostics)

- `FuxiInstaller.entitlements`: added `com.apple.installcoordinationd` to
  `com.apple.security.exception.mach-lookup.global-name` alongside `com.apple.mobile.installd`.
- `installer/FuxiInstaller.m`:
  - `FXPErrorChain()` walks `NSUnderlyingErrorKey` (domain, code, description, failureReason, file path).
  - `FXPInstallDiagnostics()` records: `installcoordinationd` binary/plist existence;
    `container_system_group_path_for_identifier("systemgroup.com.apple.installcoordinationd")`
    result and whether the directory exists; raw XPC reply/error description from a 2s-bounded
    `xpc_connection_send_message_with_reply` probe to `com.apple.installcoordinationd`; and
    `[MIInstallOptions description]`.
  - Coordinator failure now formats `[IX] <chain>\n<diagnostics>` into `lastErrorText` so the
    on-screen alert and red row reveal the exact root cause on the next device run.

## Fifth change (extracted .app directory URL first + combined diagnostics)

Sevenfold `SFApplicationSigning.m` shows its route 2 passes `appDir` (the `.app` bundle directory
itself, `Payload/<App>.app`, see lines 474 and 518) to `IXAppInstallCoordinator` before trying the
`.ipa` file URL. In `IXAppInstallCoordinator.mm` (line 14196) a directory URL skips
`_temporaryStagingLocationForInstallLocation` completely, and with `consumeSource=NO` it sets
`shouldCopy=1` on the `IXPromisedTransferToPath` (line 14305). `IXPlaceholder.mm` (lines 745-961)
accepts either a directory containing `Payload/` or a `.app` bundle directory directly.

`installer/FuxiInstaller.m` now:
- Extracts the IPA using the existing `FXPZipArchive` reader into a fresh temp directory.
- Calls `IXAppInstallCoordinator` with `installApplication:consumeSource:options:completion:`
  (`consumeSource=NO`) on the extracted `.app` bundle directory URL first.
- Falls back to the `.ipa` file URL if route A fails.
- On failure shows both underlying error chains (`dir:` and `ipa:`) plus
  `FXPInstallDiagnostics()` (binary/plist presence, group container path, raw XPC probe reply,
  and `MIInstallOptions` description) in the alert/red-row error text.

## Sixth change: installcoordinationd server entitlement gate found in decompiled daemon (iOS 26.1)

Decompiled `installcoordinationd` (`iPhone18-3_26.1_23B85_Restore`,
`InstallCoordination.framework/Support/InstallCoordination/IXSClientConnectionManager.mm:45`):

```
v8 = sub_10000D71C(connectionCopy, @"com.apple.private.InstallCoordination.allowed");
if (v8) { ...accept connection... } else { ...log: Process %@ (pid %d) is missing
  com.apple.private.InstallCoordination.allowed entitlement so rejecting connection attempt.; return NO; }
```

Without `com.apple.private.InstallCoordination.allowed = true` the daemon **rejects the XPC connection
at `listener:shouldAcceptNewConnection:`**. Our previous entitlements only listed the Mach name in
`mach-lookup.global-name` (which grants bootstrap lookup, not XPC acceptance by the daemon) and only
had `allowedSPI = [Install, InstallForLaunchServices]`. That rejection makes
`stagingLocationForInstallLocation` / coordinator calls fail immediately with a connection error,
which `_beginInstallForURL` wrapped as `"Failed to create temporary staging directory for installation"`.

Other server gates confirmed in the same decompiled sources:
- `_remote_stagingLocationForInstallLocation` (`IXSClientConnection.mm:3831`) delegates staging creation
  to `MIHelperServiceFrameworkClient` (`MobileInstallationHelperService`, which AppSync patches) and
  issues an `APP_SANDBOX_READ_WRITE` sandbox extension for the resolved URL.
- `_remote_setAppAssetPromiseUUID` (`IXSCoordinatedAppInstall.mm:10133`) checks `allowedSPI` contains
  `@"InstallLocalProvisioned"`.
- Uninstall (`IXSClientConnection.mm:3258`) accepts either boolean
  `com.apple.private.InstallCoordination.uninstall` or `allowedSPI` `UninstallForLaunchServices`.
- `LSApplicationWorkspace` `uninstallApplication:withOptions:error:usingBlock:` is also an
  unconditional `-4` stub in iOS 26.1 `CoreServices` (`LSApplicationWorkspace.mm:2793`).
- launchd cache (`wifi-prebuilt/xpc/launchd.plist`) confirms `com.apple.installcoordinationd` is an
  on-demand daemon with binary
  `/System/Library/PrivateFrameworks/InstallCoordination.framework/Support/installcoordinationd`
  (not `/usr/libexec/installcoordinationd`) and `MachServices` including `com.apple.installcoordinationd`.

Changes:
- `installer/FuxiInstaller.entitlements` adds boolean
  `com.apple.private.InstallCoordination.allowed` and `com.apple.private.InstallCoordination.uninstall`,
  and extends `allowedSPI` with `InstallLocalProvisioned` and `UninstallForLaunchServices`.
- `FXPUninstallApplication` uses `IXAppInstallCoordinator` non-interactive uninstall first on iOS 26+.
- Diagnostics `bin=` check now uses the real `Support/installcoordinationd` path.

## Seventh change: direct-to-installd route via MobileInstallationInstallApp (bypass installcoordinationd)

Source audit of iOS 26.1 decompiled `installd` (`usr/libexec/installd`, `installdroot_*.mm`) and
`MobileInstallation.framework` (`mi_MobileInstallation.mm`, `mi_MIInstallerClient.mm`,
`mi_MIInstallOptions.mm`):

- `MobileInstallationServiceDelegate.mm` `listener:shouldAcceptNewConnection:` returns `1`
  unconditionally after setting exported/remote interfaces — `installd` has no connection-level
  entitlement gate.
- `MIClientConnection.mm:888` `_validateInstallRequestForURL` checks `allowedSPI` via
  `_ValidateMIAllowedSPIEntitlement` for **`InstallForInstallCoordination`** (not `Install`), plus:
  `allowLocalProvisioned` option (if YES) requires `InstallLocalProvisioned` (we set it NO);
  `linkedParentBundleID` must be nil; `MIIsValidInstallationDomain(domain)`; and
  `options.bundleIdentifier` non-nil (if `identity` nil, server creates `MIAppIdentity` from it).
- `MIInstaller.mm` `_setupPackageStateWithError:` opens the install URL directly in `installd`
  (`open(..., O_RDONLY)`), verifies zip magic `0x04034b50`, sets `packageFormat=1`, and sets
  `stagingRoot = [installURL URLByDeletingLastPathComponent]` (`<parent>/extracted` used for
  extraction). `launchd.plist` shows `com.apple.mobile.installd` runs as **`UserName=_installd`**.
  App containers' root dirs may be `0700` (inaccessible to `_installd`), so our direct route stages
  the IPA in `/private/var/tmp/fuxi-mi-<UUID>/install.ipa` with explicit `chmod 0777` dir and
  `0644` file (`/private/var/tmp` is `1777`).
- `mi_MobileInstallation.mm:1641` exports synchronous C function `MobileInstallationInstallApp`
  (internally uses `MIInstallerClient` with `synchronousRemoteObjectProxyWithErrorHandler:` and
  runs on caller thread): signature from decompile is
  `(NSURL *url, id identity, NSUInteger domain, MIInstallOptions *opts, dispatch_queue_t q, id *outA, id *outB, NSError **outErr, progressBlock, termBlock)`
  returning `BOOL`; its completion `block_invoke_5(char ok, id p1, id p2, NSError *err)` confirms
  `a5` is `NSError *` written to `*a8` (`outErr`), and `*a7`/`a6` receive `p2`/`p1` on success.
  Passing `q=NULL`, `progress=NULL`, `term=NULL` is safe (`if (block)` guards in all three blocks).
- Uninstall (`mi_MobileInstallation.mm:2943`): `MobileInstallationUninstallAppWithIdentity(identity, options, NSError **)`
  calls `MIInstallerClient uninstallIdentity:withOptions:completion:` → `_uninstallIdentities`
  checks `allowedSPI` for **`UninstallForInstallCoordination`** and takes `NSArray` of
  `MIAppIdentity` objects; `options` may be nil. `MIAppIdentity` constructed via
  `[[MIAppIdentity alloc] initWithBundleID:bundleID]` (`MIClientConnection.mm:932` uses same init).

Installer changes:
- `FuxiInstaller.entitlements` `allowedSPI` adds `InstallForInstallCoordination` and
  `UninstallForInstallCoordination` (keeps previous entries).
- `FXPInstallIPA` now tries: LS legacy (instant -4 on iOS 26+, kept for older iOS) →
  **direct `installd` (`MobileInstallationInstallApp`)** → `IXAppInstallCoordinator` (.app dir,
  then .ipa). Failure alert / red detail row (`numberOfLines=0`) shows `mi:` chain (≤420 chars),
  `dir:` (≤230), `ipa:` (≤230), and compact `icd` diagnostics (≤210).
- Coordinator `MIInstallOptions` now uses `installTargetType=1`, `lsInstallType=1`,
  `allowLocalProvisioned=NO`, `developerInstall=NO` (standard customer install path; AppSync's
  `MICodeSigningVerifier performValidationWithError:` hook in installd handles ad-hoc signing).
- `FXPUninstallApplication` tries direct `installd` uninstall first, then coordinator uninstall.

Device retest pending next package CI (commit on top of `bfaa2fe` which also adds
`InstallCoordination.allowed` and `fuxi-logrelay` rate-limited serial logs).

## Reproduction notes

Serial console capture during the failing attempt is flooded by fuxi-logdump FXLOG relay
(`locationd`/`audiomxd` XPC error loop, thousands of "critical lines throttled"), so the
installd/AppSync NSLog messages do not survive on the serial port. The app itself shows
the NSError localizedDescription, which is where `OSStatus 错误 -4` comes from.
