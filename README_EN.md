<p align="center">
  <img src="docs/images/filesight-hero-en.png" alt="FileSight: Find your files. Keep them private." width="100%">
</p>

<p align="center"><a href="README.md">简体中文</a> · <b>English</b></p>

<p align="center">
  <a href="https://github.com/jockerxb/FileSight/releases/download/v2.3.2/FileSight.zip"><img src="docs/images/filesight-download-en.png" alt="Download FileSight for macOS" width="336"></a>
</p>

<p align="center">
  <strong>macOS 13 Ventura or later · Apple silicon only (arm64)</strong><br>
  <a href="https://github.com/jockerxb/FileSight/releases/tag/v2.3.2">v2.3.2 preview</a> · <a href="docs/USER_GUIDE.zh-CN.md">Guide (中文)</a>
</p>

# FileSight · 千里眼

Press `⌘↑` to find local files or launch apps. Change the shortcut in Settings.

## Features

- **Name search** supports Chinese, English, Pinyin, initials, and multiple keywords.
- **Filters** narrow results by kind, date, size, or extension. Try `invoice@finance` to find invoices in folders with “finance” in the name.
- **Quick Look** works in list and grid views. Press Space to preview, or configure Return to open the file or reveal it in Finder.
- **Saved searches** restore keywords, folders, filters, and sorting from the bookmark menu.

## Install

![Illustrated setup for FileSight. Unzip FileSight.zip and move 千里眼.app to Applications. If Apple cannot verify the app, check the download before choosing Open Anyway in Privacy & Security. Then choose search folders, set your shortcut, and build the index.](docs/images/filesight-install-en.png)

If Apple cannot verify the app on first launch, check the [download checksum](https://github.com/jockerxb/FileSight/releases/download/v2.3.2/SHA256SUMS) and follow [Apple’s instructions](https://support.apple.com/en-us/102445).

## Privacy

File search indexes metadata from authorized folders. The index and explicitly saved searches stay on this Mac. Routine queries leave no search history. [Privacy details (中文)](PRIVACY.md)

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
