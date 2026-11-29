# DualCam 双摄同录

基于 Apple 官方示例 [AVMultiCamPiP](https://developer.apple.com/documentation/avfoundation/avmulticampip-capturing-from-multiple-cameras)（WWDC19 Session 225）改造的 iOS 前后双摄同录 App：前后摄像头**同时录制**，各保存一个独立视频文件，带声音。

## 功能

- 前后摄像头同时录制，停止后自动存入相册，生成两个文件：
  - `DualCam_日期时间_front.mp4`（前摄）
  - `DualCam_日期时间_back.mp4`（后摄）
  - 同名前缀便于配对
- 单路麦克风，同一音轨写入两个文件
- HEVC 编码：720p ≈ 3 Mbps / 1080p ≈ 6 Mbps（约 25 / 50 MB 每路每分钟）
- 顶部 720p / 1080p 分段切换（记住选择；超出机型多摄硬件预算自动退回 720p 并提示）
- 双击画面交换前后摄像头的大小窗位置
- 来电、退后台、会话中断时自动收尾保存已录内容，不产生损坏文件
- 相册权限被拒时视频转存到「文件」App → 我的 iPhone → 双摄同录，不丢失
- iOS 原生风格快门按钮：白色外环 + 红色内圆，录制中变为红色圆角方块；带形状动画、按压反馈与触觉反馈
- 两路视频真正写入相册后，浮出轻量 HUD「视频已保存到相册」，约 2 秒自动消失，不打断取景
- 录制中顶部实时显示 `mm:ss` 时长（按秒更新）；暂停时冻结、恢复后继续累计
- iOS 录音界面风格的暂停 / 继续按钮与停止按钮并列；暂停期间时间轴自动对齐，成品不含冻结画面或静音空档
- 采用「双镜取景」应用图标：主镜头环 + 右下前摄小环 + 中心录制红点（见 `图标设计方案-DualCam.md`）

## 设备要求

- iPhone XS / XR 及之后机型（A12 芯片以上；运行时以 `AVCaptureMultiCamSession.isMultiCamSupported` 判断），iPhone 13 Pro 完全支持
- iOS 17.0+（Xcode 27 构建时 `$(RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET)` 解析出的实际最低版本）
- 已采用 UIScene 生命周期：iOS 26 起 UIKit 对未适配的 App 发出运行时警告，用 iOS 27 SDK 构建时未适配会直接启动失败，详见 Apple [TN3187](https://developer.apple.com/documentation/technotes/tn3187-migrating-to-the-uikit-scene-based-life-cycle)
- 模拟器没有多摄硬件，**必须真机运行**

## 安装

见 [安装说明.md](安装说明.md)：一台装了 Xcode 的 Mac + 免费 Apple ID 即可自签安装（签名 7 天过期，重新 ⌘R 续签；相册视频不受影响）。

## 技术说明

- `AVCaptureMultiCamSession` + 双 `AVCaptureVideoDataOutput` + 双 `AVAssetWriter`（每个摄像头一个录制器）
- 删除了官方示例的 Metal 画中画合成器（分文件录制不需要），预览用两个独立的 `AVCaptureVideoPreviewLayer`
- 采集格式锁定 30 fps，像素格式优先 420f（缓冲内存减半），HEVC 直编免转换
- 硬件成本检测（`hardwareCost` / `systemPressureCost` > 1.0 自动降级）沿用官方示例逻辑
- `Info.plist` 声明 `UIApplicationSceneManifest`，由 `SceneDelegate` 接管场景窗口；旧式 `@UIApplicationMain` + AppDelegate 持有 `window` 的写法在 iOS 27 上会被 UIKit 拒绝启动

## 已知限制

- 多机会话不能用虚拟设备：无法像系统相机那样无缝切换超广角/长焦，画质与系统相机略有差距
- 无拍照、变焦、闪光灯
- 系统压力过大时自动降帧（15–20 fps），双摄同录发热耗电高于普通录制属正常现象
- 系统自带相机的「双拍」功能仅 iPhone 17 系列可用，本 App 是旧机型实现同类功能的途径

## 许可

基于 Apple 示例代码修改，原始许可见 [LICENSE.txt](LICENSE.txt)。
