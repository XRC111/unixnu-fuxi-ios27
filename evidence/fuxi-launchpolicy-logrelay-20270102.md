# fuxi iOS 27 launchd respawn loops (fskitd/centaurid) and FXLOG serial starvation (2027-01-02)

Captured on hardware RAM-booting `b181fa5` (`boot.img` sha256 `7499a327...`) with `lite=1` in `board.toml`
`kernel_args` and `BootWatchdogPolicy` printing `fuxi launch policy: 0 (disable-watchdogd=1 lite=1)`.

## Finding 1: guessed fskitd labels in BootWatchdogPolicy.c never disabled fskitd

`package/BootWatchdogPolicy.c` `lite_jobs` listed three guessed labels:
`com.apple.fskitd`, `com.apple.fskit.fskitd`, `com.apple.FSKit.fskitd`. None is the real V57AP
LaunchDaemon label, so `disabled.plist` (written with rc=0, verified `disabled.migrated` present)
never disabled it. Live kernel serial showed `fskitd[763]`, `fskitd[767]`, `fskitd[771]`, ... and
`centaurid[754]`, `centaurid[774]`, `centaurid[778]`, ... spawning continuously throughout runtime.

Upstream already documented and hardware-verified the exact fix:
- `UniXNU/UniXNU` `docs/zh/devices/fuxi-mrioosts.md` entry #976: "replaced guessed fskitd labels in
  package/BootWatchdogPolicy.c with verified V57AP LaunchDaemon label `com.apple.filesystems.fskitd`",
  and #270cf48: "`com.apple.filesystems.fskitd` respawn loop stopped completely".
- `UniXNU/UniXNU-fuxi` `package/BootWatchdogPolicy.c` (`always_disabled_jobs`) includes
  `com.apple.filesystems.fskitd` and `com.apple.centaurid`, noting `centaurid` loops on SM8550 with
  `Chip::hasHardware: no, builtIn: no` (fuxi has no Centauri chip).

`lite_jobs` now uses `com.apple.filesystems.fskitd` and adds `com.apple.centaurid` (removing the three
ineffective guessed labels). Both remain overridable via `enable-jobs=` because `enable_jobs` is
appended after `lite_jobs` in `sheng_boot_watchdog_policy`.

## Finding 2: serial FXLOG relay starved by locationd/audiomxd XPC loops

During steady state, serial capture on COM4 showed 1040 `locationd[...] failed to do a bootstrap
look-up: xpc_error=[3: No such process]` and 1041 `invalidated after a failed init` messages in a
single boot log, plus hundreds of `audiomxd[124]` `failed to do a bootstrap look-up` lines and
`FXLOG ... (842 critical lines throttled)` / `(1233 critical lines throttled)`. Installd/AppSync
messages could not be captured during install tests (`evidence/fuxi-installer-ios27-install-api-20270102.md`).

Root cause: the device runs the prebuilt log-relay binary `wifi-prebuilt/bin/fuxi-logdump` (its serial
banner format `critical lines throttled` matches `UniXNU/UniXNU-fuxi` `package/fuxi-logdump.m`, not our
local `package/fuxi-logdump.m` which prints `lines not on the console`). That relay uses one shared
`windowLines` budget of 60 lines/s; `locationd` and `audiomxd` XPC retry loops consume all 60 slots
every second. It also calls `os_log_copy_formatted_message` on every firehose message before filtering.

Fix: `package/fuxi-logrelay.m` (built by `scripts/build-fuxi-logrelay.py`) and staged by
`scripts/build-fuxi-gpu-addon.py` at `wifi-bin/fuxi-logdump` right before `addon_hashes()` so its CDHash
is written into `owner-trust.bundle` automatically:
- Streams `flags=0` (Default/Error/Fault only).
- Skips `locationd` and `audiomxd` before `os_log_copy_formatted_message()` (zero formatting CPU spent
  on those loops); `processes.txt` override still supported.
- Per-process cap 4 lines/s + global cap 15 lines/s + duplicate-prefix suppression (same pid + first
  64 bytes at most 3 times per 5 s window), ~260 chars per line, so total console relay traffic stays
  well under the 115200-baud serial budget and cannot starve installer or backboardd logs.
- Default relay list includes `installd`, `MobileInstallationHelperService`, `installcoordinationd`,
  `lsd`, `FuxiInstaller`, `SpringBoard`, `backboardd`, `ReportCrash` and store daemons.
- Signed ad-hoc with `--pagesize 4096`, identifier `org.unixnu.fuxi.logdump`, and the same five
  entitlements verified on the existing prebuilt binary (`diagnosticd.diagnostic`,
  `private.logging.diagnostic`, `private.logging.stream`, `private.security.no-container`,
  `platform-application`).

Device retest pending next package CI image.
