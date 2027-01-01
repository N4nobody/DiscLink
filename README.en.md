<div align="center">

<img src="docs/images/icon.webp" width="132" alt="DiscLink's icon: a silver disc with blue two-way arrows at its lower right">

# DiscLink 光盘通

**Use Windows discs on your Mac like a USB drive**

Discs formatted in Windows as “Like a USB flash drive” are read-only on a Mac.<br>With DiscLink you just drop files onto them, and they keep working in Windows.

<a href="https://github.com/N4nobody/DiscLink/releases/latest"><img src="https://img.shields.io/github/v/release/N4nobody/DiscLink?label=release&color=0A84FF" alt="release"></a> <a href="https://github.com/N4nobody/DiscLink/releases"><img src="https://img.shields.io/github/downloads/N4nobody/DiscLink/total?label=downloads&color=5E5CE6" alt="downloads"></a> <img src="https://img.shields.io/badge/macOS-14_or_later-555" alt="macOS 14 or later"> <img src="https://img.shields.io/badge/chip-Apple_silicon-555" alt="Apple silicon"> <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-34C759" alt="GPL-3.0"></a>

### [⬇︎ Download the latest version](https://github.com/N4nobody/DiscLink/releases/latest)

[User guide](docs/guide.en.md) · [Supported discs](#supported-discs) · [FAQ](#faq) · [中文](README.md)

<br>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/demo-en-dark.webp"><img src="docs/images/demo-en-light.webp" width="100%" alt="Demo: a blank disc is inserted and formatted, then files are dropped onto it"></picture>

<sub>Insert a blank disc → format it → drop files. Recorded with a simulated drive; writing is sped up.</sub>

</div>

## Why

When you put files on a blank disc in Windows and choose “Like a USB flash drive”, you can add and delete files on it at any time, much like on a USB drive. On a Mac, the Finder can **open these discs but not change them**.

DiscLink talks to the optical drive directly and adds the missing half:

| | Finder | DiscLink |
|---|:---:|:---:|
| Open, preview and copy files off the disc | ✅ | ✅ |
| Add, replace, rename and delete files | — | ✅ |
| Format a blank disc this way | — | ✅ |
| Find earlier files after an interrupted write | — | ✅ |

## What it does

<table>
<tr>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/home-en-dark.webp"><img src="docs/images/home-en-light.webp" width="100%" alt="An open disc: the disc, its free space and the buttons on top, the files below"></picture>
<h4>Insert a disc and it opens</h4>
The ring shows how full it is. Press Space to preview a file, drag it to the Finder to copy it off, or sort, search, rename and create folders.
</td>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/write-en-dark.webp"><img src="docs/images/write-en-light.webp" width="100%" alt="Writing 8 items, with progress, size and time left"></picture>
<h4>Drop files to write them</h4>
You see the progress and the time left, and everything is read back to verify it. Replace, keep both or skip files with the same name. Names that don't work on Windows are pointed out first, and you can cancel halfway.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/blank-en-dark.webp"><img src="docs/images/blank-en-light.webp" width="100%" alt="This Disc Is Blank, with a Format button"></picture>
<h4>Start from a blank disc</h4>
Click Format and give it a name; you don't need a Windows PC first. Windows reads and writes the result normally.
</td>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/recover-en-dark.webp"><img src="docs/images/recover-en-light.webp" width="100%" alt="The Last Write Did Not Finish, with a button to find the earlier files"></picture>
<h4>Get files back after a power cut</h4>
A write-once disc may not open after an interrupted write. DiscLink finds the files from before it, so you can export them or repair the disc.
</td>
</tr>
</table>

It also checks discs for errors, comes in English and Chinese, supports light and dark mode and Liquid Glass on macOS 26, and includes a [command-line tool](docs/cli.en.md). It never connects to the internet and collects no data.

## Download and install

You need a Mac with **Apple silicon**, **macOS 14 or later**, and an optical drive that can burn discs.

1. Download `DiscLink.zip` from [Releases](https://github.com/N4nobody/DiscLink/releases/latest), unzip it and drag `DiscLink.app` into your Applications folder.
2. macOS blocks the app the first time, because it isn't notarized by Apple (it is only signed locally):
   - **macOS 15 or later**: double-click it once and click Done in the message. Then open System Settings › Privacy & Security, scroll down to DiscLink and click Open Anyway.
   - **macOS 14**: right-click the app, choose Open, then click Open in the dialog.
3. Connect your drive and insert a disc.

To build it yourself, see [Development and testing](docs/development.en.md#building).

## Supported discs

| Disc | Read | Write | Format when blank | Tested with real discs |
|---|:---:|:---:|:---:|---|
| **DVD-R** | ✅ | ✅ | ✅ | ✅ Written back and forth with Windows |
| CD-R | ✅ | ✅ | ✅ | ⚠️ A user formatted one on a Mac and could read and write it; discs formatted in Windows are still being confirmed |
| DVD+R | ✅ | ✅ | ✅ | ⚠️ Not yet, only with disc images and a simulated drive |
| CD-RW, DVD-RW, DVD+RW, BD-RE | ✅ | ✅ | ✅ | ⚠️ Not yet, only with disc images and a simulated drive |
| DVD-RAM | ✅ | ✅ | ✅ | ⚠️ Not yet; formatting hasn't been simulated either |
| BD-R, CD-R with UDF 1.50, UDF 2.50/2.60 | ✅ | — | — | ⚠️ Not yet |
| Finalized discs | ✅ | — | — | Can be read but no longer written |
| Ordinary data discs, audio CDs, video discs | — | — | — | Left to the Finder, which opens them as usual |

> [!IMPORTANT]
> We have only tested DiscLink ourselves with DVD-R discs in two drives. Try it with a disc you can spare first, and keep a backup of important files.

**Write-once discs** (CD-R, DVD-R, DVD+R) can only be added to: replacing a file writes a new version and deleting only hides it, so the space never comes back. Windows works the same way. On **rewritable discs**, deleting frees the space.

## FAQ

<details>
<summary><b>Why isn't the disc in the Finder while the app is open?</b></summary>
<br>

Writing needs exclusive use of the drive, so macOS lets go of the disc for the time being. Choose File › Close Disc (⇧⌘W) or quit the app, and it's back in the Finder a few seconds later.

</details>

<details>
<summary><b>What if the power fails or the drive is unplugged during a write?</b></summary>
<br>

Insert the disc again. If it opens, all is well. If not, click “Find the Earlier Files”, export what matters, then click “Repair Disc”. Files that weren't finished have to be added again. See [Discs with an interrupted write](docs/guide.en.md#discs-with-an-interrupted-write).

Repairing has only been tested with disc images and a simulated drive, not yet on a disc that really lost power.

</details>

<details>
<summary><b>How long does formatting take?</b></summary>
<br>

A little over half a minute for the DVD-R we tested. For rewritable discs the drive has to go over the whole disc first, which can take from a quarter of an hour to an hour and can't be stopped.

</details>

<details>
<summary><b>Can I wipe a used rewritable disc and start over?</b></summary>
<br>

Yes, on the command line with `udfdisc format --erase`; see [Command-line tool](docs/cli.en.md). To prevent accidents, the app only offers to format blank discs.

</details>

<details>
<summary><b>Can I try it without a drive?</b></summary>
<br>

Yes. Drop a UDF disc image (ISO) into the window and use it like a real disc. The command-line tool can also create a new image.

</details>

## Documentation

- [User guide](docs/guide.en.md): every feature, keyboard shortcuts, and what to do after an interrupted write
- [Command-line tool](docs/cli.en.md): how to use `udfdisc`, with examples
- [Development and testing](docs/development.en.md): test status, building, how writing works, code layout

## Feedback

If you have a CD-R, DVD+R or rewritable disc to spare, help with testing is very welcome. Whether it worked or not, please [open an issue](https://github.com/N4nobody/DiscLink/issues) with the drive's model, the kind of disc, your macOS version and what the app said.

## License

Copyright © 2026–2027 N4nobody. Released under the [GPL-3.0](LICENSE) or, at your option, any later version of the GPL.

You may use, change and pass on DiscLink freely, and even charge for it. Whoever distributes it or a modified version must provide the source code under the same license. It comes without any warranty.

Version 0.1.9 and earlier were released under the MIT license, which still applies to them.
