# Command-line tool

[← Back to the front page](../README.en.md) · [中文](cli.md) | English

Run `swift build` in the project folder first; the tool is then at `.build/debug/udfdisc`. Run it without arguments for the full list of commands.

```bash
.build/debug/udfdisc drives
.build/debug/udfdisc info drive:1
.build/debug/udfdisc ls drive:1 /
.build/debug/udfdisc put drive:1 ~/Desktop/file.pdf /file.pdf
.build/debug/udfdisc rename drive:1 /file.pdf contract.pdf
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

## Before using a real drive

1. Use an **unimportant test disc** first (a CD-R/DVD-R that goes wrong can only be thrown away).
2. Format it in Windows as “Like a USB flash drive” and put a few files on it. DiscLink can format a blank disc too, but on real hardware only DVD-R has been tested.
3. On the Mac, run `info`, `ls` and `check` to make sure it reads correctly, then try `put`.
4. Take the disc back to Windows and make sure everything opens.
