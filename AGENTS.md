# 给开发者和 AI agent 的说明

SubMist 是 macOS 菜单栏应用，用模糊遮住视频里的硬字幕，帮助练听力。先看 [ROADMAP.md](ROADMAP.md) 和 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 目录

- `Core/`：各平台共用的纯逻辑，Swift 包
- `macOS/`：macOS 应用，Xcode 工程。新文件放进 `macOS/SubMist/` 会自动加入工程，不用改工程文件
- `Experiments/`：一次性的验证程序和结果，不是产品代码

## 命令

```sh
swift test --package-path Core
xcodebuild build -project macOS/SubMist.xcodeproj -scheme SubMist -destination 'generic/platform=macOS' -derivedDataPath macOS/build -quiet
open macOS/build/Build/Products/Debug/SubMist.app
```

## 规则

- 任务以 GitHub Issue 为准。动手前先读对应 Issue 的完成标准和评论，做完逐条核对，没验证的如实写明。
- 每个任务开一个分支，通过 PR 合并，CI 必须全绿。
- `Core/` 不引入任何平台框架（AppKit、Vision、CoreGraphics 等）。能写成纯逻辑的判断都放进 Core，并写测试。
- 私有 API 只用于可调强度的高斯模糊，集中在一个文件里，不可用时必须能退回公开 API 的样式。
- 手动画框和模糊不能依赖任何系统权限。只有 OCR 和按网站记忆可以申请权限。
- 画面只在本机处理，不保存、不上传。
- 界面先有设计稿（Issue #7），再写代码。

## 已经踩过的坑

- 点击播放器会让它的窗口跳到最前，而且收不到软件切换的通知。层级规则见 `OverlayStacking`，改动后要同时测"点击播放器"和"切换软件"。
- 进入全屏的约 3 秒里，系统用临时窗口顶替播放器窗口，不能只靠窗口编号认播放器。
- `NSVisualEffectView` 在视频上接近纯灰，不要用。
- 用 `CGWindowListCreateImageFromArray` 截图时，画面按传入的顺序合成，不能证明真实层级，要看窗口列表。
