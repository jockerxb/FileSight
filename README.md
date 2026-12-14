<p align="center">
  <img src="docs/images/filesight-hero-zh.png" alt="千里眼 FileSight：文件一搜即见，隐私留在本机" width="100%">
</p>

<p align="center"><b>简体中文</b> · <a href="README_EN.md">English</a></p>

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.4.0/FileSight.zip"><img src="docs/images/filesight-download-zh.png" alt="下载千里眼 macOS 版" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura 或更新版本 · 仅 Apple 芯片（arm64）</strong><br>
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.4.0">v2.4.0 预览版</a> · <a href="docs/USER_GUIDE.zh-CN.md">使用指南</a>
</p>

# 千里眼 · FileSight

按 `⌘↑`，输入名称、拼音或首字母，就能在 Mac 上找文件、启动 App。搜索全程离线，界面支持简体中文和英文。

## 试试这样搜

| 输入 | 能找到什么 |
| --- | --- |
| `hyjy` | 「会议纪要.pdf」等匹配拼音首字母的文件 |
| `发票@财务` | 「财务资料」「公司财务」等目录下，文件名含「发票」的文件 |
| `本月 发票 pdf` | 本月修改过、文件名含「发票」的 PDF |

每月都要找发票？搜完点右侧书签，选择「保存当前搜索…」。下个月再点这条书签，目录、筛选和排序都会保留，「本月」自动切换到新月份。

## 筛选、预览和打开

- **缩小范围**　点击分类查看匹配项，或用「筛选」限定日期、大小和扩展名。
- **快速预览**　在列表或网格中，把鼠标移到文件上，按空格在右侧预览，用方向键切换文件，再按空格收起。
- **在目录内搜索**　右键点击结果中的文件夹，选择「在此文件夹中搜索」。
- **拖出文件**　把本地文件从列表或网格拖到其他 App，可复制文件。
- **定位或打开**　默认按 `↩` 在访达中显示，按 `⇧↩` 直接打开。可在「设置 → 通用」对调这两个操作，也能更改呼出和预览快捷键。

## 安装

解压 `FileSight.zip`，把「千里眼.app」拖到「应用程序」后打开。只想启动 App 时，可以先选「稍后授权」。

预览版尚未经过 Apple 公证。首次打开如遇「Apple 无法验证」，请先核对[安装包校验值](https://github.com/jockerxb/FileSight/releases/download/v2.4.0/SHA256SUMS)，再参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。 [查看安装图解](docs/images/filesight-install-zh.png)

### 首次使用

选好目录，点「授权并继续」。设置快捷键时，千里眼会在后台建立索引。点「开始搜索」就能查看已收录的文件。

| 1. 选择搜索目录 | 2. 设置快捷键 | 3. 索引就绪，开始搜索 |
| :---: | :---: | :---: |
| [![选择搜索目录](docs/images/filesight-folders-zh.png)](docs/images/filesight-folders-zh.png) | [![设置快捷键](docs/images/filesight-shortcut-zh.png)](docs/images/filesight-shortcut-zh.png) | [![索引就绪，开始搜索](docs/images/filesight-ready-zh.png)](docs/images/filesight-ready-zh.png) |

在「设置 → 高级」点「检查更新」。有新版本时，点「立即下载」即可在浏览器中下载。

## 隐私

千里眼只读访问你授权的目录，索引文件名、路径、大小和时间等信息，不搜索文档正文。索引和保存的搜索都留在本机，普通查询不记入历史。[隐私说明](PRIVACY.md)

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
