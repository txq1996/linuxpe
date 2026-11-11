# 踩坑记录

按「现象 → 根因 → 处理」记录，都是实际调试出来的，不是猜的。

---

## 1. initrd 里所有模块都加载不了，`/sys/block` 只有 ramN

**现象**：启动后没有任何磁盘和网卡，`ls /sys/block` 只列出 `ram0..ram15`。

**根因**：`modules.dep` 是 0 行。构建时用宿主机的 `depmod -b <树> <kver>` 重建索引，
宿主机 depmod 版本和目标内核 6.18 对不上，直接生成了一个空文件，把 rootfs 里原来那份正确的覆盖掉了。
busybox/kmod 的 modprobe 读不到依赖关系，静默失败。

**处理**：模块先解压成 `.ko`（`.ko.gz` 一并处理，避免内核对压缩模块支持差异），
再用**目标 rootfs 自己的** depmod 重建：`chroot <rootfs> depmod -b /tmp/irtree <kver>`。

---

## 2. 网卡、磁盘、键盘全部不出现（Hyper-V 里表现为键盘敲不动）

**现象**：模块文件都在 initrd 里，`modules.dep` 也正常，但设备就是不出现。

**根因**：内核探测设备发生在很早的阶段，那时 initramfs 的 `/sbin/modprobe` 还不可用（或 `/proc` 未挂载），
`request_module()` 全部失败；之后没有任何机制再触发一次，设备就一直是「有硬件、没驱动」的状态。
Hyper-V 尤其明显：合成键盘挂在 VMBus 上，**VMBus 本身没加载，键盘设备根本不存在**，
`hyperv-keyboard` 模块再全也没用。

**处理**：`init` 里分三层加载：

1. 先加载总线驱动本身：`hv_vmbus` `virtio` `virtio_pci` `virtio_mmio`
2. 再加载常见外设：`hv_storvsc` `hv_netvsc` `hyperv_keyboard` `hyperv_drm` `virtio_blk` `ahci` `nvme` `e1000` …
3. 最后对 `/sys/bus/*/devices/*/uevent` 写 `add` 重放一轮，让**所有**设备按 modalias 自动匹配驱动

等价于 `udevadm trigger`，但只依赖 busybox，不需要 udev。

---

## 3. `df /` 报 `can't find mount point`

**现象**：系统能跑，但 `df -h /` 报错，`findmnt /` 什么都没有。

**根因**：initramfs 的根是 `rootfs`（ramfs），它不是一个挂载点，不会出现在 `/proc/self/mountinfo` 里。
试过 `mount --bind / /` 也没用，df 仍然按路径查不到。

**处理**：不用 ramfs 当最终根。`init` 建一个 tmpfs，把 rootfs 拷进去，`switch_root` 切过去。
好处有三个：`/` 是真实挂载点（df/findmnt 正常）、tmpfs 页面可回收可换出、旧 ramfs 被 switch_root 释放所以占用不翻倍。

代价是启动时多一次 266M 的拷贝（约 2 秒）。

---

## 4. `apk add` 下载 146M 内核包时卡死

**现象**：`apk add linux-lts` 卡在某个包不动，缓存几十 KB/s 地涨，几十分钟不结束。
同一个 URL 用 curl 下载是 14 MB/s。

**根因**：apk 3.0 的单流下载器在这种镜像上表现极差，与网络无关。

**处理**：绕开 apk 的下载器 ——
先 `apk add --simulate` 拿到完整的包名+版本列表，解析 APKINDEX 得到 main/community 归属，
用 `xargs -P 16 curl -O` 并行抓到本地目录，最后 `apk add --no-network /本地目录/*.apk` 离线安装。
`scripts/lib.sh` 里的 `fetch_packages()` 就是干这个的。

---

## 5. QEMU 的 ARM 固件卡在版本横幅

**现象**：`qemu-system-aarch64 -M virt -cpu max` 加 AAVMF，串口只输出
`UEFI firmware (version ...)` 一行，然后什么都不发生。

**根因**：`-cpu max` 与 AAVMF 不兼容，固件在初始化阶段就挂了。

**处理**：`-cpu cortex-a72 -smp 4`，并且加 `-device virtio-gpu-pci`（给固件一个 GOP）。

---

## 6. loongarch64 内核在 `i8042_flush` 崩溃

**现象**：QEMU loongarch virt 上内核 oops，`Unable to handle kernel paging request`，
调用栈在 `i8042_flush+0x58`。

**根因**：QEMU 的 loongarch virt 不提供 ACPI 表（`System description tables not found`），
内核仍去探测 i8042 键盘控制器，读了一个不存在的地址。真机有完整 ACPI，不会走到这条路径。

**处理**：测试时加 `initcall_blacklist=i8042_init`。这只是模拟器环境的绕法，不进产品配置。

---

## 7. loongarch64 在 QEMU 里看不到网卡

**根因**：同上，没有 ACPI 表 → PCI 总线枚举不出来 → 任何 PCI 网卡（e1000/virtio-net-pci）都不出现；
而 loongarch 的 virt 机器又没有 virtio-mmio 总线，`virtio-net-device` 也挂不上。

**结论**：模拟环境测不了 loongarch 的网络，属环境限制。用户在真机（3A5000/3A6000 + UEFI/ACPI）不受影响。

---

## 8. xorriso 做 ISO 的两个坑

- `-no-emulation-boot` 不被识别，mkisofs 兼容模式里要写 **`-no-emul-boot`**
- `-e` 的路径是**相对 ISO 树根**的，引导镜像必须放在树里，不能指到树外的绝对路径

另外 `mkfs.vfat -F16` 在 8M 上会报 "too small"，El Torito 引导镜像用 16M。

---

## 9. 串口 getty 不能用 `getty -a`

busybox 的 `getty` 没有 autologin 选项，用 util-linux 的 `agetty --autologin root` 才有。
另外 inittab 里**不要写不存在的串口**（比如 x86 上写 `ttyS1`），init 会不断 respawn 失败进程。

---

## 10. QEMU 参数顺序

`-device usb-storage,bus=xhci.0` 必须写在 `-device qemu-xhci,id=xhci` **之后**，否则报
`Bus 'xhci.0' not found`。QEMU 按命令行顺序创建对象。

---

## 11. 控制台中文为什么做不了（结论：放弃，控制台保持英文）

**现象**：想在 tty1 上显示中文，做了字体却只覆盖部分汉字。

**过程**：

1. 用 GNU Unifont 的 `unifont.hex` 生成 16x16 PSF2，65536 个字形（BMP 全量）。
   `setfont` 报 `ioctl(KDFONTOP): Invalid argument` —— 内核直接拒绝。
2. 降成 512 字形后可以加载，截图确认汉字能渲染。
3. 但 512 是硬上限，只能装 ASCII + 约 400 个常用字，生僻字/新词一律显示空白。

**根因**：Linux 内核虚拟控制台的字形数上限是 **512**（`MAX_GLYPH`），编译期固定，
不是发行版限制，Debian/Ubuntu 的控制台同样显示不了中文。真正的中文控制台要靠用户态终端
（fbterm / kmscon / zhcon），Alpine 稳定仓库没有，只有 edge/testing 里有 kmscon，
依赖 DRM，且三个架构覆盖不全。

**决定**：控制台保持英文，中文只在 SSH 会话里提供（那里没有字形限制，是完整支持）。

**附带的两个坑（做 PSF2 时踩到的）**：

- PSF2 头部 magic 是 **按字节写 `72 B5 4A 86`**，其余字段小端。写成小端 magic 会报 `bad utf8`。
- kbd 的 PSF2 unicode 表既不是 UTF-16 也不是固定 2 字节，而是**每个字形一条 UTF-8 序列 + `0xFF` 分隔**。
  写成 UTF-16 会报 `Bad input file size`。判断方法：解压任意真实 `.psf.gz`，
  看 `hdrsize+charcount*charsize` 之后那段字节，就能看出是 UTF-8 文本。

`tools/mk-psf2.py` 实现了这两点，可作参考。

