# 测试记录

环境：WSL2 Ubuntu 26.04（x86_64 宿主），QEMU、OVMF / AAVMF 固件。
被测物：`linuxpe-3.24.4-all.iso` 与 `linuxpe-3.24.4-usb.img`。

## 验证矩阵

| # | 架构 | 介质 | 固件 | 结果 |
|---|---|---|---|---|
| 1 | x86_64 | USB（usb-storage） | OVMF 4M | 通过 |
| 2 | x86_64 | ISO（El Torito 0xEF） | OVMF 4M | 通过 |
| 3 | aarch64 | USB（virtio-blk） | AAVMF | 通过 |
| 4 | aarch64 | ISO（El Torito 0xAA） | AAVMF | 通过 |
| 5 | loongarch64 | `-kernel` 直载 | — | 启动到登录界面 |
| 6 | loongarch64 | ISO/USB | 无可用开源固件 | 未测 |

## 逐项结果

### x86_64（USB / ISO）

```
[live] arch=x86_64  kernel=6.18.62-0-lts
[live] 网卡: eth0 lo
[live] 磁盘: ram0…ram15 sda sr0
[live] 根文件系统已复制到内存，切换中...
[live] 可以移除介质

linux login: root (automatic login)
────────────────────────────────────────────────────
 主机    linux
 系统    Alpine Linux 3.24.4   x86_64
 内核    6.18.62-0-lts
 平台    QEMU Standard PC (Q35 + ICH9, 2009)
 CPU     …  (2 核)
 内存    0.5 GiB / 2.8 GiB    根文件系统 tmpfs
 磁盘    sda 640M / sda1 / sr0
 网络    eth0 UP 10.0.2.15/24    默认网关 10.0.2.2
 SSH     已启动    ssh root@10.0.2.15
linux:~#
```

SSH 复核（`sshpass -p root ssh root@…`）：

```
登录成功: root@linux  shell=bash
根挂载: tmpfs
df -h / → tmpfs 1.4G 265.7M 已用
```

### aarch64（USB / ISO）

```
[live] arch=aarch64  kernel=6.18.62-0-lts
Welcome to Alpine Linux 3.24
Kernel 6.18.62-0-lts on aarch64 (/dev/ttyAMA0)
```

SSH 复核：`eth0 UP 10.0.2.15/24`，`/` 为 tmpfs，`bash` 为登录 shell。

### loongarch64（-kernel）

```
[live] arch=loongarch64  kernel=6.18.62-0-lts
[live] 根文件系统已复制到内存，切换中...
Welcome to Alpine Linux 3.24
Kernel 6.18.62-0-lts on loongarch64 (/dev/ttyS0)
```

`sshd` 启动成功，但 QEMU 的 loongarch virt 无 ACPI 表，PCI 无法枚举，
因此没有网卡设备，SSH 无法在模拟环境验证。内核、init、rootfs、服务编排均已验证。

## 语言与引导界面

| 项 | 验证方式 | 结果 |
|---|---|---|
| GRUB 菜单 | 串口截图 | 全英文，`linuxpe (Alpine Linux) - x86_64 - run in RAM` 等 5 项正常显示 |
| init 输出 | 串口日志 | `[linuxpe] net: eth0 lo` / `disks: ... sda sr0` 全英文 |
| 控制台登录面板 | QEMU `screendump` 截图 | 全英文，无乱码、无方框、无缺字；`Host / OS / Kernel / Platform / CPU / Memory / Uptime / Disks / Network / SSH` 齐全 |
| 自动登录 | 控制台截图 | `linux login: root (automatic login)`，提示符 `linux:~#`（bash） |
| SSH 中文 | 建中文文件名 + 输出生僻字 | `中文文件名测试.txt` 正确列出，`龘靐齉` 正常输出 |
| SSH locale | `bash -lc 'echo $LANG'` | `zh_CN.UTF-8` |

控制台刻意不做中文：内核 512 字形上限，实测 65536 字形被 `EINVAL` 拒绝，硬做只能覆盖常用字，
反而造成"部分字变方框"的误导。详见 `docs/troubleshooting.md` 第 11 条。

## 未覆盖


| 项 | 原因 | 影响 |
|---|---|---|
| Hyper-V 实机 | 本机无 Hyper-V | 已按 VMBus → 子设备顺序修好驱动加载，需实机复核键盘 |
| 真机 3A5000/3A6000 | 无硬件 | 引导链与内核由 QEMU 部分验证，UEFI 段需上机 |
| 真机鲲鹏/飞腾 | 无硬件 | aarch64 用户空间已完整验证，固件段需上机 |
| Secure Boot | 无签名密钥 | 必须关闭 Secure Boot |
| PXE / Legacy BIOS | 阶段五内容 | 未实现 |

## 复现测试的命令

```bash
# x86_64 从 USB 镜像启动
qemu-system-x86_64 -m 3072 -smp 2 -machine q35 -cpu max \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -drive if=pflash,format=raw,file=/tmp/VARS.fd \
  -device qemu-xhci,id=xhci \
  -drive id=u,file=linuxpe-3.24.4-usb.img,format=raw,if=none \
  -device usb-storage,drive=u,bus=xhci.0 \
  -netdev user,id=n0,hostfwd=tcp::2260-:22 -device virtio-net-pci,netdev=n0 \
  -display none -serial file:/tmp/ser.log

# x86_64 从 ISO 启动：把上面两条 USB 参数换成 -cdrom xxx.iso

# aarch64 从 ISO 启动（注意 -cpu cortex-a72，不能用 max）
qemu-system-aarch64 -m 3072 -smp 4 -machine virt -cpu cortex-a72 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd \
  -drive if=pflash,format=raw,file=/tmp/VAA.fd \
  -device virtio-gpu-pci \
  -device virtio-scsi-pci,id=scsi0 \
  -drive id=cd,file=linuxpe-3.24.4-all.iso,format=raw,if=none,media=cdrom \
  -device scsi-cd,drive=cd,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp::2261-:22 -device virtio-net-pci,netdev=n0 \
  -display none -serial file:/tmp/seraa.log
```
