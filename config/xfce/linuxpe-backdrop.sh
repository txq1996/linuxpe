#!/bin/sh
# 桌面背景统一成深色纯色：xfdesktop 默认是蓝色渐变，和深色主题不搭。
# 显示器名字不固定（Virtual-1 / HDMI-1 / eDP-1 ...），所以先问 xrandr，
# 再按 xfconf 的真实路径创建属性（-n 允许新建）。
export DISPLAY=${DISPLAY:-:0}
[ -n "$XAUTHORITY" ] || export XAUTHORITY=/root/.Xauthority

# 等 xfdesktop 起来，属性才有意义
sleep 2

n=0
for out in $(xrandr --query 2>/dev/null | awk '/ connected/{print $1}'); do
    base="/backdrop/screen0/monitor$out/workspace0"
    xfconf-query -c xfce4-desktop -p "$base/last-image"  -n -t string -s "" >/dev/null 2>&1
    xfconf-query -c xfce4-desktop -p "$base/image-style" -n -t int -s 0 >/dev/null 2>&1
    xfconf-query -c xfce4-desktop -p "$base/color-style" -n -t int -s 0 >/dev/null 2>&1
    xfconf-query -c xfce4-desktop -p "$base/rgba1" \
        -n -t double -s 0.10 -t double -s 0.11 -t double -s 0.14 -t double -s 1.0 \
        >/dev/null 2>&1
    n=$((n + 1))
done

# 有显示器就重载一下，让改动立刻生效
[ "$n" -gt 0 ] && xfdesktop --reload >/dev/null 2>&1
exit 0
