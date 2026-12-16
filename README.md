<p align="center">
  <img src="docs/images/filesight-hero-zh.png" alt="千里眼 FileSight：文件一搜即见，隐私留在本机" width="100%">
</p>

<p align="center"><b>简体中文</b> · <a href="README_EN.md">English</a></p>

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.5.2/FileSight.zip"><img src="docs/images/filesight-download-zh.png" alt="下载千里眼 macOS 版" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura 或更新版本 · 仅 Apple 芯片（arm64）</strong> ·
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.5.2">v2.5.2 预览版</a>
</p>

<h3 align="center"><a href="docs/USER_GUIDE.zh-CN.md">使用指南 →</a></h3>

# 千里眼 FileSight · Mac 本地文件搜索与应用启动器

只记得文件名的一部分？按 `⌘↑`，输入 `hyjy` 就能找到「会议纪要.pdf」。千里眼是开源的 macOS 菜单栏工具，支持中文拼音、首字母和文件名片段搜索，也能启动 App。搜索离线完成，界面支持简体中文和英文。

## 试试这样搜

| 输入 | 能找到什么 |
| --- | --- |
| `hyjy` | 「会议纪要.pdf」等匹配拼音首字母的文件 |
| `发票@财务` | 「财务资料」「公司财务」等目录下，文件名含「发票」的文件 |
| `本月 发票 .pdf` | 本月修改过、文件名含「发票」的 PDF |
| `pdf` | PDF 文件和「PDF转换器.zip」这类名称含 PDF 的文件 |

每月都要找发票？搜完点右侧书签，选择「保存当前搜索…」。下个月再点这条书签，目录、筛选和排序都会保留，「本月」自动切换到新月份。

## 筛选、预览和打开

- **缩小范围**　点击分类查看匹配项，或用「筛选」限定日期、大小和扩展名。
- **快速预览**　在列表或网格中，把鼠标移到文件上，按空格在右侧预览，用方向键切换文件，再按空格收起。
- **在目录内搜索**　右键点击结果中的文件夹，选择「在此文件夹中搜索」。
- **批量复制**　按住 `⌘` 或 `⇧` 多选，拖到其他 App，或按 `⌘⇧C` 一次复制多条路径。
- **接着找**　列表和网格滚动到底部自动加载。进入子目录后按 `⌘[` 回到上次搜索，点时钟找回最近使用的 App 和文件。
- **定位或打开**　默认按 `↩` 在访达中显示，按 `⇧↩` 直接打开。可在「设置 → 通用」对调这两个操作，也能更改呼出和预览快捷键。

## 安装

解压 `FileSight.zip`，把「千里眼.app」拖进「应用程序」后打开。

预览版尚未经过 Apple 公证。首次打开如遇「Apple 无法验证」，请先核对[安装包校验值](https://github.com/jockerxb/FileSight/releases/download/v2.5.2/SHA256SUMS)，再参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

![安装千里眼及首次使用实机截图。正常打开后，选择搜索目录并授权，设置快捷键，然后开始搜索。](docs/images/filesight-install-zh.png)

**首次使用**　[选择搜索目录](docs/images/filesight-folders-zh.png) · [设置快捷键](docs/images/filesight-shortcut-zh.png) · [开始搜索](docs/images/filesight-ready-zh.png)

在「设置 → 高级」点「检查更新」。有新版本时，点「立即下载」即可在浏览器中下载。

## 隐私

千里眼只读访问你授权的目录，索引文件名、路径、大小和时间等信息，不搜索文档正文。索引和保存的搜索都留在本机，普通查询不记入历史。「最近使用」默认在本机记录最近使用的 App 和文件，共 20 项，可暂停或清空。[隐私说明](PRIVACY.md)

<details>
<summary>本机构建与验证</summary>

需要 Apple Command Line Tools、Swift 5.10 或更新版本，无第三方运行时依赖。

```sh
git clone https://github.com/jockerxb/FileSight.git
cd FileSight
zsh scripts/build-app.sh --preview
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
```

[构建与验证说明](docs/BUILD.zh-CN.md)

</details>

[MIT 许可](LICENSE) · [问题反馈](https://github.com/jockerxb/FileSight/issues) · [私下报告安全问题](SECURITY.md)
