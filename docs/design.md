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
