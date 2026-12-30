# 索引

macOS 应用启动器：按分类列出已安装的应用，打开就能看到全部图标，可以用 AI 一键整理分类。

A fast, category-first app launcher for macOS 26, with pinyin search and AI-assisted sorting. The interface is in Chinese.

![主界面](docs/main.png)

## 功能

- **快速打开**：图标缓存成一个位图文件，直接映射进内存。在 M4 上，142 个应用从按下快捷键到显示约 30 毫秒
- **自动分类**：内置常见应用的对照表，其余按系统分类归类；可以拖动应用改分类，也可以自建分类
- **搜索**：支持中文、全拼、首字母、混拼和英文缩写，例如 `wx` 找到微信，`vsc` 找到 Visual Studio Code；常用的排在前面
- **键盘**：方向键选择，回车打开，⌘1 到 ⌘8 打开常用应用；顶栏同时列出常用和最近打开
- **AI 整理**：先看改动清单，可以逐项取消，确认后才生效，之后还能撤销
- **多种呼出方式**：全局快捷键、屏幕角，或 F4 键
- **整理应用**：右键移到废纸篓、固定到常用、隐藏
- **应用内更新**：从 GitHub Releases 下载，安装前核对开发者签名

![搜索](docs/search.png)

## 安装

需要 macOS 26 或更新版本，支持 Apple 芯片和 Intel。

1. 从 [Releases](https://github.com/TgolMsk/AppIndex/releases/latest) 下载 `AppIndex-版本号.zip` 并解压
2. 把「索引」拖进「应用程序」文件夹，然后打开
3. 之后点程序坞图标，或按 <kbd>⌥</kbd> <kbd>`</kbd> 打开面板，快捷键可以在设置里改，也可以在设置里开启屏幕角或 F4 键

第一次打开要花几秒准备图标，之后不用再等。

## 配置 AI

打开设置里的「AI 整理」，选一个服务商：

| 类型 | 可选 |
|---|---|
| 填 API 密钥 | DeepSeek、阿里云百炼、OpenAI、Claude、其他兼容 OpenAI 的服务 |
| 本机模型 | Ollama |
| 本机命令行 | Codex、Claude Code（用已登录的订阅，不用密钥） |

## 隐私

- 只有点「AI 整理」或「测试连接」时才会请求 AI 服务。整理时发送应用名称、标识、系统分类、现有的分类名称和你写的补充要求，不发送文件路径和使用记录
- API 密钥存在系统钥匙串里，只发给填写时的那个接口地址
- F4 键呼出需要辅助功能权限。开启后索引只拦截 F4 这一个键，不记录任何按键
- 每天访问一次 GitHub 检查更新，可以在设置里关掉
- 没有统计和上报

分类等数据保存在 `~/Library/Application Support/AppIndex/`。

## 自己编译

需要 Xcode 27 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```bash
swift test --package-path Core
bash scripts/install.sh
```

第一条跑测试，第二条构建并安装到「应用程序」。没有开发者证书也能编译，会用本机临时签名。

代码分两部分：`Core/` 是扫描、图标缓存、搜索、排版、AI 接口和更新，带测试；`App/` 是界面。发布流程见 `scripts/release.sh`。要以自己的名义发布，需要改 `Core/Sources/Core/Release.swift` 里的仓库地址和团队标识。

## 许可证

[GPL-3.0](LICENSE)
