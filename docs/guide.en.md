# User guide

[← Back to the front page](../README.en.md) · [中文](guide.md) | English

## Opening and closing

- A disc in a drive opens automatically, whether it was already there when the app starts or you insert it while the app is running. After “Close Disc” it stays closed until you insert another disc (or eject and reinsert it).
- The menu in the middle (in the toolbar with a disc open, above the title on the start page) shows which drive or image is in use. Click it to switch to another drive, or to open a disc image with “Open Disc Image…”. While no disc is open you can also drop an image into the window (an image path given on the command line takes priority).
- While the app has a disc open it holds the drive exclusively, so the disc doesn't appear in the Finder. To use it there, choose “Close Disc” (⇧⌘W) or quit the app; macOS then mounts it again.
- Eject: the Eject button next to the disc, the drive menu, or File › Eject Disc (⌘E). With no disc in the drive, click Open Tray.

## Formatting a blank disc

Insert a blank disc and the window says “This Disc Is Blank”. Click “Format…”, give the disc a name and confirm. The disc opens as soon as it's ready: add files to it, or go on using it in Windows.

- **Write-once discs** (CD-R, DVD-R, DVD+R): quick, but each disc can be formatted only once, and it is ruined if the drive is disconnected midway.
- **Rewritable discs** (CD-RW, DVD-RW, DVD+RW, DVD-RAM, BD-RE): the drive has to go over the whole disc first, which can take from a quarter of an hour to an hour and can't be stopped. If it fails you can try again.
- Discs that already hold something don't get the Format button. To wipe a used rewritable disc, use `format --erase` on the command line.

On real hardware this has only been tested with a DVD-R; the other kinds have only been tested with disc images and simulated drives, see [Test status](development.en.md#test-status).

## Browsing and previewing

- The top of the window is your disc. The blue part of its ring is the space in use (orange when the disc is nearly full), and next to it are the name, the kind of disc and the free space, or the reason why it can't be written. Hover over the kind of disc to see what it allows. In a folder, or when you scroll down, this shrinks to a strip to make room for your files; click the small disc to go back to the top level.
- Double-click a folder to open it; the path above the list takes you back up. Double-click a file, or select it and press Space, to preview it without exporting it first. Previews are temporary read-only copies that are deleted when you quit; changes to them never reach the disc.
- Sorting: click a column header (Name, Kind, Size, Date Modified), click again to reverse. Folders stay on top, names sort naturally (“file2” before “file10”), and your choice is remembered.
- Finding files: type in the field at the top right (⌘F) to show only the items in the current folder whose names contain that text. Subfolders aren't searched.
- The bottom shows the number of items. Select files and Quick Look, Export, Rename and Delete appear there.

## Copying to the disc

- Drag files or folders from the Finder into the window to copy them into the current folder, or use “Add Files”. The space for the whole batch is worked out before writing begins, and everything written is read back and verified.
- For matching filenames, choose Replace, Keep Both or Skip; Keep Both previews the new name, such as “Report 2.docx”. Matching folders can be merged, with a separate choice for conflicting files inside. A choice can apply to later conflicts of the same type.
- While writing, the disc turns and its ring shows the progress; next to it you see how much has been written and about how long is left. The window can't be closed and the app can't be quit until it has finished.
- Writing can be cancelled: the item being written won't appear on the disc, and items finished before it stay. On write-once discs, what was already recorded can't be reclaimed and takes up some space.
- Don't cut the power or unplug the drive while writing; to stop, use Cancel. If it does happen, see [Discs with an interrupted write](#discs-with-an-interrupted-write).
- If the app says further writes are disabled, close and reopen the disc and check the files you just added before adding anything again.

## Renaming, and names on Windows

- Select a file or folder and press Return, or click Rename at the bottom, to change its name right in the list. As in the Finder, you can also click the name of the selected item and wait a moment. Return confirms, Esc gives up. At first only the part before the extension is selected.
- This works on write-once discs too: only the folder's list of names is recorded again at the end, not the contents, so even a very large file takes little space to rename.
- Some names work on a Mac but not on Windows: those with `\ / : * ? " < > |` or a line break, those that end with a period or a space, and `CON`, `PRN`, `AUX`, `NUL`, `COM1` to `COM9` and `LPT1` to `LPT9`, also with an extension. You can't use them when you rename something or create a folder; DiscLink suggests a similar name.
- When files you add have such names, they are listed before anything is written. You can rename them as they are added or keep the names. Only the names on the disc change, not your originals.
- For names that are already on a disc, and names in the same folder that differ only in upper and lower case, choose More › Check Disc.

## Copying to the Mac

- Drag files or folders from the list into a Finder window or onto the desktop, or use “Export”. You can select several at once. While you drag files out, the bottom bar shows the progress and lets you stop.
- Files only appear at the destination once they have been read completely. A read error or a cancelled export never leaves half a file behind or damages files you already have.

## Checking and repairing

- More › Check Disc compares the folders and the space records of the whole disc.
- More › Repair Current Folder Compatibility… rewrites a folder layout written by an old version (0.1.1 or earlier) without changing any file contents. Export a backup first; it repairs only the current folder and stops before writing if there isn't enough space.
- Known observation: the first refresh after one physical-disc repair reported a damaged file entry, while independent readback, checks after reopening, and the Win7 reading test all passed. The cause is not yet established. If this occurs, quit and reopen the disc and run Check Disc; do not repeat the repair solely because of this message.

## Discs with an interrupted write

If the power fails, the drive is unplugged or the app quits unexpectedly during a write, a write-once disc (CD-R, DVD-R, DVD+R) is left with an unfinished file table and may no longer open. The files written before that are usually still there, and you can get them back in two steps:

1. **Find the Earlier Files** searches backwards from the end of the disc for the last complete file table and shows the files as they were then, ready to preview and export. This only reads the disc and never changes it. The more data was written before the interruption, the longer it takes; you can cancel at any time. After a small interrupted write the disc opens right away and doesn't need this step.
2. **Repair Disc** records the file table again at the end of the disc, so it opens normally and you can keep adding to it. It takes very little space and doesn't change any existing file. Export important files to your Mac first.

Files from the unfinished write can't be recovered; add them again after the repair. If the drive reports that the disc can't be written any more, you can export the files but not repair the disc. This hasn't been tried on a disc that really lost power yet, see [Test status](development.en.md#test-status).

## Keyboard shortcuts

| Action | Keys | Action | Keys |
|---|---|---|---|
| Quick Look | Space or ⌘Y | Add files | ⇧⌘A |
| Open | ⌘↓ | New folder | ⇧⌘N |
| Enclosing folder | ⌘↑ | Export | ⇧⌘E |
| Find by name | Type its first letters | Delete | ⌘⌫ |
| Refresh | ⌘R | Eject disc | ⌘E |
| Find | ⌘F | Close disc | ⇧⌘W |
| Rename | Return (opens on a disc that can't be written) | | |
