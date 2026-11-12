#!/bin/bash
# 02 — 把整个 rootfs 打成单文件 initrd（全内存运行，无 squashfs）
# 用法: sudo ./scripts/02-build-initrd.sh <arch>
source "$(dirname "$0")/lib.sh"

ARCH=${1:?用法: $0 <arch>}
need_root

R="$WORK/build/$ARCH"
O="$OUT/$ARCH"
[ -d "$R" ] || die "缺少 rootfs，先跑 01-build-rootfs.sh $ARCH"
mkdir -p "$O"

KVER=$(ls "$R/lib/modules" | head -1)
[ -n "$KVER" ] || die "rootfs 里没有内核模块"

mep "$ARCH  内核 $KVER  rootfs $(du -sh "$R" | cut -f1)"

# 内核
KERNEL=$(ls "$R"/boot/vmlinuz* 2>/dev/null | head -1)
[ -n "$KERNEL" ] || die "找不到内核镜像"
cp "$KERNEL" "$O/kernel"

T=$(mktemp -d "/tmp/lp-ird-$ARCH.XXXXXX")
trap 'rm -rf "$T"' EXIT

mep "复制 rootfs 到临时树"
cp -a "$R/." "$T/" 2>/dev/null || true
# /boot 里是内核和 Alpine 自带 initramfs，已经在独立文件里了，不重复塞进内存
rm -rf "$T/boot" "$T/proc" "$T/sys" "$T/dev" "$T/run" "$T/tmp"/* \
       "$T/var/tmp"/* \
       "$T/usr/lib/grub" "$T/usr/share/grub" 2>/dev/null || true
# /var/cache 下只有 fontconfig 的字体缓存值得留：留着进桌面不用现场重扫字体；
# apk 缓存、帮助索引之类全部丢掉。
if [ -d "$T/var/cache" ]; then
    find "$T/var/cache" -mindepth 1 -maxdepth 1 ! -name fontconfig -exec rm -rf {} + 2>/dev/null || true
fi

mkdir -p "$T"/{proc,sys,dev,run,tmp,var/log}
chmod 1777 "$T/tmp"
mknod -m 622 "$T/dev/console" c 5 1 2>/dev/null || true
mknod -m 666 "$T/dev/null"    c 1 3 2>/dev/null || true

cp "$REPO/initramfs/init" "$T/init"
chmod 755 "$T/init"

mep "打包（zstd -$ZSTD_LEVEL）"
(cd "$T" && find . -print0 | cpio --null -o -H newc --quiet) \
    | zstd -"$ZSTD_LEVEL" -T0 -q -o "$O/initrd.img" -f
chown "${SUDO_USER:-root}": "$O/initrd.img" "$O/kernel" 2>/dev/null || true

ok "$ARCH  kernel $(du -h "$O/kernel" | cut -f1)  initrd $(du -h "$O/initrd.img" | cut -f1)  (解包 $(du -sh "$T" | cut -f1))"
