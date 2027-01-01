# 开发与测试

[← 回到首页](../README.md) · 中文 | [English](development.en.md)

## 测试情况

- ✅ 90 项单元测试全部通过；完整测试脚本通过 338 项检查（其中整套单元测试计为 1 项）。端到端测试用镜像文件模拟包写入，每包 16/32 块，以及一次性写入盘，含 CD-R 每次写入后的 7 个链接块；结果用 macOS 自带的 UDF 驱动交叉验证
- ✅ 写入中断（镜像）：把一次小写入停在每一个扇区，打开后都只会是写入前或写入后的状态；大文件写到一半中断、盘尾有读不出的区域、修复时又中断，都能找回之前的文件，修复后可以继续写入，macOS 也能正常挂载
- ✅ 重命名（镜像）：在五种盘型的镜像上改文件和文件夹，内容、编号和修改时间不变；一次性写入盘只追加目录，快写满时要么在写入前拒绝、要么完整写完；macOS 自带的 UDF 驱动能看到新名字
- ✅ 格式化空白盘（镜像和模拟光驱）：七种空白盘都走完了识别、格式化、写入、重新打开的整个流程；用镜像做出来的盘，macOS 自带的 UDF 驱动都能挂载，可擦写的还能由 macOS 写入，再由光盘通读回
- ✅ 格式化真盘（2026-12-26，ASUS SDRW-08V1M-U + 空白 DVD-R）：格式化用了半分多钟，随后写入 44 个文件（含中文名和子文件夹），一致性检查通过，macOS 自带驱动能挂载，读回的内容与原文件完全一致；拿到 Windows 上能正常读写，Windows 写入 1 GB 文件并在弹出时封段后，Mac 仍能接着追加，原有文件不变
- ✅ 真机测试（2026-10-19，LG GP78N 外置刻录机 + Windows 格式化的 DVD-R）：读取、追加文件和文件夹、删除都成功；Mac 写过的盘拿到 Windows 上能正常显示并继续追加，Windows 追加后再拿回 Mac 也能正常读写
- 2026-11-16 发现旧版追加较大目录后，Win7 可能提示格式化：目录地址和目录项标签边界不符合 UDF 要求。当前修正已通过镜像回归、真实目录元数据的离线修复及该 DVD-R 写后回读检查；同日确认，使用同一台 LG GP78N 接回 Win7，读取测试通过
- CD-R（用户反馈，[#1](https://github.com/N4nobody/DiscLink/issues/1)，联想 Ultraslim DVD，macOS 27.2.1）：用光盘通格式化的全新 CD-R 读写正常。Windows 格式化的 CD-R 在 0.1.8 里打不开，因为光驱拒绝了写入参数（5/26/00），而程序没有退回只读。现在会换用光驱的默认参数再试，仍不行就以只读方式打开；已用模拟光驱重现和验证，还没有在那台光驱上确认
- ⚠️ 还没在真机上测过：DVD-R 以外的空白盘格式化；CD-RW / DVD±RW / BD-RE（包写入）、CD-R、DVD+R；“重命名”“取消写入”“非 UDF 光盘交还 macOS”和“修复写入中断的光盘”只在镜像和模拟的光驱上测过

### 真机测试中修过的问题

- 一次性写入盘上，光驱的“已刻录容量”在追加后不更新：改用轨道信息里的“最后刻录地址”找最新的 VAT。
- 读到未刻录的空隙时光驱会长时间重试：找 VAT 时逐个扇区读、限制失败次数；缓存读整组失败时改读单个扇区。
- Windows 只在 16 扇区一组（DVD 的 ECC 块）的最后一个扇区找 VAT：写 VAT 前先补空白扇区对齐。之前没对齐的盘可以用 `udfdisc fix-vat drive:1` 修复。

## 一次性写入盘是怎么写的

光盘上的东西不能改，所以每次操作：先把新文件的数据接在末尾写入，再把改过的目录、文件条目写在后面，最后写一张新的 VAT（“虚拟块号 → 实际位置”的映射表）。读盘时总是找最后一张 VAT，所以旧版本自然被新版本取代。中途出错或取消时会把原来的 VAT 再写一遍，光盘回到操作前的状态，只是浪费了一点空间。

## 编译

图形界面 App（生成 `build/DiscLink.app`，中文系统的访达里显示为“光盘通”，双击即可打开）：

```bash
scripts/build_app.sh
```

要用这个脚本打包，不要直接 `swift run UDFDiscApp`：只装命令行工具时，SwiftPM 会把 SDK 版本记成最低系统版本（14.0），macOS 就会按老程序的兼容模式显示，窗口外框不是液态玻璃。脚本在链接时写入了真实的 SDK 版本。

如果装了 Xcode 但还没同意它的许可协议，脚本会自动改用命令行工具（Command Line Tools）编译。

只编译命令行工具：

```bash
swift build
```

## 图标

蓝底上一张完整的银色光盘，右下角压着一个液态玻璃互通徽章（透明玻璃环 + 蓝色圆 + 双向箭头）。用 Icon Composer 格式分层制作（`Resources/AppIcon.icon`），玻璃环完全透明并开启折射，会让下面的光盘边缘和刻纹发生弯曲（做法参考“地图”App 的图标）。macOS 26 起由系统渲染，并适配浅色、深色、着色、透明几种图标风格；macOS 14–15 用 actool 同时生成的普通图标。没装 Xcode 时，打包脚本退回用整张图（`Resources/AppIcon-1024.png`）。

## 中英文

- 中文系统显示“光盘通”，其他语言的系统显示英文名 DiscLink，界面、错误提示和命令行输出也跟着切换。
- 所有面向用户的文字都写成 `L("中文", "English")`（`UDFKit/Localization.swift`），两种语言放在一起，不需要 Xcode 的字符串目录。
- App 跟随 macOS 为它选定的语言（`en.lproj`、`zh-Hans.lproj`），所以和系统自带的菜单保持一致；命令行工具跟随用户的语言设置。
- 想临时切换：App 用 `open build/DiscLink.app --args -AppleLanguages "(en)"`；命令行用 `UDFDISC_LANG=en` 或 `UDFDISC_LANG=zh`。端到端测试固定用中文运行。

## 测试

```bash
scripts/test.sh
```

先编译，再同时跑单元测试（`swift run udfkit-tests`，加 `1/4` 这样的参数只跑其中一份）和端到端测试。临时文件放在系统临时文件夹，跑完自动删除；想保留就传一个文件夹路径：`scripts/test.sh ~/udf-test`。
单元测试做成了普通的可执行程序，因为 XCTest 和 Swift Testing 都需要完整安装 Xcode，只有命令行工具时用不了。

## 代码结构

| 文件 | 内容 |
|---|---|
| `Sources/CMMC/` | C 写的光驱接口：通过 IOKit 给光驱发 SCSI/MMC 命令 |
| `UDFKit/OpticalDrive.swift` | 光驱：识别盘型、设置写入参数、按包或追加写入 |
| `UDFKit/OpticalDrive+Format.swift` | 识别空白盘，让光驱格式化可擦写盘 |
| `UDFKit/DiscFormat.swift` | 在空白盘上写出 Windows 用的 UDF 初始结构 |
| `UDFKit/SectorDevice.swift` | 扇区设备（镜像文件和光驱共用的接口）、包写入缓存 |
| `UDFKit/Bytes.swift`、`Descriptors.swift` | 字节读写、CRC、描述符标签、文件名编码、时间戳 |
| `UDFKit/Structures.swift`、`SpaceBitmap.swift` | 文件条目、目录条目、空间位图 |
| `UDFKit/UDFVolume.swift` | 挂载：识别分区（物理 / 可备用 / 元数据 / VAT）、地址换算 |
| `UDFKit/UDFVolume+Read.swift` | 读取：目录、文件、路径、导出 |
| `UDFKit/UDFWrite.swift` | 写入可擦写盘：事务、空间分配、目录改写、重命名、删除 |
| `UDFKit/UDFWrite+VAT.swift` | 写入一次性写入盘：追加数据、写新的 VAT |
| `UDFKit/Recovery.swift` | 写入中断的盘：往回找最近一份完整的目录、重新写一份 |
| `UDFKit/Check.swift` | 一致性检查、调试输出 |
| `UDFKit/Localization.swift` | 中英文文字 |
| `UDFKit/DiscName.swift` | Windows 能不能用这个名字，以及建议的名字 |
| `UDFKit/DiscImportPlanner.swift` | 写入前的计划：重名处理、整批清单 |
| `UDFKit/SafeExport.swift` | 导出到 Mac：先放暂存目录，全部读完再一次到位 |
| `UDFKit/UDFVolume+ReadSession.swift` | 追加后读不到新内容时，重新连接光驱并核对 |
| `UDFKit/AutoOpenPolicy.swift` | 决定何时自动打开光驱里的盘 |
| `UDFKit/EntrySort.swift` | 文件列表排序 |
| `Sources/udfdisc/` | 命令行工具 |
| `Sources/UDFDiscApp/` | 图形界面（SwiftUI）：`DiscHome.swift` 是光盘主页，`DiscStage.swift` 是没有打开光盘时的页面，`DiscArt.swift` 画光盘，`DiscFileTable.swift` 是文件列表，`Glass.swift` 是液态玻璃效果和旧系统的退回样式 |
| `scripts/build_app.sh` | 打包成 .app（含图标） |
| `scripts/make_icon.swift`、`Resources/` | 绘制 App 图标：`flat` 画整张图，`layers` 画分层图标的四层：光盘、玻璃环、蓝色圆、箭头（写进 `AppIcon.icon/Assets`）；玻璃和折射参数在 `AppIcon.icon/icon.json` 里 |
| `Tests/UnitTests/` | 单元测试 |
| `scripts/test.sh` | 完整测试 |
