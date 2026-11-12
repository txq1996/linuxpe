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

# xfdesktop 启动时如果 /backdrop 属性还不存在，会先画内置蓝色渐变壁纸，
# 等兜底脚本改完再重画，看起来就是"先出壁纸，再变纯色"。
# 所以在会话起来之前就把深色属性写进 xfconf：xfconfd 是 D-Bus 激活的，
# 这里先把会话总线起好（startxfce4 发现已经有总线就不会再起一个）。
if [ -z "$DBUS_SESSION_BUS_ADDRESS" ] && command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax --exit-with-session)"
fi
/usr/local/bin/linuxpe-backdrop --early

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

            # 桌面背景改深色纯色（显示器名不固定，进会话后按实际路径改）
            mkdir -p "$R/usr/local/bin" "$R/root/.config/autostart"
            cp "$REPO/config/xfce/linuxpe-backdrop.sh" "$R/usr/local/bin/linuxpe-backdrop"
            chmod 755 "$R/usr/local/bin/linuxpe-backdrop"
            cp "$REPO/config/xfce/linuxpe-backdrop.desktop" "$R/root/.config/autostart/"
            ;;
        *)
            die "未知桌面 DESKTOP=$DESKTOP"
            ;;
    esac
    chmod 755 "$R/root/.xinitrc"

    # 精简菜单：Exec 指向的程序不存在的 .desktop 直接删掉，
    # 免得菜单/设置里出现点了没反应的条目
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

    # xorg-server 硬依赖 mesa-egl，会拖进 libgallium + libLLVM（约 225M）。
    # 这套桌面只用 X11 2D（pixman/fb），不需要 GL，把大块二进制去掉。
    rm -f "$R"/usr/lib/libLLVM.so.* "$R"/usr/lib/libgallium-*.so 2>/dev/null
    rm -rf "$R"/usr/lib/dri
    # spirv-tools 只是 mesa 的调试工具，X11 2D 用不到
    rm -f "$R"/usr/bin/spirv-*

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
