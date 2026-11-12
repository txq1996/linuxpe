#!/bin/sh
# Print a hardware / network summary at login (sourced by /etc/profile).
# Console output is English on purpose: the Linux kernel console is limited to
# 512 glyphs, so a CJK font cannot cover real Chinese. Chinese works over SSH,
# where LANG=zh_CN.UTF-8 is already set for the session.

if [ -z "$SYSINFO_FORCE" ]; then
    case $- in
        *i*) ;;
        *) return 0 2>/dev/null || exit 0 ;;
    esac
fi

[ -r /proc/cpuinfo ] || return 0 2>/dev/null || exit 0

cpu_model=$(awk -F': ' '/^model name/{print $2; exit}' /proc/cpuinfo)
[ -z "$cpu_model" ] && cpu_model=$(awk -F': ' '/^(CPU part|Model|Hardware)/{print $2; exit}' /proc/cpuinfo)
# ARM reports a part number; turn it into something readable
case "$cpu_model" in
    0xd03) cpu_model="ARM Cortex-A53" ;;
    0xd04) cpu_model="ARM Cortex-A35" ;;
    0xd05) cpu_model="ARM Cortex-A55" ;;
    0xd07) cpu_model="ARM Cortex-A57" ;;
    0xd08) cpu_model="ARM Cortex-A72" ;;
    0xd09) cpu_model="ARM Cortex-A73" ;;
    0xd0a) cpu_model="ARM Cortex-A75" ;;
    0xd0b) cpu_model="ARM Cortex-A76" ;;
    0xd0c) cpu_model="ARM Neoverse-N1" ;;
    0xd0d) cpu_model="ARM Cortex-A77" ;;
    0xd40) cpu_model="ARM Neoverse-V1" ;;
    0xd49) cpu_model="ARM Neoverse-N2" ;;
esac
[ -z "$cpu_model" ] && cpu_model="$(uname -m) CPU"
cores=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)

mem_total=$(awk '/^MemTotal:/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)
mem_used=$(awk '/^MemAvailable:/{a=$2} /^MemTotal:/{t=$2} END{printf "%.1f GiB", (t-a)/1048576}' /proc/meminfo)
swap_total=$(awk '/^SwapTotal:/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)
rootfs=$(findmnt -n -o FSTYPE / 2>/dev/null || echo mem)
up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
[ -n "$up" ] && up="$((up / 60))m $((up % 60))s" || up="?"

vendor=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)
product=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
[ -z "$product" ] && product=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null)
[ -z "$product" ] && product="unknown"
platform=$(echo "$vendor $product" | sed 's/^ *//;s/  */ /g')

BAR="--------------------------------------------------------------------------"

# --- 电池 ------------------------------------------------------------------
# 笔记本/平板才有；台式机和绝大多数虚拟机没有 /sys/class/power_supply/*/type=Battery，
# 这时整行不打，不留空行。多电池（外置+内置）用逗号连起来。
# LINUXPE_POWER_DIR 只是为了让这条逻辑能在没有电池的机器上测。
battery_info() {
    _out=""
    for _d in "${LINUXPE_POWER_DIR:-/sys/class/power_supply}"/*; do
        [ -r "$_d/type" ] || continue
        [ "$(cat "$_d/type" 2>/dev/null)" = "Battery" ] || continue
        _cap=$(cat "$_d/capacity" 2>/dev/null)
        [ -n "$_cap" ] || continue
        _st=$(cat "$_d/status" 2>/dev/null | tr 'A-Z' 'a-z')
        _item="${_cap}%${_st:+ $_st}"
        _out="${_out:+$_out, }$_item"
    done
    [ -n "$_out" ] && printf '%s' "$_out"
    return 0
}

echo
echo "$BAR"
printf ' Host      %s\n' "$(hostname)"
printf ' OS        Alpine Linux %s   %s\n' "$(cat /etc/alpine-release 2>/dev/null)" "$(uname -m)"
printf ' Kernel    %s\n' "$(uname -r)"
printf ' Platform  %s\n' "$platform"
printf ' CPU       %s  (%s cores)\n' "$cpu_model" "$cores"
printf ' Memory    %s / %s    swap %s    root %s\n' "$mem_used" "$mem_total" "$swap_total" "$rootfs"
battery=$(battery_info)
[ -n "$battery" ] && printf ' Battery   %s\n' "$battery"
printf ' Uptime    %s\n' "$up"
echo "$BAR"

# --- 网络信息 --------------------------------------------------------------
# 只保留真正有 IPv4 地址的物理网卡行（没地址的网卡在 brief 输出里只有 2 列）
net_addrs() {
    ip -4 -br a 2>/dev/null | grep -vE '^lo\b' | awk 'NF >= 3'
}

print_network() {
    echo " Network"
    addrs=$(net_addrs)
    if [ -n "$addrs" ]; then
        echo "$addrs" | sed 's/^/    /'
    else
        echo "    no address yet (DHCP may still be running, or check the cable)"
    fi
    gw=$(ip route show default 2>/dev/null | awk '/^default/{print $3; exit}')
    [ -n "$gw" ] && printf '    gateway %s\n' "$gw"
}

print_ssh() {
    echo " SSH"
    if rc-service sshd status >/dev/null 2>&1; then
        ip4=$(net_addrs | awk 'NR==1{split($3,x,"/"); print x[1]}')
        printf '    running    ssh root@%s\n' "${ip4:-<this-host>}"
    else
        echo "    not running"
    fi
}

# 后台监视：开机时 DHCP 还没拿到地址，就每隔 2 秒看一次；地址出现或变化时
# 把整段网络信息补打到当前终端。最多盯 30 分钟，之后静默退出。
watch_network() {
    prev=$(net_addrs)
    waited=0
    while [ "$waited" -lt 1800 ]; do
        sleep 2
        waited=$((waited + 2))
        cur=$(net_addrs)
        [ "$cur" = "$prev" ] && continue
        prev=$cur
        [ -n "$cur" ] || continue
        printf '\n%s\n' "$BAR"
        printf ' Network updated  %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
        print_network
        print_ssh
        echo "$BAR"
        echo
    done
}

echo " Disks"
lsblk -o NAME,SIZE,TYPE,MODEL 2>/dev/null | sed 's/^/    /' | head -10 || echo "    none"

print_network
print_ssh
echo "$BAR"
echo

# 没有地址时留一个后台监视，DHCP 一拿到地址就把新的网络信息打出来
if [ -t 1 ] && command -v ip >/dev/null 2>&1 && [ -z "$(net_addrs)" ]; then
    echo " watching in the background - new network info is printed when the address changes"
    { ( watch_network ) </dev/null & } 2>/dev/null
fi
