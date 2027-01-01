# Development and testing

[← Back to the front page](../README.en.md) · [中文](development.md) | English

## Test status

- ✅ All 90 unit tests pass; the full test script passes 338 checks (counting the entire unit suite as one check). End-to-end tests use images simulating packet writing with 16- and 32-block packets, and write-once discs including the 7 link blocks a CD-R drive leaves after every write; results are cross-checked with macOS's own UDF driver
- ✅ Interrupted writes (disc images): a small write was stopped at every single sector, and the disc always opened in the state before or after it. The earlier files were also recovered after stopping large files half way, with unreadable areas at the end of the disc, and when the repair itself was interrupted; repaired discs can be written again and mount in macOS
- ✅ Renaming (disc images): files and folders on images of five kinds of disc, with contents, IDs and modification dates unchanged. Write-once discs only get a new copy of the folder's list of names; on a nearly full one, renaming is either refused before the first write or finishes completely. macOS's own UDF driver sees the new names
- ✅ Formatting blank discs (disc images and simulated drives): seven kinds of blank disc went through the whole process of being recognized, formatted, written and opened again. macOS's own UDF driver mounts the formatted images, and what it writes to the rewritable ones reads back correctly in DiscLink
- ✅ Formatting a real disc (2026-12-26, ASUS SDRW-08V1M-U + a blank DVD-R): formatting took a little over half a minute. 44 files, including Chinese names and subfolders, were then written; the consistency check passes, macOS's own driver mounts the disc and reads back exactly what was written. Windows reads and writes the disc normally; after it had added a 1 GB file and closed the session on eject, the Mac could still append, and the earlier files were unchanged
- ✅ Tested on real hardware (2026-10-19, LG GP78N external burner + a DVD-R formatted in Windows): reading, appending files and folders and deleting all work; a disc written on the Mac shows up correctly in Windows and Windows can keep adding to it, and the Mac reads and writes it again afterwards
- A larger directory written by an older version was found on 2026-11-16 to violate UDF directory addressing and tag-boundary requirements; Win7 prompted to format that disc. The current fix passes image regressions, an offline repair of the actual directory metadata, and readback checks after repairing that DVD-R. The repaired disc passed the Win7 reading test the same day with the same LG GP78N drive
- CD-R (reported by a user, [#1](https://github.com/N4nobody/DiscLink/issues/1), Lenovo Ultraslim DVD, macOS 27.2.1): a new CD-R formatted with DiscLink reads and writes normally. One formatted in Windows wouldn't open in 0.1.8, because the drive refused the write parameters (5/26/00) and the app didn't fall back to reading. It now tries again from the drive's default parameters and, if that fails too, opens the disc read-only. This has been reproduced and checked with a simulated drive, but not yet confirmed on that drive
- ⚠️ Not yet tested on real hardware: formatting blank discs other than DVD-R, CD-RW / DVD±RW / BD-RE (packet writing), CD-R, DVD+R. Renaming, cancelling a write, handing non-UDF discs back to macOS and repairing interrupted discs have only been tested with disc images and simulated drives

### Problems found and fixed on real hardware

- On write-once discs the drive keeps reporting the old recorded capacity after appending, so DiscLink uses the track's Last Recorded Address to find the newest VAT.
- Drives retry for a long time when reading unrecorded gaps: the VAT search reads one sector at a time with a limit on failures, and cached reads fall back to single sectors when a whole block fails.
- Windows only looks for the VAT in the last sector of a 16-sector unit (a DVD ECC block), so DiscLink pads with empty sectors before writing the VAT. Discs written before this fix can be repaired with `udfdisc fix-vat drive:1`.

## How write-once discs are written

Nothing on a write-once disc can be changed, so every operation appends: first the new files' data, then the changed folders and file entries, and finally a new VAT (the table that maps virtual block numbers to their real positions). Readers always use the last VAT, so newer versions replace older ones. If an operation fails or is cancelled half way, the previous VAT is written again, which puts the disc back as it was, at the cost of a little space.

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

Builds everything, then runs the unit tests (`swift run udfkit-tests`; an argument such as `1/4` runs only that part) alongside the end-to-end tests. Temporary files go to the system's temporary folder and are removed afterwards; pass a folder to keep them: `scripts/test.sh ~/udf-test`.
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
| `UDFKit/UDFWrite.swift` | Writing rewritable discs: transactions, allocation, rewriting folders, renaming, deleting |
| `UDFKit/UDFWrite+VAT.swift` | Writing write-once discs: appending data and a new VAT |
| `UDFKit/Recovery.swift` | Discs with an interrupted write: finding the last complete file table and recording it again |
| `UDFKit/Check.swift` | Consistency check and troubleshooting output |
| `UDFKit/Localization.swift` | Chinese / English text |
| `UDFKit/DiscName.swift` | Whether a name works on Windows, and a suggestion if it doesn't |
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
