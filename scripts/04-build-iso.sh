#!/bin/bash
# 04 — 生成 ISO9660 光盘镜像（UEFI 引导，El Torito）
#
# 用法:
#   sudo ./scripts/04-build-iso.sh x86_64        # 单架构
#   sudo ./scripts/04-build-iso.sh all           # 三架构合一的 ISO（多个引导目录项）
#
# 说明:
#   ISO 里 /grub.cfg 与 /<arch>/ 都在光盘文件系统上，GRUB 直接读，
#   所以 EFI 必须带 iso9660 模块（03-build-grub.sh 已包含）。
#   -isohybrid-gpt-basdat 让同一个 ISO 也能直接 dd 到 U 盘启动。
source "$(dirname "$0")/lib.sh"

need_root
WHAT=${1:-all}
mkdir -p "$DIST"

# El Torito 以 platform id 区分架构：x86_64 = 0xEF，aarch64 = 0xAA，loongarch64 复用 0xEF
platform_for() {
    case "$1" in
        aarch64) echo 0xaa ;;
        *)       echo 0xef ;;
    esac
}

TREE=$(mktemp -d /tmp/lp-iso.XXXXXX)
trap 'rm -rf "$TREE"' EXIT

ROOT="$TREE/root"
mkdir -p "$ROOT/EFI/BOOT" "$ROOT/boot"

# 做一个小 FAT 镜像当 El Torito 引导项（必须放在 ISO 树内，-e 的路径相对树根）
make_efi_img() {
    local arch=$1
    local efi; efi=$(efi_name_for "$arch")
    local out="$ROOT/boot/efi-$arch.img"
    [ -f "$OUT/EFI/BOOT/$efi" ] || die "缺少 $OUT/EFI/BOOT/$efi"

    rm -f "$out"; truncate -s 16M "$out"
    mkfs.vfat -F16 -n LINUXPE "$out" >/dev/null 2>&1 \
        || mkfs.vfat -F12 -n LINUXPE "$out" >/dev/null 2>&1 \
        || die "无法创建 El Torito 引导用 FAT 镜像"

    MTOOLS_SKIP_CHECK=1 mmd -i "$out" ::/EFI ::/EFI/BOOT
    MTOOLS_SKIP_CHECK=1 mcopy -i "$out" "$OUT/EFI/BOOT/$efi" "::/EFI/BOOT/$efi"
    [ "$arch" = loongarch64 ] && \
        MTOOLS_SKIP_CHECK=1 mcopy -i "$out" "$OUT/EFI/BOOT/$efi" "::/EFI/BOOT/BOOTLOONGARCH.EFI"
    echo "boot/efi-$arch.img"
}

if [ "$WHAT" = all ]; then LIST=$ARCHES; else LIST=$WHAT; fi

mep "准备 ISO 目录树: $LIST"
ELT=()
idx=0
for a in $LIST; do
    [ -f "$OUT/$a/kernel" ] || die "缺少 $OUT/$a/kernel（先跑 01/02）"
    mkdir -p "$ROOT/$a"
    cp "$OUT/$a/kernel" "$OUT/$a/initrd.img" "$ROOT/$a/"
    cp "$OUT/EFI/BOOT/$(efi_name_for "$a")" "$ROOT/EFI/BOOT/"

    IMG=$(make_efi_img "$a")
    [ $idx -gt 0 ] && ELT+=(-eltorito-alt-boot)
    ELT+=(-eltorito-platform "$(platform_for "$a")" -e "$IMG" -no-emul-boot)
    idx=$((idx + 1))
done
cp "$OUT/grub.cfg" "$ROOT/grub.cfg"
cp -a "$OUT/grub" "$ROOT/"

if [ "$WHAT" = all ]; then
    ISO="$DIST/linuxpe-${ALPINE_VER}-all.iso"
else
    ISO="$DIST/linuxpe-${ALPINE_VER}-${WHAT}.iso"
fi

mep "生成 $(basename "$ISO")"
rm -f "$ISO"
if ! xorriso -as mkisofs \
        -o "$ISO" -V LINUXPE -R -J -joliet-long \
        "${ELT[@]}" -isohybrid-gpt-basdat "$ROOT" > /tmp/lp-iso.log 2>&1; then
    warn "isohybrid 模式失败，退回纯 ISO"
    tail -3 /tmp/lp-iso.log
    rm -f "$ISO"
    xorriso -as mkisofs -o "$ISO" -V LINUXPE -R -J -joliet-long \
        "${ELT[@]}" "$ROOT" > /tmp/lp-iso.log 2>&1 || { tail -5 /tmp/lp-iso.log; die "ISO 生成失败"; }
fi

chown "${SUDO_USER:-root}": "$ISO" 2>/dev/null || true
ok "$(du -h "$ISO" | cut -f1)  $(basename "$ISO")  引导项 $idx 个"
