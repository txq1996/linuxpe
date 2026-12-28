# 故障排查记录

按「现象 → 根因 → 处理」记录构建与启动过程中遇到的实际问题，均为实测结论。

---

## 1. initrd 内所有模块无法加载，`/sys/block` 仅有 ramN

**现象**：启动后没有任何磁盘与网卡设备，`ls /sys/block` 只列出 `ram0..ram15`。

**根因**：`modules.dep` 为 0 行。构建时以宿主机的 `depmod -b <树> <kver>` 重建索引，
宿主机 depmod 版本与目标内核 6.18 不匹配，生成了空文件并覆盖 rootfs 中原本正确的一份。
busybox / kmod 的 modprobe 读不到依赖关系，静默失败。

**处理**：先将模块解压为 `.ko`（`.ko.gz` 一并处理，避免内核对压缩模块支持差异），
再用**目标 rootfs 自身的** depmod 重建：`chroot <rootfs> depmod -b /tmp/irtree <kver>`。

---

## 2. 网卡、磁盘、键盘全部不出现（Hyper-V 中表现为键盘无响应）

**现象**：模块文件均在 initrd 内，`modules.dep` 正常，但设备不出现。

**根因**：内核探测设备发生在极早阶段，此时 initramfs 的 `/sbin/modprobe` 尚不可用
（或 `/proc` 未挂载），`request_module()` 全部失败，之后没有机制再次触发，设备始终处于
「有硬件、无驱动」状态。Hyper-V 尤为明显：合成键盘挂载于 VMBus，**VMBus 本身未加载时
键盘设备根本不存在**，`hyperv-keyboard` 模块再完整也无济于事。

**处理**：`init` 内分三层加载：

1. 先加载总线驱动本身：`hv_vmbus` `virtio` `virtio_pci` `virtio_mmio`
2. 再加载常见外设：`hv_storvsc` `hv_netvsc` `hyperv_keyboard` `hyperv_drm` `virtio_blk`
   `ahci` `nvme` `e1000` 等
3. 最后向 `/sys/bus/*/devices/*/uevent` 写入 `add` 重放一轮，使**所有**设备按 modalias
   自动匹配驱动

等价于 `udevadm trigger`，但仅依赖 busybox，不需要 udev。

---

## 3. `df /` 报 `can't find mount point`

**现象**：系统可运行，但 `df -h /` 报错，`findmnt /` 无输出。

**根因**：initramfs 的根为 `rootfs`（ramfs），并非挂载点，不会出现在
`/proc/self/mountinfo` 中。`mount --bind / /` 亦无效，df 仍按路径查不到。

**处理**：不以 ramfs 作为最终根。`init` 建立 tmpfs，将 rootfs 复制进去后 `switch_root`。
三项收益：`/` 成为真实挂载点（df / findmnt 正常）、tmpfs 页面可回收可换出、旧 ramfs 被
switch_root 释放，占用不会翻倍。代价是启动时多一次约 266 M 的复制（约 2 秒）。

---

## 4. `apk add` 下载 146 M 内核包时停滞

**现象**：`apk add linux-lts` 卡在某个包，缓存以几十 KB/s 增长，数十分钟不结束；
同一 URL 用 curl 下载可达 14 MB/s。

**根因**：apk 3.0 的单流下载器在该镜像上表现不佳，与网络无关。

**处理**：在 chroot 内直接 `apk add $PKGS` 安装，构建期使用 `MIRROR`（失败时退回
`FALLBACK_MIRROR`），安装完成后把 `/etc/apk/repositories` 写回 `APK_MIRROR`。
此前「`apk add --simulate` 解析 → 并行 curl 下载 → 本地离线安装」的绕行方案已移除：
Alpine 3.25 的 apk 会拒绝安装非仓库来源的本地包（`You tried to add a non-repository
package to system`），导致所有目标包都未安装。

---

## 5. QEMU 的 ARM 固件停在版本横幅

**现象**：`qemu-system-aarch64 -M virt -cpu max` 配合 AAVMF，串口仅输出
`UEFI firmware (version ...)` 一行，随后无任何动作。

**根因**：`-cpu max` 与 AAVMF 不兼容，固件在初始化阶段即失败。

**处理**：改用 `-cpu cortex-a72 -smp 4`，并追加 `-device virtio-gpu-pci`（为固件提供 GOP）。

---

## 6. loongarch64 内核在 `i8042_flush` 处崩溃

**现象**：QEMU loongarch virt 上内核 oops，报 `Unable to handle kernel paging request`，
调用栈位于 `i8042_flush+0x58`。

**根因**：QEMU 的 loongarch virt 不提供 ACPI 表（`System description tables not found`），
内核仍去探测 i8042 键盘控制器，读取了不存在的地址。真机具备完整 ACPI，不会进入该路径。

**处理**：测试时追加 `initcall_blacklist=i8042_init`。此为模拟器环境的规避方式，不进入
产品配置。

---

## 7. loongarch64 在 QEMU 内无法识别网卡

**根因**：同上，缺少 ACPI 表导致 PCI 总线无法枚举，任何 PCI 网卡（e1000 / virtio-net-pci）
都不会出现；而 loongarch 的 virt 机型又没有 virtio-mmio 总线，`virtio-net-device` 同样
无法挂载。

**结论**：该架构的网络无法在模拟环境中验证，属于环境限制。真机（3A5000 / 3A6000，具备
UEFI/ACPI）不受影响。

---

## 8. xorriso 生成 ISO 的两个问题

- `-no-emulation-boot` 不被识别，mkisofs 兼容模式下须写作 **`-no-emul-boot`**
- `-e` 的路径相对于 **ISO 树根**，引导镜像必须置于树内，不能指向树外的绝对路径

另：`mkfs.vfat -F16` 在 8 M 镜像上会报 "too small"，El Torito 引导镜像取 16 M。

---

## 9. 串口 getty 不能使用 `getty -a`

busybox 的 `getty` 没有 autologin 选项，须使用 util-linux 的 `agetty --autologin root`。
另：inittab 中**不要写入不存在的串口**（例如在 x86 上写 `ttyS1`），否则 init 会不断
respawn 失败进程。

---

## 10. QEMU 参数顺序

`-device usb-storage,bus=xhci.0` 必须位于 `-device qemu-xhci,id=xhci` **之后**，否则报
`Bus 'xhci.0' not found`。QEMU 按命令行顺序创建对象。

---

## 11. 控制台中文不可行（结论：控制台保持英文）

**现象**：尝试在 tty1 显示中文，制作字体后仅覆盖部分汉字。

**过程**：

1. 以 GNU Unifont 的 `unifont.hex` 生成 16x16 PSF2，共 65536 个字形（BMP 全量）。
   `setfont` 报 `ioctl(KDFONTOP): Invalid argument`，被内核直接拒绝。
2. 降至 512 字形后可加载，截图确认汉字可渲染。
3. 但 512 为硬上限，只能容纳 ASCII 与约 400 个常用字，生僻字与新词一律空白。

**根因**：Linux 内核虚拟控制台的字形数上限为 **512**（`MAX_GLYPH`），编译期固定，不属于
发行版限制，Debian / Ubuntu 的控制台同样无法显示中文。真正的中文控制台需要用户态终端
（fbterm / kmscon / zhcon），Alpine 稳定仓库未提供，仅 edge/testing 有 kmscon，且依赖 DRM，
三种架构覆盖不全。

**决定**：控制台保持英文，中文仅在 SSH 会话中提供。

**附带的两个问题（制作 PSF2 时遇到）**：

- PSF2 头部 magic 须**按字节写 `72 B5 4A 86`**，其余字段小端。以 uint32 小端写入会报
  `bad utf8`。
- kbd 的 PSF2 unicode 表既非 UTF-16 也非固定 2 字节，而是**每个字形一条 UTF-8 序列，
  以 `0xFF` 分隔**。写成 UTF-16 会报 `Bad input file size`。判断方法：解压任意真实
  `.psf.gz`，查看 `hdrsize+charcount*charsize` 之后的字节即可确认。

`tools/mk-psf2.py` 实现了上述两点，可作为参考。

## 12. 图形界面为英文或方框（三项条件缺一不可）

**现象**：`GUI=1` 的镜像进入桌面后菜单仍为英文；或程序中文位置显示为方框。

**排查顺序**（三项条件相互独立）：

```bash
# 1) 会话内是否存在 LANG —— 缺失时翻译文件再完整也不会被选用
cat /proc/$(pgrep -n xfce4-panel)/environ | tr '\0' '\n' | grep -E '^(LANG|LC_ALL)='

# 2) 翻译是否存在（Alpine 拆分为 -lang 子包，不装主包不会携带）
ls /usr/share/locale/zh_CN/LC_MESSAGES/ | head      # 应可见 xfce4-panel.mo 等
LANG=zh_CN.UTF-8 xfconf-query --help | head -3      # 输出中文说明 gettext 链路正常

# 3) 是否存在含汉字的字体（有 .mo 但无字形 = 方框）
fc-list :lang=zh
fc-match 'Sans:lang=zh-cn'
```

**两个常见原因**：

- **LANG 未传入 X**。tty1 的图形会话由 `/usr/local/bin/linuxpe-gui` 直接 exec `startx`，
  不经过 login，`/etc/profile.d/*.sh` 不会被执行，LANG 与 TZ 必须在该脚本内显式 `export`。
  缺少 `TZ` 会使面板时钟显示 UTC。
- **只安装字体或只安装 `-lang`**。二者不可互替：字体决定能否绘制汉字，翻译决定绘制出的
  是中文还是英文原文。

**关于 musl**：Alpine 没有 glibc 的 locale 数据库，也不需要 `locale-gen` 或
`/usr/lib/locale/locale-archive`。musl 的 gettext 直接解析 `LANG`，将 `zh_CN.UTF-8` 拆为
`zh_CN` 后查找目录，因此在 Alpine 上 `LANG=zh_CN.UTF-8` 有效；`locale -a` 命令不存在属正常
现象，不代表不支持。

## 13. 终端内中文字距偏大（字形完整，仅间距异常）

**现象**：界面中文正常，但终端内 `ls` 输出的中文文件名逐字间隔过大。

**根因**：终端按字符格排版，格宽取自主字体的步进。除 `font-noto-cjk` 外的中文字体多为
1 em 宽的汉字，而 DejaVu Sans Mono 的步进为 **0.602 em**，汉字占 2 格即 1.204 em，多出
0.204 em 形成空隙。这不是缺陷，而是两款字体步进不匹配。

**判断**：

```bash
fc-match monospace          # 终端实际使用的字体
fc-match 'monospace:lang=zh-cn'
# 量步进（em=1000 时）：拉丁 A 与汉字「文」的比值应为 2.00
```

**修法**：使用带等宽面的中文字体（`Noto Sans Mono CJK SC`，拉丁 0.5 em、汉字 1 em），并在
`/etc/fonts/local.conf` 中将 `monospace` 族 prefer 至该字体。注意 `xfce4-terminal` 的默认
字体为 `Monospace 12`，解析 fontconfig 通用族名，**修改 xfconf 的 `MonospaceFontName`
对其无效**。

反例（已尝试）：Google Fonts 的 Noto Sans SC 单文件仅有比例面，界面观感良好，但终端中文
必然被拉宽，除非另配 0.5 em 步进的等宽拉丁字体。

## 14. 图形桌面内的终端启动的是 sh 而非 bash

**现象**：tty1 进入桌面后打开终端，`echo $0` 为 `sh`、`$SHELL` 为 `/bin/sh`；同一镜像
经 SSH 登录则为 bash。`/etc/passwd` 中 root 的 shell 明确为 `/bin/bash`。

**根因**：图形会话由 `/usr/local/bin/linuxpe-gui` 直接 exec `startx`，不经过 login，
`SHELL` 继承 init 传入的 `/bin/sh`（busybox）。`xfce4-terminal` 启动 shell 时优先读取
`$SHELL`，**不读取 `/etc/passwd`**，该行配置因此无效。

**判断**：

```bash
tr '\0' '\n' < /proc/$(pgrep -n xfce4-panel)/environ | grep SHELL
# 输出 SHELL=/bin/sh 即命中该问题；预期为 /bin/bash
```

**修法**：在 `linuxpe-gui` 中于 `exec startx` 之前 `export SHELL=/bin/bash`。
`/etc/profile.d/*.sh` 对此无效，该机制仅对 login shell 生效。

## 15. 修改 xfconf 面板属性后界面无变化

**现象**：`xfconf-query -c xfce4-panel -p /plugins/plugin-5/digital-time-font -s "Sans 20"`
返回成功，`-lv` 也能读到新值，但时钟外观无变化，容易误判为属性未生效。
（该属性实际有效，问题在于面板未重新布局。）

**根因**：面板将插件属性读入内存后，仅在收到通知时重新布局。以 `xfce4-panel -r` 尝试重启，
在 Alpine 上会经 D-Bus 报 `org.xfce.Panel was not provided by any .service files`，看似
已执行，实际未发生任何动作。

**判断**：修改属性后截图比对墨迹尺寸，未变化即未生效；或查看
`/root/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml` 的 mtime
（xfconfd 落盘需等待数十秒，内存中的值才是实时的）。

**修法**：修改配置后于**下次启动**生效（构建时写入 xml 即可，为推荐路径）。若需在运行中的
会话内立即生效，须终止面板并以会话自身的环境重新启动：

```bash
P=$(pgrep -o -f 'xfce4-panel$')
# 从 /proc/$P/environ 取 DISPLAY / DBUS_SESSION_BUS_ADDRESS 等，否则新进程无法连接会话总线
```

实测 `digital-time-font` 由 `Sans 11` 改为 `Sans 14`，时钟墨迹立即由 111×11 变为 139×14。

## 16. 图形会话只有 xfce4-session，没有窗口管理器，且黑屏很久

**现象**：`GUI=1` 镜像启动后，SSH/串口都正常，但画面长时间纯黑；`ps` 里只有
`xfce4-session` 与 `xfconfd`，看不到 `xfwm4` / `xfce4-panel` / `xfdesktop`。
手工执行 `xfwm4 --replace` 报 `Couldn't open libGL.so.1`。

**根因**：为缩减体积，`configure-rootfs.sh` 删掉了 `libgallium-*.so` 与
`libLLVM.so.*`（合计约 224 MiB），却留下了 `libGL.so.1`。mesa 26 的
`libGL.so.1` 直接链接 libgallium，符号全部来自该库（而 libgallium 又硬链接
libLLVM）——删掉依赖后，`ldd /usr/lib/libGL.so.1` 会列出数十个
`symbol not found`。libepoxy 打开这个半残的 libGL 即失败，xfwm4 因此无法启动；
xfce4-session 反复等待/重试窗口管理器，把首屏时间拖到两分钟。

注意 **libgallium 不能单独保留**：它同样硬依赖 libLLVM 的 `_ZN4llvm*` 符号，
只留前者依旧加载失败。要么整条 GL 链全留（+224 MiB 解包 / 约 65 MiB 压缩包），
要么全删。

**当时处理**（历史方案，现已不再裁剪）：删除 `libgallium` / `libLLVM` / `dri` /
`spirv-*` 的同时，把 GL 用户态入口一并移除——`libGL.so.*`、`libGLX.so.*`、
`libGLdispatch.so.*`、`libEGL.so.*`、`libGLESv2.so.*`、`libOpenGL.so.*` 与
Xorg 的 `extensions/libglx.so`。这样 `dlopen` 会干净地失败并回退到 X11 软件
渲染，而不是加载一个坏掉的库。

**当前状态**：用户软件需要完整的 OpenGL / EGL / GLES 与 DRI 驱动，构建不再删除 GL 栈，
`configure-rootfs.sh` 中已移除上述裁剪逻辑，`packages-gui.txt` 显式保留 `mesa` /
`mesa-gl` / `mesa-egl` / `mesa-gles` / `mesa-dri-gallium` / `llvm22-libs`。

**验证**（2026-11-12，Alpine 3.24.4 / mesa 26.1.6，QEMU + OVMF）：修复后
`xfwm4`、`xfce4-panel`、`xfdesktop`、`xfce4-power-manager` 均在开机约 55 秒内
全部就绪；打开终端可见完整标题栏与任务栏窗口项。

## 17. 传了 `GUI=1`，构建出来的却是命令行版

**现象**：按文档执行 `sudo -E GUI=1 DESKTOP=xfce ./scripts/01-build-rootfs.sh x86_64`，
构建日志显示只解析出约 196 个包（桌面版应为约 386 个），成品没有 X。

**根因**：Ubuntu 25.10 起默认 sudo 为 `sudo-rs`，它不支持 `-E`，只打印一行
`sudo: preserving the entire environment is not supported, '-E' is ignored`，
然后**继续执行**。环境变量并未传入，`GUI=1` 因此被静默丢弃。经典 sudo 无此问题。

**处理**：用环境变量赋值语法，两种 sudo 行为一致：

```bash
sudo GUI=1 DESKTOP=xfce ./scripts/01-build-rootfs.sh x86_64
# 或
sudo env GUI=1 DESKTOP=xfce WORK=/path ./scripts/01-build-rootfs.sh x86_64
```

`--preserve-env=GUI,DESKTOP` 同样有效。构建日志里「需要 386 个包」与
`GUI=1: tty1 进 xfce` 可作为是否生效的快速核对点。

## 18. CI 构建 aarch64/loongarch64 时报 `安装失败`，但日志显示包都装好了

**现象**：GitHub Actions 的 x86_64 rootfs 正常，轮到 aarch64 时：

```
* creating /boot/initramfs-lts for 6.18.63-0-lts
10 errors; 784.2 MiB in 400 packages
err 安装失败
```

但包数与 x86_64 完全一致（400 + grub 2 个），镜像其实已经可用。

**根因**：`01-build-rootfs.sh` 旧的成功判据是
「安装日志里含有 `error` 且不含 grub trigger」就 `die`。跨架构 chroot 依赖
qemu-user-static，post-install / trigger 脚本（`mkinitfs`、`fontconfig`、
`glib`、`gtk-update-icon-cache`、`ca-certificates` 等）在不同 qemu 版本下
表现不一致：本机 WSL（qemu 10.2 static-pie）全部成功，GitHub runner 上有
10 个失败，apk 于是在末尾汇总为 `10 errors;`。这属于**脚本缓存未生成**，
不是包安装失败——旧判据把两者混为一谈。

**处理**：改为以 `/lib/apk/db/installed` 为准核对包清单：

```
期望包（/tmp/lp-pkg-<arch>.txt 的第一列） ⊆ 已安装包（数据库里的 P: 行）
```

全部命中即视为成功；trigger 报错改为 `warn` 并打印原文，便于在 CI 日志里定位，
不再中断构建。同时让 workflow 用 `sudo make VAR=值` 传参，避免依赖 `sudo -E`。

**已知影响**：若 trigger 确实失败，字体缓存、glib schemas、图标缓存等可能未生成。
`configure-rootfs.sh` 已补跑 `fc-cache`；其余缓存由程序在首次运行时自行建立，
不阻断启动。
