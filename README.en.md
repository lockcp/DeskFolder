# DeskFolder

[简体中文](README.md) · [English](README.en.md)

Put your favorite folders on your Mac desktop to find, preview, and organize files. Choose a local folder or one synced to your Mac by a service such as Synology Drive, then switch folders from the menu bar. DeskFolder leaves your Desktop folder and iCloud settings unchanged.

## Choose a view

**Icon view** lets you arrange files by location. Place icons where you want them, resize them, and browse one page at a time. Double-click a folder to open it in Finder. Your selection carries over as you turn pages, so you can organize files from several pages at once.

**List view** lets you browse nested folders. Click the arrow next to a folder to expand it, double-click to enter it, or click a folder in the path bar at the bottom to go back up. Click a column heading to sort, drag headings to reorder columns, and drag dividers to resize them. Right-click the header to choose which columns to show. Hover over the list to see the selected and total item counts.

- Hold ⌥ and drag the header to move the list. Drag an edge or corner to resize it. Press Esc to cancel the adjustment. Switching between favorite folders keeps your layout in place.
- In Settings, turn on **Show the list on desktop hover and hide it on exit**. Move the pointer over an uncovered part of the desktop where the list usually sits to reveal it. Move away to hide it. Hiding DeskFolder manually pauses this behavior. Choose **Resume list on hover (paused)** in Settings to turn it back on.
- Choose a transparent or opaque list background. Use light mode, dark mode, or your system appearance. The interface can follow your system language or use Simplified Chinese or English.

## Find, preview, and organize files

- Press ⌘F to filter the current view by filename as you type. Press it again to close the search field. You can customize the search shortcut and the global show/hide shortcut, and set DeskFolder to open at login.
- Select a file and press Space to open Quick Look. Press ↑ or ↓ to preview another file. Double-click a file to open it. To rename an item in place, select it and click its name again, or force click on a supported trackpad.
- Select multiple items to preview and apply a batch rename. Right-click to duplicate, compress to ZIP, share, or copy a path. DeskFolder adds a number to resolve name conflicts when copying or moving files.
- Dragging files between folders moves them by default. Hold ⌥ before you start dragging to copy instead. Images dragged from a browser and items from sources that only support copying keep their originals. When you drag into another app, the result also depends on which operations that app supports.
- Drop files onto the inbox icon to send them to your chosen inbox folder. In list view, turn on **Accept file drops across the desktop** to choose a separate destination for files dropped on empty desktop space outside the list.

DeskFolder works directly with the files in your chosen folder. Moving or removing files in a synced folder may affect your other devices.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 | Switch to icon view / list view |
| ⌘F / ⌘R | Toggle search / refresh |
| ⌘A | Select the current page in icon view or all current results in list view |
| ⌥⌘A | Select all pages of the current results in icon view |
| ⇧ Click | Select a range of items |
| Space | Open or close Quick Look |
| ⌘O / ⌘↓ | Open the selection |
| ⌘↑ | Go up one folder in list view |
| Return | Rename one or more items |
| ⌘C / ⌘V | Copy / paste |
| ⌘X or ⌃X, then ⌘V | Cut and move |
| ⌥⌘V | Move copied files here |
| ⌥⌘C | Copy file paths |
| ⇧⌘X | Move to a folder of your choice |
| ⇧⌘N / ⌃⌘N | Create a folder / create a folder with the selection |
| ⌘Z | Undo a move or rename from the current session |
| ⌘⌫ | Move to the Trash if the location supports it |

## Work with Finder

Turn on **Enable cut and paste in Finder** in Settings and grant Accessibility access. You can then cut files with ⌘X or ⌃X in Finder or DeskFolder and press ⌘V at the destination to move them. This also works between Finder windows. Some Finder views require Automation access to read the items you select when you cut.

If another utility handles Cut in Finder, enable only one at a time. You can also copy with ⌘C and move the files to their destination with ⌥⌘V.

## Check for updates

Choose **Check for Updates…** from the menu bar to see the latest available version and release notes. Click **View Release** to open GitHub, where you can download the update and install it yourself.

DeskFolder checks once a day by default. You can turn this off in Settings. When a background check finds a new version, only the menu text changes. DeskFolder won’t interrupt you with a pop-up or install updates automatically. It fetches public release information from the GitHub API and compares versions on your Mac. It doesn’t send filenames, paths, or your installed version.
