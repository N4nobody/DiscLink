#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Full test run without a drive:
#   1. unit tests (swift run udfkit-tests)
#   2. end-to-end: images formatted by macOS's own newfs_udf, written by udfdisc while
#      simulating packet writing (CD-RW/DVD±RW) and write-once discs (CD-R/DVD-R), then
#      checked with fsck_udf, our own checker, and by mounting them with macOS.
# Usage: scripts/test.sh [work dir]   (default: a temporary folder, deleted afterwards)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# If Xcode is installed but its license hasn't been accepted yet, fall back to the Command Line Tools.
if ! xcrun --show-sdk-version >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# Default to failure: macOS Bash can report $? as zero after a nounset error in an EXIT trap.
test_status=1
if [ $# -ge 1 ]; then
    W="$1"; mkdir -p "$W"
else
    W="$(mktemp -d)"
    trap 'rm -rf "$W"; exit "$test_status"' EXIT
fi
cd "$W"
B="$ROOT/.build/debug/udfdisc"
export UDFDISC_LANG=zh   # the checks below look for Chinese output

pass=0; failn=0
ok()  { echo "  ✓ $*"; pass=$((pass+1)); }
bad() { echo "  ✗ $*"; failn=$((failn+1)); }
t()      { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }      # must succeed
t_fail() { local d=$1; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi; }      # must fail
same()   { cmp -s "$1" "$2"; }

echo "== 编译"
(cd "$ROOT" && swift build)

# Groups of tests that don't depend on each other run at the same time, each in a folder and
# subshell of its own. Their output is shown in order afterwards.
groups=()
group() {  # name, commands...
    local name=$1; shift
    groups+=("$name")
    mkdir -p "$name"
    ln -sfn ../src "$name/src"
    rm -f "$name/result"
    (cd "$name"; pass=0; failn=0; "$@"; echo "$pass $failn" > result) > "$name/log" 2>&1 &
}
finish_groups() {
    wait
    local g p f
    for g in "${groups[@]}"; do
        cat "$g/log"
        if read -r p f < "$g/result" 2>/dev/null; then pass=$((pass + p)); failn=$((failn + f)); else bad "“$g”组中途退出"; fi
    done
}

unit_tests() {  # in four parts side by side
    echo "== 单元测试"
    local n parts=()
    for n in 1 2 3 4; do (cd "$ROOT" && exec .build/debug/udfkit-tests "$n/4") > "part$n" 2>&1 & parts+=($!); done
    local good=1
    for n in "${parts[@]}"; do wait "$n" || good=0; done
    sed 's/^/  /' part1 part2 part3 part4
    if [ "$good" = 1 ]; then ok "单元测试全部通过"; else bad "单元测试有失败"; fi
}

# Test data: tiny (stored inside the file entry), medium, large, Chinese names, a folder of 122 files.
mkdir -p "src/资料/子文件夹"
echo "hello" > src/tiny.txt
echo "changed" > src/tiny2.txt
head -c 150000 /dev/urandom > src/medium.bin
head -c 25000000 /dev/urandom > src/large.bin
echo "中文内容" > "src/资料/说明 文档.txt"
head -c 70000 /dev/urandom > "src/资料/子文件夹/photo.jpg"
for i in $(seq 1 120); do echo "$i" > "src/资料/子文件夹/file_$i.txt"; done

# MARK: image helpers

format_image() {  # name, size MB, newfs_udf args...
    local name=$1 mb=$2; shift 2
    rm -f "$name.img"; mkfile -n "${mb}m" "$name.img"
    local dev
    dev=$(diskutil image attach --noMount "$name.img" 2>/dev/null | awk '{print $1}' | head -1)
    /sbin/newfs_udf -b 2048 "$@" "$dev" | sed -nE 's/.*last written block address: ([0-9]+).*/\1/p'
    diskutil eject "$dev" >/dev/null
}

# A fresh write-once disc: format, then cut the image down to what was recorded.
format_write_once() {  # name, size MB
    local last
    last=$(format_image "$1" "$2" -r 2.01 -m blk -t wo -v "$1")
    python3 -c "import os,sys; os.truncate(sys.argv[1], (int(sys.argv[2]) + 1) * 2048)" "$1.img" "$last"
}

DEV=""; MP=""
mount_image() {  # image [readonly]
    DEV=""; MP=""
    local out
    out=$(diskutil image attach ${2:+-readOnly} "$1" 2>&1) || return 1
    DEV=$(echo "$out" | awk '{print $1}' | head -1)
    MP=$(mount | grep -F "$DEV on" | sed -E 's/.* on (.*) \(udf.*/\1/' || true)
    [ -n "$MP" ] && [ -d "$MP" ]
}

# diskutil returns before the disk-image helper has written everything back to the file.
unmount_image() {  # image
    diskutil eject "$DEV" >/dev/null
    local path; path="$(pwd)/$1"
    for _ in $(seq 1 50); do hdiutil info | grep -qF "$path" || break; sleep 0.2; done
    sleep 1
}

check_fs() {  # image: fsck_udf where it understands the layout, plus our own checker
    if /sbin/fsck_udf -n "$1" >fsck.log 2>&1; then ok "fsck_udf 检查通过"
    elif grep -q "Unknown partition type" fsck.log; then echo "  - fsck_udf 不支持这种分区，只用自带检查"
    else bad "fsck_udf 报错：$(tail -3 fsck.log | tr '\n' ' ')"; fi
    if "$B" check "$1" >check.log 2>&1; then ok "自带一致性检查通过"
    else bad "一致性检查：$(grep 问题 check.log | head -3 | tr '\n' ' ')"; fi
}

read_back() {  # image: compare what we wrote through our own reader
    rm -rf out && mkdir out
    "$B" get "$1" /资料 out/资料 && "$B" get "$1" /large.bin out/large.bin && "$B" get "$1" /tiny.txt out/tiny.txt
    if same out/large.bin src/large.bin && same out/tiny.txt src/tiny2.txt; then ok "读回内容一致"; else bad "读回内容不一致"; fi
    if [ "$(ls out/资料/子文件夹 | wc -l | tr -d ' ')" = "120" ]; then ok "子文件夹剩 120 项"; else bad "子文件夹数量不对"; fi
}

rename_items() {  # image, options...: gives the items the names that the checks below look for
    local img=$1; shift
    t "重命名文件（只改大小写）" "$B" rename "$@" "$img" /LARGE.BIN large.bin
    t "重命名文件夹" "$B" rename "$@" "$img" "/old folder" "资料"
    t "重命名子文件夹里的文件" "$B" rename "$@" "$img" "/资料/子文件夹/file_9.txt" "第 9 个文件 – 名字变长了.txt"
    t_fail "重命名不覆盖同名的" "$B" rename "$@" "$img" /tiny.txt LARGE.bin
    t_fail "不能改成 Windows 不接受的名字" "$B" rename "$@" "$img" /tiny.txt "CON.txt"
    if "$B" ls "$img" / | grep -q "  large.bin$" && ! "$B" ls "$img" / | grep -q "old folder"; then ok "列表里是新名字"; else bad "列表里不是新名字"; fi
}

compare_in_macos() {  # mounted at $MP
    if same "$MP/large.bin" src/large.bin && same "$MP/tiny.txt" src/tiny2.txt; then ok "macOS 挂载后文件一致"; else bad "macOS 挂载后文件不一致"; fi
    if [ ! -e "$MP/资料/子文件夹/file_7.txt" ] && [ -d "$MP/空文件夹" ]; then ok "macOS 看到删除和新文件夹"; else bad "macOS 目录状态不对"; fi
    if same "$MP/资料/子文件夹/第 9 个文件 – 名字变长了.txt" "src/资料/子文件夹/file_9.txt" && [ ! -e "$MP/资料/子文件夹/file_9.txt" ] && [ ! -e "$MP/old folder" ] && ls "$MP" | grep -qx large.bin; then ok "macOS 看到重命名后的名字"; else bad "macOS 看到的名字不对"; fi
    if same "$MP/资料/说明 文档.txt" "src/资料/说明 文档.txt"; then ok "macOS 读中文文件名"; else bad "macOS 中文文件名"; fi
}

# MARK: rewritable discs

rewritable_suite() {  # image, packet size
    local img=$1 pk=$2
    local O=(--packet "$pk" --strict)
    echo "== ${img}（可擦写盘，模拟每包 $pk 块，严格对齐）"
    t "写入小文件（内嵌在文件条目里）" "$B" put "${O[@]}" "$img" src/tiny.txt /tiny.txt
    t "写入 150KB 文件" "$B" put "${O[@]}" "$img" src/medium.bin /medium.bin
    t "写入 25MB 文件" "$B" put "${O[@]}" "$img" src/large.bin /LARGE.BIN
    t "写入含 122 个文件的中文文件夹" "$B" put "${O[@]}" "$img" "src/资料" "/old folder"
    t "新建文件夹" "$B" mkdir "${O[@]}" "$img" /空文件夹
    rename_items "$img" "${O[@]}"
    t_fail "同名文件不覆盖" "$B" put "${O[@]}" "$img" src/tiny.txt /tiny.txt
    t "覆盖文件" "$B" put --overwrite "${O[@]}" "$img" src/tiny2.txt /tiny.txt
    t "删除文件" "$B" rm "${O[@]}" "$img" /medium.bin
    t "删除子文件夹里的文件" "$B" rm "${O[@]}" "$img" "/资料/子文件夹/file_7.txt"
    read_back "$img"
    check_fs "$img"

    if ! mount_image "$img"; then bad "macOS 无法挂载镜像"; return; fi
    compare_in_macos
    if [ -e "$MP/medium.bin" ]; then bad "macOS 仍看到已删除的文件"; else ok "macOS 看不到已删除的文件"; fi
    # Reverse direction: macOS writes, we read, then we keep writing.
    echo "from macOS" > "$MP/mac.txt"; sync
    unmount_image "$img"
    local got=0
    for _ in $(seq 1 30); do   # the image helper can take a few seconds to write back
        "$B" get "$img" /mac.txt out/mac.txt 2>/dev/null && grep -q "from macOS" out/mac.txt && { got=1; break; }
        sleep 0.5
    done
    if [ $got = 1 ]; then ok "读取 macOS 写入的文件"; else bad "读取 macOS 写入的文件"; fi
    t "在 macOS 写过之后继续写入" "$B" put "${O[@]}" "$img" src/tiny.txt /after-mac.txt
    t "删除 macOS 写入的文件" "$B" rm "${O[@]}" "$img" /mac.txt
    check_fs "$img"
}

# The same on discs we formatted ourselves.
format_own() {  # name, size MB, options...
    local name=$1 mb=$2; shift 2
    rm -f "$name.img"
    echo "== ${name}.img（自己格式化）"
    t "格式化" "$B" format "$name.img" "空白盘 $name" --size "$mb" "$@"
    if "$B" info "$name.img" | grep -q "卷名：空白盘 $name"; then ok "卷名正确"; else bad "卷名不对"; fi
    check_fs "$name.img"
    t_fail "不覆盖已有的镜像" "$B" format "$name.img" again --size "$mb"
}

small_disc() {
    echo "== 可擦写盘空间不足"
    format_image small 4 -r 2.01 -v SMALL >/dev/null
    t_fail "空间不足时报错" "$B" put small.img src/large.bin /large.bin
    check_fs small.img
    t "报错后还能继续写" "$B" put small.img src/tiny.txt /t.txt
}

plain_disc()  { format_image plain 200 -r 2.01 -v PLAIN >/dev/null;                         rewritable_suite plain.img 16; }
spar16_disc() { format_image spar16 200 -r 2.01 -m blk -d -p 16 -t ow -v SPAR16 >/dev/null; rewritable_suite spar16.img 16; }
spar32_disc() { format_image spar32 200 -r 2.01 -m blk -d -p 32 -t ow -v SPAR32 >/dev/null; rewritable_suite spar32.img 32; }
r150_disc()   { format_image r150 200 -r 1.50 -m blk -d -p 32 -t ow -v R150 >/dev/null;     rewritable_suite r150.img 32; }
ownplain_disc() { format_own ownplain 200;                   rewritable_suite ownplain.img 16; }
own16_disc()    { format_own own16 200 --packet 16 --strict; rewritable_suite own16.img 16; }
own32_disc()    { format_own own32 200 --packet 32 --strict; rewritable_suite own32.img 32; }

# MARK: write-once discs

write_once_suite() {  # image, link blocks (7 after every write on CD-R; 16 after each flush on DVD-R), alignment
    local img=$1 link=$2 align=${3:-1}
    local O=(--sequential --link "$link" --align "$align")
    if [ "$align" -gt 1 ]; then echo "== ${img}（一次性写入盘，模拟 DVD-R：刷新时补满 $align 扇区一组，再跳过 $link 个链接扇区）"
    else echo "== ${img}（一次性写入盘，模拟 CD-R：每次写入后跳过 $link 个扇区）"; fi
    if "$B" info "$img" | grep -q "写入：不可用"; then ok "不用追加模式打开时不允许写"; else bad "没有拦截写入"; fi
    t "追加小文件" "$B" put "${O[@]}" "$img" src/tiny.txt /tiny.txt
    t "追加 25MB 文件" "$B" put "${O[@]}" "$img" src/large.bin /LARGE.BIN
    t "追加含 122 个文件的中文文件夹" "$B" put "${O[@]}" "$img" "src/资料" "/old folder"
    t "新建文件夹" "$B" mkdir "${O[@]}" "$img" /空文件夹
    rename_items "$img" "${O[@]}"
    t "覆盖文件（写新版本）" "$B" put --overwrite "${O[@]}" "$img" src/tiny2.txt /tiny.txt
    t "删除文件" "$B" rm "${O[@]}" "$img" "/资料/子文件夹/file_7.txt"
    local before after
    before=$(stat -f %z "$img")
    "$B" put "${O[@]}" "$img" src/large.bin /large2.bin >/dev/null 2>&1 || true
    "$B" put "${O[@]}" "$img" src/large.bin /large3.bin >/dev/null 2>&1 || true
    t_fail "空间用完时报错" "$B" put "${O[@]}" "$img" src/large.bin /large4.bin
    after=$(stat -f %z "$img")
    if [ "$after" -ge "$before" ]; then ok "只在末尾追加，从不缩小"; else bad "镜像变小了"; fi
    check_fs "$img"
    read_back "$img"
    if [ "$align" -gt 1 ]; then
        local vat; vat=$("$B" info "${O[@]}" "$img" | sed -nE 's/VAT 位置：扇区 ([0-9]+)/\1/p')
        if [ -n "$vat" ] && [ $(( (vat + 1) % align )) = 0 ]; then ok "VAT 落在 $align 扇区一组的最后一个扇区（Windows 要求）"; else bad "VAT 位置没对齐：$vat"; fi
    fi
    cp "$img" mounted.img
    if mount_image mounted.img readonly; then compare_in_macos; unmount_image mounted.img
    else bad "macOS 无法挂载一次性写入镜像"; fi
}

cdr_disc()  { format_write_once cdr 80;  write_once_suite cdr.img 7; }
dvdr_disc() { format_write_once dvdr 80; write_once_suite dvdr.img 16 16; }
owncdr_disc()  { format_own owncdr 80 --sequential --link 7;              write_once_suite owncdr.img 7; }
owndvdr_disc() { format_own owndvdr 80 --sequential --link 16 --align 16; write_once_suite owndvdr.img 16 16; }

# MARK: interrupted writes

power_cut_suite() {  # image, link blocks, alignment
    local img=$1 link=$2 align=${3:-1} start
    local O=(--sequential --link "$link" --align "$align")
    echo "== ${img}（写大文件写到一半断电，每组 $align 扇区）"
    t "先写入一批文件" "$B" put "${O[@]}" "$img" "src/资料" "/资料"
    t "再写入 150KB 文件" "$B" put "${O[@]}" "$img" src/medium.bin /medium.bin
    start=$(stat -f %z "$img")
    "$B" put "${O[@]}" "$img" src/large.bin /large.bin >/dev/null
    # What is on the disc when the power fails 20 MB into the write.
    python3 -c "import os,sys; os.truncate(sys.argv[1], int(sys.argv[2]))" "$img" $((start + 20 * 1024 * 1024))
    local said; said=$("$B" info "$img" 2>&1 || true)
    if [[ "$said" == *--recover* ]]; then ok "照常打开时说明写入中断"; else bad "没有说明写入中断"; fi
    local before; before=$(stat -f %z "$img")
    rm -rf out && mkdir out
    "$B" get --recover "$img" /medium.bin out/medium.bin; "$B" get --recover "$img" /资料 out/资料
    if same out/medium.bin src/medium.bin && diff -r src/资料 out/资料 >/dev/null; then ok "不修复也能导出之前的文件"; else bad "导出之前的文件"; fi
    if [ "$(stat -f %z "$img")" = "$before" ]; then ok "查找和导出不写盘"; else bad "查找时写了盘"; fi
    t "修复光盘" "$B" repair "${O[@]}" "$img"
    if "$B" ls "$img" / | grep -q large; then bad "没写完的文件不应出现"; else ok "没写完的文件不出现"; fi
    t "修复后继续写入" "$B" put "${O[@]}" "$img" src/tiny.txt /tiny.txt
    check_fs "$img"
    if mount_image "$img" readonly; then
        if same "$MP/medium.bin" src/medium.bin && diff -r src/资料 "$MP/资料" >/dev/null && same "$MP/tiny.txt" src/tiny.txt; then ok "macOS 挂载修复后的盘，文件一致"; else bad "macOS 挂载修复后的盘，文件不一致"; fi
        unmount_image "$img"
    else bad "macOS 无法挂载修复后的盘"; fi
}

cutcd_disc()  { format_write_once cutcd 80;  power_cut_suite cutcd.img 7; }
cutdvd_disc() { format_write_once cutdvd 80; power_cut_suite cutdvd.img 16 16; }

# MARK: read-only layouts

r250_disc() {
    echo "== UDF 2.50"
    format_image r250 200 -r 2.50 -v R250 >/dev/null
    if "$B" info r250.img | grep -q "写入：不可用"; then ok "2.50 只读"; else bad "2.50 未拦截写入"; fi
}

# MARK: run

# Two rounds, so that not too many images are mounted at once.
group unit unit_tests
for d in plain spar16 spar32 r150 small r250 cdr; do group "$d" "${d}_disc"; done
finish_groups
groups=()
for d in ownplain own16 own32 dvdr owncdr owndvdr cutcd cutdvd; do group "$d" "${d}_disc"; done
finish_groups

echo
echo "通过 ${pass}，失败 $failn"
if [ "$failn" = 0 ]; then test_status=0; fi
exit "$test_status"
