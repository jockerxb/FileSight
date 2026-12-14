# FileSight User Guide

[简体中文](USER_GUIDE.zh-CN.md) · [Install](../README_EN.md#install) · [Examples](#search-examples) · [Folders and filters](#folders-and-filters) · [Saved searches](#saved-searches) · [Shortcuts](#shortcuts) · [Settings](#settings) · [Missing files](#missing-files)

Press `⌘↑` and type an app or file name. If you forget your shortcut, click the eye in the menu bar and choose **Show search**.

## Search examples

Replace “invoice” with part of a filename. Separate words with spaces to match all of them, in any order. English searches ignore case.

| Find | Type |
| --- | --- |
| Files with both “travel” and “invoice” in their names | `travel invoice` |
| PDF invoices | `invoice pdf` |
| Invoices modified in March 2026 | `2026-03 invoice` |
| Invoice PDFs in folders such as “Finance team” | `invoice pdf@finance` |
| 会议纪要.pdf (meeting minutes) by Pinyin or initials | `huiyijiyao` or `hyjy` |

Dates use the modification time by default. To search by creation date instead, choose **Created** in **Filters**.

## Folders and filters

- **Search one folder.** Right-click a folder, choose **Search in This Folder**, then enter your keywords. Click × on the folder label to remove the restriction and keep your keywords.
- **Choose between folders with similar names.** Type `invoice@finance` and pick a path from the suggestions. Put the date and type before `@`, as in `2026-03 invoice pdf@finance`.
- **Find recent PDFs.** Type `invoice pdf`, click **Filters**, choose **Modified** and **Last 7 days**, then click **Apply filters**. You can also set size limits, enter extensions, or select several file types.
- **Find the newest copy.** Change **Name match** to **Modified** and use the arrow to switch the sort order.

![Three sample invoice PDFs in Downloads with the date, file size, extension, and file type controls expanded](images/guide-filters-en.png)

<details>
<summary>Why does the All count differ from the visible results?</summary>

**All** counts matching files and folders. Apps and similar spellings are separate. Results load in batches of 100. Click **Show 100 more** to see the next batch.

If a single English word has no exact matches, FileSight tries swapping adjacent letters. For example, `xcdoe` may return Xcode with a **Similar spelling** label.

</details>

## Saved searches

For a weekly expense report, search for `invoice pdf` and filter by **Last 7 days**. Click the bookmark beside the search field, choose **Save current search…**, and name it “Recent invoices”.

Choose that bookmark next week to run the search again. FileSight recalculates the dates and restores your folder, filters, and sort order. **Delete saved search** removes the bookmark and leaves your files in place.

**Does a bookmark ask for access?** Go to **Settings → Folders → Add folder…**, grant access to the original folder, then choose the bookmark again.

## Shortcuts

Click the grid icon at the top right to see image and video thumbnails. Click the list icon to switch back. In either view, right-click a file and choose **Quick Look** to preview it.

| Default action | Result |
| --- | --- |
| `⌘↑` | Show or hide search |
| Press `↓` after typing, then Space | Focus the results and preview the highlighted file |
| Hover over a file in either view and press Space | Open the preview on the right. Press Space again to close it |
| Arrow keys while previewing | Switch files |
| Return or double-click | Reveal a file in Finder or launch an app |
| Shift-Return | Open a file in its default app |
| `⌘⇧C` | Copy the full path |
| Esc | Close the preview first, then hide search |

While typing, use spaces to separate words. To attach a local file, drag it from the list or grid into an app that accepts files.

## Settings

Click the eye in the menu bar and choose **Settings**. FileSight runs in the menu bar without a Dock icon. After changing the language, quit and reopen FileSight.

- **General.** Click a shortcut and press a new key combination, or press Esc to cancel. Select **Open** under **Enter or double-click a file** to make Shift-Return reveal it in Finder instead.
- **Folders.** Use **Add folder…** to allow read-only access. To hide results from folders named `.venv`, click **Edit…** beside **Excluded folders** and enter the name.
- **Advanced.** Click **Check for Updates**. If an update is available, click **Download Now**, quit FileSight, then replace the app in Applications with the unzipped copy.

<img src="images/guide-settings-en.png" width="628" alt="General settings with shortcut and file action controls and the User Guide link at the bottom left">

## Missing files

1. **Check the scope.** Choose **All folders** and **All**. Clear the filters and remove any date, type, or folder restrictions from the search field.
2. **Check the name.** FileSight searches filenames. If you remember only the contents, try filtering by folder, file type, and date.
3. **Check access.** In **Settings → Folders**, check the authorized and excluded folders. External drives need separate access. FileSight skips network volumes and symbolic links. Cloud folders may need to be downloaded first.
4. **Check indexing.** During the first scan, you can search files already indexed. If a new or renamed file is missing, press `⌘R` in FileSight to refresh or use **Settings → Advanced → View diagnostics**.

[Privacy (中文)](../PRIVACY.md) · [Report an issue](https://github.com/jockerxb/FileSight/issues)
