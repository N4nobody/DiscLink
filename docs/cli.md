# 命令行工具

[← 回到首页](../README.md) · 中文 | [English](cli.en.md)

先在项目文件夹里运行 `swift build` 编译，程序在 `.build/debug/udfdisc`。不带参数运行会列出全部命令。

```bash
.build/debug/udfdisc drives
.build/debug/udfdisc info drive:1
.build/debug/udfdisc ls drive:1 /
.build/debug/udfdisc put drive:1 ~/Desktop/文件.pdf /文件.pdf
.build/debug/udfdisc rename drive:1 /文件.pdf 合同.pdf
.build/debug/udfdisc check drive:1
.build/debug/udfdisc eject drive:1
```

把空白盘格式化成 Windows“类似于 USB 闪存驱动器”的格式（光驱要加 `--yes` 确认；`--erase` 会清空用过的可擦写盘）；目标是还不存在的镜像时会新建它，`--size` 是容量（MB）：

```bash
.build/debug/udfdisc format drive:1 照片备份 --yes
.build/debug/udfdisc format ~/Desktop/测试.iso 测试 --size 700
```

上次写入中断、打不开的盘，加 `--recover` 往回查找之前的文件（只读），或者用 `repair` 修复：

```bash
.build/debug/udfdisc ls --recover drive:1 /
.build/debug/udfdisc get --recover drive:1 /文件.pdf ~/Desktop/文件.pdf
.build/debug/udfdisc repair drive:1
```

目标也可以是镜像文件路径。打开光驱时会先卸载光盘，并独占光驱。
一次性写入盘的镜像要加 `--sequential`（只能在末尾追加），`--link 7` 模拟 CD-R 的链接块。

## 第一次上真光驱前

1. 先用一张**不重要的测试盘**（CD-R/DVD-R 写坏了就只能扔掉）。
2. 在 Windows 上把它格式化成“类似于 USB 闪存驱动器”，放几个文件；也可以用光盘通格式化空白盘，不过真盘上只测过 DVD-R。
3. 在 Mac 上依次运行 `info`、`ls`、`check`，确认能读，再试 `put`。
4. 写完拿回 Windows 确认能正常打开。
