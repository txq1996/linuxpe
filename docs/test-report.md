# 测试记录

环境：WSL2 Ubuntu 26.04（x86_64 宿主），QEMU + OVMF / AAVMF 固件。
被测物：`linuxpe-<ver>-all.iso` 与 `linuxpe-<ver>-usb.img`（构建于 Alpine 3.24.4）。

## 验证矩阵

| # | 架构 | 介质 | 固件 | 结果 |
|---|---|---|---|---|
| 1 | x86_64 | USB（usb-storage） | OVMF 4M | 通过 |
| 2 | x86_64 | ISO（El Torito 0xEF） | OVMF 4M | 通过 |
| 3 | aarch64 | USB（virtio-blk） | AAVMF | 通过 |
| 4 | aarch64 | ISO（El Torito 0xAA） | AAVMF | 通过 |
| 5 | loongarch64 | `-kernel` 直载 | — | 启动至登录界面 |
| 6 | loongarch64 | ISO / USB | 无可用开源固件 | 未测 |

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

SSH 复核：`eth0 UP 10.0.2.15/24`，`/` 为 tmpfs，登录 shell 为 `bash`。

### loongarch64（-kernel）

```
[live] arch=loongarch64  kernel=6.18.62-0-lts
[live] 根文件系统已复制到内存，切换中...
Welcome to Alpine Linux 3.24
Kernel 6.18.62-0-lts on loongarch64 (/dev/ttyS0)
```

`sshd` 启动成功，但 QEMU 的 loongarch virt 无 ACPI 表，PCI 无法枚举，因此不存在网卡设备，
SSH 无法在模拟环境中验证。内核、init、rootfs 与服务编排均已验证。

## 语言与引导界面

| 项 | 验证方式 | 结果 |
|---|---|---|
| GRUB 菜单 | 串口截图 | 全英文，Desktop / Command Line / Boot from local disk / BIOS Setup / Reboot / Power off 共 6 项正常显示 |
| init 输出 | 串口日志 | `[linuxpe] net: eth0 lo` / `disks: ... sda sr0` 全英文 |
| 控制台登录面板 | QEMU `screendump` 截图 | 全英文，无乱码、无方框、无缺字；Host / OS / Kernel / Platform / CPU / Memory / Uptime / Disks / Network / SSH 各字段齐全 |
| 自动登录 | 控制台截图 | `linux login: root (automatic login)`，提示符 `linux:~#`（bash） |
| SSH 中文 | 创建中文文件名并输出生僻字 | `中文文件名测试.txt` 正确列出，`龘靐齉` 正常输出 |
| SSH locale | `bash -lc 'echo $LANG'` | `zh_CN.UTF-8` |

控制台不提供中文：内核 512 字形上限，实测 65536 字形被 `EINVAL` 拒绝，强行实现只能覆盖
常用字，反而造成部分汉字显示为方框。详见 `docs/troubleshooting.md` 第 11 条。

## 图形界面的中文（GUI=1 DESKTOP=xfce，x86_64）

被测物：`linuxpe-<ver>-x86_64.iso`（GUI=1 DESKTOP=xfce，OVMF + El Torito，1280×800）。
验证时间：2026-11-12，WSL2 Ubuntu 26.04 + QEMU。

| 项 | 验证方式 | 结果 |
|---|---|---|
| 字体 | `fc-list :lang=zh` | `NotoSansCJK-Regular.ttc`：Noto Sans CJK SC / TC / JP / KR / HK 与 **Noto Sans Mono CJK SC** 等 10 个字面（Bold / Serif 的 ttc 已裁剪） |
| 字体族名 | `fc-match 'sans:lang=zh-cn'` / `'monospace:lang=zh-cn'` | 分别命中 `Noto Sans CJK SC` / `Noto Sans Mono CJK SC`（后者依赖 `/etc/fonts/local.conf` 的别名） |
| 等宽对齐 | 终端输出中文文件名，逐字检查列宽 | `中文文件名测试.txt` / `文件夹A` / `文档B` 汉字各占 2 格，字符间距正常（改用 0.602 em 的 DejaVu Mono 时会被拉宽半格） |
| gettext 链路 | chroot 内 `LANG=zh_CN.UTF-8 xfconf-query --help` | 输出「用法：/ 帮助选项：/ 应用程序选项：」；未设置 LANG 时输出英文 |
| 面板 | `screendump` 截图 | 左上角「所有应用程序」，时钟 `2026 11 12 13:59`（北京时间，非 UTC） |
| 应用菜单 | 点开面板菜单截图 | 运行程序… / 终端模拟器 / 文件管理器 / 设置 / 系统 / 附件 / 关于 Xfce / 注销，全部中文 |
| Thunar | 截图 | 菜单「文件(F) 编辑(E) 视图(V) 转到(G) 书签(B) 帮助(H)」、状态栏「51 个文件夹 \| 可用空间：1.0 GiB」 |
| 终端 | 截图 | 标题「中文显示测试」，菜单「文件(F) 编辑(E) 视图(V) 终端(T) 标签(A) 帮助(H)」，正文中文与 `ls` 输出对齐正常 |
| 缺字检查 | 逐张截图目视 | 无方框、无空白、无乱码 |
| 终端 shell | 从面板菜单启动「终端模拟器」，`ps -eo args` | 运行 `bash`（会话 `SHELL=/bin/bash`）；修改前为 busybox `sh` |
| 终端字体 | `terminalrc` = `Monospace 10` + 截图 | 落到 Noto Sans Mono CJK SC 10，与界面同族同字号；`ls -l` 列对齐 |
| 菜单精简 | 点开应用菜单 | 仅保留 运行程序… / 终端模拟器 / 文件管理器 / 设置 / 系统 / 附件 / 关于 Xfce / 注销，邮件阅读器与网络浏览器已移除 |
| 电池（无电池） | QEMU（无 ACPI 电池）截图 + `xfconf-query` | 面板 `plugin-ids` 仅 1–5，右侧不出现电池图标 |
| 电池（有电池） | 以模拟 `/sys/class/power_supply` 运行 `sysinfo` | `Battery 87% discharging, 100% full`（两块电池以逗号连接）；无电池时整行不打印 |
| 时钟字号 | 从 ISO 启动后以 `PIL` 计算截图墨迹包围盒 | `digital-time-font = Sans 11`：时钟 111×11 px；同屏菜单汉字 10 pt 为 86×14 px。未设置该键时为 84×8 px。改为 14 pt 实测 139×14，与菜单等高 |
| 体积 | `du` | 字体 19.5 M + 翻译 2.2 M（解包），zstd -19 后 12 M；initrd 201 M / ISO 235 M（含 nano / btop / ncdu / ripgrep） |

翻译裁剪后 `/usr/share/locale` 仅保留 `zh_CN`（824 K）、`zh_TW`（812 K）、`zh_HK`（580 K）。

## 未覆盖项

| 项 | 原因 | 影响 |
|---|---|---|
| Hyper-V 实机 | 本机无 Hyper-V 环境 | 已按 VMBus → 子设备顺序修正驱动加载，键盘行为需实机复核 |
| 真机 3A5000 / 3A6000 | 无硬件 | 引导链与内核经 QEMU 部分验证，UEFI 段需实机验证 |
| 真机鲲鹏 / 飞腾 | 无硬件 | aarch64 用户空间已完整验证，固件段需实机验证 |
| Secure Boot | 无签名密钥 | 须关闭 Secure Boot |
| PXE / Legacy BIOS | 未实现 | 当前仅支持 UEFI 引导 |
| 带电池真机（笔记本）的面板电池图标 | 无硬件，QEMU 不提供 ACPI 电池 | 逻辑两端均已验证：无电池时不挂载插件、`sysinfo` 电池行以模拟 sysfs 验证；图标在真机上的具体表现需实测 |
| 长时间空闲下的电源行为 | 需静置 30 分钟以上观察 | 已按三层关闭（内核 `consoleblank=0`、X `xset -dpms`、xfce4-power-manager 配置），未做长时实测 |

## 复现测试的命令

```bash
# x86_64 从 USB 镜像启动
qemu-system-x86_64 -m 3072 -smp 2 -machine q35 -cpu max \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -drive if=pflash,format=raw,file=/tmp/VARS.fd \
  -device qemu-xhci,id=xhci \
  -drive id=u,file=linuxpe-<ver>-usb.img,format=raw,if=none \
  -device usb-storage,drive=u,bus=xhci.0 \
  -netdev user,id=n0,hostfwd=tcp::2260-:22 -device virtio-net-pci,netdev=n0 \
  -display none -serial file:/tmp/ser.log

# x86_64 从 ISO 启动：将上述两条 USB 参数替换为 -cdrom <iso>

# aarch64 从 ISO 启动（须用 -cpu cortex-a72，不能用 max）
qemu-system-aarch64 -m 3072 -smp 4 -machine virt -cpu cortex-a72 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd \
  -drive if=pflash,format=raw,file=/tmp/VAA.fd \
  -device virtio-gpu-pci \
  -device virtio-scsi-pci,id=scsi0 \
  -drive id=cd,file=linuxpe-<ver>-all.iso,format=raw,if=none,media=cdrom \
  -device scsi-cd,drive=cd,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp::2261-:22 -device virtio-net-pci,netdev=n0 \
  -display none -serial file:/tmp/seraa.log
```

以上命令已封装为 `scripts/90-run-qemu.sh <arch>`。
