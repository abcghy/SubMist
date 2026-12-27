# 架构说明（草案）

语言是 Swift，分成两层。

## Core：各平台共用

只有纯逻辑，不允许引入 AppKit、Vision 等平台框架：

- 配置和存储格式
- 根据软件或网站匹配对应的配置
- 屏幕、窗口、画面之间的坐标换算
- 从 OCR 结果里判断哪些文字是字幕
- 显示、隐藏、偷看、锁定等状态的切换规则

CI 会在 macOS、Linux、Windows 上都编译并测试 Core，一旦混进平台专属代码就会失败。

## 平台层：各平台各写一份

Core 用协议描述需要什么能力，平台层负责实现：

| 能力 | macOS 实现 |
|---|---|
| 模糊窗口 | `NSPanel` + `NSGlassEffectView`（macOS 26+），见下文 |
| 截取画面 | ScreenCaptureKit（`SCScreenshotManager`，macOS 14+） |
| 文字识别 | Vision |
| 前台软件和窗口位置 | `NSWorkspace`、`CGWindowListCopyWindowInfo` |
| 全局快捷键 | `RegisterEventHotKey` |
| 菜单栏和设置 | AppKit / SwiftUI |

## 已有的实测结论

在 macOS 26 上用测试窗口得到，**还没有在真实播放器和全屏视频上验证**：

- `NSGlassEffectView` 两种样式都能让字幕认不出来，同时透出画面颜色。
- 私有的 `CABackdropLayer` 高斯模糊可以调强度。对 34pt 的文字，半径 6 时人眼仍能辨认，12 及以上认不出。
- `NSVisualEffectView` 在截图中接近纯灰，原因待确认。
- 模糊窗口可以排在另一个软件的窗口正上方、其他窗口下方，不需要系统权限。目标窗口被点到最前时，需要重新排一次。
- 读取其他窗口的位置不需要权限，一次约 1.4 毫秒。

## 关于私有 API

只用于"可调强度的高斯模糊"这一种样式，集中放在一个文件里。运行时先检查是否可用，不可用就退回公开 API 的样式。因此这个版本不能上架 Mac App Store。

## 最低系统版本

macOS 14，因为单帧截图接口 `SCScreenshotManager` 从 14 开始提供。液态玻璃需要 macOS 26，更早的系统使用其他样式。GitHub 提供的 CI 机器目前只有 macOS 15 和 26，macOS 14 靠用户反馈。
