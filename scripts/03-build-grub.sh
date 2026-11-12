#!/bin/bash
# 03 — 生成单文件 GRUB EFI（三架构各一个）
#
# 原理：grub-mkimage 是「打包器」，与目标架构无关。用 x86_64 rootfs 里的
#      grub-mkimage，配上目标架构的模块目录，就能直接产出 arm64 / loongarch64
#      的 EFI，不需要 qemu 跑另一种架构的工具链。
#
# 用法: sudo ./scripts/03-build-grub.sh [arch...]
source "$(dirname "$0")/lib.sh"

need_root
ARCHS=${*:-$ARCHES}
HOSTR="$WORK/build/x86_64"          # 提供 grub-mkimage 二进制
[ -x "$HOSTR/usr/bin/grub-mkimage" ] || die "缺少 grub-mkimage，先跑 01-build-rootfs.sh x86_64"

# 引导链需要的模块。iso9660/udf 是为了从 ISO 启动时能读光盘文件系统。
CANDS="normal configfile search search_fs_file search_fs_uuid search_label
       fat iso9660 udf part_gpt part_msdos part_apple
       linux initrd echo test ls cat reboot halt sleep
       serial terminal all_video gfxterm gfxmenu font gfxterm_background png efi_gop
       efifwsetup"

mkdir -p "$OUT/EFI/BOOT"

for ARCH in $ARCHS; do
    TARGET=$(target_for "$ARCH") || die "未知架构 $ARCH"
    EFI=$(efi_name_for "$ARCH")
    MODDIR="$WORK/build/$ARCH/usr/lib/grub/$TARGET"
    [ -d "$MODDIR" ] || die "缺少模块目录 $MODDIR（先跑 01-build-rootfs.sh $ARCH）"

    STAGE="$HOSTR/tmp/lp-grub"
    rm -rf "$STAGE"; mkdir -p "$STAGE"
    cp -a "$MODDIR" "$STAGE/"
    cp "$REPO/boot/embed.cfg" "$HOSTR/tmp/lp-embed.cfg"

    MODS=""
    for m in $CANDS; do
        [ -f "$MODDIR/$m.mod" ] && MODS="$MODS $m"
    done

    mep "$ARCH  target=$TARGET  模块 $(echo $MODS | wc -w) 个"
    chroot "$HOSTR" grub-mkimage -O "$TARGET" -o "/tmp/$EFI" \
        -p /EFI/BOOT -c /tmp/lp-embed.cfg -d "/tmp/lp-grub/$TARGET" $MODS

    cp "$HOSTR/tmp/$EFI" "$OUT/EFI/BOOT/$EFI"
    # 部分固件只认不带 64 的名字
    [ "$ARCH" = loongarch64 ] && cp "$OUT/EFI/BOOT/$EFI" "$OUT/EFI/BOOT/BOOTLOONGARCH.EFI"

    rm -rf "$STAGE" "$HOSTR/tmp/lp-embed.cfg" "$HOSTR/tmp/$EFI"
    ok "$EFI  $(file -b "$OUT/EFI/BOOT/$EFI" | cut -d, -f1-2)  $(du -h "$OUT/EFI/BOOT/$EFI" | cut -f1)"
done

chown -R "${SUDO_USER:-root}": "$OUT/EFI" 2>/dev/null || true
cp "$REPO/boot/grub.cfg" "$OUT/grub.cfg"

# --- 菜单主题：字体 + theme.txt 放到介质根目录的 /grub 下 -------------------
# grub.cfg 里用 loadfont /grub/fonts/unicode.pf2 和 set theme=... 引用；
# unicode.pf2 来自 rootfs 里的 grub 包（运行期不需要它，只在引导菜单用）。
mkdir -p "$OUT/grub/fonts" "$OUT/grub/themes/linuxpe"
cp "$HOSTR/usr/share/grub/unicode.pf2" "$OUT/grub/fonts/unicode.pf2"
cp "$REPO/boot/theme/theme.txt"        "$OUT/grub/themes/linuxpe/theme.txt"
chown -R "${SUDO_USER:-root}": "$OUT/grub.cfg" "$OUT/grub" 2>/dev/null || true
