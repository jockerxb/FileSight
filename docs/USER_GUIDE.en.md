# FileSight User Guide

[简体中文](USER_GUIDE.zh-CN.md) · [Install](../README_EN.md#install) · [Examples](#search-examples) · [Folders and filters](#folders-and-filters) · [Working with results](#working-with-results) · [Recents](#recents) · [Saved searches](#saved-searches) · [Shortcuts](#shortcuts) · [Settings](#settings) · [Missing files](#missing-files)

Press `⌘↑` and type an app or file name. If you forget your shortcut, click the eye in the menu bar and choose **Show search**.

**Upgrading from 2.4 or earlier?** FileSight upgrades your local index in the background on first launch. If results look incomplete, check progress in **Settings → Folders**.

## Search examples

Replace “invoice” with part of a filename. Separate words with spaces to match all of them, in any order. English searches ignore case.

**Need a specific format?** `pdf` finds PDF files and names like “PDF Converter.zip”. Use `.pdf` to limit results to PDFs. Date terms can also match filenames. Use **Filters** for a strict date range.

| Find | Type |
| --- | --- |
| Files with both “travel” and “invoice” in their names | `travel invoice` |
| PDF invoices | `invoice .pdf` |
| Invoices modified in March 2026 | `2026-03 invoice` |
| Invoice PDFs in folders such as “Finance team” | `invoice .pdf@finance` |
| 会议纪要.pdf (meeting minutes) by Pinyin or initials | `huiyijiyao` or `hyjy` |

Dates use the modification time by default. To search by creation date instead, choose **Created** in **Filters**.

## Folders and filters

- **Search one folder.** Right-click a folder, choose **Search in This Folder**, then enter your keywords. Click × on the folder label to remove the restriction and keep your keywords.
- **Choose between folders with similar names.** Type `invoice@finance` and pick a path from the suggestions. Put the date and type before `@`, as in `2026-03 invoice .pdf@finance`.
- **Search by format.** `png` also finds names like `PNG tools.zip`. Use `docx` for Word documents or `xlsx` for spreadsheets. Add a leading dot for an exact extension, as in `.png` or `budget .xlsx`.
- **Find recent PDFs.** Type `invoice .pdf`, click **Filters**, choose **Modified** and **Last 7 days**, then click **Apply filters**. You can also set size limits, enter extensions, or select several file types.
- **Find the newest copy.** Change **Name match** to **Modified** and use the arrow to switch the sort order.

![Three sample invoice PDFs in Downloads with the date, file size, extension, and file type controls expanded](images/guide-filters-en.png)

<details>
<summary>Why does the All count differ from the visible results?</summary>

**All** counts matching files and folders. Apps and similar spellings are separate. Both views load up to 100 items at a time. Scroll near the bottom to load more automatically.

If a single English word has no exact matches, FileSight tries swapping adjacent letters. For example, `xcdoe` may return Xcode with a **Similar spelling** label.

</details>

## Working with results

- **Go to a path.** Paste one local path such as `~/Downloads/Meeting notes.pdf`, an absolute path starting with `/`, or a local `file://` URL. Follow the hint at the bottom to reveal the item in Finder. The path must be inside an authorized folder. Exclusions still apply.
- **Go back.** With a search active, search inside a folder, switch folders, or open a saved search. Click the back arrow at the top left or press `⌘[` to restore the previous search, view, selection, and scroll position. Typing does not add a step for each character.
- **Browse results.** Scroll near the bottom of the list or grid to load more automatically. Hover over a shortened name to see the full name.
- **Select multiple files.** Command-click individual items or Shift-click to select a range. The footer shows the selection count and combined file size. Folders and apps count as items only. An indicator appears for missing sizes.
- **Copy or drag.** Select local files in the results, press `⌘C` to copy them or drag them together into a compatible app. Press `⌘⇧C` to copy their paths, one per line.
- **Browse images.** Press Space to preview an image and use the arrow keys to switch files. FileSight preloads adjacent local still images in the background and clears this cache when you close the preview.

## Recents

Click the clock to the left of the bookmark to see up to 20 apps and files used through FileSight, most recent first. Your query stays in the search field. Click the clock again, use the back arrow or press Esc to return to your results. Edit the query to resume searching.

- **What gets recorded?** Launching an app through FileSight moves it to the top. Opening, revealing, copying or dragging out a file does the same. Searches, previews, copied paths, and cancelled drags are skipped.
- **Remove entries.** Right-click an app or file and choose **Remove from Recents** or use **Clear History** to remove all entries. Your files stay in place.
- **Pause recording.** Turn off **Record activity** to stop adding entries and keep existing ones. History stays on this Mac. Revoking folder access removes the corresponding file entries and keeps app entries.

## Saved searches

For a weekly expense report, search for `invoice .pdf` and filter by **Last 7 days**. Click the bookmark beside the search field, choose **Save current search…**, and name it “Recent invoices”.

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
| `⌘[` | Return to the previous search |
| `⌘C` | Copy local files selected in the results |
| `⌘⇧C` | Copy full paths, one per line |
| Esc | Close the preview first, then hide search |

While typing, use spaces to separate words.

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
4. **Check indexing.** During the first scan, you can search files already indexed. If a new or renamed file is missing, go to **Settings → Folders** to see the indexed item count. Click **Refresh index** or press `⌘R`. If a folder shows **Some items skipped**, click it to see why.

[Privacy (中文)](../PRIVACY.md) · [Report an issue](https://github.com/jockerxb/FileSight/issues)
