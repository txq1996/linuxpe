# 设计说明

本文记录主要技术选型的取舍依据。

## 为什么选择 Alpine 而非裁剪 openEuler

项目最初的目标是裁剪 openEuler 制作维护盘。实测下来，该链路的成本几乎全部消耗在
「让 dracut 正确识别根文件系统」上：

- 每个架构的 rootfs 解包约 2.0 G，squashfs 压缩后 406 M
- Live 启动依赖 `dmsquash-live` + overlayfs，initramfs 64 M，且需自行注入 hook
- udev 创建设备链接是异步的，`/dev/disk/by-label/XXX` 到达时刻不确定，最终需以 pre-udev
  轮询脚本绕过
- 每次修改配置都要重新执行 dracut 并重新打包，单轮耗时数分钟

Alpine 可以消去以上全部环节：minirootfs 仅 3.6 M，rootfs 解包 260 M，initramfs 完全自行编写，
不依赖 udev、dmsquash 或 dracut。三个架构的 rootfs 只是同一份包清单对应不同二进制。

## 为什么将整个 rootfs 打入 initrd

需求是「产物即若干文件，写入 U 盘即可启动」「启动完成后可拔出介质」。三种方案对比：

| 方案 | 文件数 | 启动后可否拔盘 | 内存占用 | 复杂度 |
|---|---|---|---|---|
| squashfs + overlay | kernel + initrd + squashfs | 否（除非另行拷入内存） | 拷入内存后才翻倍 | 需要 loop / overlay 逻辑 |
| squashfs 拷入内存再挂载 | 同上 | 是 | 两份（squashfs + 解包） | 需要 toram 逻辑 |
| **rootfs 全在 initrd**（采用） | kernel + initrd | 是 | 一份 | 最低 |

采用第三种。内核将 cpio 解包至 rootfs 即为内存运行，不需要任何 loop / overlay 代码，
`init` 只负责「挂载文件系统 → 加载驱动 → 复制到 tmpfs → switch_root」。

代价是 initrd 体积较大（155 M / 124 M / 78 M，zstd -19），但其主体是完整的
`/lib/modules`，换来的是任何硬件接入均有对应驱动。

## init 的三层驱动加载

详见 `docs/troubleshooting.md` 第 2 条。核心顺序为：

```
modprobe 总线驱动 → modprobe 常见外设 → 重放 /sys/bus/*/devices/*/uevent → mdev -s
```

重放 uevent 等价于 `udevadm trigger --action=add`，使内核针对每个设备重新执行
`request_module()`，此时 `/sbin/modprobe` 已在 rootfs 中可用。该机制与硬件型号无关，
新增硬件无需修改驱动列表。

## 三架构共用一个 grub.cfg

GRUB 在运行期提供 `$grub_cpu` 变量（`x86_64` / `arm64` / `loongarch64`），配置据此选择目录：

```sh
if [ "$grub_cpu" = "x86_64" ]; then
    set linuxpe_arch=x86_64
elif [ "$grub_cpu" = "arm64" ]; then
    set linuxpe_arch=aarch64
elif [ "$grub_cpu" = "loongarch64" ]; then
    set linuxpe_arch=loongarch64
else
    set linuxpe_arch=$grub_cpu
fi
```

串口设备名亦在此分支（aarch64 为 `ttyAMA0`，其余为 `ttyS0`）。

## 跨架构生成 GRUB EFI

`grub-mkimage` 是**打包器**，不执行目标代码。因此 x86_64 上的 `grub-mkimage` 配合
`arm64-efi/` 或 `loongarch64-efi/` 模块目录，即可直接产出对应架构的 EFI，无需以 qemu
运行另一架构的工具链。三份 EFI 可在单台 x86 机器上于数秒内生成。

模块目录取自 Alpine 的 `grub-efi` 包（版本 2.14，与 mkimage 完全匹配）。其中 `iso9660`
与 `udf` 模块必须包含，否则从 ISO 启动时 GRUB 无法读取光盘文件系统。

## ISO 的多架构引导

El Torito 以 platform id 区分架构：

| 架构 | platform id |
|---|---|
| x86_64 | 0xEF |
| aarch64 | 0xAA |
| loongarch64 | 0xEF |

三个引导项各携带一个 16 M 的 FAT 镜像（内含对应 EFI），由 xorriso 以 `-eltorito-alt-boot`
串联，固件按自身 platform id 选择对应项。追加 `-isohybrid-gpt-basdat` 后，同一 ISO 也可
直接 dd 至 U 盘。

## 一次启动的完整链路

```
固件(UEFI)
  └─ /EFI/BOOT/BOOT<ARCH>.EFI        自编译 GRUB，内置引导壳
       └─ search --file /grub.cfg   定位介质上的主配置
            └─ configfile /grub.cfg 按 $grub_cpu 选择 <arch>/kernel + initrd.img
                 └─ 内核解开 initrd → /init
                      ├─ 挂载 devtmpfs/proc/sys，建立 tmpfs(/run /tmp)
                      ├─ 三层加载驱动
                      ├─ 复制 rootfs 至 tmpfs，switch_root
                      └─ busybox init → openrc → agetty --autologin root
                           └─ /etc/profile.d/99-sysinfo.sh 打印硬件与 IP
                                （无 IP 时后台等待 DHCP，地址变化后补打网络信息）
```

## 体积构成（x86_64 initrd 155 M）

| 项 | 解包大小 | 说明 |
|---|---|---|
| `/lib/modules` | ~135 M | 全量 6.18 模块，硬件兼容性的来源 |
| `/usr` | ~80 M | 工具集 |
| `/lib/firmware` | ~1 M | 以 `linux-firmware-none` 替代默认的 500 M 全平台固件 |
| 其他 | ~50 M | busybox / musl / openssl / locale |

进一步瘦身只能裁剪内核模块，与「任何硬件均可识别」的目标存在冲突，需要权衡。

`GUI=1` 的镜像另行计算：x86_64 + xfce 为解包 477 M / initrd 199 M / ISO 233 M，
增量主要来自 Xorg、GTK、XFCE 与字体。

## 图形界面的中文

同一「中文」需求，两条链路的技术上限完全不同：

| | 本机控制台（tty1，命令行模式） | 图形桌面（X，GUI=1） |
|---|---|---|
| 渲染者 | 内核 console + PSF 字体 | X + fontconfig + FreeType/Pango |
| 字形上限 | **512 个**（内核硬限制，实测 65536 字形被 `EINVAL` 拒绝） | 无限制（TrueType 按需取字形） |
| 结论 | 不可实现，保持英文 | 默认中文 |

Unifont 裁剪至 512 字形仅能覆盖四百余个常用字，结果是部分汉字显示、部分变为方框，
可读性低于纯英文。因此控制台坚持英文，中文仅在图形界面与 SSH 会话中提供。

### 字体选型

| 候选 | apk 体积 | 实际占用 | 评价 |
|---|---|---|---|
| **font-noto-cjk**（采用） | 72 M | 19.5 M | 仅保留 `NotoSansCJK-Regular.ttc`，TTC 内同时含 **Sans** 与 **Mono** 两个字面，界面与终端一次解决 |
| font-wqy-zenhei | 9 M | 16.3 M | 2007 年设计，笔画偏窄，仅一个字面 |
| font-droid-nonlatin | 6.5 M | 4.3 M | 体积最小，字重偏细 |
| Noto Sans SC 单文件（试用后弃用） | — | 10.1 M | 观感与 Noto 一致且更小，**但只有比例面**，终端内汉字被拉宽，无法采用 |

选择 `font-noto-cjk` 的决定因素是终端：其 `Noto Sans Mono CJK SC` 拉丁 0.5 em、汉字 1 em，
汉字恰好占据 2 个字符格。若以其它中文字体搭配 DejaVu Sans Mono（0.602 em），1 em 的汉字
放入 2 格会空出半格，`ls` 输出的中文文件名呈现字距偏大。代价是包本身 72 M，构建时删除
Sans/Serif × Regular/Bold 中的三个，89 M 降至 19.5 M。

### 字体族名

`config/fonts/local.conf` 将 `monospace` 与 `sans-serif` 两个通用族名 prefer 至 Noto。
此步不可省略：`xfce4-terminal` 默认字体为 `Monospace 12`，解析的是 fontconfig 通用族名，
修改 xfconf 的 `MonospaceFontName` 对其无效。`sans-serif` 一并指向，是为让未显式设置字体
的 GTK 程序共用同一套拉丁设计（Source Sans）。

### 终端字体

`terminalrc` 中为 `FontName=Monospace 10`：族名经上述别名落到 Noto Sans Mono CJK SC，
与界面同族、同字号。曾直接使用界面的比例字体（`Noto Sans CJK SC 10`），中文不再被拉宽，
但 `ls -l`、`df`、`smartctl` 的列全部错位——终端按字符格排版，比例字体不存在列对齐。
因此「跟随系统字体」在此落实为：同一族、同一字号、等宽面。

### 面板时钟字号

`xfce4-panel` 的 clock 插件未设置 `digital-time-font` 时使用内建默认值，实测数字墨迹仅
**8 px**，而左侧「所有应用程序」的汉字为 **14 px**（`Gtk/FontName` = 10 pt），视觉上明显偏小。
因此 `config/xfce/xfce4-panel.xml` 中显式设置 `digital-time-font = Sans 11`。

数字的字面高度约为汉字的 0.71，同一 pt 下始终显小：

| 时钟字号 | 数字墨迹 | 与 10 pt 汉字（14 px）之比 |
|---|---|---|
| 8 pt（插件默认） | 8 px | 0.57 |
| **11 pt（当前）** | 11 px | 0.79 |
| 13 pt | 13 px | 0.93 |
| 14 pt | 14 px | 1.00，视觉等高 |

取 11 pt 为主观取舍：14 pt 与菜单等高但时钟过于突出。调整时只需修改该值。

### 终端 shell

tty1 的图形会话由 `/usr/local/bin/linuxpe-gui` 直接 exec `startx`，不经过 login，`SHELL`
沿用 init 传入的 `/bin/sh`（busybox）。`xfce4-terminal` 启动 shell 时优先读取 `$SHELL`，
不读取 `/etc/passwd`，因此尽管 `/etc/passwd` 中 root 的 shell 为 `/bin/bash`，终端内运行的
仍是 ash。修法是在 `linuxpe-gui` 中 `export SHELL=/bin/bash`。SSH 会话不受影响，
sshd 会依据 passwd 设置 `SHELL`。

### 翻译

Alpine 将 gettext 目录拆分为 `-lang` 子包，主包安装后不含任何翻译。每个 XFCE 组件都需要
对应的 `xxx-lang`（`packages-gui-xfce.txt` 中两份清单并排维护，增删组件时需同步）。
`-lang` 携带全部语言，`gtk+3.0-lang` 单个即 10 M，构建时将 `/usr/share/locale` 裁剪至
`zh_CN` / `zh_TW` / `zh_HK`：21 M 降至 2.2 M。程序内原文为英文，删除其余语言只会退回英文，
不会造成缺字。

### 语言环境

musl 没有 glibc 的 locale 数据库，但其 gettext 会解析 `LANG=zh_CN.UTF-8` 并从
`/usr/share/locale/zh_CN/LC_MESSAGES/*.mo` 取翻译，无需 `locale-gen`。关键在于变量必须在
启动 X 之前进入环境：tty1 的图形会话由 `/usr/local/bin/linuxpe-gui` 直接 exec，不经过 login，
`/etc/profile.d/00-lang.sh` 对其无效，因此 LANG 与 TZ 均写在该脚本内。缺少 TZ 时面板时钟
显示 UTC。

不包含输入法：`fcitx5` + `fcitx5-chinese-addons` 约 30 M，且需为 GTK 配置输入法模块。
当前版本仅解决界面显示，输入仍为英文。

整体代价实测：解包 22 M（字体 19.5 M + 翻译 2.2 M），zstd -19 压缩后 12 M。

## 电源管理：不休眠、不息屏

维护盘常驻现场，若在无人值守时自动休眠或关闭显示器，等同于失联。相关超时分布在三条
互不相干的链路上，必须分别关闭：

| 链路 | 默认行为 | 关闭方式 |
|---|---|---|
| 内核虚拟控制台 | 10 分钟无输入后 blanking，画面变黑 | 内核参数 `consoleblank=0`（两个菜单项均携带） |
| X 服务端 | 内建屏保 10 分钟后 blank，DPMS 可关闭显示器 | `.xinitrc` 中 `xset s off -dpms s noblank` |
| xfce4-power-manager | 空闲休眠、DPMS 关屏、合盖待机 | `config/xfce/xfce4-power-manager.xml` |

`xfce4-power-manager` 的键值语义需要留意：`inactivity-on-*` 的取值 **0–14 均表示「从不」**，
15 起才是分钟数（14 即上游界面中「从不」对应的值）；`dpms-on-*-sleep/off` 与 `blank-on-*`
以 0 表示从不；`lid-action-on-*` 的 0 表示无动作。配置中显式写出这些值，而不是依赖缺省，
是因为不同版本的默认值不一致——尤其是电池供电一栏的默认休眠时间为 15 分钟。

由于本镜像用 OpenRC、没有 logind，合盖事件不会由登录管理器接管，`logind-handle-lid-switch`
置 false 属防御性设置。console 模式下没有电源管理器，仅靠 `consoleblank=0` 即可。

## 保留完整 GL 栈

`xorg-server` 硬依赖 `mesa-egl`，会连带装入 `libgallium` 与 LLVM 运行时。早期版本为缩减
体积曾在 `GUI=1` 构建时删除整条 GL 链（`libgallium` / `libLLVM` / `dri` / `libGL` 等）；
现在用户软件需要 OpenGL / EGL / GLES 与 DRI，因此 `configure-rootfs.sh` 不再裁剪，
镜像完整保留 `packages-gui.txt` 中的 `mesa`、`mesa-gl`、`mesa-egl`、`mesa-gles`、
`mesa-dri-gallium` 及 `llvm22-libs`（Alpine 3.25 的 mesa 另依赖 `llvm23-libs`，由 apk
自动解析装入），Xorg 的 `libglx.so` 与 `dri` 驱动也照常保留。历史上的误删故障见
`docs/troubleshooting.md` 第 16 条。
