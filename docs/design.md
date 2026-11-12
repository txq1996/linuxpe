# 设计说明

## 为什么是 Alpine 而不是 openEuler 裁剪版

最初目标是裁剪 openEuler 做维护盘。实际跑下来，openEuler 那条链路的成本几乎都花在「让 dracut 认路」上：

- 每个架构的 rootfs 解包 2.0G，squashfs 后 406M
- Live 启动依赖 `dmsquash-live` + overlayfs，initramfs 64M，还要塞自定义 hook
- udev 创建设备链接是异步的，`/dev/disk/by-label/XXX` 可能比 dmsquash 的等待先到也可能后到，
  最后是靠写 pre-udev 轮询脚本才绕过去
- 改一次配置就要重新 dracut + 重新打包，一轮好几分钟

Alpine 把这些全部消掉：minirootfs 3.6M，rootfs 解包 260M，initramfs 可以完全自己写，
不需要 udev、不需要 dmsquash、不需要 dracut。三个架构的 rootfs 只是同一份包清单换了二进制。

## 为什么把整个 rootfs 打进 initrd

需求是「产物就是几个文件，解压到 U 盘就能启动」「启动后可以拔 U 盘」。

三种做法对比：

| 方案 | 文件数 | 启动后能拔盘 | 内存占用 | 复杂度 |
|---|---|---|---|---|
| squashfs + overlay | kernel + initrd + squashfs | 否（除非再拷到内存） | 拷到内存才翻倍 | 需要 loop/overlay 逻辑 |
| squashfs 拷进 RAM 再挂 | 同上 | 是 | 两份（squashfs + 解包） | 需要 toram 逻辑 |
| **rootfs 全在 initrd** | kernel + initrd | 是 | 一份 | 最简单 |

选第三种。内核解包 cpio 到 rootfs 就是内存运行，不需要任何 loop/overlay 代码，
`init` 只剩「挂文件系统 → 加载驱动 → 拷到 tmpfs → switch_root」。

代价是 initrd 比较大（155M/124M/78M，zstd -19），但这三个数已经压过了：
完整 `/lib/modules` 就在里面，占了大头，换来的是**任何硬件插上都有驱动**。

## init 的三层驱动加载

见 `docs/troubleshooting.md` 第 2 条。核心是：

```
modprobe 总线驱动 → modprobe 常见外设 → 重放 /sys/bus/*/devices/*/uevent → mdev -s
```

重放 uevent 这一步等价于 `udevadm trigger --action=add`，让内核重新对每个设备
`request_module()`，此时 `/sbin/modprobe` 已经在 rootfs 里可用了。
这一步是通用的 —— 不需要为每种硬件写死驱动名，新增硬件自动覆盖。

## 三架构共用一个 grub.cfg

GRUB 在运行时提供 `$grub_cpu` 变量（`x86_64` / `arm64` / `loongarch64`），
配置文件据此选目录：

```sh
if [ "$grub_cpu" = "arm64" ]; then set oe_arch=aarch64
elif [ "$grub_cpu" = "loongarch64" ]; then set oe_arch=loongarch64
else set oe_arch=$grub_cpu; fi
```

串口设备名也顺带在这里分支（ARM 是 `ttyAMA0`，其余 `ttyS0`）。

## 跨架构生成 GRUB EFI

`grub-mkimage` 是**打包器**，不执行目标代码，所以 x86_64 上的 `grub-mkimage`
配上 `arm64-efi/` 或 `loongarch64-efi/` 的模块目录，就能直接产出对应架构的 EFI。

这样就完全不需要 qemu 去跑另一种架构的 GRUB 工具链 —— 三份 EFI 在一台 x86 机器上几秒生成。
模块目录来自 Alpine 的 `grub-efi` 包，版本 2.14，和 mkimage 完全匹配。

`iso9660` 和 `udf` 模块必须带上，否则从 ISO 启动时 GRUB 读不了光盘文件系统。

## ISO 的多架构引导

El Torito 用 platform id 区分：

| 架构 | platform id |
|---|---|
| x86_64 | 0xEF |
| aarch64 | 0xAA |
| loongarch64 | 0xEF |

三个引导项各带一个 16M 的 FAT 镜像（内含对应 EFI），xorriso 用
`-eltorito-alt-boot` 串起来。固件按自己的 platform id 挑对应那一条。
加 `-isohybrid-gpt-basdat` 之后同一个 ISO 也能直接 dd 到 U 盘。

## 一次启动的完整链路

```
固件(UEFI)
  └─ /EFI/BOOT/BOOT<ARCH>.EFI        自编译 GRUB，内置 5 行引导壳
       └─ search --file /grub.cfg   找到 U 盘/光盘上的主配置
            └─ configfile /grub.cfg 按 $grub_cpu 选 <arch>/kernel + initrd.img
                 └─ 内核解开 initrd → /init
                      ├─ 挂 devtmpfs/proc/sys，建 tmpfs(/run /tmp)
                      ├─ 三层加载驱动
                      ├─ 拷 rootfs 到 tmpfs，switch_root
                      └─ busybox init → openrc → agetty --autologin root
                           └─ /etc/profile.d/99-sysinfo.sh 打印硬件与 IP
                                （无 IP 时后台等 DHCP，地址变了补打网络信息）
```

## 体积构成（x86_64 initrd 155M）

| 项 | 解包大小 | 说明 |
|---|---|---|
| `/lib/modules` | ~135M | 全量 6.18 模块，硬件兼容性的来源 |
| `/usr` | ~80M | 工具集（含 python 依赖等） |
| `/lib/firmware` | ~1M | 用 `linux-firmware-none` 顶掉默认的 500M 全平台固件 |
| 其他 | ~50M | busybox/musl/openssl/locale |

要再瘦，只能裁剪模块（阶段六的工作），但会和「什么硬件都能认」冲突，需要权衡。

`GUI=1` 的镜像另算：x86_64 + xfce 是解包 477 M / initrd 199 M / ISO 233 M，
多出来的是 Xorg、GTK、XFCE 和字体（见下）。

## 图形界面的中文：为什么控制台英文而桌面中文

同一个「中文」需求，两条链路的技术上限完全不同：

| | 本机控制台（tty1，命令行模式） | 图形桌面（X，GUI=1） |
|---|---|---|
| 渲染者 | 内核 console + PSF 字体 | X + fontconfig + FreeType/Pango |
| 字形上限 | **512 个**（内核硬限制，实测 65536 字形被 `EINVAL` 拒绝） | 无（TrueType，按需取字形） |
| 结论 | 做不到，保持英文 | 默认中文 |

内核控制台那条路再说也没意义：Unifont 裁到 512 字形只能覆盖四百来个常用字，
结果是「有的字显示、有的字变方框」，比全英文更难用。所以控制台坚持英文，
中文只在图形界面和 SSH 里出现——两处都是真能显示，不是"看起来能"。

### 字体选型

| 候选 | apk | 实际占用 | 评价 |
|---|---|---|---|
| **font-noto-cjk**（选中） | 72 M | 19.5 M | 只留 `NotoSansCJK-Regular.ttc`。TTC 里同时有 **Sans** 和 **Mono** 两个字面，界面和终端一次解决；思源黑体的设计，小字号干净 |
| font-wqy-zenhei | 9 M | 16.3 M | 文泉驿正黑，2007 年的设计，笔画偏方偏窄，只有一个字面 |
| font-droid-nonlatin | 6.5 M | 4.3 M | Droid Sans Fallback，最省，但偏细、像 Android 4 时代 |
| Noto Sans SC 单文件（试过，弃用） | — | 10.1 M | 从 Google Fonts 取的单字重 TTF，观感同 Noto、比正黑还小 2.8 M，**但没有等宽面**，终端里汉字被拉松，只能弃用 |

选 `font-noto-cjk` 的决定因素是**终端**：它带的 `Noto Sans Mono CJK SC` 拉丁 0.5 em、
汉字 1 em，汉字正好占 2 个字符格。用别的中文字体配 DejaVu Sans Mono（0.602 em）时，
1 em 的汉字塞进 2 格会空出半格——`ls` 里的中文文件名看起来像被加了字距。
代价是包本身 72 M：构建时把 Sans/Serif × Regular/Bold 四个 ttc 删掉三个，
只留 Regular，89 M → 19.5 M。

### 字体族名（不止改 xfconf）

`config/fonts/local.conf` 把 `monospace` 和 `sans-serif` 两个通用族名 prefer 到 Noto。
这一步不能省：`xfce4-terminal` 默认字体是 `Monospace 12`，走的是 fontconfig 通用族名，
改 xfconf 里的 `MonospaceFontName` 影响不到它。`sans-serif` 一起指过去，
是为了让没显式设字体的 GTK 程序也用同一套拉丁设计（Source Sans）。

### 终端：字体跟系统一致，但必须是等宽面

`terminalrc` 里写的是 `FontName=Monospace 10`：族名经上面的别名落到
Noto Sans Mono CJK SC，和界面同一套设计、同一个字号（10）。

试过直接写界面那个比例字体（`Noto Sans CJK SC 10`）：中文确实不再被"拉松"，
但 `ls -l`、`df`、`smartctl` 的列全歪了——终端是字符格排版，比例字体没有列可言。
所以「跟随系统字体」在这里落成：**同一族、同一字号、等宽面**。

### 面板时钟的字号必须显式写

`xfce4-panel` 的 clock 插件不写 `digital-time-font` 时用内建默认值，实测数字墨迹只有
**8 px**，而左边「所有应用程序」的汉字是 **14 px**（`Gtk/FontName` = 10pt），
一眼就能看出右上角小一号。所以 `config/xfce/xfce4-panel.xml` 里显式写
`digital-time-font = Sans 11`（`Sans` 经 `local.conf` 落到 Noto Sans CJK SC）。

字号不是随便定的：数字的字面高度只有汉字的 ~0.71，同一 pt 下永远显小。

| 时钟字号 | 数字墨迹 | 与 10pt 汉字（14 px）比 |
|---|---|---|
| 8pt（插件默认） | 8 px | 0.57，明显小一圈 |
| **11pt（当前）** | 11 px | 0.79 |
| 13pt | 13 px | 0.93 |
| 14pt | 14 px | 1.00，视觉等高 |

选 11 而不是 14 是主观取舍：14 与菜单齐平但时钟会更抢眼；要改只动这一个值。

### 终端：为什么要补一刀 SHELL

tty1 的图形会话由 `/usr/local/bin/linuxpe-gui` 直接 exec `startx`，不经过 login，
`SHELL` 沿用了 init 传下来的 `/bin/sh`（busybox）。`xfce4-terminal` 起 shell 时优先看
`$SHELL`，不读 `/etc/passwd`——于是 `/etc/passwd` 里 root 明明写着 `/bin/bash`，
终端里跑的却是 ash。修法是在 `linuxpe-gui` 里 `export SHELL=/bin/bash`（一行）。
SSH 会话不受影响：sshd 会按 passwd 设置 `SHELL`。

### 翻译

Alpine 把 gettext 目录拆进了 `-lang` 子包，主包装完一句中文都没有。
所以每个 XFCE 组件都要对应加一个 `xxx-lang`（`packages-gui-xfce.txt` 里两份清单并排写，
加组件时别只加本体）。`-lang` 带的是全语言，`gtk+3.0-lang` 一个就 10 M，
构建时把 `/usr/share/locale` 裁到只剩 `zh_CN/zh_TW/zh_HK`：21 M → 2.2 M。
程序里的原文是英文，删掉别的语言只会退回英文，不会缺字。

### 语言环境

musl 没有 glibc 那套 locale 数据库，但它的 gettext 会解析 `LANG=zh_CN.UTF-8`
并去 `/usr/share/locale/zh_CN/LC_MESSAGES/*.mo` 找翻译，所以不需要 `locale-gen`。
关键是**变量要在起 X 之前就在环境里**：tty1 的图形会话由 `/usr/local/bin/linuxpe-gui`
直接 exec，不经过 login，`/etc/profile.d/00-lang.sh` 对它无效——LANG 和 TZ
都写在这个脚本里（不写 TZ 的话面板时钟会显示 UTC，差 8 小时）。

不含输入法：`fcitx5` + `fcitx5-chinese-addons` 约 30 M，还要给 GTK 配输入法模块。
这一版只解决「界面看得懂」，打字仍是英文。

整体代价实测：解包 22 M（字体 19.5 M + 翻译 2.2 M），zstd -19 压完 12 M。

