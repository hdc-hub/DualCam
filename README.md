# DualCam · 双摄同录

一款 iPhone 前后**双摄同时录制**的 iOS App：前后摄像头各采集一路画面，各保存为一个独立的 MP4 文件（均带声音），停止录制后自动存入系统相册。

基于 Apple 官方示例 [AVMultiCamPiP](https://developer.apple.com/documentation/avfoundation/avmulticampip-capturing-from-multiple-cameras)（WWDC19 Session 225，`AVCaptureMultiCamSession`）改造，删除了示例中的 Metal 画中画合成器，改为双路分别写盘。**纯系统框架实现，无任何第三方依赖。**

> 整理日期：2026-11-29 · 本目录为整理后的干净交付副本，仅保留构建、运行与查阅所必需的文件。

---

## 一、项目用途与功能

### 核心能力

- 前后摄像头**同时录制**，停止后生成两个同名前缀、便于配对的视频：
  - `DualCam_日期时间_front.mp4`（前摄）
  - `DualCam_日期时间_back.mp4`（后摄）
- 单路麦克风采集，同一音轨写入两个文件；两路时长一致
- HEVC 编码：720p ≈ 3 Mbps / 1080p ≈ 6 Mbps（约 25 / 50 MB 每路每分钟）
- 顶部 720p / 1080p 分段切换；记住选择，录制中不可切换；超出机型多摄硬件预算时自动退回 720p 并提示
- **双击画面**交换前后摄像头的大小窗位置（后摄全屏 + 前摄右下小窗）

### 交互与界面

- **iOS 原生风格快门按钮**：白色外环 + 红色内圆，录制中变为红色圆角方块；带形状动画、按压缩放、启用状态变暗、触觉反馈与无障碍标签（已移除原文字按钮样式）
- **暂停 / 继续**按钮与停止按钮并列，参考 iOS 原生录音界面：暂停时计时冻结、图标变为播放；恢复后继续累计时长
- **实时录制时长** `mm:ss`：开始后顶部持续可见、按秒更新；暂停冻结、恢复续计、停止归零
- **保存成功轻提示**：两路视频真正写入相册后，浮出 iOS 风格 HUD「视频已保存到相册」，约 2 秒自动消失，不打断取景
- **暂停时间轴对齐**：暂停期间丢弃样本，恢复时对两路样本做 PTS 重映射，成品不含冻结画面或静音空档
- **中断自动收尾**：来电、退后台、会话中断时自动保存已录内容，不产生损坏文件
- **相册权限回退**：未授予相册写入权限时，视频转存到「文件」App → 我的 iPhone → 双摄同录，不丢失
- **「双镜取景」应用图标**：主镜头环 + 右下前摄小环 + 中心录制红点，已加入工程并生效，详见 [图标设计方案.md](图标设计方案.md)
- **画中画小窗可自由拖动**：当前处于小窗状态的预览（默认前摄，双击交换后为后摄）可在主画面内拖动；系统自动约束在画面内，并避开底部快门 / 暂停按钮与顶部时长 HUD。默认位置已抬到控制区上方，按钮始终清晰可见、可正常点击
- **拖动不影响录制结果**：拖动只改变预览视图的显示位置（`UIView.transform`），不触碰采集会话、连接、输出或样本缓冲；无论小窗移到哪里，保存的两路视频在画面内容、构图与尺寸上完全一致

---

## 二、目录结构

```
DualCam/
├── .git/                             Git 仓库：关联 GitHub，保留完整提交历史
├── README.md                         本说明（唯一使用入口）
├── 图标设计方案.md                   App 图标的图形概念 / 构图 / 配色 / 视觉层级 / 落地状态
├── LICENSE.txt                       Apple 示例代码许可（项目基于官方示例改造）
├── .gitignore                        macOS / Swift / Xcode 缓存与用户态文件忽略规则
│
├── Configuration/
│   └── SampleCode.xcconfig           工程级配置：由 DEVELOPMENT_TEAM 派生唯一 Bundle ID
│
├── AVMultiCamPiP/                    App 源码与资源
│   ├── AppDelegate.swift             应用入口（@UIApplicationMain）+ SceneDelegate
│   ├── CameraViewController.swift    核心：双摄会话、预览、录制状态机、UI、保存流程
│   │                                  内含 ShutterButton / SaveToastView / 时长 HUD / 暂停逻辑
│   ├── MovieRecorder.swift           单路 AVAssetWriter 封装（MP4 / HEVC / PTS 重映射）
│   ├── PreviewView.swift             预览视图（承载 AVCaptureVideoPreviewLayer）
│   ├── Utilities.swift               Bundle 名称、方向转换、中断原因描述等扩展
│   ├── Info.plist                    显示名、权限文案、Scene Manifest、文件共享等运行配置
│   ├── Assets.xcassets/
│   │   └── AppIcon.appiconset/
│   │       ├── Contents.json         Single Size（1024×1024）图标清单
│   │       └── AVMultiCamPiP.png     已落地的「双镜取景」1024×1024 图标
│   └── Base.lproj/
│       ├── Main.storyboard           主界面布局（双预览、分段控件、快门、暂停、时长）
│       └── LaunchScreen.storyboard   启动页
│
└── AVMultiCamPiP.xcodeproj/
    └── project.pbxproj               Xcode 工程与构建配置（唯一必需工程文件）
```

本目录已关联 GitHub（见第七章），因此保留 `.git/` 与完整提交历史。

**未收录的内容**（均为缓存、用户态数据、旧备份或一次性产物，不影响构建与运行）：
`.DS_Store`、`xcuserdata/`、`UserInterfaceState.xcuserstate`、`xcschemes/`、WorkspaceSettings、DerivedData、旧压缩包、验收截图、图标生成脚本与预览图、旧版 `安装说明.md`（内容已全部并入本 README）。
Xcode 首次打开工程时会自动重新生成所需的用户态与工作区文件。

---

## 三、运行环境与依赖

| 项 | 要求 | 说明 |
|---|---|---|
| 设备 | iPhone XS / XR 及之后机型（A12 芯片以上） | 运行时以 `AVCaptureMultiCamSession.isMultiCamSupported` 判断；iPhone 13 Pro 完全支持 |
| iOS | **17.0+** | Xcode 27 下 `$(RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET)` 解析为 17.0，产物 `MinimumOSVersion = 17.0` |
| 真机 | **必须** | 模拟器没有多摄硬件，无法运行双摄会话；iPad 不在目标范围 |
| 开发工具 | Xcode 15+（推荐与手机系统匹配的最新版，本项目用 Xcode 27 验证） | 含 Command Line Tools；`xcode-select` 需指向该 Xcode |
| 签名 | 普通（免费）Apple ID 即可 | 自动签名；需在 Xcode → Settings → Accounts 登录 |
| 连接 | USB 数据线 | 首次安装、续签、命令行调试所需 |
| 语言 / 框架 | Swift 5.0 · UIKit · AVFoundation · Photos · CoreMedia | 系统框架，无需 SPM / CocoaPods / Carthage |
| 第三方依赖 | **无** | 不含任何外部库、资源包或网络服务 |

> **UIScene 要求（重要）**：iOS 26 起 UIKit 对未适配 Scene 生命周期的 App 发出运行时警告；用 iOS 27 SDK 构建时，**未适配会直接启动失败**（`EXC_BREAKPOINT` / `___UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption_block_invoke`）。本项目已通过 `Info.plist` 的 `UIApplicationSceneManifest` + `SceneDelegate` 适配，详见 Apple [TN3187](https://developer.apple.com/documentation/technotes/tn3187-migrating-to-the-uikit-scene-based-life-cycle)。**不要回退这部分改动。**

---

## 四、安装 / 启动 / 使用方法

### 4.1 用 Xcode 安装（推荐，约 10 分钟，只需做一次）

1. 双击 `AVMultiCamPiP.xcodeproj` 用 Xcode 打开。
2. Xcode → **Settings**（旧版 Preferences）→ **Accounts** → 左下角 `+` → 登录你的 Apple ID。
3. 左侧选择最顶部的工程 → 中间 **TARGETS: AVMultiCamPiP** → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**
   - **Team** 选择刚登录的个人团队（名称带 `Personal Team`）
   - Bundle ID 无需手改，工程通过 `SAMPLE_CODE_DISAMBIGUATOR` 按团队自动派生唯一 ID
4. iPhone 数据线连接 Mac → 手机上点「**信任**」。首次真机调试需开启开发者模式：
   手机 **设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启**。
5. Xcode 工具栏设备下拉选择你的 iPhone → 按 **⌘R** 编译并安装（首次约 1–2 分钟）。
6. 若手机提示「不受信任的开发者」：**设置 → 通用 → VPN 与设备管理** → 点你的 Apple ID → **信任**。

### 4.2 命令行构建与安装（可选）

```bash
cd <本目录>

# 构建（将 TEAM 换成你的个人团队 ID）
xcodebuild -project AVMultiCamPiP.xcodeproj -target AVMultiCamPiP \
  -sdk iphoneos -configuration Debug build \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> -allowProvisioningUpdates \
  SYMROOT=/tmp/dualcam-build

# 安装到设备
xcrun devicectl device install app --device <DEVICE_UDID> \
  /tmp/dualcam-build/Debug-iphoneos/AVMultiCamPiP.app

# 启动（设备必须处于解锁亮屏状态，否则报 FBSOpenApplicationErrorDomain error 7 / Locked）
xcrun devicectl device process launch --device <DEVICE_UDID> \
  com.hdc.dualcam.<YOUR_TEAM_ID>
```

### 4.3 首次启动

- 按提示**全部允许**：相机、麦克风、（保存到相册时）照片添加权限。
- 主界面为后摄全屏预览 + 右下角前摄小窗；若主预览为黑，先确认后摄未被桌面或手遮挡。

### 4.4 日常使用

| 操作 | 结果 |
|---|---|
| 顶部 **720p / 1080p** | 切换清晰度（默认 720p）；录制中不可切换，超硬件预算自动退回并提示 |
| 底部**快门按钮** | 开始录制（白环红点 → 红色圆角方块）；再次点击停止 |
| 快门左侧**暂停按钮** | 暂停（`pause.fill` → `play.fill`），计时冻结；再点恢复，继续累计 |
| 顶部**时长胶囊** | 录制中显示 `mm:ss`，按秒更新，暂停时冻结 |
| **双击画面** | 交换前后摄像头大小窗位置（交换后新的小窗仍可拖动，并回到默认安全位置） |
| **拖动小窗** | 在当前主画面内移动画中画预览；自动避让底部控制按钮与顶部 HUD，**不影响保存的视频** |
| 停止后 | 相册出现 2 个同名前缀视频；成功后浮出「视频已保存到相册」轻提示 |

**产物位置**：系统相册；若相册权限被拒，则落在「文件」App → 我的 iPhone → **双摄同录**（`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` 已开启，可通过 Finder / iTunes 文件共享取出）。

### 4.5 续签（免费账号限制）

免费 Apple ID 签名 **7 天过期**，过期后 App 无法打开。续签：数据线连 Mac → 打开本工程 → 再按一次 **⌘R** 重装（约 1 分钟）。**相册中的视频与设置均不受影响**。同一台手机上免费账号最多同时安装 3 个自签 App。

---

## 五、主要配置

### 5.1 工程构建设置（`project.pbxproj`）

| 键 | 值 | 说明 |
|---|---|---|
| `PRODUCT_BUNDLE_IDENTIFIER` | `com.hdc.dualcam.$(SAMPLE_CODE_DISAMBIGUATOR)` | 由团队 ID 派生，避免与他人重名 |
| `SAMPLE_CODE_DISAMBIGUATOR` | `${DEVELOPMENT_TEAM}` | 见 `Configuration/SampleCode.xcconfig` |
| `DEVELOPMENT_TEAM` / `CODE_SIGN_STYLE` | 个人团队 ID / `Automatic` | 换 Apple ID 时需在 Xcode 中改选 Team，Bundle ID 随之变化 |
| `IPHONEOS_DEPLOYMENT_TARGET` | `$(RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET)` | Xcode 27 解析为 17.0 |
| `ASSETCATALOG_COMPILER_APPICON_NAME` | `AppIcon` | 图标资源集名称；产物 `CFBundleIconName = AppIcon` |
| `SWIFT_VERSION` / `TARGETED_DEVICE_FAMILY` | `5.0` / `1,2` | Swift 版本 / iPhone + iPad 设备族 |
| `SDKROOT` / `SUPPORTED_PLATFORMS` | `iphoneos` | 仅真机 iOS，不含模拟器 |
| `INFOPLIST_FILE` | `AVMultiCamPiP/Info.plist` | 运行配置来源 |

### 5.2 运行配置（`Info.plist`）

| 键 | 用途 |
|---|---|
| `CFBundleDisplayName` | 主屏幕显示名「双摄同录」 |
| `NSCameraUsageDescription` | 相机权限文案（同时录制前后两个画面） |
| `NSMicrophoneUsageDescription` | 麦克风权限文案（为录像录制声音） |
| `NSPhotoLibraryAddUsageDescription` | 仅添加相册权限（不申请读取权限） |
| `UIApplicationSceneManifest` | **UIScene 生命周期声明**：`SceneDelegate` + `Main` storyboard，iOS 27 必需 |
| `UIMainStoryboardFile` / `UILaunchStoryboardName` | `Main` / `LaunchScreen` |
| `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace` | 相册权限被拒时的「文件」App 回退目录可见 |
| `UISupportedInterfaceOrientations` | 仅竖屏（沿用官方示例方向处理） |
| `UIStatusBarHidden` / `UIRequiresFullScreen` | 全屏取景、隐藏状态栏 |

### 5.3 采集与编码（代码中）

- `AVCaptureMultiCamSession` + 双 `AVCaptureVideoDataOutput` + 各一路 `AVAssetWriter`
- 采集格式锁定 **30 fps**，像素格式优先 `420f`（缓冲内存减半），HEVC 直编免转换
- 硬件成本检测（`hardwareCost` / `systemPressureCost` > 1.0 自动降级）沿用官方示例逻辑
- 预览用两个独立的 `AVCaptureVideoPreviewLayer`，不做画中画合成
- 暂停恢复：`MovieRecorder` 的 `isPaused` 丢弃样本，`timeOffset` + `CMSampleBufferCreateCopyWithNewTiming` 对 PTS/DTS 做重映射，两路共用同一 offset 保证音画同步

**预览与录制是两条独立链路**（这是小窗可自由拖动的架构前提）：

| 链路 | 来源 | 去向 |
|---|---|---|
| 录制 | 两个 `AVCaptureVideoDataOutput` → `captureOutput(_:didOutput:from:)` 的 `CMSampleBuffer` | 各写入一个 `MovieRecorder`（MP4） |
| 预览 | 两个 `AVCaptureVideoPreviewLayer`，各自独立的 `AVCaptureConnection` | 仅用于屏幕显示 |

小窗拖动只修改预览 `UIView` 的 `transform`（显示层几何），不修改任何 `AVCaptureSession` / `AVCaptureConnection` / `AVCaptureVideoDataOutput` / `videoSettings`，也不参与画中画合成。因此录制尺寸仍由 720p / 1080p 采集格式决定，与小窗位置、大小、是否交换完全无关。

---

## 六、注意事项与已知限制

1. **免费签名 7 天过期** —— 见 4.5，续签只需重装；换 Apple ID 或换电脑后需在 Xcode 重新选择 Team。
2. **UIScene 适配不可回退** —— 升级 Xcode / iOS 大版本后也要保留 `UIApplicationSceneManifest`，否则 iOS 27 上启动即崩溃。
3. **必须真机** —— 模拟器无多摄硬件；设备锁屏时 `devicectl` 启动会被 `Locked` 拒绝，先解锁并保持亮屏。
4. **硬件限制** —— 多机会话不能使用虚拟设备，无法像系统相机那样无缝切换超广角 / 长焦；画质与系统相机略有差距；无拍照、变焦、闪光灯。
5. **性能与发热** —— 双摄同录功耗明显高于普通录制，属正常现象；系统压力过大时自动降帧（15–20 fps）。
6. **仅竖屏** —— 界面方向按官方示例逻辑处理，竖持录制最稳。
7. **暂停行为** —— 暂停时预览不中断、仅停止写盘与计时；恢复后时间轴自动对齐，因此暂停区间不会在成品中留下静音或冻结画面。
8. **小窗拖动只影响预览** —— 画中画小窗可在主画面内自由拖动，但底部控制按钮区与顶部 HUD 区是自动避让的禁区，按钮始终可见可点；录制内容与尺寸完全不受拖动影响（见 5.3）。双击交换大小窗后，新小窗回到默认安全位置并重新可拖动。
9. **构建状态** —— 整理后副本已用 Xcode 27 完整签名构建验证：**BUILD SUCCEEDED**；小窗拖动改动后再次构建同样通过。仅 4 个无害源码警告（`videoOrientation` deprecated ×3、Switch exhaustive ×1）与 1 条 AppIntents 工具链提示（工程未使用该框架，可忽略）；App icon 相关警告已通过 Single Size 配置清零，产物 `MinimumOSVersion = 17.0`、`CFBundleIconName = AppIcon`、`UISceneDelegateClassName = AVMultiCamPiP.SceneDelegate` 均已确认。
10. **隐私** —— App 不联网、不上传、无埋点；所有视频仅存本机相册或本机「文件」App。
11. **系统相机「双拍」** 仅 iPhone 17 系列支持，本 App 是旧机型实现同类功能的途径。

---

## 七、版本管理与 GitHub

| 项 | 值 |
|---|---|
| 远程仓库 | `git@github.com:hdc-hub/DualCam.git` · 公开仓库 [hdc-hub/DualCam](https://github.com/hdc-hub/DualCam) |
| 分支 | `main`，与 `origin/main` 同步 |
| 认证 | SSH（`gh` 已登录，SSH key 归属 hdc-hub；HTTPS 无凭据助手，故用 SSH） |
| 提交身份 | 仅仓库内配置为 `Mr-loster` / noreply 邮箱，避免公开仓库泄露个人信息 |
| 提交历史 | 保留原仓库 8 个提交，后续整理、文档与小窗拖动改动持续追加提交 |

```bash
git status                       # 查看改动
git add -A && git commit -m "说明"
git push origin main             # 推送到 GitHub
git pull origin main             # 拉取远程更新
```

> 本目录是唯一的本地工作副本；代码与全部历史在 GitHub 上另有完整备份。

## 八、许可

基于 Apple 示例代码修改，原始许可见 [LICENSE.txt](LICENSE.txt)。本项目新增的界面、状态机、时长与暂停逻辑、图标设计均为自用改造。
