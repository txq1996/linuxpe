#!/bin/bash
# 05 — 组装可直写的 U 盘镜像（GPT + 单个 FAT32 ESP）
#
# 用法:
#   sudo ./scripts/05-mk-usb-img.sh [大小] [arch...]
#   sudo ./scripts/05-mk-usb-img.sh 512M      # 指定镜像大小，需大于内容体积
#
# 产物在 dist/ 下：linuxpe-<ver>-usb.img（稀疏文件，实际占用≈内容大小）。
# 是否再压一层 zstd 由调用方决定；实测收益约 4%（initrd 本身已是 zstd），
# 仅在网络传输场景有意义。
source "$(dirname "$0")/lib.sh"

need_root
SIZE=${1:-640M}; shift || true   # 与 Makefile 的 SIZE 默认值保持一致
ARCHS=${*:-$ARCHES}

IMG="$DIST/linuxpe-${ALPINE_VER}-usb.img"
mkdir -p "$DIST"

NEED=$(du -sm "$OUT/EFI" "$OUT/grub.cfg" "$OUT/grub" $(for a in $ARCHS; do echo "$OUT/$a"; done) 2>/dev/null | awk '{s+=$1} END{print s}')
mep "内容约 ${NEED}M，镜像大小 $SIZE"

rm -f "$IMG"
truncate -s "$SIZE" "$IMG"
sgdisk --clear --new=1:2048:0 --typecode=1:ef00 --change-name=1:LINUXPE "$IMG" >/dev/null 2>&1

LD=$(losetup -Pf --show "$IMG")
mkfs.vfat -F32 -n LINUXPE "${LD}p1" >/dev/null 2>&1
mkdir -p /mnt/lp-usb
mount "${LD}p1" /mnt/lp-usb

cp -r "$OUT/EFI" /mnt/lp-usb/
cp "$OUT/grub.cfg" /mnt/lp-usb/
cp -r "$OUT/grub" /mnt/lp-usb/
for a in $ARCHS; do cp -r "$OUT/$a" /mnt/lp-usb/; done
sync

echo "--- 镜像内容 ---"
find /mnt/lp-usb -type f -printf '%10s  %p\n' | sed 's|/mnt/lp-usb||' | sort -k2
echo "占用 $(du -sh /mnt/lp-usb | cut -f1) / 镜像表观 $(du -h --apparent-size "$IMG" | cut -f1) 实际 $(du -h "$IMG" | cut -f1)"

umount /mnt/lp-usb
losetup -d "$LD"
chown "${SUDO_USER:-root}": "$IMG" 2>/dev/null || true
chmod 664 "$IMG"
ok "$IMG"
