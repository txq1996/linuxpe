#!/bin/bash
# 前台启动 QEMU（配合 agent 的后台任务使用，不要自行 detach）
# 用法: run-qemu.sh <arch> [内存MB] [ssh端口] [超时秒]
set -e
ARCH=${1:-x86_64}
MEM=${2:-3072}
PORT=${3:-2223}
SECS=${4:-240}
IMG=${IMG:-$HOME/oe2/usb-$ARCH.img}
LOG="/tmp/ser-$ARCH.log"
rm -f "$LOG"

case "$ARCH" in
  x86_64)
    cp /usr/share/OVMF/OVMF_VARS_4M.fd /tmp/VARS-$ARCH.fd
    timeout "$SECS" qemu-system-x86_64 -m "$MEM" -smp 2 -machine q35 -cpu max \
      -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
      -drive if=pflash,format=raw,file=/tmp/VARS-$ARCH.fd \
      -device qemu-xhci,id=xhci \
      -drive id=u,file="$IMG",format=raw,if=none \
      -device usb-storage,drive=u,bus=xhci.0 \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG"
    ;;
  aarch64)
    # 注意: -cpu max 会让 AAVMF 卡在 banner，必须用 cortex-a72 之类具体型号
    cp /usr/share/AAVMF/AAVMF_VARS.fd /tmp/VARS-$ARCH.fd
    timeout "$SECS" qemu-system-aarch64 -m "$MEM" -smp 4 -machine virt -cpu cortex-a72 \
      -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd \
      -drive if=pflash,format=raw,file=/tmp/VARS-$ARCH.fd \
      -device virtio-gpu-pci \
      -drive id=u,file="$IMG",format=raw,if=none \
      -device virtio-blk-pci,drive=u \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG"
    ;;
  loongarch64)
    timeout "$SECS" qemu-system-loongarch64 -m "$MEM" -smp 2 -machine virt \
      -device qemu-xhci,id=xhci \
      -drive id=u,file="$IMG",format=raw,if=none \
      -device usb-storage,drive=u,bus=xhci.0 \
      -netdev user,id=n0,hostfwd=tcp::$PORT-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial "file:$LOG"
    ;;
esac
echo "qemu 结束 ($ARCH)"
