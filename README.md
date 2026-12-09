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

按 `⌘↑` 呼出千里眼，搜索本机文件或启动 App。快捷键可在设置中更改。

## 主要功能

- **名称搜索**：支持中英文、拼音、首字母和多个关键词。
- **精细筛选**：按类型、日期、大小或扩展名筛选。试试 `发票@财务`，在名称包含「财务」的目录中找发票。
- **预览与打开**：切换列表或缩略图，按空格预览。回车可直接打开文件或在访达中显示。
- **保存搜索**：用书签恢复关键词、目录、筛选和排序。

## 安装

![千里眼安装图示：解压 FileSight.zip 并将千里眼.app 拖入应用程序。若提示无法验证，先核对安装包，再在隐私与安全性中选择仍要打开。打开后按引导选择搜索目录、设置快捷键并建立索引。](docs/images/filesight-install-zh.png)

首次打开如遇「Apple 无法验证」，请先核对[安装包校验值](https://github.com/jockerxb/FileSight/releases/download/v2.3.2/SHA256SUMS)，再参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

## 隐私

文件搜索只读取已授权目录中的文件元数据。索引和主动保存的搜索都留在本机，普通查询不写入搜索历史。[隐私说明](PRIVACY.md)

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

</details>

[MIT 许可](LICENSE) · [问题反馈](https://github.com/jockerxb/FileSight/issues) · [私下报告安全问题](SECURITY.md)
