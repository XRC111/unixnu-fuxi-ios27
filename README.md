**中文** | [English](README_EN.md)

# 小米 13（`fuxi`）

小米 13（`fuxi`，SM8550 / 骁龙 8 Gen 2）的 [UniXNU](https://unixnu.com/zh/) 设备仓库（格式 2）：板级 DTS、外设、组件选择、分区和打包。在手机上运行 iPhone 17（`iPhone18,3` / `V57AP`）的 iOS 27.0.1（`24A446`，arm64e）。

| 相关仓库 | 内容 |
| --- | --- |
| [Kerfand/UniXNU](https://github.com/Kerfand/UniXNU) | 构建工具和共享组件，本地改动见 [upstream-patches/](upstream-patches/) |
| [Kerfand/uefi-fuxi](https://github.com/Kerfand/uefi-fuxi) | UEFI 固件（含 10 GiB 高位 + 低位内存映射扩展） |
| [Kerfand/NativeMetal（`fuxi-ios27` 分支）](https://github.com/Kerfand/NativeMetal/tree/fuxi-ios27) | GPU 驱动的 iOS 27 移植 |
| [UniXNU-sm8550-common](https://github.com/UniXNU/UniXNU-sm8550-common) | SM8550 共享支持，版本固定在 [feeds.toml](feeds.toml) |

## 近期更新 · 基带并入与上游同步

并入 `yigezhong011-ops` 的 iOS 27 实验性基带适配（FuxiModem + COACHZ 桥 + IPA v5.5 + GNSS QMI LOC），基带与 GNSS 在代码中默认开启（`fuxi-modem=0`、`fuxi-gnss=0` 可关闭），`kernel_args` 保持 997 字节不变；本仓库尚未完成基带真机实测。新增内置 **Fuxi 安装器**（`FuxiInstaller.app`）与 UniXNU AppSync 适配：无论 IPA 是否签名，都可像安卓应用安装器一样预览并一键安装。最新合并 Kerfand 上游（Round 707–715）：新增锁屏密码（`FuxiPasscode.m`）、基于前摄 OV32C 的 2D 面容解锁（`FuxiFaceID.m`/`FuxiFaceUnlockd.m`）、Rootless 根权限 `/var/jb`（Procursus/Sileo/ElleKit/OpenSSH，`FuxiJbBoot.m`/`jbsetup.c`/`fuxi-rootless-jb.patch`）、开机 Wi-Fi 自动加入最强已保存热点（`FuxiWifiAutoJoin.m`）、高德地图 Metal `vertexAttributes` 修复、相机 30× 变焦与 YCbCr 540/543 取景器偏色修复，以及性能调优补丁。此前还合并 Kerfand 上游更新：12GB 机型采用 9.90 GiB 高位内存配置（`owned_memory_outside_reserved` 排除低位段以免 Gunyah 看门狗咬死）、NativeMetal `24d1597`（含 RenderBox 小组件修复、着色器缓存校验）、`fuxi_cpu_tune=73`、UFS 4.0 零拷贝 DMA/8 路流水线（顺序写 2488.9 MB/s）、控制中心小组件修复、120Hz 性能与平台睡眠、67W MiPPS 快充及 QcomDwc3 UCSI / ArmCpu platform-sleep 补丁。第 605–620 轮完成 GPS 定位链路与蓝牙、手电筒、文件 App、自动亮度修复。最新合并 Kerfand 上游 `c8fe78d`/`792576b`/`692724a`：`fuxi-ldid` 修复 App Store FAT/Universal 重签（支持 `-I` 标识）、SM8550 DPU INTF_1 硬件 VSync、完整 AKS keybag 回调与 `f08daaa` PAC 钩子、OpenGL ES（`AppleMetalGLRenderer`）`yInvert` 与 `canGenerateMipmapLevels` 闪退修复。

| 模块 | 变化 |
| --- | --- |
| 基带与数据面 | 引入 `coachz_baseband` / `coachz_bb_pdp`（22 个 IOKit 服务伪装 Mav25 基带）、`fuxi_modem.c`（PAS/GLINK/QRTR）、`fuxi_ipa.c`（IPA v5.5/GSI 数据面）、`FuxiModemProbe.cpp`（MPSS 启动）及 `FuxiModemRmtfs` / `FuxiModemTftp` / `FuxiModemFirmware` / `FuxiModemStubs` / `ModemGlink` / `modem_qrtr` 等；删除旧的 `package/gnss/` 子集。 |
| 系统集成 | `board.toml` 增加 `/baseband` ADT 节点与 4 条 CommCenter text fixup，profile 增加 `/product/baseband-chipset=mav25`；`HidInputProbe` 默认拉起 `native_fuxi_modem_probe`，`BootWatchdogPolicy` 在基带开启时保留 `com.apple.CommCenter`；`fuxi-vmm-present-proc-filter.patch` 的默认隐藏列表加入 CommCenter / abm-helper / MobileGestaltHelper 等；新增 `fuxi-baseband-fw-mount.patch`，默认把 `/private/var/ngpu/baseband-fw/standalone` 联合挂载到 `/usr/standalone/firmware`。 |
| 定位（GPS） | 原 GNSS QMI LOC 客户端与 `FuxiGnss` 服务移植到新的 `fuxi_modem.c` / `FuxiModemProbe.cpp`：以 `STANDALONE` 模式注入 UTC 时间并以 1 Hz 上报位置/卫星；`FuxiGnss` 经 `fuxi-sensord` 通过 `CoreLocation` 喂给 `locationd`，`locationd` 禁用自动 Cohort 合并以避开 FPAC 崩溃。 |
| 无线、手电筒与系统应用 | 修复蓝牙经典查询与 BLE 共存调度后扫描数量提升；手电筒从锁屏/控制中心 UI 到硬件全链路点亮；文件 App 由 `fuxi-union-one-volume.patch` 修复 bindfs 卷 `FINode(/)` 解析；自动亮度接入 ALS 元数据与 `DisplayBrightness` 通知转发。 |
| 内存、性能、存储与充电（上游同步） | `owned_memory_size=0x280000000`，`owned_memory_outside_reserved` 保留 `0x80000000:0x80000000` + `0x880000000:0x4000`，稳定采用 9.90 GiB 高位内存；NativeMetal 升级到 `24d1597`（RenderBox 小组件/玻璃 SYSMEM 优化、着色器缓存修复），`fuxi_cpu_tune=73`（轻载降频提效），UFS 4.0 零拷贝 DMA + 8 路并发流水线（顺序读 3500.6 MB/s、顺序写 2488.9 MB/s），`BootWatchdogPolicy` 保留 `siriactionsd` 修复控制中心小组件；120Hz 策略、平台睡眠、67W MiPPS 快充、QcomDwc3 UCSI / ArmCpu platform-sleep 驱动补丁；GNSS 随亮灭屏启停并降低日志频率。 |
| 应用安装器（FuxiInstaller） | 合并 UniXNU AppSync 适配（`fuxi-appsync-user-trust.patch`、`fuxi-appsync-runtime.patch`、`scripts/build-appsync.py`）：在 `installd` / `MobileInstallationHelperService` / `SpringBoard` 注入 `UniXNUAppSync.dylib`，对未签名/伪签名/过期 IPA 启用原生 ad-hoc 签名并用机内 `ldid` 修复代码与资源签名；内核 `appsync_trust_user_code` 动态信任其 CDHash。新增内置 `FuxiInstaller.app`（`installer/FuxiInstaller.m`）：支持文件选择器、从「文件」App 共享打开、本地 IPA 列表和已安装应用管理，显示图标/版本/架构/签名/加密状态与声明权限，一键调用 `LSApplicationWorkspace` 安装并打开应用。 `appsync` 与基带一样在代码中默认开启（`appsync=0` 关闭）。 |
| 构建与 CI | `build-fuxi-touch-hid-27.py` 将完整基带对象编进 `libFuxiTouchHid.a`；`package` 工作流先应用 `upstream-patches/`，再给 UniXNU `devicetree.py` 加上 `baseband` 节点输出，fetch 后重新固定 DarwinBoot `f4fda813` / RamBlock `847e7207` 并打包 `images-ios-27.0.1-24A446-v57ap`。GPU addon 步骤传入 `--appsync`：从 OS DMG 提取 24A446 `installd` / helper / `SpringBoard` 构建 AppSync，并把 `applications/FuxiInstaller.app` 一并写入 addon（挂载到 `/Applications`）。 |

### 应用安装器（FuxiInstaller）

桌面会出现「Fuxi 安装器」图标（从 GPU addon 的 `applications/FuxiInstaller.app` union 挂载到 `/Applications`）。打开后：

- 点右上角「选择 IPA」或页面上的「选择 IPA 文件」，也可在「文件」App 中长按 IPA → 共享 → Fuxi 安装器，或在「文件」App 的「我的 iPhone → Fuxi 安装器」里直接放入 IPA，列表会自动出现。
- 预览页显示应用图标、名称、Bundle ID、版本、大小、最低系统、CPU 架构、签名状态（未签名 / 只有签名段 / 完整签名）、FairPlay 加密状态，以及 Info.plist 声明的隐私权限与后台模式。
- 点「一键安装」后交给系统 `LSApplicationWorkspace` / `MobileInstallation` 安装；AppSync 在 `installd` 内对未签名或签名损坏的包自动 ad-hoc 重签（已有有效签名不重写），并让 `SpringBoard` 放行其信任状态。安装完成后可直接「打开应用」。
- 「已安装」页列出用户应用（图标、名称、版本、Bundle ID），点按打开，左滑可卸载。
- 关闭 AppSync：使用 `appsync=0` 启动参数（当前默认开启，`kernel_args` 仍为 997 字节）；未加密但已脱壳的 App Store IPA 无需重签即可安装，FairPlay 加密的应用仍需先脱壳。

串口调试默认使用 [board.toml](board.toml) 中的 `qcom-usb-debug=1`。要使用 Apple USB，请将该参数替换为 `usb=1`，再重新打包载荷和启动镜像。Apple USB 模式下无法通过串口截图、模拟触摸或远程重启。

| 组件 | 提交 | 组件 | 提交 |
| --- | --- | --- | --- |
| ArmCpu | `1e2da726` | Ath12kWifi | `b5c542ab` |
| QcaBluetooth | `f61266ce` | XnuPrelink | `6f4a567b` |
| DarwinBoot | `f4fda813` | RamBlock | `847e7207` |
| ShengUfs | `31f953f4` | ShengHidInput | `d2830921` |
| UniXNU-sm8550-common | `507be685` | GopFramebuffer | `46de7847` |

## 状态

| 功能 | 状态 | 说明 |
| --- | --- | --- |
| 触摸 | ✅ | 工作正常、点击、拖动、多指触摸 |
| 按键 | ✅ | 工作正常、电源按键、音量上按键、音量下按键 |
| 声音 | ✅ | 工作正常、播放声音、调节音量 |
| 存储 | ✅ | 工作正常、重启保留用户数据、128G；UFS 4.0（HS-G5 2-Lane）零拷贝 DMA + 8 路并发流水线，实测顺序读 `3500.6 MB/s`、顺序写 `2488.9 MB/s`、随机 4K 写 `209.1 MB/s (53.5K IOPS)` |
| 电池 | ✅ | 工作正常、电量显示、充电状态 |
| 充电 | ✅ | 工作正常、快充:PD/PPS、MiPPS |
| 亮度 | ✅ | 工作正常、亮度控制、自动亮度 |
| 震动 | ✅ | 工作正常、官方手感 |
| 蓝牙 | ✅ | 工作正常、扫描、配对小米耳机并正常播放音乐 |
| 内存 | ✅ | 工作正常、12 GB 物理内存稳定可用 9.90 GiB（高位 DRAM；UEFI 已开放 10 GiB 高位 + 低位空闲段） |
| 麦克风 | ✅ | 工作正常、备忘录录音 |
| 手电筒 | ✅ | 工作正常、锁屏界面正常点亮 |
| 传感器 | ✅ | 工作正常、自动旋转、指南针可用、自动亮度 |
| 视频硬解 | ✅ | 工作正常、播放视频 |
| 面容解锁 | ✅ | 工作正常、基于前摄 OV32C 的 2D 人脸识别解锁（`FuxiFaceID.m` + `FuxiFaceUnlockd.m` + Vision Faceprint），支持原生「面容 ID 与密码」彩色实时取景录入与锁屏居中面容锁图标解锁，解锁速度/录入过程待优化 |
| Apple id和App store及APNs消息推送 | ✅ | 工作正常、Apple id登录、App store安装应用、应用脱壳与重签（`fuxi-ldid` 支持 `-I` 标识与 FAT/Universal 框架）、消息推送 |
| 应用安装器 | ⚠️ | 内置「Fuxi 安装器」+ AppSync 已并入并完成构建接入；支持未签名/企业证书/已脱壳 IPA 预览与一键安装、已安装应用打开/卸载，尚未真机验证 |
| Wi-Fi | ✅ | 正常上网、连接 5G Wi-Fi（下载 972.80 Mbps、上传 60.25 Mbps）；支持开机自动扫描已保存网络并连接信号最强热点（`FuxiWifiAutoJoin.m`） |
| USB | ✅ | 工作正常、串口:日志、重启、截图、触摸 AppleUSB:连接爱思助手 |
| CPU | ✅ | 工作正常、SM8550 3 簇动态调频 + AMP Edge 调度 + SpringBoard 主线程 Prime X3 优先调度 + 轻载降频提效（`fuxi_cpu_tune=73`） |
| GPU | ✅ | 工作正常、SM8550 DPU INTF_1 硬件 VSync + `backboardd` GMEM + 已合入上游 NativeMetal `24d1597` + PR #83/#92，修复 OpenGL ES `yInvert` 横屏镜像 / Mipmap 闪退（《我的世界》正常）、Metal `vertexAttributes` 反射（高德地图 3D 渲染正常）与 `MTLPixelFormatRGB8_420_2P` (`540`/`543`) 采样通道顺序（相机取景器与视频播放颜色正常）、最高 120 Hz、开机自动校验着色器缓存 |
| GPS | ✅ | 工作正常、定位正常、卫星待测试 |
| 天气 App | ⚠️ | 换用 NativeMetal 后曾出现卡死/闪退（上游已有 Weather/GLES 修复记录），本仓库待真机复测 |
| Rootless 根权限（`/var/jb`） | ✅ | 完整 Rootless 根权限支持：Procursus（`dpkg`/`apt`）、Sileo 商店（含 `giveMeRoot` 提权）、ElleKit 插件注入（`libfuxi-tweaks.dylib`）、`su`/`sudo`/`setuid` 与 OpenSSH |
| 相机 | ⚠️ | 四摄 HEIC 拍照正常、后摄补全至 30× 变焦、修复取景器/视频播放偏色与长焦/前摄倒置，1080p/4K 录像仍在完善中，详见[相机进展](#相机进展) |
| 发热功耗 | ⚠️ | 待优化 |
| 双击亮屏 | ❌ |  |
| 抬手亮屏 | ❌ |  |
| 基带 / SIM | ⚠️ | 已并入 `yigezhong011-ops` 的 iOS 27 实验性基带适配（FuxiModem + COACHZ 桥 + IPA v5.5 + GNSS QMI LOC），基带与 GNSS 默认开启（`fuxi-modem=0`、`fuxi-gnss=0` 可关闭）；本仓库尚未完成真机实测。`Mav25` 的 `Info.plist` / `Options.plist` 需由 addon 放到 `/private/var/ngpu/baseband-fw/standalone`，当前 addon 未携带，ABM 固件路径待验证。 |

✅ 可工作 · ⚠️ 不完全工作 · ❌ 不工作

其他已知问题：未实现 Wi-Fi 随机 MAC，设置里会显示“隐私警告”；部分场景偶发掉帧，功耗/发热异常，相机 1080p/4K 30/60fps 录像仍在完善中。

## 更新日志

### 2026-12-23
- **锁屏密码支持**：参考 `melvincarroz/ios-hyper` 新增 `package/jb/FuxiPasscode.m`（注入 `SpringBoard` 与 `Preferences`），实现软件 PBKDF2-HMAC-SHA512 锁屏密码存储与验证，支持在「设置」中开启、更改、关闭密码及开机 `nopin=1` 应急解锁。
- **2D 人脸解锁支持**：新增 `package/jb/FuxiFaceID.m` 与 `package/jb/FuxiFaceUnlockd.m`，将前置取帧适配至小米 13 `AppleCamera`（前摄 OV32C RAW10），通过 `NSBundle` 重定向加载 Vision CPU 人脸权重，自动写入 `MobileGestalt` `PearlIDCapability`，新增独立线程 BGGR RAW10 彩色实时圆形录入预览与居中锁屏面容锁图标（`SBUIProudLockIconView`）。
- **相机取景器与视频播放偏色修复**：新增 `patches/adreno740/fuxi-nm-v2-ycbcr-540-codes.patch`，修正 `NativeAdrenoMetalV2` 对 `MTLPixelFormatRGB8_420_2P`（`540`/`543`）的原始 `(R=Cr, G=Y, B=Cb, A=1)` 采样打包，彻底解决相机取景器与相册视频播放的粉红/青色偏色。
- **相机后摄 30× 变焦、方向与 ISP 管线改进**：新增 `camera/FuxiIspPipeline.h`（高效 Bayer 去马赛克/缩放管线）与 `package/jb/FuxiCamAppZoom.m`（配合 `jbsetup.c` 每次开机同步 `kern.fuxi_tweak_procs`），实机验证后摄 0.5×–30× 变焦正常；修复长焦（>3.2×）与前摄 OV32C 画面倒置、前摄缓冲池饥饿及 VCM 镜头 CDAF 对焦逻辑，更新 `QcomIris` 编码器与 V57 相机配置净化脚本。
- **性能调优、Wi-Fi 自动加入与 Rootless JB（round707-715）**：`fuxi-perf-strip-dev-overhead.patch`、`fuxi-edge-prime-cpu.patch` 调整；`FuxiWifiAutoJoin.m` 开机扫描并加入最强已保存热点；`FuxiJbBoot.m`/`jbsetup.c` 与 `fuxi-rootless-jb.patch` 提供 `/var/jb` Rootless 根环境、Procursus/Sileo、ElleKit 插件注入与 OpenSSH；新增 `FuxiUicache.m` 与 Amap Metal `vertexAttributes` 修复补丁。

### 相机进展

在运行 iOS 27.0.1 的小米 13 上，后置超广角（0.5×）、主摄、长焦和前摄均已实测保存 HEIC 照片。超广角画面相对自然，其他镜头仍有方向或偏色问题，自动对焦尚未完成。

一次 1080p 录像测试的实测帧率约为 7.7 fps。1080p 和 4K 均未通过 30 或 60 fps 验证。

仓库包含[相机 HAL](camera/FuxiIspCapture.m) 和[传感器驱动](package/FuxiCamSensorProbe.cpp)源码。安装 iPhoneOS SDK 后，可在本设备仓库根目录运行以下命令单独编译 HAL。该命令不会将 HAL 安装到手机上。

```sh
python3 scripts/build-camera-hal.py ../out/fuxi-camera ios27
```

## 构建

完整构建需要 **macOS + Xcode**。通用说明见 [构建环境](https://unixnu.com/zh/guide/requirements)、[构建与启动](https://unixnu.com/zh/building)。

> 下面的命令来自本机日常使用的构建流程；第 2 步的补丁脚本和第 3 步的检查单独跑通过。**还没有在一台全新的 Mac 上从头到尾完整走过一遍**，遇到问题请提 issue。

### 1. 准备工具和输入

```bash
brew install python@3.12 git cmake ninja unifdef llvm lld mtools dtc openssl@3 meson bison blacktop/tap/ipsw
brew install --cask android-platform-tools
brew install rustup && rustup toolchain install 1.98.0 --profile minimal --component rust-src
```

还要准备（都不在本仓库里，也不要提交）：

| 输入 | 来源 |
| --- | --- |
| `iPhone18,3_27.0.1_24A446_Restore.ipsw` | 苹果官方固件，用 `UNIXNU_IPSW` 指定本地文件 |
| `a740_zap.mbn` | 小米 13 官方固件里由 TrustZone 签名的 GPU ZAP（每台设备独立签名），用 `FUXI_A740_ZAP_MBN` 指定；当前仓库单元核对 SHA-256 `d7b9ec43…` |
| 平台种子 | 自己选一个固定的十六进制数，用 `UNIXNU_UNIQUE_CHIP_ID` 指定，以后保持不变 |

```bash
export UNIXNU_IPSW=~/Downloads/iPhone18,3_27.0.1_24A446_Restore.ipsw
export FUXI_A740_ZAP_MBN=~/firmware/a740_zap.mbn
export UNIXNU_UNIQUE_CHIP_ID=12345678
export OS=ios-27.0.1-24A446-v57ap
export CMAKE_POLICY_VERSION_MINIMUM=3.5
```

### 2. 下载源码并打补丁

```bash
mkdir -p ~/unixnu && cd ~/unixnu
git clone https://github.com/Kerfand/UniXNU.git
git clone https://github.com/Kerfand/UniXNU-fuxi.git
git clone --recurse-submodules https://github.com/Kerfand/uefi-fuxi.git
UniXNU-fuxi/scripts/apply-upstream-patches.sh
ln -sfn ../../../UniXNU-fuxi/os-profiles/$OS UniXNU/profiles/os/$OS
# 让 devicetree.py 也输出 board.toml 里的 /baseband 节点（CI 同款；Linux 的 sed -i 不带空串）
sed -i '' "s/for name in ('defaults', 'options', 'product', 'buttons'):/for name in ('defaults', 'options', 'product', 'buttons', 'baseband'):/" \
  UniXNU/scripts/unixnu/devicetree.py
```

脚本直接固定 DarwinBoot 和 RamBlock 版本，其余补丁按文件头标注的提交应用。NativeMetal 需按[驱动说明](scripts/nativemetal/)单独构建。

> 注意：`unixnu fetch` 与 `scripts/package.sh` 的 deps 会再次执行 `git submodule update`，把干净的 DarwinBoot / RamBlock 重置回 UniXNU 记录的 gitlink（`59fcf5d` / `00a6e5dd`），导致固件阶段 `patches/darwinboot/01-entry-poc-clean.patch` 在 `Entry.S:27` 打不上。CI 在 fetch 后重新 checkout `f4fda813` / `847e7207`，并在两个子模块的 README 留一行本地修改（deps 会跳过有 tracked 修改的子模块）；本地按 [`.github/workflows/package.yml`](.github/workflows/package.yml) 的 `re-pin DarwinBoot and RamBlock after fetch` 步骤同样处理。

> 基带固件：24A446 的 rootfs 里没有 `/usr/standalone/firmware/Baseband/Mav25`；`fuxi-baseband-fw-mount.patch` 会把 `/private/var/ngpu/baseband-fw/standalone` 联合挂载到 `/usr/standalone/firmware`。需要把从 Apple 固件提取的 `Mav25` `Info.plist` / `Options.plist`（仅本机用，不入库）放进 addon 的 `/private/var/ngpu/baseband-fw/standalone/Baseband/Mav25/`；当前 `build-fuxi-gpu-addon.py` 尚未自动写入该目录，缺失时 ABM 的基带固件查找会失败。

### 3. 选择配置并检查

```bash
cd ~/unixnu/UniXNU
./unixnu defconfig fuxi_defconfig -D ../UniXNU-fuxi
./unixnu fetch -D ../UniXNU-fuxi
../UniXNU-fuxi/scripts/package.sh --os $OS --check --no-deps
```

### 4. 准备信任缓存、Data 种子和系统镜像

```bash
cd ~/unixnu/UniXNU-fuxi && mkdir -p ../work
static=$(python3 ../UniXNU/unixnu ipsw fetch --os $OS -D . StaticTrustCache | tail -n 1)
systemos=$(python3 ../UniXNU/unixnu ipsw fetch --os $OS -D . "Cryptex1,SystemTrustCache" | tail -n 1)
python3 ../UniXNU/scripts/bundle-ipsw-trust.py ../work/apple-trust.bundle "$static" "$systemos"

# 119 GiB 的 Data 种子；新种子有新的卷 UUID，会写进 defconfig
python3 scripts/prepare-fuxi-data-seed.py --os $OS --gib 119 --reuse --skip-setup \
  --output ../work/fuxi-data.dbr --update-defconfig configs/fuxi_defconfig

# 系统镜像（约 16 GB）和它的校验表
python3 scripts/prepare-fuxi-root-policies.py --os $OS --build-tables --keep-dmg
R=../UniXNU/out/fuxi/$OS/fuxi/fuxi-root
python3 ../UniXNU/unixnu build userdata -D . --os $OS \
  --object OS.vroot=$R/OS.vroot --object SystemOS.vroot=$R/SystemOS.vroot
```

### 5. 构建 GPU 与用户态组件包，再生成启动镜像

```bash
python3 scripts/build-fuxi-gpu-addon.py --unixnu ../UniXNU --apple-trust ../work/apple-trust.bundle \
  --output-addon ../work/gpuaddon.bin --output-trust ../work/owner-trust.bundle --target ios27 --wifi

scripts/package.sh --os $OS --uefi ../uefi-fuxi --edk2 ../uefi-fuxi/Mu_Basecore \
  --owner-trust-cache ../work/owner-trust.bundle --gpu-addon ../work/gpuaddon.bin \
  --data-ramdisk ../work/fuxi-data.dbr
```

产物在 `UniXNU/out/fuxi/$OS/fuxi/`：

- `userdata/userdata-root.img`：系统镜像，只在首次安装时用
- `boot/boot.img`：启动镜像，每次启动都用

这样得到的是基础镜像，GPU 默认用 `metal2vulkan` 驱动（`GpuPowerProbe` 的 `gpu-nm` 默认已为 0，与 CI 打包的 `NativeAdrenoMetal.bundle` 匹配）。CI 的 `package.yml` 还会尝试额外构建并打包 **NativeMetal** 插件 `NativeAdrenoMetalNM.bundle`（若 NativeMetal 编译失败则自动跳过、不影响 m2v 镜像）：两个插件同时存在时，启动参数 `gpu-nm=1` 即可切换到原生 AIR→ir3 的 NativeMetal 驱动（液态玻璃材质路径与 m2v 转译不同），默认 `gpu-nm=0` 仍走 m2v。另外默认给 `backboardd` 注入 `CA_DISABLE_ASYNCHRONOUS=1`（启动参数 `ca-disable-async=0` 可关闭），修复非 Metal 回退上下文绘制异步图层时 QuartzCore `ogl-context.cpp` `push_surface`（`found != slist->end ()`）断言崩溃导致的 respring 与整机重启。传感器服务和 Apple ID 组件说明见 [scripts/nativemetal/](scripts/nativemetal/)、[scripts/pack-sensord.sh](scripts/pack-sensord.sh)。

### 只改了内核时

```bash
cd ~/unixnu/UniXNU && python3 unixnu build kernel -D ../UniXNU-fuxi --os $OS -j 8     # 约 10～15 分钟
O=out/fuxi/$OS/fuxi; cp $O/kernel/kernel.macho $O/payload/stage/EFI/UniXNU/Payloads/
python3 ../UniXNU-fuxi/scripts/repack-bootimg-v4-payload.py --boot 能正常启动的旧镜像.img \
  --stage $O/payload/stage --output new-boot.img
```

## 启动

### 首次安装

> ⚠️ **当前配置把 iOS 系统和数据都放在安卓的 `userdata` 分区，首次安装会清空手机里的全部安卓数据，请先备份。**
> 想保留安卓，要先按 [双系统分区指南](https://unixnu.com/zh/porting/dual-system-partition)（实验性）建独立的 `unixnu` 分区，把镜像写到那个分区，并加启动参数 `vermeer-root-partition=unixnu`。

1. 解锁 bootloader（解锁本身也会清空数据）。
2. 关机后按住 **音量下 + 电源** 进入 fastboot，连接电脑，确认能看到设备：
   ```bash
   fastboot devices
   ```
3. 写入系统镜像。这是唯一需要刷写的一步，只做一次：
   ```bash
   fastboot flash userdata ~/unixnu/UniXNU/out/fuxi/$OS/fuxi/userdata/userdata-root.img
   fastboot reboot bootloader
   ```
4. 按下面的方法启动。

### 每次启动

```bash
fastboot boot ~/unixnu/UniXNU/out/fuxi/$OS/fuxi/boot/boot.img
```

Windows 用 `fastboot.exe boot "C:\路径\boot.img"`。

- 镜像只加载到内存，**不要 `fastboot flash boot`**；重启手机就回到原来的系统或 fastboot。
- 启动菜单 3 秒后自动进入 iOS。带按键驱动的 UEFI 可以用 **音量键** 选择、**电源键** 确认。
- 菜单里的 **Install and boot** 会清空 iOS 的用户数据并重新初始化，平时不要选。
- 内核卡死时，看门狗约 20 秒后会让手机自动回到 fastboot，再执行一次上面的命令即可。

### 看日志和控制手机

```bash
cd ~/unixnu/UniXNU-fuxi/scripts
python3 fuxi-serial.py ~/fuxi.log &                             # 把 USB 串口日志写到文件
python3 fuxi-ctl.py --log ~/fuxi.log status                     # 状态
python3 fuxi-ctl.py --log ~/fuxi.log shot --out screen.png      # 截图
python3 fuxi-ctl.py --log ~/fuxi.log reboot-fastboot            # 回到 fastboot
```

### GitHub Actions

[`.github/workflows/package.yml`](.github/workflows/package.yml) 在 `macos-26` 上按同一流程打包并上传 `boot.img`、`payload.img`、`kernel.macho` 等（产物保留 7 天）。在仓库 Secrets 配置 `UNIXNU_UNIQUE_CHIP_ID`（平台种子）与 `FUXI_A740_ZAP_MBN_B64`（本机 `a740_zap.mbn` 的 Base64）后，可手动 `workflow_dispatch` 触发。工作流还会给 UniXNU 的 `scripts/unixnu/devicetree.py` 打上输出 `/baseband` 节点的补丁；基带 `Mav25` 的 `Info.plist` / `Options.plist` 不在仓库里，CI 产物不含该固件目录。

## 文档

- [porting.toml](porting.toml)：按硬件部分整理的移植记录
- [AGENTS.md](AGENTS.md)：参与开发前先读
- UniXNU 指南：[设备仓库](https://unixnu.com/zh/porting/device-repository) · [移植步骤](https://unixnu.com/zh/porting/steps) · [启动镜像](https://unixnu.com/zh/guide/boot) · [仓库规范](https://unixnu.com/zh/contributing/repository)

提交信息按规范使用 `feat(<area>)`、`fix(<area>)`、`docs`、`build(<area>)`、`chore` 前缀。不要提交镜像、固件、苹果二进制、证书或手机的校准文件。
