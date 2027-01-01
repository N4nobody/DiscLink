<div align="center">

<img src="docs/images/icon.webp" width="132" alt="光盘通的图标：一张银色光盘，右下角是蓝色双向箭头">

# 光盘通 DiscLink

**在 Mac 上，像用 U 盘一样读写 Windows 光盘**

Windows 用“类似于 USB 闪存驱动器”格式化的光盘，在 Mac 上也能直接拖文件进去。<br>拿回 Windows，照样能读，还能接着写。

<a href="https://github.com/N4nobody/DiscLink/releases/latest"><img src="https://img.shields.io/github/v/release/N4nobody/DiscLink?label=%E6%9C%80%E6%96%B0%E7%89%88&color=0A84FF" alt="最新版"></a> <a href="https://github.com/N4nobody/DiscLink/releases"><img src="https://img.shields.io/github/downloads/N4nobody/DiscLink/total?label=%E4%B8%8B%E8%BD%BD&color=5E5CE6" alt="下载"></a> <img src="https://img.shields.io/badge/macOS-14_%E6%88%96%E6%9B%B4%E6%96%B0-555" alt="macOS 14 或更新"> <img src="https://img.shields.io/badge/%E8%8A%AF%E7%89%87-Apple_%E8%8A%AF%E7%89%87-555" alt="Apple 芯片"> <a href="LICENSE"><img src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-GPL--3.0-34C759" alt="GPL-3.0"></a>

### [⬇︎ 下载最新版](https://github.com/N4nobody/DiscLink/releases/latest)

[使用说明](docs/guide.md) · [支持哪些光盘](#支持哪些光盘) · [常见问题](#常见问题) · [English](README.en.md)

<br>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/demo-zh-dark.webp"><img src="docs/images/demo-zh-light.webp" width="100%" alt="演示：放入空白光盘，格式化，再把文件拖进去写入"></picture>

<sub>放入空白盘 → 格式化 → 拖入文件。画面用模拟光驱录制，写入过程加快了。</sub>

</div>

## 为什么需要它

在 Windows 上往空白光盘放文件时，选“类似于 USB 闪存驱动器”，这张盘就能随时增删文件，用起来和 U 盘差不多。可是拿到 Mac 上，访达**只能看，不能改**。

光盘通直接和光驱通信，把缺的这一半补上：

| | 访达 | 光盘通 |
|---|:---:|:---:|
| 打开、预览、拷出文件 | ✅ | ✅ |
| 添加、替换、重命名、删除文件 | — | ✅ |
| 把空白盘格式化成这种格式 | — | ✅ |
| 写入中断后，找回之前的文件 | — | ✅ |

## 能做什么

<table>
<tr>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/home-zh-dark.webp"><img src="docs/images/home-zh-light.webp" width="100%" alt="打开的光盘：上方是光盘、剩余空间和按钮，下方是文件列表"></picture>
<h4>放进光盘就打开</h4>
外圈显示用了多少空间。按空格直接预览文件，拖到访达就是拷出，也可以排序、查找、重命名、新建文件夹。
</td>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/write-zh-dark.webp"><img src="docs/images/write-zh-light.webp" width="100%" alt="正在写入 8 项，显示进度、大小和剩余时间"></picture>
<h4>拖进去就写入</h4>
显示进度和剩余时间，写完自动读回校验。遇到同名文件可以替换、保留两者或跳过，名字在 Windows 上不能用会先提醒，中途也能取消。
</td>
</tr>
<tr>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/blank-zh-dark.webp"><img src="docs/images/blank-zh-light.webp" width="100%" alt="这是一张空白盘，下方是格式化按钮"></picture>
<h4>空白盘也能直接用</h4>
点“格式化”，起个名字就行，不用先找一台 Windows 电脑。做出来的盘 Windows 能正常读写。
</td>
<td width="50%" valign="top">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/recover-zh-dark.webp"><img src="docs/images/recover-zh-light.webp" width="100%" alt="上次写入没有完成，可以查找之前的文件"></picture>
<h4>写到一半断电，文件还能找回</h4>
一次性写入盘写入中断后可能打不开。光盘通能往回找到之前的文件，导出或修复光盘。
</td>
</tr>
</table>

还有：光盘检查、中英文界面、浅色和深色外观、macOS 26 的液态玻璃，以及一个[命令行工具](docs/cli.md)。程序不联网，也不收集任何数据。

## 下载和安装

需要 **Apple 芯片**的 Mac、**macOS 14 或更新版本**，以及一台能刻录的光驱。

1. 在 [Releases](https://github.com/N4nobody/DiscLink/releases/latest) 下载 `DiscLink.zip`，解压后把 `DiscLink.app` 拖进“应用程序”文件夹。
2. 第一次打开会被 macOS 拦下，因为程序没有经过 Apple 公证（只做了本机签名）：
   - **macOS 15 或更新**：先双击打开一次，在提示里点“完成”；再到“系统设置 › 隐私与安全性”，拉到下面找到 DiscLink，点“仍要打开”。
   - **macOS 14**：在程序上点右键选“打开”，再在对话框里点“打开”。
3. 插上光驱，放进光盘。

想自己编译，看[开发与测试](docs/development.md#编译)。

## 支持哪些光盘

| 光盘 | 读 | 写 | 格式化空白盘 | 真盘测试 |
|---|:---:|:---:|:---:|---|
| **DVD-R** | ✅ | ✅ | ✅ | ✅ 已和 Windows 来回读写 |
| CD-R | ✅ | ✅ | ✅ | ⚠️ 有用户在 Mac 上格式化并读写正常；Windows 格式化的还在确认 |
| DVD+R | ✅ | ✅ | ✅ | ⚠️ 还没有，只用镜像和模拟光驱测过 |
| CD-RW、DVD-RW、DVD+RW、BD-RE | ✅ | ✅ | ✅ | ⚠️ 还没有，只用镜像和模拟光驱测过 |
| DVD-RAM | ✅ | ✅ | ✅ | ⚠️ 还没有，格式化也没有模拟测试过 |
| BD-R、UDF 1.50 的 CD-R、UDF 2.50/2.60 | ✅ | — | — | ⚠️ 还没有 |
| 已封盘的盘 | ✅ | — | — | 只能读，不能再写 |
| 普通数据盘、音乐 CD、影碟 | — | — | — | 不处理，交还给访达照常使用 |

> [!IMPORTANT]
> 我们自己只在两台光驱上用 DVD-R 测过。第一次使用请先拿不重要的盘试，重要的文件留好备份。

**一次性写入盘**（CD-R、DVD-R、DVD+R）只能往后追加：替换是写一份新版本，删除只是不再显示，空间都不会回来，在 Windows 上也是这样。重命名不用重写文件，再大的文件也只占很少的空间。**可擦写盘**删除后空间可以再用。

## 常见问题

<details>
<summary><b>程序开着时，为什么访达里看不到这张盘？</b></summary>
<br>

要写入就必须独占光驱，所以 macOS 会暂时把它让出来。选“文件 › 关闭光盘”（⇧⌘W）或退出程序，几秒后光盘就会回到访达。

</details>

<details>
<summary><b>写入时断电或拔了线怎么办？</b></summary>
<br>

重新放入光盘。能直接打开就没事；打不开时，点“查找之前的文件”，先把重要的文件导出，再点“修复光盘”。没写完的那批文件需要重新添加。详见[写入中断的盘](docs/guide.md#写入中断的盘)。

修复功能只用镜像和模拟光驱测过，还没有在真正断过电的光盘上试过。

</details>

<details>
<summary><b>格式化要多久？</b></summary>
<br>

DVD-R 实测半分多钟。可擦写盘要由光驱先处理整张盘，可能要十几分钟到一小时，中途不能停。

</details>

<details>
<summary><b>用过的可擦写盘，能清空重来吗？</b></summary>
<br>

可以用命令行：`udfdisc format --erase`，见[命令行工具](docs/cli.md)。为了避免误删，程序界面里只对空白盘显示“格式化”。

</details>

<details>
<summary><b>没有光驱，能先试试吗？</b></summary>
<br>

可以。把 UDF 格式的光盘镜像（ISO）拖进窗口，操作和真光盘一样；也能用命令行新建一个镜像。

</details>

## 文档

- [使用说明](docs/guide.md)：所有功能、快捷键、写入中断后怎么处理
- [命令行工具](docs/cli.md)：`udfdisc` 的用法和示例
- [开发与测试](docs/development.md)：测试情况、编译、写入原理、代码结构

## 反馈

手上有 CD-R、DVD+R 或可擦写盘的话，很欢迎帮忙测试。成功或失败都可以[告诉我](https://github.com/N4nobody/DiscLink/issues)，请写上光驱型号、光盘类型、macOS 版本，以及程序给出的提示。

## 许可证

Copyright © 2026–2027 N4nobody，以 [GPL-3.0](LICENSE) 或更高版本的 GPL 许可证发布。

可以自由使用、修改和分发，也可以收费；但分发它或修改过的版本时，必须以同样的许可证提供源代码。程序不提供任何担保。

0.1.9 及更早的版本以 MIT 许可证发布，那些版本仍按 MIT 使用。
