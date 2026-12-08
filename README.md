<p align="center">
  <img src="docs/images/filesight-hero-zh.png" alt="千里眼 FileSight：文件一搜即见，隐私留在本机" width="100%">
</p>

<p align="center"><b>简体中文</b> · <a href="README_EN.md">English</a></p>

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.3.2/FileSight.zip"><img src="docs/images/filesight-download-zh.png" alt="下载千里眼 macOS 版" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura 或更新版本 · 仅 Apple 芯片（arm64）</strong><br>
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.3.2">v2.3.2 预览版</a> · <a href="docs/USER_GUIDE.zh-CN.md">使用指南</a>
</p>

# 千里眼 · FileSight

**文件一搜即见，隐私留在本机。**

千里眼是一款原生 macOS 本地搜索工具。按下快捷键，可以启动本机 App，也可以从下载目录或你选择的文件夹中找到文件，按需直接打开、快速查看或在访达中定位。没有账号、上传或联网搜索，也不提供修改和删除文档的操作。

## 应用场景

下载目录堆满了发票、表格和资料，只记得文件名中的几个字；同名文件有好几个版本，希望按名称匹配程度和最近修改时间找到需要的那一份。

## 基础功能

- **随时呼出**：常驻菜单栏，默认 `⌘↑` 呼出搜索。快捷键可在设置中点击直接录入。
- **启动本机 App**：App 结果不等待文件搜索，支持中英文本地化名称、拼音和首字母，按回车立即启动。
- **按名称查找**：支持中文、英文、扩展名和空格分隔的多个关键词；同名文件显示各自路径。
- **拼音与首字母**：输入完整拼音或首字母，可以搜索中文 App 与中文文件名。
- **文件与目录筛选**：按类型、日期、大小或扩展名缩小范围。输入 `发票@财务`，查找名字包含「财务」的目录中的发票。
- **排序可选**：默认完整名称优先，其次开头匹配、包含匹配，同级最近修改优先；也可按修改时间、创建时间、文件类型、文件大小排序。
- **持久化增量索引**：启动时直接加载沙盒内 SQLite 元数据索引，并通过 FSEvents 补齐 App 退出期间的变化。
- **及时响应**：快捷键先显示搜索面板，索引状态在后台更新；范围过大时显示当前最佳结果，不无限等待。
- **预览和文件操作**：切换列表或缩略图网格，按空格快速查看。可设定回车或双击时直接打开文件，或在访达中显示。
- **保存搜索**：用书签恢复关键词、目录、筛选和排序。条件相同的搜索只需保存一次。

## 隐私与文件安全

搜索只读取 App 名称、图标以及文件名、路径、时间等元数据，不读取文档正文。App 从 macOS 标准本地应用位置读取，不受文件搜索目录限制。主程序和扫描助手启用 App Sandbox，无网络权限，授权目录只读。文件元数据与派生候选保存在沙盒内的本地 SQLite 数据库，启动通过 FSEvents checkpoint 增量补齐变化。主动保存的搜索条件留在本机，普通查询不会形成搜索历史。

文件搜索默认为“下载”，首次需选择目录授权；同一目录的只读凭证保存在 App 沙盒内，后续启动自动恢复，可在设置中取消。不扫描网络卷，不跟随符号链接，也不主动下载云端文件。GitHub 按钮仅由用户主动点击后交给浏览器打开项目页。

[查看隐私设计与验证说明](PRIVACY.md) · [私下报告安全问题](SECURITY.md)

## 安装与开始使用

1. 下载 Release 中的 `FileSight.zip` 并解压，将「千里眼.app」放入「应用程序」。
2. 打开 App，按首次引导授权搜索目录、设置呼出快捷键。也可稍后在目录菜单添加授权。
3. 输入 App 或文件名。按 `↩` 启动 App 或执行已设置的文件操作，按 `Esc` 收起搜索。

点击菜单栏图标 → **设置**，切换浅色或深色模式、简体中文或 English，也可设置快捷键与登录时启动。`⌘↑` 也用于 Finder 返回上一级，若与你的习惯冲突，可直接更换组合。

## 适配系统

| 项目 | 当前支持 |
| --- | --- |
| macOS | macOS 13 Ventura 及以上 |
| 下载包 | Apple Silicon（arm64） |
| App 界面 | 简体中文、English |
| 搜索内容 | 本地文件及文件夹名称，不搜索正文 |

> 当前为未经过 Apple 公证的预览版，首次打开可能被 macOS 拦截。请先确认来自本仓库，再参考 [Apple 官方打开说明](https://support.apple.com/zh-cn/102445)。无需关闭系统整体安全保护。Apple 正式分发支持后续再做。

<details>
<summary>源码构建与验证</summary>

[![Verify](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml/badge.svg)](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml)

需要 Apple Command Line Tools、Swift 5.10 或更新版本，无第三方运行时依赖。

```sh
git clone https://github.com/jockerxb/FileSight.git
cd FileSight
zsh scripts/build-app.sh --preview
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
```

构建结果位于 `dist/千里眼.app` 和 `dist/FileSight.zip`。构建自动检查签名和权限。搜索测试覆盖大量结果、所有排序方向、目录边界、文件变化及扫描助手超时恢复；隐私测试使用一次性文件与本机回环端口，不连接互联网。

</details>

## 开源许可

本项目采用 [MIT License](LICENSE)。你可以使用、修改和分发源码，但须保留原始版权与许可声明。

## 支持与反馈

欢迎 [提交 Issue](https://github.com/jockerxb/FileSight/issues)，附上 macOS 版本和复现步骤；请用示例文件名代替个人文档信息。

如果千里眼帮你更快找到了文件，欢迎点一个 [Star ⭐](https://github.com/jockerxb/FileSight)。
