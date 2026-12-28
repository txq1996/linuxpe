# linuxpe — 三架构 Linux 维护盘

面向 x86_64 / aarch64 / loongarch64 的 Linux 维护盘。一套构建脚本产出三种架构的 UEFI
引导镜像，根文件系统完整装入 initrd 并以内存方式运行，开机后自动以 root 登录并打印硬件信息。

## 规格

| 项 | 值 |
|---|---|
| 基础系统 | Alpine Linux 当前稳定版（`latest-stable`），构建时解析为具体分支及其最新正式版（可固定，见「版本与软件源」） |
| 内核 | Alpine `linux-lts`（随分支滚动，本次构建为 6.18.63-0-lts） |
| 引导 | GRUB 2.14，单文件 EFI + 外置 `grub.cfg`；菜单为英文，提供桌面 / 命令行 / 固件设置等入口 |
| 根文件系统 | 全部打入 initrd，解包后运行于内存，**启动完成后可移除引导介质** |
| 主机名 | `linux` |
| 账号 | `root` / `root` |
| Shell | `/bin/bash` |
| 登录方式 | tty1 与串口均自动登录 root |
| 网络 | 所有网卡自动 DHCP，常驻服务，支持热插拔与网线插拔 |
| 电源管理 | 不自动休眠、不待机、不关闭显示器；控制台关闭 blanking，合盖不动作 |
| 串口 | x86_64 / loongarch64 使用 `ttyS0`，aarch64 使用 `ttyAMA0`，115200 8N1 |
| 控制台语言 | 英文 |
| 会话语言 | `LANG=zh_CN.UTF-8`，SSH 会话中文完整可用 |

网络由常驻服务 `linuxpe-net`（`/usr/local/sbin/linuxpe-net-dhcp`）管理，而非开机执行一次：
每 3 秒扫描 `/sys/class/net`，网卡无 IPv4 地址时将其置为 up 并启动 `udhcpc`；载波消失
（拔网线、拔 USB 网卡）时终止该网卡的 `udhcpc` 并清除旧地址，重新接入后自动重新申请。
开机后才接入的 USB 网卡、驱动延迟就绪的网卡同样能取得地址。
状态查询用 `rc-service linuxpe-net status`，起停记录见 `dmesg | grep linuxpe-net`。

开机后自动打印 CPU、内存、平台、磁盘、IP、网关、时区。带电池的设备（笔记本、平板）额外
输出一行 `Battery 87% discharging`，多块电池以逗号分隔，无电池时整行省略。随时执行
`sysinfo` 可重新打印。若打印时 DHCP 尚未取得地址，会启动后台监视（最长 30 分钟），
地址出现或变化时将新的网络信息补打到当前终端。

## 中文支持

分三种场景，结论不同：

| 场景 | 中文支持 | 原因 |
|---|---|---|
| 图形桌面（X / XFCE） | **完整**，界面默认中文 | 安装 Noto Sans CJK 与各组件 `-lang` 翻译，X 会话内 `LANG=zh_CN.UTF-8` |
| SSH / 串口终端 | **完整**，支持任意汉字、文件名与文档 | 终端由客户端渲染，服务端仅输出 UTF-8 字节 |
| 本机控制台 tty1 | **不支持**，刻意保持英文 | 内核控制台最多 **512 个字形**（实测 65536 字形被内核以 `EINVAL` 拒绝），无法容纳中文 |

因此控制台上的菜单、提示与 `sysinfo` 输出全部为英文，以避免出现「看似支持、实际缺字变方框」
的中间状态。GRUB 菜单同理保持英文（显示中文需内嵌大体积 unicode 字体）。
图形界面是例外：X 使用 TrueType 渲染，不受字形数量限制，`GUI=1` 的镜像默认即为中文界面。

`tools/mk-psf2.py` 保留了将 Unifont 转换为控制台字体的能力（含 512 字形裁剪），可用作
`setfont` 实验，但覆盖面仅约 400 个常用字，不属于完整中文支持，默认不启用。

### 图形界面的中文实现

Alpine 默认全英文，中文显示需要三项条件同时成立，缺任一项即退回英文或方框：

| 要素 | 做法 | 缺失后果 |
|---|---|---|
| 字形 | `font-noto-cjk`，仅保留 `NotoSansCJK-Regular.ttc`（19.5 M，含 Sans 与 Mono 两个字面） | 菜单、标题、对话框显示为方框 |
| 翻译 | 各组件的 `-lang` 子包（`xfce4-panel-lang`、`thunar-lang` 等） | 有字形但界面仍为英文原文 |
| 语言环境 | `LANG=LC_ALL=zh_CN.UTF-8`，在启动 X 之前导出 | 翻译文件存在但未被选用，界面仍为英文 |

具体落点见 `scripts/configure-rootfs.sh` 与 `config/packages-gui*.txt`：

- **字体**位于公共清单 `packages-gui.txt`。选择 Noto（思源黑体）而非 `font-wqy-zenhei`：
  后者为 2007 年设计，小字号下笔画偏窄；Noto 的 TTC 同时包含**等宽面**，终端内汉字才能
  恰好占据 2 个字符格。包内 4 个 ttc（Sans/Serif × Regular/Bold，合计 89 M），构建时仅保留
  Regular，Bold 交由 GTK 合成。许可文件随字体置于 `/usr/share/fonts/noto/OFL-Noto-CJK.txt`。
- **字体族名**：`config/fonts/local.conf` 将 `monospace` / `sans-serif` 指向 Noto。终端
  （`xfce4-terminal` 默认字体为 `Monospace 12`）解析的是 fontconfig 通用族名而非 xfconf 设置，
  未指向时回落到 DejaVu Sans Mono——其步进为 0.602 em，汉字 1 em 落入 2 格会空出半格，
  中文文件名显示被拉宽。
- **翻译**位于 `packages-gui-xfce.txt`，与组件清单一一对应。`-lang` 子包携带全部语言
  （`gtk+3.0-lang` 单个即 10 M），构建时将 `/usr/share/locale` 裁剪至仅保留 `zh_*`，整套翻译
  降至 2.2 M。
- **LANG/TZ** 写入 `/usr/local/bin/linuxpe-gui`：tty1 的图形会话不经过 login，
  `/etc/profile.d/` 对其无效。时区亦在此补充，否则面板时钟显示 UTC（相差 8 小时）。
- **字体缓存**（`fc-cache`）在构建期生成并打入 initrd，进入桌面时无需重新扫描。

界面字体为 `Noto Sans CJK SC 10`（标题栏 `Bold 10`，等宽 `Noto Sans Mono CJK SC`），
配置见 `config/xfce/xsettings.xml` 与 `xfwm4.xml`。中英文均取自同一套设计，避免行高不一致。

体积代价：解包后约 22 M（字体 19.5 M + 翻译 2.2 M），zstd -19 压缩后在 initrd 内约 12 M。

不包含输入法：本项目仅解决中文**显示**，输入仍为英文。如需中文输入，需另行加入 `fcitx5` +
`fcitx5-chinese-addons`（约 30 M）并配置 GTK 输入法模块。

## 产物

`dist/` 目录（不进 git，见 `.gitignore`）：

| 文件 | 大小 | 用途 |
|---|---|---|
| `linuxpe-<ver>-all.iso` | 443 M | 三架构合一 ISO，可挂载为 BMC 虚拟光驱，也可 dd 至 U 盘 |
| `linuxpe-<ver>-usb.img` | 640 M | GPT + FAT32 ESP，整盘 dd |
| `EFI/` `grub.cfg` `grub/` `<arch>/` | 396 M | 文件树，可直接复制至 U 盘分区 |

以上为默认（无图形桌面）构建的体积。`GUI=1 DESKTOP=xfce` 时 x86_64 单架构为
rootfs 477 M / initrd 199 M / ISO 233 M；GitHub Release 中的附件即为该图形桌面版本。

U 盘目录结构：

```
EFI/BOOT/BOOTX64.EFI          x86_64 的 GRUB（890K）
EFI/BOOT/BOOTAA64.EFI         aarch64 的 GRUB（972K）
EFI/BOOT/BOOTLOONGARCH64.EFI  loongarch64 的 GRUB（1.3M）
grub.cfg                      三架构共用，按固件报告的 CPU 选择目录
grub/fonts/unicode.pf2        菜单字体
grub/themes/linuxpe/theme.txt 菜单主题
<arch>/kernel                 内核
<arch>/initrd.img             完整根文件系统（155M / 124M / 78M）
```

## 使用

**写入 U 盘**：分区表为 GPT，单一 FAT32 分区，将文件树按原样复制到分区根目录。

```bash
sudo parted -s /dev/sdX mklabel gpt
sudo parted -s /dev/sdX mkpart ESP fat32 1MiB 100%
sudo mkfs.vfat -F32 -n LINUXPE /dev/sdX1
sudo mount /dev/sdX1 /mnt
sudo cp -r EFI grub.cfg grub x86_64 aarch64 loongarch64 /mnt/
sudo sync && sudo umount /mnt
```

**或整盘 dd**：

```bash
sudo dd if=linuxpe-<ver>-usb.img of=/dev/sdX bs=4M status=progress conv=fsync
```

**虚拟机 / BMC**：将 ISO 挂载为光驱即可，三种架构的固件会各自选中对应的 El Torito 引导项。

### 引导菜单

| 菜单项 | 行为 |
|---|---|
| `Linux PE Desktop - <arch>` | 进入图形桌面（默认项）。图形桌面仅 `GUI=1` 构建的镜像包含，其余镜像选择该项仍进入命令行 |
| `Linux PE Command Line - <arch>` | tty1 提供 root shell，不启动 X |
| `Boot from local disk` | 退出 GRUB，从本地磁盘启动 |
| `BIOS Setup` | 调用 UEFI `fwsetup` 重启进入固件设置；OVMF 下先进入 Boot Manager，再选 `EFI Firmware Setup` |
| `Reboot` / `Power off` | 重启 / 关机 |

桌面模式与命令行模式由内核参数 `linuxpe.mode=desktop|console` 区分，
`/usr/local/bin/linuxpe-gui` 读取 `/proc/cmdline` 决定启动 X 还是 agetty。

菜单主题见 `boot/theme/theme.txt`：纯黑背景、单色文字、不依赖图片资源，不显示标题与
GRUB 版本号；底部倒计时进度条为暗蓝灰细线（`height: 2`，按屏高百分比计算，1080p 下约 21 px）。

**开机日志**：内核参数未加 `quiet`，并显式设置 `loglevel=7`，从 GRUB 移交开始屏幕持续输出——
内核解包 initrd、init 加载驱动、复制根文件系统至内存（每秒一个点）、OpenRC 启动服务，
不会出现「选择菜单后长时间黑屏」。init 的每行日志附带内核启动秒数，便于定位停滞阶段。

两个 `console=` 均接收内核日志，但 `/dev/console`（init、OpenRC、agetty 的输出）始终绑定
最后一个，因此 `console=ttyS0 console=tty0` 中将 **tty0 置于末位**：屏幕获得完整日志，
串口仍可收到内核消息，且 inittab 中另有 ttyS0 的 agetty 供登录。

已知问题：在 QEMU 的 `-vga std` 下，GRUB 以 gfxterm 切换图形模式后，内核取得的 framebuffer
参数与实际模式不一致，开机头一两秒控制台出现花屏。init 中提前 `modprobe bochs`（QEMU 显卡
的 DRM 驱动）后恢复正常；真机与 `-vga virtio` 不受影响。

### 传入启动脚本（linuxpe.script）

在内核参数中追加 `linuxpe.script=<URL>`，开机后自动取回并执行该脚本：

```text
linux /x86_64/kernel ... loglevel=7 linuxpe.mode=desktop linuxpe.script=http://192.168.1.10/setup.sh
```

- 网络未就绪时每 5 秒重试一次，不设放弃上限；支持 http 与 https；
- 取回后保存至 `/run/linuxpe/boot.sh`，以 root 执行；
- **图形模式**：等待 `:0` 就绪后，在 `xfce4-terminal` 窗口中执行，输出可见且可交互，
  窗口在脚本结束后保留；
- **命令行模式**：输出写至 `/dev/console`，同时记录到 `/var/log/linuxpe-bootscript.log`。

临时使用：在 GRUB 菜单按 `e`，于 `linux` 行末尾追加该参数。需长期生效时，修改构建时的
`boot/grub.cfg`。

## 构建

依赖：Linux 环境（本项目在 WSL2 Ubuntu 上验证）。

```bash
sudo apt install qemu-user-static xorriso mtools dosfstools parted gdisk \
                 zstd cpio curl openssl file jq
```

必须使用 `qemu-user-static`：其 binfmt 指向静态的 `*-binfmt-P` 包装，chroot 进入
aarch64 / loongarch64 后才能执行 `/sbin/apk`。动态版 `qemu-user` 在 chroot 内找不到宿主机的
`ld-linux`，会报 `chroot: failed to run command '/sbin/apk': No such file or directory`。
安装后若 `/proc/sys/fs/binfmt_misc/qemu-aarch64` 不存在，执行
`sudo systemctl restart systemd-binfmt`。

构建需要写入 rootfs 与挂载 loop 设备，因此以 root 执行。环境变量以 `sudo VAR=值 命令`
的形式传入（也可写 `sudo env VAR=值 命令`）。

**不要依赖 `sudo -E`**：Ubuntu 25.10 起默认使用 sudo-rs，`-E` 会被忽略且只打印一行
`preserving the entire environment is not supported` 警告，`GUI=1` 就此静默丢失，
最终构建出的是命令行版镜像而非桌面版。`sudo VAR=值 命令` 在经典 sudo 与 sudo-rs 上行为一致。

全量构建：

```bash
export WORK=$HOME/linuxpe-work        # 中间产物目录，约 3G

sudo ./scripts/01-build-rootfs.sh x86_64
sudo ./scripts/01-build-rootfs.sh aarch64
sudo ./scripts/01-build-rootfs.sh loongarch64

sudo ./scripts/02-build-initrd.sh x86_64
sudo ./scripts/02-build-initrd.sh aarch64
sudo ./scripts/02-build-initrd.sh loongarch64

sudo ./scripts/03-build-grub.sh                 # 三个 EFI
sudo ./scripts/04-build-iso.sh all              # 三合一 ISO
sudo ./scripts/05-mk-usb-img.sh 640M            # 整盘镜像
```

或使用 Makefile：

```bash
sudo make rootfs   # 三个架构的 rootfs
sudo make initrd
sudo make grub
sudo make iso
sudo make usb
sudo make          # 全流程
```

修改软件包仅需编辑 `config/packages.txt`；修改密码、主机名等编辑
`scripts/configure-rootfs.sh` 顶部变量；修改引导菜单编辑 `boot/grub.cfg`，改后只需重做
03 / 04 / 05，无需重建 rootfs。

本机验证可用 `scripts/90-run-qemu.sh <arch>`，脚本以 UEFI 方式启动 `dist/` 下的成品镜像，
串口日志写入 `/tmp/lp-<arch>.log`。

### 版本与软件源

默认不固定版本：`ALPINE_BRANCH=latest-stable`，构建时解析当前稳定分支（如 `v3.24`）与该
分支内最新的正式版（如 `3.24.4`，形如 `alpine-minirootfs-3.24.x-<arch>.tar.gz`），结果缓存
6 小时。解析后分支会被落成具体值 `v3.24`，因此镜像内的 `/etc/apk/repositories` 写死具体
分支，不会在下个大版本发布后与已安装的包错配。

离线无法解析时退回内置的兜底分支与版本，并给出提示。需要复现历史构建时显式固定：

```bash
sudo ALPINE_VER=3.24.4 make          # 固定版本，分支由其反推（v3.24）
sudo ALPINE_BRANCH=v3.25 make        # 固定分支，版本仍取该分支最新
```

软件源分为两个独立变量：

| 变量 | 默认值 | 用途 |
|---|---|---|
| `ALPINE_BRANCH` | `latest-stable` | 版本线；解析后落成具体分支（`v3.24`），失败时退回 `v3.24` |
| `ALPINE_VER` | 空（自动） | 指定后固定版本 |
| `MIRROR` | 腾讯云 | 构建期下载 minirootfs 与 apk 包 |
| `FALLBACK_MIRROR` | 官方 CDN | 腾讯云不可达时的备用源 |
| `APK_MIRROR` | 腾讯云 | 写入成品 `/etc/apk/repositories`，即镜像内 apk 的默认源 |

海外 CI 场景可只替换构建源，成品仍指向国内镜像：

```bash
sudo MIRROR=https://dl-cdn.alpinelinux.org/alpine make
```

构建缓存位于 `$WORK` 内：`dl/` 缓存 minirootfs，`.alpine-version` 缓存 6 小时内的
Alpine 版本解析结果，`cache/apk/` 缓存 apk 下载的软件包与索引，重复构建不会重新下载
已缓存且版本未变的包（`make distclean` 会一并清掉这些缓存）。

### 图形桌面镜像

`GUI=1` 会额外安装 Xorg + eudev，并使用 XFCE 桌面（`DESKTOP` 默认 `xfce`）。
tty1 开机直接进入桌面，tty2 保留 root shell，串口行为不变；默认构建不受影响。
包清单为 `config/packages-gui.txt`（公共 X 栈）与 `config/packages-gui-<desktop>.txt`。

`xfce` 为精简套件，不安装 `xfce4` 元包与 `tumbler`——元包会经 libgepub 引入 webkit2gtk，
体积由约 63 MB 增至 365 MB。Mesa / GL 运行库由 `xorg-server` 的依赖自动装入且不再裁剪
（`mesa`、`mesa-gl`、`mesa-egl`、`mesa-gles` 与 `llvm23-libs`），公共包清单包含
`xorg-server` 与 `ntfs-3g`。

界面预置项（`config/xfce/`，构建时直接写入 rootfs 的 xfconf）：

| 项 | 内容 |
|---|---|
| 面板 | 仅一条顶栏（应用菜单 / 窗口列表 / 托盘 / 时钟），无底部 dock；不启用 actions 插件，右侧不显示用户名。窗口列表关闭抓手（`show-handle=false`） |
| 时钟 | 显式设置 `digital-time-font = Sans 11`。默认值下数字墨迹仅 8 px，明显小于左侧汉字的 14 px。数字字面高度约为汉字的 0.71，欲视觉等高需 14 pt |
| 电池 | 面板最右端挂 `power-manager-plugin`，且**仅在带电池的设备上启用**：`.xinitrc` 启动会话前检查 `/sys/class/power_supply/*/type`，无 Battery 时从 `plugin-ids` 移除该插件，否则 xfce4-power-manager 会绘制空状态电池图标 |
| 工作区 | `workspace_count=1`，顶栏不显示工作区切换器 |
| 外观 | GTK `Adwaita` + `ApplicationPreferDarkTheme`（镜像内无 Adwaita-dark 主题目录）+ `Adwaita` 图标主题，桌面为深色纯色 |
| 桌面背景 | 在 `startxfce4` 之前写入 `/backdrop` 属性，xfdesktop 启动即为深色，不会先闪现默认壁纸 |
| 菜单 | 构建时删除 `Exec` 指向的程序不存在的 `.desktop`；并单独删除 exo 自带的 `xfce4-mail-reader.desktop` / `xfce4-web-browser.desktop`——二者为 `exo-open` 存根，程序存在但镜像内无浏览器与邮件客户端 |
| 终端 | shell 固定为 `bash`（会话内 `SHELL=/bin/bash`）；字体 `Monospace 10`，经 fontconfig 别名落到 Noto Sans Mono CJK SC，与界面同族、同字号 |
| 分辨率 | GRUB 使用 `gfxmode=auto` + `gfxpayload=keep` 选择最高模式，进入 X 后再以 `xrandr --auto` 兜底 |
| 电源 | 不待机、不息屏、合盖不动作：`config/xfce/xfce4-power-manager.xml` 关闭 DPMS、空闲休眠与合盖动作，`.xinitrc` 再以 `xset s off -dpms` 关闭 X 内建屏保 |
| 语言 | 界面中文，时区 `Asia/Shanghai`，详见「中文支持」 |

```bash
sudo GUI=1 DESKTOP=xfce ./scripts/01-build-rootfs.sh x86_64
sudo ./scripts/02-build-initrd.sh x86_64
sudo ./scripts/03-build-grub.sh x86_64
sudo ./scripts/04-build-iso.sh x86_64     # dist/linuxpe-<ver>-x86_64.iso
```

三种架构均适用：将 `x86_64` 替换为 `aarch64` / `loongarch64`，最后以
`04-build-iso.sh all` 生成三合一 ISO。

Xorg 的 libinput 仅识别 udev 的枚举结果，而 linuxpe 默认只有 mdev；`linuxpe-gui` 会先启动
`udevd` 并执行 `udevadm trigger`，再启动 `startx` 进入 XFCE 桌面。

### 预装外部工具

`config/tools.txt` 声明需要随镜像预装的工具（每行：`名称|GitHub仓库|Release 资产模板|安装到 /usr/local/bin 的文件|桌面快捷方式文件名`），
构建时由 `scripts/install-tools.sh` 按当前架构获取各仓库的 `latest` Release，校验 `SHA256SUMS`
（若发布包提供）后安装；`GUI=1` 时按 `config/tools/<文件名>` 创建桌面快捷方式并登记到应用菜单。
下载包缓存在 `$WORK/dl/tools/<名称>/`，校验值一致时不会重复下载。后续新增同类工具只需在
`config/tools.txt` 加一行并放入对应的桌面快捷方式模板。

当前预装 DImg（`https://github.com/txq1996/DImg`，`dimg-linux-<arch>.tar.gz`，x86_64 → amd64、
aarch64 → arm64、loongarch64 → loongarch64）：安装 `dimg` 与 `dimg-gui` 到 `/usr/local/bin/`，
`LICENSE` 放入 `/usr/share/licenses/dimg/`；桌面快捷方式 `/root/Desktop/dimg.desktop` 名称为
`dimg`，执行 `/usr/local/bin/dimg-gui`。

DImg 仓库目前为私有，需要提供可读取 Release 的 GitHub token：GitHub Actions 需在仓库 Secrets
中配置 `TOOLS_TOKEN`（兼容 `DIMG_TOKEN`），本地构建可设置 `TOOLS_TOKEN`（或 `GH_TOKEN` /
`GITHUB_TOKEN`）；本地未配置 token 时会给出警告并跳过该工具，CI 中则直接报错。仓库公开后无需
token。

### 自动发布

推送 `main`（或在 Actions 中手动触发）后，`.github/workflows/release.yml` 会全量构建三种架构，
并覆盖唯一的 `latest` Release：发布前删除旧 `latest`（连同 tag）与其它历史 Release，
仅上传 `dist/*.iso` 与 `dist/*.img`，仓库中始终只保留一个 Release。

```bash
git push origin main
```

## 目录结构

```
boot/            GRUB 引导壳（embed.cfg）、主配置 grub.cfg、菜单主题
config/          打进镜像的配置：包清单、sysinfo、DHCP 服务、启动脚本、字体与 XFCE 预置
docs/            设计说明、故障排查记录、测试记录
initramfs/init   全内存启动的 init 脚本
scripts/         构建脚本（01 rootfs → 05 U 盘镜像，90 本机 QEMU 验证）
tools/           PSF2 字体生成、QEMU 截图等辅助脚本
dist/            构建产物（不进 git）
```

## 验证结果

| 架构 | 引导方式 | 结果 |
|---|---|---|
| x86_64 | OVMF → GRUB → 内核 → init | 自动登录、`sysinfo` 正常、SSH `root/root` 可用、`eth0` DHCP、识别磁盘 |
| x86_64 | ISO 光驱（OVMF + El Torito） | 同上，全部通过 |
| aarch64 | AAVMF → GRUB → 内核 → init | 自动登录、SSH 可用、`eth0` 取得 IP、`ttyAMA0` 控制台正常 |
| loongarch64 | QEMU `-kernel` 直载 | 启动至登录界面、`sshd` 启动；QEMU 的 loongarch virt 缺少 ACPI 表，PCI 无法枚举，模拟环境无法验证网卡，真机不受影响 |
| x86_64 GUI（`GUI=1 DESKTOP=xfce`） | ISO 光驱（OVMF + El Torito） | 自动进入桌面，面板 / 应用菜单 / Thunar / 终端中文完整，无方框；面板时钟为北京时间。2026-11-12 复验：窗口管理器、面板、桌面、电源管理器均在开机约 55 秒内就绪，终端窗口标题栏正常 |

详细用例与未覆盖项见 `docs/test-report.md`。

## Hyper-V

内核内 Hyper-V 驱动齐全且均为模块（`hv_vmbus` `hv_netvsc` `hv_storvsc` `hyperv-keyboard`
`hyperv_drm` `hyperv_fb` `hid-hyperv`）。`init` 会**先加载 `hv_vmbus` 总线**再重放 uevent，
这是此前 Hyper-V 中键盘无响应的根因：总线未加载时，挂载于 VMBus 的合成键盘不会出现，
`hyperv-keyboard` 模块再完整也不会被加载。

两点注意事项：

1. **必须关闭安全启动（Secure Boot）**。GRUB 为自行编译，无微软签名，Secure Boot 开启时固件
   会直接拒绝执行，表现为无法进入引导菜单。
   Hyper-V：`Set-VMFirmware -VMName <名称> -EnableSecureBoot Off`
2. Hyper-V 第二代虚拟机没有串口，使用 VMBus 合成显卡与合成键盘，`hyperv_drm` 已包含并会加载。

## 致谢与来源

- 软件包来自 Alpine 官方仓库（当前稳定分支），默认经腾讯云镜像获取
- GRUB 模块来自 Alpine 的 `grub-efi` 包
- 构建脚本、init、文档为本项目原创

## 许可

[MIT](LICENSE)。随镜像分发的 Noto Sans CJK 字体遵循 SIL Open Font License 1.1，
许可原文见 `config/fonts/OFL-Noto-CJK.txt`。
