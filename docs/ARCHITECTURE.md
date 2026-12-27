# 架构说明

语言是 Swift，分成两层。

## Core：各平台共用

只有纯逻辑，不允许引入 AppKit、Vision 等平台框架。坐标原点在主显示器左上角，y 向下。

| 文件 | 负责什么 |
|---|---|
| `Rect` | 矩形、取整、相对播放器窗口的位置 |
| `AreaEdit` | 拖动和缩放模糊区域时的边界和最小尺寸 |
| `OverlayStacking` | 模糊该浮在最上面、排在播放器正上方，还是隐藏 |
| `PlayerTracker` | 窗口列表变化后，哪个才是播放器窗口 |
| `BlurStyle` | 有哪些样式，系统不支持时换成哪个，高斯半径怎么算 |
| `ToolbarTiming` | 工具栏出现和收回的时机状态机 |
| `ToolbarLayout` | 工具栏（上方/下方/内部）、样式面板与尺寸提示的位置计算 |
| `ScreenCapturePermissionFlow` | 录屏权限处于哪种状态，引导显示哪一页，什么时候才能向系统请求 |

以后还会放进来的：配置和存储格式、按软件或网站匹配配置、从 OCR 结果判断哪些是字幕。

CI 会在 macOS、Linux、Windows 上都编译并测试 Core，一旦混进平台专属代码就会失败。

## 平台层：各平台各写一份

Core 给出判断，平台层提供数据并执行。等第二个平台开始做时，再决定要不要抽出协议。

| 能力 | macOS 用什么 |
|---|---|
| 模糊窗口 | `NSPanel` + `NSGlassEffectView`（macOS 26+），见下文 |
| 截取画面（还没做） | ScreenCaptureKit（`SCScreenshotManager`，macOS 14+） |
| 文字识别（还没做） | Vision |
| 前台软件和窗口位置 | `NSWorkspace`、`CGWindowListCopyWindowInfo` |
| 全局快捷键（还没做） | `RegisterEventHotKey` |
| 菜单栏和设置 | SwiftUI |

`macOS/SubMist/` 里的文件：

| 文件 | 负责什么 |
|---|---|
| `SubMistApp` | 入口和菜单栏菜单 |
| `BlurManager` | 管理所有模糊，决定多久检查一次窗口，保存样式设置 |
| `AppBlur` | 一个软件的模糊：跟随播放器，执行 `OverlayStacking` 的结果 |
| `BlurPanel` | 模糊窗口本身，鼠标点击会穿过它 |
| `ToolbarPanel` | 非激活悬停工具栏、调整工具栏和样式面板 |
| `AdjustPanel` | 调整位置时可以拖动的边框 |
| `AreaPicker` | 画框 |
| `ScreenCapturePermission` | 唯一向系统查询和请求权限的地方。识别字幕从 `BlurManager.ensureScreenCapturePermissionForOCR` 进来，别的功能不碰它 |
| `ScreenCaptureGuide` | 录屏权限的引导页 |
| `PrivateGaussian` | 唯一使用私有 API 的地方 |
| `WindowList`、`ScreenGeometry` | 读取系统窗口列表，换算两套坐标 |

**状态放在哪**：是否显示、是否偷看、用什么样式，只存在 `BlurManager` 里；每个软件自己的位置和是否在调整，存在 `AppBlur` 里。菜单、快捷键和工具栏都调用它们的同一套方法，窗口类（`…Panel`）只负责画和接收鼠标，不自己保存状态。

**M1 剩下的功能放在哪**：

| 任务 | Core | macOS |
|---|---|---|
| 全屏里画的框（#38） | `PlayerTracker` | 只在需要时改 `AppBlur` |
| 快捷键和偷看（#11） | | 新文件 `HotKeys`；`BlurManager` 加偷看状态，`BlurPanel` 做散开和合上 |
| 悬停工具栏（#28） | 新文件：出现和收回的时机、工具栏位置 | 新文件 `ToolbarPanel`；改 `AdjustPanel`、`AreaPicker` |
| 菜单和设置（#12） | | 新文件 `SettingsView`；改 `SubMistApp` |

#28 和 #12 都要用 #11 加的状态，所以等它先完成。之后两者都会改的只有翻译文件 `Localizable.xcstrings`，由后合并的那个解决冲突，两边新增的文字都保留。

**怎么跟随窗口**：别的软件的窗口移动时，系统不会通知我们，只能反复查看窗口列表。有变化或鼠标在操作时每秒 60 次，安静 0.4 秒后降到每秒 4 次。

**怎么检查**：Core 用单元测试。平台层用 `macOS/Checks/`，它把应用的真实代码和替身播放器窗口放在一起跑，检查层级、跟随、全屏和耗电，并生成一张各种样式的对比图。

## 已有的实测结论

完整数据和局限见 [M0 验证结果](../Experiments/M0/README.md)。

- 字幕区域没被其他窗口挡住时，模糊窗口用浮动层级，这样点击播放器不会闪；被挡住时退回普通层级，排在播放器正上方，这样不会挡住聊天软件。都不需要系统权限。
- 从其他软件切回播放器时，字幕会露出约 10 毫秒。
- 进出全屏时，系统会用临时窗口顶替播放器窗口，有的软件还会换新窗口，不能只靠窗口编号认播放器，规则见 `PlayerTracker`。系统播放缩放动画的约 0.5 秒里，模糊盖不住字幕。
- 已关闭的窗口可能仍留在系统的窗口列表里，公开接口分不清“关闭”和“最小化”。所以播放器不在屏幕上时，不会跳到同一个软件的其他窗口。
- 液态玻璃只用 `.clear`。`.regular` 和半径固定为 12 的高斯模糊，在 48pt 的中文上仍能看出字形。高斯半径要随遮挡区域的高度变化，见 `BlurStrength`。
- 液态玻璃会在边缘折射画面，在又宽又矮的条里显得一格一格。做法是让玻璃比可见区域大一圈，再裁掉边缘，细纹就和理想模糊一样少（`Experiments/M0` 的 `grid`）。
- 不使用 `NSVisualEffectView`，它在视频上接近纯灰。
- Vision 精确模式识别一帧约 25 毫秒，足够在一次快捷键里连续取多帧。

## 关于私有 API

只用于“可调强度的高斯模糊”这一种样式，集中放在一个文件里。运行时先检查是否可用，不可用就退回公开 API 的样式。因此这个版本不能上架 Mac App Store。

## 最低系统版本

macOS 14，因为单帧截图接口 `SCScreenshotManager` 从 14 开始提供。液态玻璃需要 macOS 26，更早的系统使用其他样式。合并前的检查只在 macOS 15 上跑，macOS 26 可以手动启动“Real players”检查，macOS 14 靠用户反馈。
