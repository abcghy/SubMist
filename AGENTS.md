# 给开发者和 AI agent 的说明

SubMist 是 macOS 菜单栏应用，用模糊遮住视频里的硬字幕，帮助练听力。

## 先看哪里

| 想知道 | 看 |
|---|---|
| 现在做到哪、接下来做什么 | [ROADMAP.md](ROADMAP.md) 和 GitHub Issue |
| 怎么领任务、交接、提交、合并 | [CONTRIBUTING.md](CONTRIBUTING.md) |
| 怎么审查 | [REVIEW.md](REVIEW.md) |
| 代码怎么分工、为什么这样做 | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| 维护者已经决定了什么，不要再争论 | [docs/DECISIONS.md](docs/DECISIONS.md) |
| 界面长什么样、动画和尺寸 | [docs/design/README.md](docs/design/README.md) |

## 目录

- `Core/`：各平台共用的纯逻辑，Swift 包
- `macOS/`：macOS 应用，Xcode 工程。新文件放进 `macOS/SubMist/` 会自动加入工程，不用改工程文件
- `macOS/Checks/`：用替身窗口检查真实的应用代码
- `scripts/`：开发流程用的脚本
- `Experiments/`：一次性的验证程序和结果，不是产品代码，不受格式检查

## 命令

```sh
scripts/claim.sh 28                                      # 领任务
swift test --package-path Core
swift format -i -r Core macOS/SubMist macOS/Checks       # 提交前运行，CI 会检查
xcodebuild build -project macOS/SubMist.xcodeproj -scheme SubMist -destination 'generic/platform=macOS' -derivedDataPath macOS/build -quiet
open macOS/build/Build/Products/Debug/SubMist.app
macOS/Checks/run.sh   # 约 40 秒，屏幕上会闪过一些窗口；有别人在跑时会自动排队
gh workflow run players.yml --ref 分支名   # 在云端用真实的 Safari、QuickTime 和第二显示器测试
```

## 规则

- 任务以 GitHub Issue 为准，流程见 CONTRIBUTING.md。只做带 `ready` 标签的任务，做完逐条核对完成标准，没验证的如实写明。
- 改动模糊窗口、跟随或样式后，必须在苹果芯片的 Mac 上跑 `macOS/Checks/run.sh`，并亲眼看它生成的 `legibility.png`，人眼比 OCR 更容易认出字。改动跟随规则后，还要跑云端的“Real players”。
- `Core/` 不引入任何平台框架（AppKit、Vision、CoreGraphics 等）。能写成纯逻辑的判断都放进 Core，并写测试。
- 私有 API 只用于可调强度的高斯模糊，集中在一个文件里，不可用时必须能退回公开 API 的样式。
- 手动画框和模糊不能依赖任何系统权限。只有 OCR 和按网站记忆可以申请权限。
- 画面只在本机处理，不保存、不上传。
- 界面照 `docs/design/README.md` 做。菜单栏菜单和设置窗口直接用系统原生控件，不另出设计。
- 界面文字同时写英文和简体中文，放在 `Localizable.xcstrings`。
- 代码注释用英文，只写代码本身看不出来的原因。Issue、PR 和文档用中文，`README.md` 和 `SECURITY.md` 除外。
- 提交用 GitHub 的匿名邮箱，不把任何人的真实邮箱、本机路径或屏幕截图里的隐私内容写进仓库。
- 学到了别人也会踩的坑，就写进下面的列表；结论变了，就改掉旧的，不要两种说法并存。

## 已经踩过的坑

- 点击播放器会让它的窗口跳到最前，而且收不到软件切换的通知。层级规则见 `OverlayStacking`。
- 进出全屏时，系统用临时窗口顶替播放器窗口，Chrome 还会换新窗口。Safari 的新旧窗口会同时存在一会儿，并在原来的桌面空间留一个空窗口。Safari 退出网页全屏后，全屏窗口仍可能留在列表里，下次全屏还会复用它。系统全部窗口列表的顺序可能和屏幕上的前后顺序不同，不能用它判断哪个 Safari 窗口排在最前。跟随规则见 `PlayerTracker`。
- 已关闭的窗口可能仍在系统列表里，和最小化分不清。
- 液态玻璃的边缘会折射出条纹，玻璃要比可见区域大一圈再裁掉。
- 窗口只能放在整数坐标上，区域要先用 `roundedOut` 取整，否则边上会漏一条线。
- 画测试字幕时先画描边、再画文字，反过来会吃掉笔画。
- `NSVisualEffectView` 在视频上接近纯灰，不要用。
- 用 `CGWindowListCreateImageFromArray` 截图时，画面按传入的顺序合成，不能证明真实层级，要看窗口列表。
- GitHub 上苹果芯片的 macOS 机器经常排不上队，所以 CI 只用 Intel 的，苹果芯片版本只编译不运行。
- 从终端或 IDE 启动的程序沿用它们的录屏权限，`macOS/Checks` 里的 `CGPreflightScreenCaptureAccess()` 可能直接返回 true，权限流程要用替身测。要看真实应用查没查权限，用 `/usr/bin/log show --info --debug --predicate 'subsystem == "com.apple.TCC"'`；zsh 里的 `log` 是另一个命令。
- `NSWindow(contentViewController:)` 配 SwiftUI 内容时，窗口要过一会儿才有尺寸，先 `setContentSize` 再 `center()`。
- SwiftUI 的 `drawingGroup()` 在应用进程里用 Metal 渲染，在 CI 的 Intel 虚拟显卡上会触发 `Target device architecture is nil` 断言直接退出，只想先合成再加效果时用 `compositingGroup()`。
- `Experiments/M0/players` 直接编译应用源码，但合并前的 CI 不编译它。改了应用类型的初始化参数要一起改，并手动跑一次“Real players”。
- Vision 的语言列表里中文排第一时，日文整行认不出，连框都没有。要开自动检测语言。快速模式不支持中文和日文。
- OCR 检查共用采样计数器。空画面也会采满五帧，慢机器上固定等待后仍可能有采样未完成。重置计数器前要等上一轮识别任务结束，否则后续的零采样检查会误报。
- 工具栏的 `NSHostingView` 如果设 `sizingOptions = []`，首次显示前的 `fittingSize` 可能为零。保留 `.intrinsicContentSize`，显示前量好宽度，动画中再用布局回调调整窗宽会横跳。
- macOS 26 的工具栏玻璃在暗底首次出现时需要时间适应背景。每组用独立窗口，在悬停等待期间设为 1/255 不透明度并穿透点击。设成 0 或 0.001 时实测仍会先亮后暗。不要反复切换窗口的 `ignoresMouseEvents`，切回 false 时透明边距也会拦截点击。
- 每帧移动 `NSWindow` 只能落在整数点上，弹簧尾段会一格一格地跳，偶尔还要等 WindowServer 好几毫秒，看起来卡。这和 Debug 还是 Release 无关，两者每帧都只用零点几毫秒。动画时窗口留够行程不动，只移动里面的内容视图，见 `ToolbarRow`。
- 样式面板这样较大的玻璃在暗底上一直是浅色，实测 4 秒不变，提前预热也一样，而小胶囊会变深。这是系统对大块玻璃的规则，不是闪白，不用去修。
- 样式面板开关时会重新读取真实鼠标位置。检查用合成悬停打开面板后，要把合成指针移进面板，否则鼠标在外面时会启动 0.5 秒的收起计时器。
- 空闲跟踪计时器的间隔是 0.25 秒。检查恢复遮挡时用同一主循环的计时器判定期限，并核对浏览器读取次数。按墙钟在 0.25 秒时退出轮询可能漏掉最后一次更新。

## Code Review Rules

完整标准见 [REVIEW.md](REVIEW.md)，审查前先读它。最不能放过的几条：

- 画面、识别出的文字、窗口标题或网址被保存、写进日志或传出去
- 手动画框和模糊开始依赖系统权限
- 字幕会闪出来或能读出来，或者模糊挡住了别的软件
- `Core/` 引入平台框架，私有 API 出现在 `PrivateGaussian.swift` 以外
- 完成标准没做到却勾选了，或为了通过检查而放宽测试
