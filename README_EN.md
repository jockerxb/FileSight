<p align="center">
  <img src="docs/images/filesight-hero-en.png" alt="FileSight: Find your files. Keep them private." width="100%">
</p>

<p align="center"><a href="README.md">简体中文</a> · <b>English</b></p>

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.4.0/FileSight.zip"><img src="docs/images/filesight-download-en.png" alt="Download FileSight for macOS" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura or later · Apple silicon only (arm64)</strong><br>
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.4.0">v2.4.0 preview</a> · <a href="docs/USER_GUIDE.zh-CN.md">Guide (中文)</a>
</p>

# FileSight · 千里眼

Press `⌘↑` to find files or launch apps on your Mac. Search works offline and supports filenames, Pinyin, and initials. The interface is available in English and Simplified Chinese.

## Try a search

| Type | What you'll find |
| --- | --- |
| `invoice pdf` | PDFs with “invoice” in the filename |
| `invoice@finance` | Files with “invoice” in the name under folders such as “Finance team” |
| `hyjy` | Chinese filenames such as “会议纪要.pdf” (meeting minutes) by their Pinyin initials |

Looking for invoices every week? Search for `invoice pdf` and apply **Last 7 days** under **Filters**. Click the bookmark and choose **Save current search…**. Each time you run it, FileSight restores your folder, filters, and sort order and recalculates the date range.

## Work with results

- **Narrow the list.** Select a category or filter by date, size, and extension.
- **Preview a file.** In list or grid view, hover over a file and press Space to preview it on the right. Use the arrow keys to switch files and press Space again to close the preview.
- **Search a folder.** Right-click a folder in the results and choose **Search in This Folder**.
- **Copy a file.** Drag a local file from either view into another app.
- **Reveal or open.** By default, Return reveals the file in Finder and Shift-Return opens it. Swap these actions or change the search and preview shortcuts in **Settings → General**.

## Install

Unzip `FileSight.zip`, move `千里眼.app` to Applications, then open it. If you only want to launch apps, choose **Allow access later**.

This preview hasn't been notarized by Apple. If macOS can't verify the app on first launch, check the [download checksum](https://github.com/jockerxb/FileSight/releases/download/v2.4.0/SHA256SUMS) and follow [Apple’s instructions](https://support.apple.com/en-us/102445). [Illustrated installation guide](docs/images/filesight-install-en.png)

### First launch

Choose folders and click **Allow & Continue**. Indexing runs while you set your shortcut. Click **Start searching** to find files already indexed.

| 1. Choose folders | 2. Set your shortcut | 3. Start searching |
| :---: | :---: | :---: |
| [![Choose folders](docs/images/filesight-folders-en.png)](docs/images/filesight-folders-en.png) | [![Set your shortcut](docs/images/filesight-shortcut-en.png)](docs/images/filesight-shortcut-en.png) | [![Start searching](docs/images/filesight-ready-en.png)](docs/images/filesight-ready-en.png) |

In **Settings → Advanced**, click **Check for Updates**. If a new version is available, click **Download Now** to download it in your browser.

## Privacy

FileSight uses read-only access to the folders you choose. It indexes filenames, paths, sizes, and dates without searching document contents. The index and saved searches stay on your Mac. Other queries leave no search history. [Privacy details (中文)](PRIVACY.md)

<details>
<summary>Build from source and verify</summary>

[![Verify](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml/badge.svg)](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml)

Requires Apple Command Line Tools and Swift 5.10 or later, with no third-party runtime dependencies.

```sh
git clone https://github.com/jockerxb/FileSight.git
cd FileSight
zsh scripts/build-app.sh --preview
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
```

</details>

[MIT License](LICENSE) · [Report an issue](https://github.com/jockerxb/FileSight/issues) · [Report a security issue privately](SECURITY.md)
