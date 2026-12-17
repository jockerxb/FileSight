<p align="center">
  <img src="docs/images/filesight-hero-en.png" alt="FileSight: Find your files. Keep them private." width="100%">
</p>

<p align="center"><a href="README.md">简体中文</a> · <b>English</b></p>

https://github.com/user-attachments/assets/3aef5850-c708-4199-a8ff-62dc2cde6b6e

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.5.2/FileSight.zip"><img src="docs/images/filesight-download-en.png" alt="Download FileSight for macOS" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura or later · Apple silicon only (arm64)</strong> ·
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.5.2">v2.5.2 preview</a>
</p>

<h3 align="center"><a href="docs/USER_GUIDE.en.md">User Guide →</a> · <a href="https://github.com/jockerxb/FileSight/releases/download/v2.5.2/FileSight-Demo-zh-CN.mp4">Download demo (Chinese, 1080p)</a></h3>

# FileSight · Offline file search and app launcher for macOS

FileSight is an open-source Mac menu bar app. Press `⌘↑` to search by part of a filename or launch an app. Searches run locally, even offline. The interface is available in English and Simplified Chinese.

**Which copy is signed?** In the demo, searching for `合同` (contract) finds 36 files. Searching for `2026-12 合同` narrows the list to three files modified in December 2026. Add `.pdf` and two PDFs with the same name remain. Press Space and use the arrow keys to check which one is signed.

![FileSight showing two PDFs named 项目合同.pdf in separate folders for the signed copy and the draft](docs/images/filesight-contract-search.png)

## Try a search

| Type | What you'll find |
| --- | --- |
| `invoice .pdf` | PDFs with “invoice” in the filename |
| `pdf` | PDFs and files named things like “PDF Converter.zip” |
| `invoice@finance` | Files with “invoice” in the name under folders such as “Finance team” |
| `hyjy` | Chinese filenames such as “会议纪要.pdf” (meeting minutes) by their Pinyin initials |

Looking for invoices every week? Search for `invoice .pdf` and apply **Last 7 days** under **Filters**. Click the bookmark and choose **Save current search…**. Each time you run it, FileSight restores your folder, filters, and sort order and recalculates the date range.

## Work with results

- **Narrow the list.** Select a category or filter by date, size, and extension.
- **Preview a file.** In list or grid view, hover over a file and press Space to preview it on the right. Use the arrow keys to switch files and press Space again to close the preview.
- **Search a folder.** Right-click a folder in the results and choose **Search in This Folder**.
- **Copy in bulk.** Command-click or Shift-click to select files. Drag them into another app or press `⌘⇧C` to copy all their paths.
- **Pick up where you left off.** Both views load more results as you scroll. Press `⌘[` after searching a subfolder to go back, or click the clock to revisit recent apps and files.
- **Reveal or open.** By default, Return reveals the file in Finder and Shift-Return opens it. Swap these actions or change the search and preview shortcuts in **Settings → General**.

## Install

Unzip `FileSight.zip`, drag `千里眼.app` to Applications, then open it.

This preview hasn't been notarized by Apple. If macOS can't verify the app on first launch, check the [download checksum](https://github.com/jockerxb/FileSight/releases/download/v2.5.2/SHA256SUMS) and follow [Apple’s instructions](https://support.apple.com/en-us/102445).

![Install FileSight and follow the three first-run screens to allow folders, set a shortcut, and start searching.](docs/images/filesight-install-en.png)

### First launch

[Choose folders](docs/images/filesight-folders-en.png) · [Set your shortcut](docs/images/filesight-shortcut-en.png) · [Start searching](docs/images/filesight-ready-en.png)

In **Settings → Advanced**, click **Check for Updates**. If a new version is available, click **Download Now** to download it in your browser.

## Privacy

FileSight uses read-only access to the folders you choose. It indexes filenames, paths, sizes, and dates without searching document contents. The index and saved searches stay on your Mac. Other queries leave no search history. By default, Recents stores the last 20 apps and files you used through FileSight on your Mac. You can pause or clear it. [Privacy details (中文)](PRIVACY.md)

<details>
<summary>Build and test locally</summary>

Requires Apple Command Line Tools and Swift 5.10 or later, with no third-party runtime dependencies.

```sh
git clone https://github.com/jockerxb/FileSight.git
cd FileSight
zsh scripts/build-app.sh --preview
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
```

[Build and test notes (中文)](docs/BUILD.zh-CN.md)

</details>

[MIT License](LICENSE) · [Report an issue](https://github.com/jockerxb/FileSight/issues) · [Report a security issue privately](SECURITY.md)
