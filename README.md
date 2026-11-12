# linuxpe — 三架构 Linux 维护盘

x86_64 / aarch64 / loongarch64 共用一套构建，UEFI 引导，全内存运行，开机自动以 root 登录并打印硬件信息。

| 项 | 值 |
|---|---|
| 基础系统 | Alpine Linux 3.24.4 |
| 内核 | 6.18.62-0-lts（Alpine linux-lts） |
| 引导 | GRUB 2.14，单文件 EFI + 外置 grub.cfg，**菜单英文**，可选桌面 / 命令行 / 固件设置 |
| 根文件系统 | 全部打进 initrd，解包即内存运行，**启动后可移除介质** |
| 主机名 | `linux` |
| 账号 | `root` / `root` |
| Shell | `/bin/bash` |
| 登录方式 | tty1 与串口均**自动登录 root** |
| 网络 | 所有网卡自动 DHCP，常驻服务，支持热插拔与网线拔插 |
| 串口 | x86/龙芯 `ttyS0`，ARM `ttyAMA0`，115200 |
| 控制台语言 | 英文 |
| 会话语言 | `LANG=zh_CN.UTF-8`，SSH 下中文完整可用 |

网络由常驻服务 `linuxpe-net`（`/usr/local/sbin/linuxpe-net-dhcp`）管理，不是开机跑一次：每 3 秒扫一遍 `/sys/class/net`，
网卡没有 IPv4 就 `ip link set up` 再起一个 `udhcpc`；载波消失（拔网线、拔 USB 网卡）就停掉该网卡的 `udhcpc` 并清掉旧地址，
插回来自动重新申请。开机后才插上的 USB 网卡、驱动晚就绪的网卡都能自己拿到地址；
`rc-service linuxpe-net status` 查状态，`dmesg | grep linuxpe-net` 看每次起停。

开机后自动打印 CPU、内存、平台、磁盘、IP、网关、时区；**带电池的设备**（笔记本、平板）还会多一行
`Battery 87% discharging`（多块电池用逗号连起来，没有电池就整行不打印），任何时候敲 `sysinfo` 可重新打印。
若打印时 DHCP 还没拿到地址，会留一个后台监视（最多 30 分钟）：地址一出现或发生变化，就把新的网络信息补打到当前终端，不用再手动敲 `sysinfo`。

## 关于中文

分三处，结论不同，别混淆：

| 场景 | 中文支持 | 原因 |
|---|---|---|
| 图形桌面（X / XFCE） | **完整，界面默认中文** | 装了 Noto Sans CJK + 各组件的 `-lang` 翻译，X 会话里 `LANG=zh_CN.UTF-8`（见下） |
| SSH / 串口终端 | **完整**，任意汉字、文件名、文档 | 终端由客户端渲染，服务器只输出 UTF-8 字节，`LANG=zh_CN.UTF-8` 已设置 |
| 本机控制台 tty1 | **不支持，故意保持英文** | Linux 内核控制台最多 **512 个字形**（实测 65536 字形被内核以 `EINVAL` 拒绝），装不下中文 |

所以**控制台**上的菜单、提示、`sysinfo` 全部是英文——这是刻意的选择，避免出现"看起来支持、实际缺字变方框"的半吊子状态。
GRUB 也保持英文（同理，要显示中文得内嵌很大的 unicode 字体）。**图形界面是例外**：X 用 TrueType 字体渲染，
没有字形数量限制，所以 `GUI=1` 的镜像默认就是中文界面。

`tools/mk-psf2.py` 保留了把 Unifont 转成控制台字体的能力（含 512 字形裁剪），想自己试 `setfont` 可以用，
但它只能覆盖约 400 个常用字，不是真正的中文支持，默认不启用。

### 图形界面的中文是怎么来的

Alpine 默认什么都是英文，中文要三样东西同时到位，缺一样就退回英文或方框：

| 要素 | 做法 | 缺了会怎样 |
|---|---|---|
| 字形 | `font-noto-cjk`，只留 `NotoSansCJK-Regular.ttc`（19.5 M，含 Sans 与 Mono 两个字面） | 菜单、标题、对话框全是方框 |
| 翻译 | 每个组件的 `-lang` 子包（`xfce4-panel-lang`、`thunar-lang`…） | 有字但全是英文原文 |
| 语言环境 | `LANG=LC_ALL=zh_CN.UTF-8`，在起 X 之前导出 | `.mo` 在，但没人去选它，界面仍英文 |

具体落点（`scripts/configure-rootfs.sh` 与 `config/packages-gui*.txt`）：

- **字体**放公共清单 `packages-gui.txt`。选 Noto（思源黑体）而不是 `font-wqy-zenhei`：
  正黑是 2007 年的设计，小字号笔画偏方偏窄；Noto 这套包里的 TTC 还带**等宽面**，
  终端里汉字才能正好占 2 个字符格。
  包里 4 个 ttc（Sans/Serif × Regular/Bold，合计 89 M），构建时只留 Regular 那一个，
  Bold 交给 GTK 合成。许可文件随字体放在 `/usr/share/fonts/noto/OFL-Noto-CJK.txt`。
- **字体族名**：`config/fonts/local.conf` 把 `monospace` / `sans-serif` 两个通用族名指向
  Noto。终端（`xfce4-terminal` 默认字体是 `Monospace 12`）走的是 fontconfig 族名而不是
  xfconf 设置，不指过去就会用 DejaVu Sans Mono——它的步进是 0.602 em，汉字 1 em 落在
  2 格里要空出半格，中文文件名看着被"拉松"。
- **翻译**放 `packages-gui-xfce.txt`，与上面的组件一一对应。`-lang` 子包带的是全部语言
  （`gtk+3.0-lang` 单个就 10 M），构建时把 `/usr/share/locale` 裁到只剩 `zh_*`，整套翻译 2.2 M。
- **LANG/TZ** 写进 `/usr/local/bin/linuxpe-gui`：tty1 直连的图形会话不经过 login，
  `/etc/profile.d/` 那套对它无效。时区也在这里补，否则面板时钟显示 UTC（差 8 小时）。
- **字体缓存**（`fc-cache`）在构建时生成并打进 initrd，进桌面不用现场重扫。

界面字体是 `Noto Sans CJK SC 10`（标题栏 `Bold 10`，等宽 `Noto Sans Mono CJK SC`），
写在 `config/xfce/xsettings.xml` 与 `xfwm4.xml` 里——不是"DejaVu + 汉字回退"，
中英混排的行高才不会忽大忽小（拉丁部分同样来自 Source Sans）。

代价：解包后约 22 M（字体 19.5 M + 翻译 2.2 M），zstd -19 压完在 initrd 里约 12 M。

不含输入法：这套东西只负责"显示"中文，打字仍是英文。要输入中文得再加 `fcitx5` +
`fcitx5-chinese-addons`（约 30 M，还要配 GTK 的输入法模块），需要时再叠。


---

## 一、成品

`dist/` 下（该目录不进 git，见 `.gitignore`）：

| 文件 | 大小 | 用途 |
|---|---|---|
| `linuxpe-3.24.4-all.iso` | 443 M | 三架构合一 ISO，可挂 BMC 虚拟光驱，也可 dd 到 U 盘 |
| `linuxpe-3.24.4-usb.img` | 640 M | GPT + FAT32 ESP，整盘 dd |
| `EFI/` `grub.cfg` `x86_64/` `aarch64/` `loongarch64/` | 396 M | 文件树，直接拷进 U 盘分区即可 |

U 盘结构：

```
EFI/BOOT/BOOTX64.EFI          x86_64 的 GRUB（890K）
EFI/BOOT/BOOTAA64.EFI         aarch64 的 GRUB（972K）
EFI/BOOT/BOOTLOONGARCH64.EFI  loongarch64 的 GRUB（1.3M）
grub.cfg                      三架构共用，按固件报告的 CPU 自动选目录
grub/fonts/unicode.pf2        菜单字体
grub/themes/linuxpe/theme.txt 菜单主题（纯黑、无标题，不显示版本号/按键提示）
<arch>/kernel                 内核
<arch>/initrd.img             完整根文件系统（155M / 124M / 78M）
```

## 二、使用

**写入 U 盘**：分区表 GPT，一个 FAT32 分区，把文件树按原样拷进根目录。

```bash
sudo parted -s /dev/sdX mklabel gpt
sudo parted -s /dev/sdX mkpart ESP fat32 1MiB 100%
sudo mkfs.vfat -F32 -n LINUXPE /dev/sdX1
sudo mount /dev/sdX1 /mnt
sudo cp -r EFI grub.cfg x86_64 aarch64 loongarch64 /mnt/
sudo sync && sudo umount /mnt
```

**或者整盘 dd**：

```bash
sudo dd if=linuxpe-3.24.4-usb.img of=/dev/sdX bs=4M status=progress conv=fsync
```

**虚拟机 / BMC**：直接把 ISO 当光驱挂上，三架构固件各自会选中自己那条 El Torito 引导项。

### 引导菜单

| 菜单项 | 行为 |
|---|---|
| `Linux PE Desktop - <arch>` | 进图形桌面（默认项，仅 `GUI=1` 构建的镜像） |
| `Linux PE Command Line - <arch>` | tty1 直接给 root shell，不起 X |
| `BIOS Setup` | 调用 UEFI `fwsetup` 重启进固件设置；OVMF 下先进 Boot Manager，再选 `EFI Firmware Setup` |
| `Boot from local disk` / `Reboot` / `Power off` | 退出 GRUB 从本地盘启动 / 重启 / 关机 |

桌面和命令行通过内核参数 `linuxpe.mode=desktop|console` 区分，`/usr/local/bin/linuxpe-gui` 读 `/proc/cmdline` 决定是起 X 还是 agetty。

菜单是 `boot/theme/theme.txt` 定义的**纯黑**主题：不显示标题，只用纯色，
不依赖图片；底部那条倒计时进度条是暗蓝灰细线（`height: 2`，按屏高百分比算，
1080p 上约 21px），不抢菜单的视觉重心。

**开机日志**：内核参数里没有 `quiet`，并带 `loglevel=7`，所以从 GRUB 交棒开始
屏幕上一直有输出——内核解包 initrd、init 加载驱动、复制根文件系统到 RAM（每秒一个点）、
OpenRC 起服务，不会出现"选完菜单黑屏等很久"。init 的每行日志还带内核启动秒数，
一眼能看出卡在哪一步。

两个 `console=` 都会收到内核日志，但 `/dev/console`（init、OpenRC、agetty 的输出）
永远绑在最后一个上，所以 `console=ttyS0 console=tty0` 里 **tty0 在最后**：屏幕上有完整日志，
串口仍然有内核消息，并且 inittab 里另有 ttyS0 的 agetty 可以登录。

已知问题：QEMU 的 `-vga std` 上，GRUB 用 gfxterm 切过图形模式后，内核拿到的 framebuffer
参数和实际模式不一致，开机头一两秒的控制台会花屏。init 里提前 `modprobe bochs`（QEMU 显卡的
DRM 驱动），DRM 接管并重设模式后就恢复正常；真机和 `-vga virtio` 上没有这个问题。

### 传入启动脚本（linuxpe.script）

内核参数再加一个 `linuxpe.script=<URL>`，开机后会自动把这个脚本取回来执行：

```text
linux /x86_64/kernel ... loglevel=7 linuxpe.mode=desktop linuxpe.script=http://192.168.1.10/setup.sh
```

- 网络没起来就一直重试（每 5 秒一次，不会放弃），地址是 http/https 都行；
- 取回后存到 `/run/linuxpe/boot.sh`，以 root 执行；
- **图形模式**：等 `:0` 起来后弹一个 `xfce4-terminal` 窗口跑它，输出可见、也能交互，窗口在脚本结束后保留；
- **命令行模式**：输出打到 `/dev/console`，同时记到 `/var/log/linuxpe-bootscript.log`。

临时用：GRUB 菜单上按 `e`，在 `linux` 那一行末尾追加该参数；
要固定下来就改镜像里的 `/` 根目录 `grub.cfg` 或构盘时的 `boot/grub.cfg`。

## 三、构建

依赖：Linux（本项目在 WSL2 Ubuntu 上验证）、`podman` 不用、`qemu-user-static`（跨架构 chroot 跑 apk）、`xorriso`、`mtools`、`squashfs` 不需要、`grub-efi-amd64-bin` 不强制（用 Alpine 自带的 grub-mkimage）。

```bash
sudo apt install qemu-user-static xorriso mtools \
                 dosfstools parted gdisk zstd cpio curl
```

必须用 `qemu-user-static`：它的 binfmt 指向静态的 `*-binfmt-P` 包装，chroot 进 aarch64/loongarch64 才能执行 `/sbin/apk`。动态版 `qemu-user` 在 chroot 里找不到宿主机的 `ld-linux`，会报 `chroot: failed to run command '/sbin/apk': No such file or directory`。装完若 `/proc/sys/fs/binfmt_misc/qemu-aarch64` 不存在，执行 `sudo systemctl restart systemd-binfmt`。

全量构建：

```bash
export WORK=$HOME/linuxpe-work        # 中间产物目录，约 3G

sudo -E ./scripts/01-build-rootfs.sh x86_64
sudo -E ./scripts/01-build-rootfs.sh aarch64
sudo -E ./scripts/01-build-rootfs.sh loongarch64

sudo -E ./scripts/02-build-initrd.sh x86_64
sudo -E ./scripts/02-build-initrd.sh aarch64
sudo -E ./scripts/02-build-initrd.sh loongarch64

sudo -E ./scripts/03-build-grub.sh                 # 三个 EFI
sudo -E ./scripts/04-build-iso.sh all              # 三合一 ISO
sudo -E ./scripts/05-mk-usb-img.sh 640M            # 整盘镜像
```

也可以用 Makefile：

```bash
sudo -E make rootfs   # 三个架构的 rootfs
sudo -E make initrd
sudo -E make grub
sudo -E make iso
sudo -E make usb
sudo -E make          # 全流程
```

改软件包只动 `config/packages.txt`，改密码/主机名改 `scripts/configure-rootfs.sh` 顶部变量，改引导菜单改 `boot/grub.cfg`（改完只需重做 03/04/05，不用重建 rootfs）。

### 带 GUI 桌面的调试镜像

`GUI=1` 会额外安装 Xorg + eudev，并按 `DESKTOP` 选择桌面（默认 `fluxbox`，可选 `xfce`），
tty1 开机直接进桌面，tty2 保留 root shell，串口行为不变。默认构建不受影响。
包清单：`config/packages-gui.txt`（公共 X 栈）+ `config/packages-gui-<desktop>.txt`。

`xfce` 是精简套件，不装 `xfce4` 元包和 `tumbler`——元包会经 libgepub 拉入
webkit2gtk，体积从约 63 MB 涨到 365 MB。

界面做了这些预置（`config/xfce/`，直接写进 rootfs 的 xfconf）：

| 项 | 内容 |
|---|---|
| 面板 | 只保留一条顶栏（应用菜单 / 窗口列表 / 托盘 / 时钟），没有底部 dock；也没有 actions 插件，所以右侧不会出现用户名。窗口列表不画"抓手"（`show-handle=false`），否则开始菜单右边会多一个很小的竖条 |
| 时钟 | 显式写 `digital-time-font = Sans 11`。不写的话插件用内建默认值，数字只有 8 px 高，比左边「所有应用程序」的汉字（14 px）小一圈。数字字面只有汉字高度的 0.71，想视觉等高得 14pt |
| 电池 | 面板最右端挂 `power-manager-plugin`，但**只在真带电池的设备上挂**：`.xinitrc` 起会话前查 `/sys/class/power_supply/*/type`，没有 Battery 就把这个插件从 `plugin-ids` 里去掉（否则 xfce4-power-manager 会画一个"带闪电的电池"空状态，看着像一直在充电） |
| 工作区 | `workspace_count=1`，顶栏不再有 4 个工作区切换器 |
| 外观 | GTK `Adwaita` + `ApplicationPreferDarkTheme`（镜像里没有 Adwaita-dark 主题目录）+ `Adwaita` 图标主题，桌面深色纯色底 |
| 桌面底 | 在 `startxfce4` 之前就把 `/backdrop` 属性写好，xfdesktop 一起来就是深色，不会先闪一下默认壁纸 |
| 菜单 | `Exec` 指向的程序不存在的 `.desktop` 在构建时删掉；另外单独删掉 exo 自带的 `xfce4-mail-reader.desktop` / `xfce4-web-browser.desktop`——这两个是 `exo-open` 的存根，程序存在但镜像里没有浏览器和邮件客户端，留着就是点不开的菜单项 |
| 终端 | shell 固定 `bash`（会话里 `SHELL=/bin/bash`，不然继承 init 的 `/bin/sh`）；字体 `Monospace 10`——通用族名经 fontconfig 别名落到 Noto Sans Mono CJK SC，与界面同族、同字号，用等宽面保证 `ls -l` 的列对齐 |
| 分辨率 | GRUB `gfxmode=auto` + `gfxpayload=keep` 选最高模式，进 X 后再 `xrandr --auto` 兜底 |
| 语言 | 界面中文（`font-noto-cjk` 的 Sans/Mono 面 + `-lang` 翻译 + `LANG=zh_CN.UTF-8`），时区 `Asia/Shanghai`；详见开头「关于中文」 |

桌面内建体积（x86_64，`GUI=1 DESKTOP=xfce`）：rootfs 解包 477 M、initrd 199 M、ISO 233 M。
其中中文相关的字体 + 翻译约 22 M（解包后），压进 initrd 约 12 M。

```bash
sudo -E GUI=1 DESKTOP=xfce ./scripts/01-build-rootfs.sh x86_64
sudo -E ./scripts/02-build-initrd.sh x86_64
sudo -E ./scripts/03-build-grub.sh x86_64
sudo -E ./scripts/04-build-iso.sh x86_64     # dist/linuxpe-3.24.4-x86_64.iso
```

三架构都适用：把 `x86_64` 换成 `aarch64` / `loongarch64`，最后用
`04-build-iso.sh all` 生成三合一 ISO。

Xorg 的 libinput 只认 udev 的枚举结果，而 linuxpe 平时只有 mdev；`linuxpe-gui` 会先起 `udevd`
并 `udevadm trigger`，再 `startx`。桌面右键是 fluxbox 菜单，菜单里有 Terminal。

### 自动发布

推 `main`（或在 Actions 里手动触发）即由 `.github/workflows/release.yml` 三架构全量构建，并覆盖唯一的 `latest` Release：
发布前先删掉旧 `latest`（连 tag）和其它历史 Release，只上传 `dist/*.iso` 与 `dist/*.img`，仓库里始终只有一个 Release。

```bash
git push origin main
```

## 四、验证结果

| 架构 | 引导方式 | 结果 |
|---|---|---|
| x86_64 | OVMF → GRUB → 内核 → init | 自动登录、`sysinfo` 正常、SSH `root/root` 通、`eth0` DHCP、识别磁盘 |
| x86_64 | ISO 光驱（OVMF + El Torito） | 同上，全部通过 |
| aarch64 | AAVMF → GRUB → 内核 → init | 自动登录、SSH 通、`eth0` 拿到 IP、`ttyAMA0` 控制台正常 |
| loongarch64 | QEMU `-kernel` 直载 | 启动到登录界面、`sshd` 启动；QEMU 的 loongarch virt 缺 ACPI 表，PCI 枚举不了，模拟环境测不到网卡，真机不受影响 |
| x86_64 GUI（`GUI=1 DESKTOP=xfce`） | ISO 光驱（OVMF + El Torito） | 自动进桌面，面板 / 应用菜单（运行程序、终端模拟器、文件管理器、设置、系统、附件、注销）/ Thunar 菜单与文件类型 / 终端汉字**全部中文**，无方框；面板时钟为北京时间 |

## 五、Hyper-V

内核里 Hyper-V 驱动齐全且都是模块（`hv_vmbus` `hv_netvsc` `hv_storvsc` `hyperv-keyboard` `hyperv_drm` `hyperv_fb` `hid-hyperv`），
`init` 会**先加载 `hv_vmbus` 总线**再重放 uevent —— 这是之前 Hyper-V 里键盘敲不动的根因：
总线没起来，挂在 VMBus 上的合成键盘就永远不出现，`hyperv-keyboard` 模块再全也不会被加载。

两个注意事项：

1. **必须关闭安全启动（Secure Boot）**。我们的 GRUB 是自编译的，没有微软签名，Secure Boot 打开时固件会直接拒绝执行，表现是进不了引导菜单。
   Hyper-V：`Set-VMFirmware -VMName <名字> -EnableSecureBoot Off`
2. Hyper-V 第二代虚拟机没有串口，走的是 VMBus 合成显卡 + 合成键盘，`hyperv_drm` 已包含并会加载。

## 六、致谢与来源

- 包来自 Alpine 官方仓库 `v3.24`（阿里云镜像）
- GRUB 模块来自 Alpine 的 `grub-efi` 包
- 构建脚本、init、文档为本项目原创
