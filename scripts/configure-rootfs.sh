#!/bin/bash
# 配置 rootfs：主机名 / root 密码 / 自动登录 / 默认 bash / 硬件信息 / sshd / DHCP
# 用法: sudo ./scripts/configure-rootfs.sh <rootfs> <arch>
source "$(dirname "$0")/lib.sh"

R=${1:?}; ARCH=${2:?}
HOST=${HOST:-linux}
ROOT_PASS=${ROOT_PASS:-root}
GUI=${GUI:-0}          # GUI=1: tty1 直接进超轻量 X 桌面（见 config/packages-gui*.txt）
DESKTOP=${DESKTOP:-fluxbox}

mount --bind /dev "$R/dev" 2>/dev/null || true
mount -t proc proc "$R/proc" 2>/dev/null || true
mount -t sysfs sysfs "$R/sys" 2>/dev/null || true

# --- root 密码（直接写 shadow，不依赖 crypt 工具链）-----------------------
HASH=$(openssl passwd -6 "$ROOT_PASS")
awk -v h="$HASH" 'BEGIN{FS=OFS=":"} $1=="root"{$2=h} {print}' "$R/etc/shadow" > "$R/etc/.shadow.new"
mv "$R/etc/.shadow.new" "$R/etc/shadow"
chmod 600 "$R/etc/shadow"

# --- 默认 shell 用 bash ----------------------------------------------------
awk 'BEGIN{FS=OFS=":"} $1=="root"{$7="/bin/bash"} {print}' "$R/etc/passwd" > "$R/etc/.passwd.new"
mv "$R/etc/.passwd.new" "$R/etc/passwd"
chmod 644 "$R/etc/passwd"
[ -x "$R/bin/bash" ] || warn "rootfs 里没有 /bin/bash，登录会退回 sh"

# --- 主机名 ---------------------------------------------------------------
echo "$HOST" > "$R/etc/hostname"
cat > "$R/etc/hosts" <<EOF
127.0.0.1	localhost $HOST
::1		localhost $HOST
EOF

# --- sshd -----------------------------------------------------------------
S="$R/etc/ssh/sshd_config"
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/'               "$S"
sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/'  "$S"
sed -i 's/^#*PermitEmptyPasswords.*/PermitEmptyPasswords no/'       "$S"
grep -q '^PermitRootLogin'        "$S" || echo 'PermitRootLogin yes'        >> "$S"
grep -q '^PasswordAuthentication' "$S" || echo 'PasswordAuthentication yes' >> "$S"

# --- 自动登录：tty1(图形控制台) + 本架构串口 -------------------------------
case "$ARCH" in
    aarch64) CON=ttyAMA0 ;;
    *)       CON=ttyS0 ;;
esac

if [ "$GUI" = 1 ]; then
    TTY1_LINE='tty1::respawn:/usr/local/bin/linuxpe-gui'
else
    TTY1_LINE='tty1::respawn:/sbin/agetty --autologin root --noclear tty1 linux'
fi

cat > "$R/etc/inittab" <<EOF
# /etc/inittab —— busybox init
::sysinit:/sbin/openrc sysinit
::sysinit:/sbin/openrc boot
::wait:/sbin/openrc default

::ctrlaltdel:/sbin/reboot
::shutdown:/sbin/openrc shutdown

# 本机控制台，自动以 root 登录
$TTY1_LINE
EOF

if [ "$ARCH" = aarch64 ]; then
    echo "ttyAMA0::respawn:/sbin/agetty --autologin root -L ttyAMA0 115200 vt100" >> "$R/etc/inittab"
else
    echo "ttyS0::respawn:/sbin/agetty --autologin root -L ttyS0 115200 vt100"   >> "$R/etc/inittab"
fi

# --- 可选：超轻量 X 桌面（GUI=1）------------------------------------------
# tty1 进 X，tty2 保留一个 root shell；串口不受影响。
if [ "$GUI" = 1 ]; then
    echo 'tty2::respawn:/sbin/agetty --autologin root --noclear tty2 linux' >> "$R/etc/inittab"

    mkdir -p "$R/usr/local/bin"
    cat > "$R/usr/local/bin/linuxpe-gui" <<'EOF'
#!/bin/sh
# tty1 的图形会话：先让 udev 枚举键鼠，再启动 X。
# linuxpe 平时只有 mdev，而 Xorg 的 libinput 只认 udev 的枚举结果。
export HOME=/root
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

# 这里没有经过 login，/etc/profile.d/00-lang.sh 不会被执行，所以语言要在
# 起 X 之前显式设好：X 下的所有程序都是从这里继承环境变量的。
# 不设的话界面全是英文（.mo 在，只是没有 LANG 去选它）。
export LANG=zh_CN.UTF-8
export LC_ALL=zh_CN.UTF-8
export LC_CTYPE=zh_CN.UTF-8

# 时区同理：/etc/profile.d/tz.sh 只有 login shell 读得到，X 会话不读，
# 不设的话面板时钟显示 UTC（比北京时间慢 8 小时）。
[ -r /etc/timezone ] && TZ=$(cat /etc/timezone) && export TZ

# 这里没有 login，SHELL 继承自 init（/bin/sh），终端模拟器会照着它起 shell，
# 于是 tty1 里的终端跑的是 busybox ash 而不是 bash。
export SHELL=/bin/bash

# GRUB 菜单选 Command Line 时，tty1 直接给登录 shell，不起 X
case " $(cat /proc/cmdline 2>/dev/null) " in
    *linuxpe.mode=console*)
        exec /sbin/agetty --autologin root --noclear tty1 linux ;;
esac

mkdir -p /run/udev /tmp/.X11-unix

if ! pidof udevd >/dev/null 2>&1; then
    for d in /usr/lib/udev/udevd /lib/udev/udevd "$(command -v udevd 2>/dev/null)"; do
        [ -n "$d" ] && [ -x "$d" ] && { "$d" --daemon 2>/dev/null; break; }
    done
fi
udevadm trigger --action=add >/dev/null 2>&1
udevadm settle --timeout=5 >/dev/null 2>&1

exec startx -- :0 vt1 -nolisten tcp
EOF
    chmod 755 "$R/usr/local/bin/linuxpe-gui"

    case "$DESKTOP" in
        fluxbox)
            cat > "$R/root/.xinitrc" <<'EOF'
#!/bin/sh
# 关闭 X 服务端内建的屏保与 DPMS：维护盘不允许自行变黑或关屏
xset s off 2>/dev/null
xset -dpms 2>/dev/null
xset s noblank 2>/dev/null
fbsetroot -solid '#2e3440' 2>/dev/null
xterm -fa 'DejaVu Sans Mono' -fs 11 -bg '#1e1e1e' -fg '#dcdcdc' &
exec fluxbox
EOF
            mkdir -p "$R/root/.fluxbox"
            cat > "$R/root/.fluxbox/menu" <<'EOF'
[begin] (linuxpe)
  [exec] (Terminal) {xterm}
  [exec] (Restart Fluxbox) {fluxbox -restart}
  [separator]
  [exit] (Exit)
[end]
EOF
            ;;
        xfce)
            cat > "$R/root/.xinitrc" <<'EOF'
#!/bin/sh
# 先让 X 用输出设备的首选（通常也是最高）分辨率，再起会话
xrandr --auto 2>/dev/null

# 禁止休眠、待机与关屏。这里关掉的是 X 服务端内建的屏保与 DPMS；
# xfce4-power-manager 的同类设置写在 xfce4-power-manager.xml，两层互为兜底。
xset s off 2>/dev/null
xset -dpms 2>/dev/null
xset s noblank 2>/dev/null

# xfdesktop 启动时如果 /backdrop 属性还不存在，会先画内置蓝色渐变壁纸，
# 等兜底脚本改完再重画，看起来就是"先出壁纸，再变纯色"。
# 所以在会话起来之前就把深色属性写进 xfconf：xfconfd 是 D-Bus 激活的，
# 这里先把会话总线起好（startxfce4 发现已经有总线就不会再起一个）。
if [ -z "$DBUS_SESSION_BUS_ADDRESS" ] && command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax --exit-with-session)"
fi
/usr/local/bin/linuxpe-backdrop --early

# 面板的电池插件仅在带电池的设备上启用：无电池时 xfce4-power-manager 会绘制空状态
# 电池图标（带闪电），显示效果不如不显示。
# 面板配置中带有 plugin-6，此处按实际硬件将 6 从 plugin-ids 中移除。
ids="1 2 3 4 5"
for d in /sys/class/power_supply/*; do
    [ -r "$d/type" ] && [ "$(cat "$d/type" 2>/dev/null)" = "Battery" ] && { ids="1 2 3 4 5 6"; break; }
done
set --
for id in $ids; do set -- "$@" -t int -s "$id"; done
# xfconfd 是 D-Bus 激活的，刚起会话总线时可能还没就绪（写失败是静默的），
# 所以写完回读对一遍，不对就重试几次。
i=0
while [ "$i" -lt 10 ]; do
    xfconf-query -c xfce4-panel -p /panels/panel-1/plugin-ids "$@" >/dev/null 2>&1
    got=$(xfconf-query -c xfce4-panel -p /panels/panel-1/plugin-ids 2>/dev/null | tr '\n' ' ')
    [ "${got% }" = "$ids" ] && break
    i=$((i + 1))
    sleep 1
done

exec startxfce4
EOF
            # xfce4-session 需要 dbus 会话总线；startxfce4 会用 dbus-launch
            chroot "$R" rc-update add dbus default 2>/dev/null || true

            # 预置面板/窗管/外观：只留一条顶栏，取消 4 个工作区，深色主题
            XF="$R/root/.config/xfce4/xfconf/xfce-perchannel-xml"
            mkdir -p "$XF"
            cp "$REPO/config/xfce/xfce4-panel.xml" "$XF/"
            cp "$REPO/config/xfce/xfwm4.xml"       "$XF/"
            cp "$REPO/config/xfce/xsettings.xml"   "$XF/"
            # 不休眠、不待机、不关屏（合盖也不动作）
            cp "$REPO/config/xfce/xfce4-power-manager.xml" "$XF/"

            # 桌面背景改深色纯色（显示器名不固定，进会话后按实际路径改）
            mkdir -p "$R/usr/local/bin" "$R/root/.config/autostart"
            cp "$REPO/config/xfce/linuxpe-backdrop.sh" "$R/usr/local/bin/linuxpe-backdrop"
            chmod 755 "$R/usr/local/bin/linuxpe-backdrop"
            cp "$REPO/config/xfce/linuxpe-backdrop.desktop" "$R/root/.config/autostart/"

            # 终端字体跟随系统：用通用族名 Monospace + 与界面相同的字号 10。
            # 族名经 /etc/fonts/local.conf 的别名落到 Noto Sans Mono CJK SC，
            # 和界面同一套设计、同一字号。这里必须用等宽面：界面那个比例字体
            # 放进终端会把 ls -l / df 的列排歪（实测过）。
            mkdir -p "$R/root/.config/xfce4/xfce4-terminal"
            cat > "$R/root/.config/xfce4/xfce4-terminal/terminalrc" <<'EOF'
[Configuration]
FontName=Monospace 10
EOF
            ;;
        *)
            die "未知桌面 DESKTOP=$DESKTOP"
            ;;
    esac
    chmod 755 "$R/root/.xinitrc"

    # --- 触控板：改成 Windows 精密触控板的操作逻辑 ------------------------
    # libinput 出厂默认把「轻触点击」关掉（必须用力按压），物理按压又按触控板
    # 底部左右分区判键，和 Windows 的单指/两指习惯不一样。这段只匹配 udev
    # 标记为 Touchpad 的设备，外接鼠标与轨迹球不受影响。
    #
    # 装到 /usr/share/X11/xorg.conf.d：Alpine 的 Xorg 以它为配置目录
    # （Xorg.0.log: "Using system config directory"），实测 X 启动时会打印
    # Applying InputClass "linuxpe touchpad" 及全部 Option，属性随之生效。
    mkdir -p "$R/usr/share/X11/xorg.conf.d"
    cp "$REPO/config/xorg/30-linuxpe-touchpad.conf" "$R/usr/share/X11/xorg.conf.d/"

    # --- 中文：字体裁剪与族名兜底 -----------------------------------------
    # font-noto-cjk 装了 4 个 ttc（Sans/Serif × Regular/Bold，合计 89M），
    # 只用得上 Regular 那一个：界面取里面的 Sans 面，终端取 Mono 面，
    # Bold 交给 GTK 合成（中文界面很少用粗体，省 19M 值）。
    NOTODIR="$R/usr/share/fonts/noto"
    if [ -d "$NOTODIR" ]; then
        find "$NOTODIR" -maxdepth 1 -type f -name '*.ttc' \
            ! -name 'NotoSansCJK-Regular.ttc' -delete 2>/dev/null || true
        cp "$REPO/config/fonts/OFL-Noto-CJK.txt" "$NOTODIR/" 2>/dev/null || true
        ok "  字体保留: $(ls "$NOTODIR" 2>/dev/null | tr '\n' ' ')"
    else
        warn "没有 /usr/share/fonts/noto（font-noto-cjk 没装上？界面会是方框）"
    fi

    # 通用族名（monospace / sans-serif）指向中文字体，终端才会用 Mono 面
    mkdir -p "$R/etc/fonts"
    cp "$REPO/config/fonts/local.conf" "$R/etc/fonts/local.conf"

    # --- 中文：翻译裁剪 ---------------------------------------------------
    # -lang 子包携带全部语言（gtk+3.0-lang 单个即 10M），全部保留会使 initrd
    # 增大约 20M。程序内原文均为英文，删除非中文目录只会退回英文，不会造成缺字。
    if [ -d "$R/usr/share/locale" ]; then
        find "$R/usr/share/locale" -mindepth 1 -maxdepth 1 -type d \
            ! -name 'zh_CN' ! -name 'zh_TW' ! -name 'zh_HK' ! -name 'zh_SG' \
            -exec rm -rf {} + 2>/dev/null || true
        ok "  翻译目录保留: $(ls "$R/usr/share/locale" 2>/dev/null | tr '\n' ' ')"
    fi

    # 字体缓存打进镜像：不建的话第一次开图形界面要现场扫一遍字体库，
    # 桌面出来会慢一两秒（虽然也就一两秒，但没必要）。
    [ -x "$R/usr/bin/fc-cache" ] && chroot "$R" fc-cache -f >/dev/null 2>&1 || true

    # 打印实际生效的字体（界面 / 等宽各一条），构建日志里就能看出对不对
    if [ -x "$R/usr/bin/fc-match" ]; then
        CJK=$(chroot "$R" fc-match -f '%{family}' 'sans:lang=zh-cn' 2>/dev/null || true)
        MONO=$(chroot "$R" fc-match -f '%{family}' 'monospace:lang=zh-cn' 2>/dev/null || true)
        ok "  界面字体: ${CJK:-（无！界面会是方框）}   等宽字体: ${MONO:-（无！）}"
    fi

    # exo 自带两个 launcher 存根（Exec=exo-open --launch WebBrowser/MailReader）。
    # 镜像内没有浏览器与邮件客户端，保留即为两个无法启动的菜单项；
    # 下述「Exec 不存在则删除」的规则无法覆盖它们——exo-open 本身是存在的。
    rm -f "$R/usr/share/applications/xfce4-mail-reader.desktop" \
          "$R/usr/share/applications/xfce4-web-browser.desktop"

    # 精简菜单：删除 Exec 所指向的程序不存在的 .desktop，
    # 避免菜单与设置中出现无法启动的条目
    for f in "$R"/usr/share/applications/*.desktop; do
        [ -f "$f" ] || continue
        line=$(sed -n 's/^Exec=//p' "$f" | head -1)
        exe=$(echo "$line" | awk '{print $1}' | tr -d '"')
        if [ "$exe" = "env" ]; then
            exe=$(echo "$line" | awk '{for (i = 2; i <= NF; i++) if ($i !~ /=/) { print $i; exit }}')
        fi
        [ -n "$exe" ] || continue
        case "$exe" in
            /*) [ -x "$R$exe" ] && continue ;;
            *)  if [ -x "$R/usr/bin/$exe" ] || [ -x "$R/bin/$exe" ] \
                   || [ -x "$R/usr/sbin/$exe" ] || [ -x "$R/sbin/$exe" ]; then
                    continue
                fi ;;
        esac
        rm -f "$f"
    done

    # --- 去掉 GL 栈（约 224M）---------------------------------------------
    # xorg-server 硬依赖 mesa-egl，会连带装入 libgallium（42M）与 llvm22-libs
    # （182M，libgallium 直接链接其符号）。这套桌面只用 X11 2D（pixman），
    # 不需要 GL。
    #
    # 必须整条链一起删：若只删 libgallium/libLLVM 而留下 libGL.so.1，会得到
    # 一个符号全部无法解析的 libGL。libepoxy 打开它即失败，xfwm4 因此起不来
    # （Alpine 的 XFCE 4.20 还经 libglycin 加载窗口图标，同一路径），表现为
    # 会话里只有 xfce4-session、没有窗口管理器，且首屏黑屏被拖到约两分钟。
    rm -f "$R"/usr/lib/libLLVM.so.* "$R"/usr/lib/libgallium-*.so 2>/dev/null
    rm -rf "$R"/usr/lib/dri
    # spirv-tools 只是 mesa 的调试工具
    rm -f "$R"/usr/bin/spirv-*
    # GL/EGL 用户态入口一并移除，让 dlopen 干净失败并回退软件渲染
    rm -f "$R"/usr/lib/libGL.so.* "$R"/usr/lib/libGLX.so.* "$R"/usr/lib/libGLdispatch.so.* \
          "$R"/usr/lib/libEGL.so.* "$R"/usr/lib/libGLESv2.so.* "$R"/usr/lib/libOpenGL.so.* \
          "$R"/usr/lib/xorg/modules/extensions/libglx.so 2>/dev/null

    ok "GUI=1: tty1 进 $DESKTOP，tty2 为 root shell"
fi

# --- 登录时打印硬件/IP ----------------------------------------------------
mkdir -p "$R/etc/profile.d"
cp "$REPO/config/sysinfo.sh" "$R/etc/profile.d/99-sysinfo.sh"
chmod 755 "$R/etc/profile.d/99-sysinfo.sh"

# --- 网络：lo + 所有网卡 DHCP（常驻服务，覆盖热插拔）---------------------
cat > "$R/etc/network/interfaces" <<'EOF'
auto lo
iface lo inet loopback
EOF

# 开机跑一次的 `local` 脚本管不到后插的 USB 网卡，改用常驻巡检服务
mkdir -p "$R/usr/local/sbin"
cp "$REPO/config/net-dhcp.sh" "$R/usr/local/sbin/linuxpe-net-dhcp"
chmod 755 "$R/usr/local/sbin/linuxpe-net-dhcp"

cat > "$R/etc/init.d/linuxpe-net" <<'EOF'
#!/sbin/openrc-run

description="Auto DHCP for every NIC, including hotplugged USB NICs"

command="/usr/local/sbin/linuxpe-net-dhcp"
command_background="yes"
pidfile="/run/linuxpe-net-dhcp.pid"

depend() {
    need localmount
    after mdev udev networking
}

start_pre() {
    checkpath --directory --mode 0700 /run/linuxpe-net-dhcp
}
EOF
chmod 755 "$R/etc/init.d/linuxpe-net"

# --- 启动脚本：内核参数 linuxpe.script=<URL> ----------------------------
mkdir -p "$R/usr/local/sbin"
cp "$REPO/config/bootscript.sh" "$R/usr/local/sbin/linuxpe-bootscript"
chmod 755 "$R/usr/local/sbin/linuxpe-bootscript"

cat > "$R/etc/init.d/linuxpe-bootscript" <<'EOF'
#!/sbin/openrc-run
description="Fetch and run the script given by linuxpe.script= on the kernel command line"

depend() {
    need localmount
    after linuxpe-net
}

start() {
    if ! grep -q 'linuxpe\.script=' /proc/cmdline 2>/dev/null; then
        einfo "linuxpe.script not set, nothing to do"
        return 0
    fi
    ebegin "Fetching boot script"
    start-stop-daemon --start --background --make-pidfile \
        --pidfile /run/linuxpe-bootscript.pid \
        --exec /usr/local/sbin/linuxpe-bootscript
    eend $?
}

stop() {
    start-stop-daemon --stop --pidfile /run/linuxpe-bootscript.pid --retry TERM/5 >/dev/null 2>&1
    rm -f /run/linuxpe-bootscript.pid
    return 0
}
EOF
chmod 755 "$R/etc/init.d/linuxpe-bootscript"

# --- 服务自启 -------------------------------------------------------------
for svc in sshd networking linuxpe-net linuxpe-bootscript local; do
    chroot "$R" rc-update add "$svc" default 2>/dev/null || true
done
chroot "$R" rc-update del hwclock boot 2>/dev/null || true

# --- ssh host key 预生成 ---------------------------------------------------
chroot "$R" ssh-keygen -A >/dev/null 2>&1 || true

# --- 中文：只做 locale，不做控制台字体 -------------------------------------
# 内核控制台硬限制 512 个字形，无法覆盖真实中文（实测 65536 字形被内核
# 以 EINVAL 拒绝），所以控制台一律英文。locale 仍然设成中文，SSH 会话里
# 任意中文/文件名/文档都正常。
cat > "$R/etc/profile.d/00-lang.sh" <<'EOF'
export LANG=zh_CN.UTF-8
export LC_ALL=zh_CN.UTF-8
export LC_CTYPE=zh_CN.UTF-8
EOF
chmod 644 "$R/etc/profile.d/00-lang.sh"

# --- 时区 / issue / motd --------------------------------------------------
echo "Asia/Shanghai" > "$R/etc/timezone"
echo 'export TZ=Asia/Shanghai' > "$R/etc/profile.d/tz.sh"

cat > "$R/etc/issue" <<EOF
linuxpe  Alpine Linux $(cat "$R/etc/alpine-release" 2>/dev/null)  ($ARCH)
EOF

cat > "$R/etc/motd" <<EOF

 linuxpe   Alpine Linux $(cat "$R/etc/alpine-release" 2>/dev/null)  ($ARCH)
 everything runs in RAM - the boot media can be removed
 type 'sysinfo' to print hardware and network again
 (Chinese text is supported in SSH sessions; the console is English only)

EOF

# --- 把 sysinfo 做成命令，随时可再看一次 ----------------------------------
mkdir -p "$R/usr/local/bin"
cat > "$R/usr/local/bin/sysinfo" <<'EOF'
#!/bin/sh
SYSINFO_FORCE=1
export SYSINFO_FORCE
. /etc/profile.d/99-sysinfo.sh
EOF
chmod 755 "$R/usr/local/bin/sysinfo"

umount "$R/sys" 2>/dev/null || true
umount "$R/proc" 2>/dev/null || true
umount "$R/dev" 2>/dev/null || true

ok "host=$HOST shell=$(awk -F: '$1=="root"{print $7}' "$R/etc/passwd") autologin_entries=$(grep -c autologin "$R/etc/inittab") hostkeys=$(ls "$R"/etc/ssh/ssh_host_* 2>/dev/null | wc -l)"
