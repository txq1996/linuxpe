#!/bin/bash
# 90 — 用 QEMU 以 UEFI 方式启动 dist/ 下的成品镜像，用于本机验证。
#
# 用法:
#   ./scripts/90-run-qemu.sh [arch] [内存MB] [SSH 转发端口] [超时秒]
#
# QEMU 以普通用户运行即可，不需要 root。
# 默认取 dist/linuxpe-<ver>-usb.img，可用 IMG=<路径> 指定其它镜像。
# QEMU 在前台运行，超时或中断后退出；串口输出记到 /tmp/lp-<arch>.log。
#
# 依赖 OVMF / AAVMF 固件与对应架构的 qemu-system，Ubuntu 下为：
#   sudo apt install ovmf qemu-system-arm qemu-system-misc
source "$(dirname "$0")/lib.sh"

ARCH=${1:-x86_64}
MEM=${2:-3072}
PORT=${3:-2223}
SECS=${4:-240}
IMG=${IMG:-$DIST/linuxpe-${ALPINE_VER}-usb.img}
LOG="/tmp/lp-$ARCH.log"

[ -f "$IMG" ] || die "找不到镜像 $IMG，先执行 05-mk-usb-img.sh 或设置 IMG="
rm -f "$LOG"
mep "$ARCH  镜像 $(basename "$IMG")  内存 ${MEM}M  SSH 端口 $PORT"

case "$ARCH" in
  x86_64)
    FW=/usr/share/OVMF/OVMF_CODE_4M.fd
    [ -f "$FW" ] || FW=/usr/share/OVMF/OVMF_CODE.fd
    [ -f "$FW" ] || die "找不到 OVMF 固件（Ubuntu: apt install ovmf）"
    cp "$(dirname "$FW")/OVMF_VARS_4M.fd" /tmp/VARS-$ARCH.fd 2>/dev/null \
        || cp "$(dirname "$FW")/OVMF_VARS.fd" /tmp/VARS-$ARCH.fd 2>/dev/null || true
    timeout "$SECS" qemu-system-x86_64 -m "$MEM" -smp 2 -machine q35 -cpu max \
      -drive if=pflash,format=raw,readonly=on,file="$FW" \
      -drive if=pflash,format=raw,file=/tmp/VARS-$ARCH.fd \
      -device qemu-xhci,id=xhci \
      -drive id=u,file="$IMG",format=raw,if=none \
      -device usb-storage,drive=u,bus=xhci.0 \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG" || true
    ;;
  aarch64)
    FW=/usr/share/AAVMF/AAVMF_CODE.fd
    [ -f "$FW" ] || die "找不到 AAVMF 固件（Ubuntu: apt install aavmf）"
    cp /usr/share/AAVMF/AAVMF_VARS.fd /tmp/VARS-$ARCH.fd
    # -cpu max 会让 AAVMF 停在版本横幅，必须用具体型号
    timeout "$SECS" qemu-system-aarch64 -m "$MEM" -smp 4 -machine virt -cpu cortex-a72 \
      -drive if=pflash,format=raw,readonly=on,file="$FW" \
      -drive if=pflash,format=raw,file=/tmp/VARS-$ARCH.fd \
      -device virtio-gpu-pci \
      -drive id=u,file="$IMG",format=raw,if=none \
      -device virtio-blk-pci,drive=u \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG" || true
    ;;
  loongarch64)
    # 该架构目前没有可用的开源 UEFI 固件，改用 -kernel 直载内核与 initrd。
    # QEMU 的 loongarch virt 不提供 ACPI 表，需屏蔽 i8042 探测（见
    # docs/troubleshooting.md 第 6 条）；也因此该机型枚举不到 PCI 网卡。
    K="$OUT/loongarch64/kernel"
    I="$OUT/loongarch64/initrd.img"
    [ -f "$K" ] && [ -f "$I" ] || die "缺少 $K 或 $I，先完成 01/02 构建"
    timeout "$SECS" qemu-system-loongarch64 -m "$MEM" -smp 2 -machine virt \
      -kernel "$K" -initrd "$I" \
      -append "console=ttyS0,115200n8 loglevel=7 linuxpe.mode=console initcall_blacklist=i8042_init" \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG" || true
    ;;
  *)
    die "未知架构 $ARCH（可用: $ARCHES）"
    ;;
esac

ok "QEMU 退出（$ARCH），串口日志 $LOG"
