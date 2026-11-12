#!/bin/sh
# linuxpe 后台网络服务：给所有网卡自动 DHCP
#
# 不使用仅在开机执行一次的 `local` 脚本：该方式无法覆盖启动后才枚举出来的 USB 网卡，
# 以及网线后插、驱动延迟就绪等情形。此处改为常驻巡检：
#   - 每 3 秒扫描一遍 /sys/class/net
#   - 网卡无 IPv4 地址且没有 udhcpc 在运行，则 `ip link set up` 并启动 udhcpc
#   - 载波消失（拔网线、拔卡）时终止该网卡的 udhcpc，重新接入后自动重新申请
# 不依赖 udev，仅有 mdev 的环境同样适用。

STATE=/run/linuxpe-net-dhcp
mkdir -p "$STATE" 2>/dev/null

has_ipv4() {
    ip -4 -o addr show dev "$1" 2>/dev/null | grep -q 'inet '
}

alive() {
    [ -f "$STATE/$1.pid" ] || return 1
    pid=$(cat "$STATE/$1.pid" 2>/dev/null)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 1
    # pid 可能已被别的进程复用，确认一下还是 udhcpc
    tr -d '\0' < "/proc/$pid/cmdline" 2>/dev/null | grep -q udhcpc
}

stop_dhcp() {
    [ -f "$STATE/$1.pid" ] || return 0
    pid=$(cat "$STATE/$1.pid" 2>/dev/null)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    rm -f "$STATE/$1.pid"
    # udhcpc 被 kill 时不一定跑 deconfig，这里自己清掉，否则网线插回来时
    # 会因为"已经有 IPv4"而不再重新申请
    ip -4 addr flush dev "$1" 2>/dev/null
    ip -4 route flush dev "$1" 2>/dev/null
    echo "linuxpe-net-dhcp: $1 link down, udhcpc stopped" > /dev/kmsg 2>/dev/null
}

start_dhcp() {
    ip link set "$1" up 2>/dev/null
    has_ipv4 "$1" && return 0
    alive "$1" && return 0
    # -f 前台运行，这样 $! 就是 udhcpc 本身；拿不到地址它会一直重试，
    # 地址变化（续租失败、换网段）也由它自己处理。
    udhcpc -f -i "$1" -s /usr/share/udhcpc/default.script </dev/null >/dev/null 2>&1 &
    echo $! > "$STATE/$1.pid"
    echo "linuxpe-net-dhcp: udhcpc started on $1" > /dev/kmsg 2>/dev/null
}

while :; do
    for d in /sys/class/net/*; do
        n=${d##*/}
        [ "$n" = lo ] && continue
        # 读不到 carrier（如 admin down、虚拟设备）按“有线”处理，交给 start_dhcp 去 up
        carrier=$(cat "$d/carrier" 2>/dev/null)
        if [ "$carrier" = 0 ]; then
            stop_dhcp "$n"
            continue
        fi
        start_dhcp "$n"
    done
    sleep 3
done
