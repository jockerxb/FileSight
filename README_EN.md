[中文](README.md) · **English**

[![Verify](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml/badge.svg)](https://github.com/jockerxb/FileSight/actions/workflows/verify.yml)

[![FileSight: Find your files. Keep them private.](docs/images/filesight-hero-en.png)](https://github.com/jockerxb/FileSight)

# FileSight · 千里眼

**Find your files. Keep them private.**

FileSight is a native macOS local search app. Press a shortcut to launch an installed app or find a file in Downloads or a folder you choose. Open, preview, or reveal files in Finder. No accounts, uploads, or online search; no document editing or deletion actions.

[Download v2.3 preview](https://github.com/jockerxb/FileSight/releases/tag/v2.3) · [Detailed guide (中文)](docs/USER_GUIDE.zh-CN.md) · [Source code](https://github.com/jockerxb/FileSight)

The download is the published v2.3 preview. The features and setup below describe the current 2.3.2 source.

## When to use FileSight

Your Downloads folder is full of invoices, spreadsheets, and reference files. You remember a few words in a filename, or need to distinguish several versions by name match and modification date.

## Features

- **A shortcut away:** Lives in the menu bar. Press `⌘↑` to search, or click the shortcut field in Settings to record your own combination.
- **Launch local apps:** App results do not wait for file search and match localized names, original names, Pinyin, and initials. Press Return to launch one.
- **Filename search:** Chinese, English, extensions, and multiple space-separated keywords. Separate paths distinguish files with the same name.
- **Pinyin and initials:** Find Chinese app and file names using full Pinyin or their initials.
- **File and folder filters:** Narrow results by kind, date, size, or extension. Search `invoice@finance` to find invoices in folders whose names contain “finance”.
- **Flexible sorting:** Exact names first, then prefix and substring matches; newest modification first within each tier. You can also sort by modification date, creation date, file type, or file size.
- **Persistent incremental index:** Loads a sandboxed SQLite metadata index immediately and replays FSEvents changes that occurred while the app was closed.
- **Responsive by design:** The shortcut paints and focuses the panel before reading index state; broad searches return the best current results instead of waiting indefinitely.
- **Preview and file actions:** Switch between a list and a thumbnail grid, and press Space for Quick Look. Choose whether Return and double-click open a file or reveal it in Finder.
- **Saved searches:** Restore keywords, folders, filters, and sort order from the bookmark menu. The menu shows when those same criteria are already saved.

## Privacy and file safety

Search reads installed-app names and icons plus file names, paths, timestamps, and other metadata, not document contents. App discovery uses standard local macOS application locations and is independent of the authorized file-search folder. Both the app and its scanner use App Sandbox with no network entitlements and read-only access to authorized folders. File metadata and derived search candidates are stored in a local sandboxed SQLite database. Searches you explicitly save stay on this Mac. Routine queries do not create search history.

File search defaults to Downloads. Authorize a folder once; its read-only security-scoped bookmark is kept inside the app sandbox and restored on later launches, and can be revoked in Settings. FileSight skips network volumes, does not follow symbolic links, and does not request cloud-file downloads. Clicking the GitHub button explicitly opens the project page in your browser.

[Privacy design and verification (中文)](PRIVACY.md) · [Report a security issue privately](SECURITY.md)

## Get started with the current source

1. Follow the build instructions below to create `dist/FileSight.zip`. Unzip it and move **千里眼.app** into **Applications**.
2. Open the app. Follow the setup prompts to authorize a folder and set the search shortcut. You can also add a folder later from the search scope menu.
3. Type an app or filename. Press `Return` to launch the app or perform your chosen file action. Press `Esc` to dismiss search.

Click the menu bar icon → **Settings** to switch between Light and Dark Mode, Simplified Chinese and English, or change shortcuts and launch at login. `⌘↑` is also Finder's parent-folder shortcut; record another combination if needed.

## Requirements

| Item | Current support |
| --- | --- |
| macOS | macOS 13 Ventura or later |
| Download package | Apple Silicon (arm64) |
| App interface | Simplified Chinese and English |
| Search content | Local file and folder names, not document contents |

> This preview is not notarized by Apple and may be blocked on first launch. Verify that it came from this repository, then consult [Apple's opening instructions](https://support.apple.com/102445). You do not need to disable system-wide security protections. Apple distribution support is deferred.

<details>
<summary>Build from source and verify</summary>

Requires Apple Command Line Tools and Swift 5.10 or later, with no third-party runtime dependencies.

```sh
git clone https://github.com/jockerxb/FileSight.git
cd FileSight
zsh scripts/build-app.sh --preview
zsh scripts/verify.sh
python3 scripts/verify-privacy.py
```

Outputs: `dist/千里眼.app` and `dist/FileSight.zip`. Building checks signatures and entitlements. Search verification covers large result sets, every sort direction, directory boundaries, file changes, and scanner timeout recovery. Privacy tests use disposable files and a local loopback listener, with no internet connection.

</details>

## License

FileSight is available under the [MIT License](LICENSE). You may use, modify, and distribute the source while retaining the original copyright and license notice.

## Support and feedback

[Open an issue](https://github.com/jockerxb/FileSight/issues) with your macOS version and reproduction steps. Use sample filenames instead of personal document information.

If FileSight helps you find your files faster, give it a [Star ⭐](https://github.com/jockerxb/FileSight).
