# 给开发者和 AI agent 的说明

SubMist 是 macOS 菜单栏应用，用模糊遮住视频里的硬字幕，帮助练听力。先看 [ROADMAP.md](ROADMAP.md) 和 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 目录

- `Core/`：各平台共用的纯逻辑，Swift 包
- `macOS/`：macOS 应用，Xcode 工程。新文件放进 `macOS/SubMist/` 会自动加入工程，不用改工程文件
- `macOS/Checks/`：用替身窗口检查真实的应用代码，需要桌面环境，CI 不跑
- `docs/design/`：界面设计，尺寸、动画、出现时机都在它的 README 里
- `Experiments/`：一次性的验证程序和结果，不是产品代码

## 命令

```sh
swift test --package-path Core
xcodebuild build -project macOS/SubMist.xcodeproj -scheme SubMist -destination 'generic/platform=macOS' -derivedDataPath macOS/build -quiet
open macOS/build/Build/Products/Debug/SubMist.app
macOS/Checks/run.sh   # 约 40 秒，屏幕上会闪过一些窗口
```

## 规则

- 任务以 GitHub Issue 为准。动手前先读对应 Issue 的完成标准和评论，做完逐条核对，没验证的如实写明。
- 每个任务开一个分支，通过 PR 合并，“All checks” 必须通过。CI 只检查受改动影响的部分，只用 Intel 的 macOS 机器，因为苹果芯片的经常排不上队；苹果芯片上靠本机跑 `macOS/Checks/run.sh`。
- 改动模糊窗口、跟随或样式后，必须跑 `macOS/Checks/run.sh`，并亲眼看它生成的 `legibility.png`，人眼比 OCR 更容易认出字。
- `Core/` 不引入任何平台框架（AppKit、Vision、CoreGraphics 等）。能写成纯逻辑的判断都放进 Core，并写测试。
- 私有 API 只用于可调强度的高斯模糊，集中在一个文件里，不可用时必须能退回公开 API 的样式。
- 手动画框和模糊不能依赖任何系统权限。只有 OCR 和按网站记忆可以申请权限。
- 画面只在本机处理，不保存、不上传。
- 界面照 `docs/design/README.md` 做。菜单栏菜单和设置窗口直接用系统原生控件，不另出设计。

## 已经踩过的坑

- 点击播放器会让它的窗口跳到最前，而且收不到软件切换的通知。层级规则见 `OverlayStacking`。
- 进出全屏时，系统用临时窗口顶替播放器窗口，Chrome 还会换新窗口。跟随规则见 `PlayerTracker`。
- 已关闭的窗口可能仍在系统列表里，和最小化分不清。
- 液态玻璃的边缘会折射出条纹，玻璃要比可见区域大一圈再裁掉。
- 窗口只能放在整数坐标上，区域要先用 `roundedOut` 取整，否则边上会漏一条线。
- 画测试字幕时先画描边、再画文字，反过来会吃掉笔画。
- `NSVisualEffectView` 在视频上接近纯灰，不要用。
- 用 `CGWindowListCreateImageFromArray` 截图时，画面按传入的顺序合成，不能证明真实层级，要看窗口列表。
