#!/bin/sh
# 内核参数 linuxpe.script=<URL> 指定一个脚本（http/https），开机后自动取回来执行：
#   - 网络没通就一直重试（每 5 秒一次，不放弃）
#   - 取回后存到 /run/linuxpe/boot.sh
#   - 有 X（GUI 模式）就在弹出的 xfce4-terminal 里跑，输出看得见也能交互
#   - 没有 X 就把输出打到 /dev/console
# 用法：GRUB 里按 e 在 linux 行末尾加 linuxpe.script=http://192.168.1.10/setup.sh

URL=$(tr ' ' '\n' < /proc/cmdline | sed -n 's/^linuxpe\.script=//p' | head -n1)
[ -n "$URL" ] || exit 0

STATE=/run/linuxpe
TARGET=$STATE/boot.sh
LOG=/var/log/linuxpe-bootscript.log
mkdir -p "$STATE" /var/log

log() {
    msg="linuxpe-bootscript: $*"
    echo "$msg" > /dev/kmsg 2>/dev/null
    echo "$(date '+%F %T') $msg" >> "$LOG" 2>/dev/null
}

log "waiting for network: $URL"
tries=0
while :; do
    if curl -fsSL --max-time 60 -o "$TARGET.part" "$URL" 2>>"$LOG"; then
        mv -f "$TARGET.part" "$TARGET"
        chmod 755 "$TARGET"
        break
    fi
    tries=$((tries + 1))
    [ $((tries % 12)) -eq 0 ] && log "still not reachable, retrying"
    sleep 5
done
log "saved $(wc -c < "$TARGET") bytes"

# GUI 模式下 X 可能还没起来，最多等 120 秒
i=0
while [ $i -lt 120 ] && [ ! -S /tmp/.X11-unix/X0 ]; do
    sleep 1
    i=$((i + 1))
done

if [ -S /tmp/.X11-unix/X0 ]; then
    log "running in a terminal window"
    DISPLAY=:0 XAUTHORITY=/root/.Xauthority \
        xfce4-terminal --title="linuxpe: $URL" --hold \
        --command="sh -c '/bin/sh $TARGET 2>&1 | tee -a $LOG'" \
        >/dev/null 2>&1 &
else
    log "no X, running on console"
    setsid sh -c "/bin/sh $TARGET </dev/null 2>&1 | tee -a $LOG >/dev/console" &
fi
