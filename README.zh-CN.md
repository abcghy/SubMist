# SubMist

[English](README.md) | 简体中文

**给字幕蒙上一层薄雾，用耳朵听，不用眼睛读。**

SubMist 是一个 macOS 菜单栏小工具，可以模糊任何播放器、任何网页里的硬字幕。它是给看视频学外语、字幕又关不掉的人做的。

> **当前状态：早期开发**。进度见[路线图](ROADMAP.md)。

## 计划中的功能

- **真模糊，不是黑条**：画面颜色能透出来，字认不出来。
- **一键定位字幕**：按下快捷键，用系统自带的 OCR 找到字幕并盖上模糊。
- **只跟着视频走**：模糊属于播放器窗口，切到聊天软件时不会挡住你。
- **偷看一眼**：按住快捷键临时显示字幕，松开就恢复遮挡。
- **记住位置**：每个软件、每个网站各记各的。
- **原生、本地**：只用系统自带的框架，不上传任何内容。

## 平台

先做 macOS（14 及以上），以后可能做 Windows 和 Linux，所以共用逻辑里不放任何 macOS 专属代码，见[架构说明](docs/ARCHITECTURE.md)。

## 安装和首次打开

1. 从 [GitHub Releases](https://github.com/abcghy/SubMist/releases) 下载通用版 `.dmg` 或 `.zip`。两种格式都支持 macOS 14 及以上的苹果芯片和 Intel Mac。如果还没有安装包，可以[自行编译](#编译)。
2. 打开磁盘映像，把 SubMist 拖到“应用程序”文件夹，然后推出磁盘映像。如果下载的是 ZIP，双击解压，再把 SubMist 移到“应用程序”。
3. 从“应用程序”打开 SubMist。我们没有购买 Apple 开发者账号，应用使用免费的临时签名（ad hoc），未经 Apple 公证，首次打开时通常会被 macOS 的 Gatekeeper 拦截。
4. 如果系统提示无法验证开发者或无法检查恶意软件，先关闭提示。确认下载来源可信后，打开**系统设置 → 隐私与安全性**，向下滚动找到 SubMist，点“仍要打开”，再点“打开”确认。启动后在菜单栏找 SubMist。详见 [Apple 说明](https://support.apple.com/zh-cn/102445)。

也可以用终端移除这个应用的下载隔离标记。请只在确认安装包来自本项目的 GitHub Releases 且信任它时运行以下命令，然后重新打开 SubMist。

```sh
xattr -dr com.apple.quarantine /Applications/SubMist.app
```

升级时，先退出 SubMist，再替换“应用程序”里的旧版本。如果之前授予的录屏或自动化权限失效，可在“隐私与安全性”里关闭再重新打开相应权限，然后重启 SubMist。手动画框模糊不需要任何权限。

## 编译

需要 Xcode 26 或更高版本。打开 `macOS/SubMist.xcodeproj` 直接运行，命令行方式见 [AGENTS.md](AGENTS.md)。目前可以从菜单栏画出要模糊的区域，调整位置和大小，并切换样式。

## 参与

流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请[私下报告](SECURITY.md)。

## 许可证

[GPL-3.0](LICENSE)。你可以使用、修改和分发 SubMist，包括商用，但你分发的版本必须以同样的许可证公开源码。
