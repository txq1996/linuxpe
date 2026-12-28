#!/bin/bash
# 01 — 构建某个架构的 rootfs（下载 minirootfs、直接安装软件包、系统配置）
# 用法: sudo ./scripts/01-build-rootfs.sh <arch>
source "$(dirname "$0")/lib.sh"

ARCH=${1:?用法: $0 <arch>}
need_root

R="$WORK/build/$ARCH"
mkdir -p "$WORK/dl" "$R"

TARBALL="$WORK/dl/alpine-minirootfs-$ALPINE_VER-$ARCH.tar.gz"
# 用 -s 而非 -f：上次中断留下的空文件不该被当作有效缓存
if [ ! -s "$TARBALL" ]; then
    mep "下载 $ARCH minirootfs"
    curl -sL --max-time 180 -o "$TARBALL" \
        "$MIRROR/$ALPINE_BRANCH/releases/$ARCH/alpine-minirootfs-$ALPINE_VER-$ARCH.tar.gz" \
        || curl -sL --max-time 180 -o "$TARBALL" \
        "$FALLBACK_MIRROR/$ALPINE_BRANCH/releases/$ARCH/alpine-minirootfs-$ALPINE_VER-$ARCH.tar.gz" \
        || die "下载失败"
fi
ok "$(du -h "$TARBALL" | cut -f1)  $TARBALL"

mep "解包到 $R"
rm -rf "$R"; mkdir -p "$R"
tar -xzf "$TARBALL" -C "$R"
cp /etc/resolv.conf "$R/etc/resolv.conf"
# 构建期用 MIRROR（可用备用源兜底）直接 apk add 安装；
# 安装完成后再把镜像内 /etc/apk/repositories 写回 APK_MIRROR。
set_repos() {
    printf '%s\n%s\n' "$1/$ALPINE_BRANCH/main" "$1/$ALPINE_BRANCH/community" \
        > "$R/etc/apk/repositories"
}
set_repos "$MIRROR"

# 包缓存：apk 下载的 .apk 与索引放在 $WORK/cache/apk，重复构建复用，不再重下
CACHE="$WORK/cache/apk"
mkdir -p "$CACHE" "$R/etc/apk/cache"
CACHE_MOUNTED=0
cleanup_cache() {
    if [ "$CACHE_MOUNTED" = 1 ]; then
        umount "$R/etc/apk/cache" 2>/dev/null || true
        CACHE_MOUNTED=0
    fi
}
trap cleanup_cache EXIT
if mount --bind "$CACHE" "$R/etc/apk/cache" 2>/dev/null; then
    CACHE_MOUNTED=1
else
    warn "无法挂载 apk 缓存目录 $CACHE，本次会重新下载软件包"
fi
apk_build() {
    if [ "$CACHE_MOUNTED" = 1 ]; then
        chroot "$R" /sbin/apk --cache-dir /etc/apk/cache "$@"
    else
        chroot "$R" /sbin/apk "$@"
    fi
}

mep "更新索引"
if ! apk_build update >/tmp/lp-update-$ARCH.log 2>&1; then
    warn "主源 $MIRROR 更新索引失败，改用备用源 $FALLBACK_MIRROR"
    set_repos "$FALLBACK_MIRROR"
    apk_build update 2>&1 | tail -1
else
    tail -1 /tmp/lp-update-$ARCH.log
fi

PKGS=$(grep -vE '^\s*(#|$)' "$REPO/config/packages.txt" | tr '\n' ' ')
# GUI=1 时叠加 XFCE 桌面（默认 xfce），默认构建不受影响
if [ "${GUI:-0}" = 1 ]; then
    DESKTOP=${DESKTOP:-xfce}
    GUI_PKGS="$REPO/config/packages-gui-$DESKTOP.txt"
    [ -f "$GUI_PKGS" ] || die "未知桌面 DESKTOP=$DESKTOP（可用: $(ls "$REPO"/config/packages-gui-*.txt | sed 's/.*packages-gui-//; s/\.txt//' | tr '\n' ' ')）"
    PKGS="$PKGS $(grep -vE '^\s*(#|$)' "$REPO/config/packages-gui.txt" | tr '\n' ' ')"
    PKGS="$PKGS $(grep -vE '^\s*(#|$)' "$GUI_PKGS" | tr '\n' ' ')"
fi
mep "解析依赖"
# shellcheck disable=SC2086
apk_build add --simulate $PKGS 2>&1 \
    | sed -n 's/.*Installing \([^ ]*\) (\(.*\)).*/\1 \2/p' > "/tmp/lp-pkg-$ARCH.txt"
ok "需要 $(wc -l < "/tmp/lp-pkg-$ARCH.txt") 个包"

# grub 的 trigger 会跑 grub-probe，chroot 里没有块设备必然失败；apk 会把 grub
# 记成 broken，之后在 PE 里每次 apk 操作都固定报一行 "1 error"，apk fix 也会
# 一直想把 grub 重装。所以 grub 单独装，跳过它的脚本（EFI 由 03 用 grub-mkimage
# 生成，运行期用不到这些 trigger）。
GRUB_PKGS=""
INSTALL_PKGS=""
for p in $PKGS; do
    case "$p" in
        grub|grub-efi|grub-bios) GRUB_PKGS="$GRUB_PKGS $p" ;;
        *) INSTALL_PKGS="$INSTALL_PKGS $p" ;;
    esac
done

mep "安装到 rootfs"
LOG="/tmp/lp-install-$ARCH.log"
: > "$LOG"
# shellcheck disable=SC2086
apk_build add --cache-packages --no-progress $INSTALL_PKGS >> "$LOG" 2>&1 || true
if [ -n "$GRUB_PKGS" ]; then
    # shellcheck disable=SC2086
    apk_build add --cache-packages --scripts=no --no-progress $GRUB_PKGS >> "$LOG" 2>&1 || true
fi
DB="$R/lib/apk/db/installed"
# 跨架构 chroot 下 post-install / trigger 常因模拟器差异失败（mkinitfs、
# fontconfig、gtk-update-icon-cache、udevadm 等），apk 会在末尾汇总成
# "N errors"，但包本身已全部装好。旧逻辑靠「日志里有没有 error」判成败，
# 在 aarch64 / loongarch64 上会误判，CI 因此中断。
# 改以 apk 的 installed 数据库核对：期望的包都在，就算安装成功。
[ -f "$DB" ] || die "缺少 apk 数据库 $DB"
awk -F: '/^P:/{print $2}' "$DB" | sort -u > "/tmp/lp-installed-$ARCH.txt"
awk '{print $1}' "/tmp/lp-pkg-$ARCH.txt" | sort -u > "/tmp/lp-expected-$ARCH.txt"
missing=$(comm -23 "/tmp/lp-expected-$ARCH.txt" "/tmp/lp-installed-$ARCH.txt")
if [ -n "$missing" ]; then
    grep -inE 'error|failed|not found' "$LOG" | head -20
    die "以下包未安装成功: $(echo "$missing" | tr '\n' ' ')"
fi

# trigger 报错只提示、不中断；把原文打出来，便于在 CI 日志里定位
if grep -qiE '^ERROR:|[0-9]+ errors;' "$LOG"; then
    warn "apk 的 post-install / trigger 脚本有报错（包已齐全，多为跨架构 chroot 环境差异）"
    grep -inE '^ERROR:|[0-9]+ errors;|\.trigger|not found' "$LOG" | head -20
fi
ok "apk 已安装 $(awk -F: '/^P:/{n++} END{print n+0}' "$DB") 个包"

# 成品内 apk 源写回 APK_MIRROR（与构建期 MIRROR 相互独立）
set_repos "$APK_MIRROR"
cleanup_cache
rmdir "$R/etc/apk/cache" 2>/dev/null || true
rm -rf "$R/var/cache/apk"/*

mep "安装预置工具"
bash "$REPO/scripts/install-tools.sh" "$R" "$ARCH"

mep "系统配置"
bash "$REPO/scripts/configure-rootfs.sh" "$R" "$ARCH"

ok "rootfs 完成 $(du -sh "$R" | cut -f1)  $R"
