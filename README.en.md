# DiscLink (光盘通)

[中文](README.md) | English

Read and write discs on a Mac that were formatted in Windows as **“Like a USB flash drive”** (Windows' Live File System, which is UDF).

macOS can read these discs but can't write to them. DiscLink talks to the optical drive directly, so you can add, delete and replace files on them from your Mac, and keep using the same disc in Windows.

![DiscLink's main window](docs/app-en.png)

## Download

Download `DiscLink.zip` from [GitHub Releases](https://github.com/N4nobody/DiscLink/releases/latest), unzip it and drag `DiscLink.app` into your Applications folder. The current download is for Macs with Apple silicon and requires macOS 14 or later.

The app isn't notarized by Apple (it is only signed locally), so macOS blocks it the first time you open it:

- **macOS 15 or later**: double-click the app once and click Done in the message. Then go to System Settings › Privacy & Security, scroll down to DiscLink and click Open Anyway.
- **macOS 14**: Control-click the app, choose Open, then click Open in the dialog.

## Which discs work

| Disc | Format written by Windows | DiscLink |
|---|---|---|
| CD-RW, DVD-RW, DVD+RW, DVD-RAM, BD-RE | UDF 2.01, sparable or physical partition | Read & write: add, replace, delete; deleting frees the space |
| CD-R, DVD-R, DVD+R (not finalized) | UDF 2.01 + VAT (virtual allocation table) | Read & write, append only: replacing writes a new version, deleting only hides the file, space is not freed (same as in Windows) |
| UDF 2.50/2.60 (metadata partition), UDF 1.50 CD-R, BD-R | — | Read only |
| Blank discs (except BD-R) | — | Can be formatted the way Windows does with “Like a USB flash drive”, see [Formatting a blank disc](#formatting-a-blank-disc) |
| Finalized discs | — | Read only |
| Discs that aren't UDF (ordinary data discs, music CDs…) | — | Left to macOS; use them in the Finder as usual |

On real drives only DVD-R has been tested so far, see [Test status](#test-status). Try an unimportant disc first.

## Using the app

**Opening and closing**

- A disc in a drive opens automatically, whether it was already there when the app starts or you insert it while the app is running. After “Close Disc” it stays closed until you insert another disc (or eject and reinsert it).
- The menu in the middle (in the toolbar with a disc open, above the title on the start page) shows which drive or image is in use. Click it to switch to another drive, or to open a disc image with “Open Disc Image…”. While no disc is open you can also drop an image into the window (an image path given on the command line takes priority).
- While the app has a disc open it holds the drive exclusively, so the disc doesn't appear in the Finder. To use it there, choose “Close Disc” (⇧⌘W) or quit the app; macOS then mounts it again.
- Eject: the Eject button next to the disc, the drive menu, or File › Eject Disc (⌘E). With no disc in the drive, click Open Tray.

#### Formatting a blank disc

Insert a blank disc and the window says “This Disc Is Blank”. Click “Format…”, give the disc a name and confirm. The disc opens as soon as it's ready: add files to it, or go on using it in Windows.

- **Write-once discs** (CD-R, DVD-R, DVD+R): quick, but each disc can be formatted only once, and it is ruined if the drive is disconnected midway.
- **Rewritable discs** (CD-RW, DVD-RW, DVD+RW, DVD-RAM, BD-RE): the drive has to go over the whole disc first, which can take from a quarter of an hour to an hour and can't be stopped. If it fails you can try again.
- Discs that already hold something don't get the Format button. To wipe a used rewritable disc, use `format --erase` on the command line.

On real hardware this has only been tested with a DVD-R; the other kinds have only been tested with disc images and simulated drives, see [Test status](#test-status).

**Browsing and previewing**

- The top of the window is your disc. The blue part of its ring is the space in use (orange when the disc is nearly full), and next to it are the name, the kind of disc and the free space, or the reason why it can't be written. Hover over the kind of disc to see what it allows. In a folder, or when you scroll down, this shrinks to a strip to make room for your files; click the small disc to go back to the top level.
- Double-click a folder to open it; the path above the list takes you back up. Double-click a file, or select it and press Space, to preview it without exporting it first. Previews are temporary read-only copies that are deleted when you quit; changes to them never reach the disc.
- Sorting: click a column header (Name, Kind, Size, Date Modified), click again to reverse. Folders stay on top, names sort naturally (“file2” before “file10”), and your choice is remembered.
- Finding files: type in the field at the top right (⌘F) to show only the items in the current folder whose names contain that text. Subfolders aren't searched.
- The bottom shows the number of items. Select files and Quick Look, Export and Delete appear there.

**Copying to the disc**

- Drag files or folders from the Finder into the window to copy them into the current folder, or use “Add Files”. The space for the whole batch is worked out before writing begins, and everything written is read back and verified.
- For matching filenames, choose Replace, Keep Both or Skip; Keep Both previews the new name, such as “Report 2.docx”. Matching folders can be merged, with a separate choice for conflicting files inside. A choice can apply to later conflicts of the same type.
- While writing, the disc turns and its ring shows the progress; next to it you see how much has been written and about how long is left. The window can't be closed and the app can't be quit until it has finished.
- Writing can be cancelled: the item being written won't appear on the disc, and items finished before it stay. On write-once discs, what was already recorded can't be reclaimed and takes up some space.
- Don't cut the power or unplug the drive while writing; to stop, use Cancel. If it does happen, see [Discs with an interrupted write](#discs-with-an-interrupted-write).
- If the app says further writes are disabled, close and reopen the disc and check the files you just added before adding anything again.

**Copying to the Mac**

- Drag files or folders from the list into a Finder window or onto the desktop, or use “Export”. You can select several at once. While you drag files out, the bottom bar shows the progress and lets you stop.
- Files only appear at the destination once they have been read completely. A read error or a cancelled export never leaves half a file behind or damages files you already have.

**Checking and repairing**

- More › Check Disc compares the folders and the space records of the whole disc.
- More › Repair Current Folder Compatibility… rewrites a folder layout written by an old version (0.1.1 or earlier) without changing any file contents. Export a backup first; it repairs only the current folder and stops before writing if there isn't enough space.
- Known observation: the first refresh after one physical-disc repair reported a damaged file entry, while independent readback, checks after reopening, and the Win7 reading test all passed. The cause is not yet established. If this occurs, quit and reopen the disc and run Check Disc; do not repeat the repair solely because of this message.

#### Discs with an interrupted write

If the power fails, the drive is unplugged or the app quits unexpectedly during a write, a write-once disc (CD-R, DVD-R, DVD+R) is left with an unfinished file table and may no longer open. The files written before that are usually still there, and you can get them back in two steps:

1. **Find the Earlier Files** searches backwards from the end of the disc for the last complete file table and shows the files as they were then, ready to preview and export. This only reads the disc and never changes it. The more data was written before the interruption, the longer it takes; you can cancel at any time. After a small interrupted write the disc opens right away and doesn't need this step.
2. **Repair Disc** records the file table again at the end of the disc, so it opens normally and you can keep adding to it. It takes very little space and doesn't change any existing file. Export important files to your Mac first.

Files from the unfinished write can't be recovered; add them again after the repair. If the drive reports that the disc can't be written any more, you can export the files but not repair the disc. This hasn't been tried on a disc that really lost power yet, see [Test status](#test-status).

**Keyboard shortcuts**

| Action | Keys | Action | Keys |
|---|---|---|---|
| Quick Look | Space or ⌘Y | Add files | ⇧⌘A |
| Open | Return or ⌘↓ | New folder | ⇧⌘N |
| Enclosing folder | ⌘↑ | Export | ⇧⌘E |
| Find by name | Type its first letters | Delete | ⌘⌫ |
| Refresh | ⌘R | Eject disc | ⌘E |
| Find | ⌘F | Close disc | ⇧⌘W |

## Test status

- ✅ All 76 unit tests pass; the full test script passes 261 checks (counting the entire unit suite as one check). End-to-end tests use images simulating packet writing with 16- and 32-block packets, and write-once discs including the 7 link blocks a CD-R drive leaves after every write; results are cross-checked with macOS's own UDF driver
- ✅ Interrupted writes (disc images): a small write was stopped at every single sector, and the disc always opened in the state before or after it. The earlier files were also recovered after stopping large files half way, with unreadable areas at the end of the disc, and when the repair itself was interrupted; repaired discs can be written again and mount in macOS
- ✅ Formatting blank discs (disc images and simulated drives): seven kinds of blank disc went through the whole process of being recognized, formatted, written and opened again. macOS's own UDF driver mounts the formatted images, and what it writes to the rewritable ones reads back correctly in DiscLink
- ✅ Formatting a real disc (2026-12-26, ASUS SDRW-08V1M-U + a blank DVD-R): formatting took a little over half a minute. 44 files, including Chinese names and subfolders, were then written; the consistency check passes, macOS's own driver mounts the disc and reads back exactly what was written. Windows reads and writes the disc normally; after it had added a 1 GB file and closed the session on eject, the Mac could still append, and the earlier files were unchanged
- ✅ Tested on real hardware (2026-10-19, LG GP78N external burner + a DVD-R formatted in Windows): reading, appending files and folders and deleting all work; a disc written on the Mac shows up correctly in Windows and Windows can keep adding to it, and the Mac reads and writes it again afterwards
- A larger directory written by an older version was found on 2026-11-16 to violate UDF directory addressing and tag-boundary requirements; Win7 prompted to format that disc. The current fix passes image regressions, an offline repair of the actual directory metadata, and readback checks after repairing that DVD-R. The repaired disc passed the Win7 reading test the same day with the same LG GP78N drive
- ⚠️ Not yet tested on real hardware: formatting blank discs other than DVD-R, CD-RW / DVD±RW / BD-RE (packet writing), CD-R, DVD+R. Cancelling a write, handing non-UDF discs back to macOS and repairing interrupted discs have only been tested with disc images and simulated drives

### Problems found and fixed on real hardware

- On write-once discs the drive keeps reporting the old recorded capacity after appending, so DiscLink uses the track's Last Recorded Address to find the newest VAT.
- Drives retry for a long time when reading unrecorded gaps: the VAT search reads one sector at a time with a limit on failures, and cached reads fall back to single sectors when a whole block fails.
- Windows only looks for the VAT in the last sector of a 16-sector unit (a DVD ECC block), so DiscLink pads with empty sectors before writing the VAT. Discs written before this fix can be repaired with `udfdisc fix-vat drive:1`.

### How write-once discs are written

Nothing on a write-once disc can be changed, so every operation appends: first the new files' data, then the changed folders and file entries, and finally a new VAT (the table that maps virtual block numbers to their real positions). Readers always use the last VAT, so newer versions replace older ones. If an operation fails or is cancelled half way, the previous VAT is written again, which puts the disc back as it was, at the cost of a little space.

## Command-line tool

```bash
.build/debug/udfdisc drives
.build/debug/udfdisc info drive:1
.build/debug/udfdisc ls drive:1 /
.build/debug/udfdisc put drive:1 ~/Desktop/file.pdf /file.pdf
.build/debug/udfdisc check drive:1
.build/debug/udfdisc eject drive:1
```

Format a blank disc the way Windows does with “Like a USB flash drive” (drives need `--yes` as confirmation; `--erase` wipes a used rewritable disc). If the target is an image that doesn't exist yet, it is created with `--size` megabytes:

```bash
.build/debug/udfdisc format drive:1 Photos --yes
.build/debug/udfdisc format ~/Desktop/test.iso Test --size 700
```

If a disc no longer opens because its last write was interrupted, add `--recover` to search for the earlier files (read only), or repair it with `repair`:

```bash
.build/debug/udfdisc ls --recover drive:1 /
.build/debug/udfdisc get --recover drive:1 /file.pdf ~/Desktop/file.pdf
.build/debug/udfdisc repair drive:1
```

The target can also be the path of a disc image. Opening a drive unmounts the disc and takes the drive exclusively.
Images of write-once discs need `--sequential` (append only); `--link 7` simulates a CD-R's link blocks.

## Building

The app (produces `build/DiscLink.app`, shown as “光盘通” in a Chinese Finder; double-click to open):

```bash
scripts/build_app.sh
```

Use this script rather than `swift run UDFDiscApp`: with only the Command Line Tools installed, SwiftPM records the deployment target as the SDK version (14.0), and macOS then runs the app in compatibility mode with the old window chrome instead of Liquid Glass. The script records the real SDK version at link time.

If Xcode is installed but its license hasn't been accepted yet, the script falls back to the Command Line Tools.

Only the command-line tool:

```bash
swift build
```

## Icon

A complete silver disc on blue with a Liquid Glass badge (a clear glass ring, a blue puck and two-way arrows) over its lower right edge. Built as a layered Icon Composer icon (`Resources/AppIcon.icon`); the clear ring has refraction turned on, so it bends the disc's rim and tracks beneath it (the same technique as the Maps app icon). macOS 26+ renders it and adapts it to the light, dark, tinted and clear icon styles; macOS 14–15 use a regular icon that actool generates alongside. Without Xcode, the build script falls back to a flat picture (`Resources/AppIcon-1024.png`).

## Languages

- The app is called “光盘通” on Chinese systems and “DiscLink” elsewhere; its interface, error messages and command-line output follow.
- Every user-facing string is written as `L("中文", "English")` (`UDFKit/Localization.swift`), keeping both languages side by side without Xcode string catalogs.
- The app follows the language macOS picks for it (`en.lproj`, `zh-Hans.lproj`), so it matches the system-provided menus; the command-line tool follows the user's language settings.
- To switch temporarily: `open build/DiscLink.app --args -AppleLanguages "(en)"` for the app, `UDFDISC_LANG=en` or `UDFDISC_LANG=zh` for the command-line tool. The end-to-end tests always run in Chinese.

## Tests

```bash
scripts/test.sh
```

Runs the unit tests (`swift run udfkit-tests`) and then the end-to-end tests. Temporary files go to the system's temporary folder and are removed afterwards; pass a folder to keep them: `scripts/test.sh ~/udf-test`.
The unit tests are a plain executable because XCTest and Swift Testing need a full Xcode install and aren't available with only the Command Line Tools.

## Code layout

| File | What it does |
|---|---|
| `Sources/CMMC/` | Optical drive access in C: sends SCSI/MMC commands through IOKit |
| `UDFKit/OpticalDrive.swift` | The drive: detects the disc type, sets write parameters, writes by packet or by appending |
| `UDFKit/OpticalDrive+Format.swift` | Recognizing blank discs and having the drive format rewritable ones |
| `UDFKit/DiscFormat.swift` | Writing the initial UDF structures Windows uses to a blank disc |
| `UDFKit/SectorDevice.swift` | Sector devices (the interface shared by images and drives) and the packet-writing cache |
| `UDFKit/Bytes.swift`, `Descriptors.swift` | Byte access, CRC, descriptor tags, file name encoding, timestamps |
| `UDFKit/Structures.swift`, `SpaceBitmap.swift` | File entries, folder entries, the space bitmap |
| `UDFKit/UDFVolume.swift` | Mounting: partitions (physical / sparable / metadata / VAT) and address translation |
| `UDFKit/UDFVolume+Read.swift` | Reading: folders, files, paths, export |
| `UDFKit/UDFWrite.swift` | Writing rewritable discs: transactions, allocation, rewriting folders, deleting |
| `UDFKit/UDFWrite+VAT.swift` | Writing write-once discs: appending data and a new VAT |
| `UDFKit/Recovery.swift` | Discs with an interrupted write: finding the last complete file table and recording it again |
| `UDFKit/Check.swift` | Consistency check and troubleshooting output |
| `UDFKit/Localization.swift` | Chinese / English text |
| `UDFKit/DiscImportPlanner.swift` | Planning a batch before writing: name conflicts and the list of items |
| `UDFKit/SafeExport.swift` | Exporting to the Mac: staged first, put in place once everything was read |
| `UDFKit/UDFVolume+ReadSession.swift` | Reconnecting to the drive and checking the disc when new data can't be read after an append |
| `UDFKit/AutoOpenPolicy.swift` | Deciding when a disc in a drive opens by itself |
| `UDFKit/EntrySort.swift` | Sorting the file list |
| `Sources/udfdisc/` | Command-line tool |
| `Sources/UDFDiscApp/` | The SwiftUI app: `DiscHome.swift` is the page of an open disc, `DiscStage.swift` the one shown without a disc, `DiscArt.swift` draws the disc, `DiscFileTable.swift` is the file list, `Glass.swift` holds the Liquid Glass effects and their fallbacks for older systems |
| `scripts/build_app.sh` | Builds the .app, including the icon |
| `scripts/make_icon.swift`, `Resources/` | Draws the app icon: `flat` draws the single picture, `layers` draws the four layers of the layered icon (disc, glass ring, blue puck, arrows) into `AppIcon.icon/Assets`; the glass and refraction settings are in `AppIcon.icon/icon.json` |
| `Tests/UnitTests/` | Unit tests |
| `scripts/test.sh` | Full test run |

## Before using a real drive

1. Use an **unimportant test disc** first (a CD-R/DVD-R that goes wrong can only be thrown away).
2. Format it in Windows as “Like a USB flash drive” and put a few files on it. DiscLink can format a blank disc too, but on real hardware only DVD-R has been tested.
3. On the Mac, run `info`, `ls` and `check` to make sure it reads correctly, then try `put`.
4. Take the disc back to Windows and make sure everything opens.

## License

[MIT](LICENSE)
