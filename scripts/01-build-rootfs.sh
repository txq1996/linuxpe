#!/bin/bash
# 01 — 构建某个架构的 rootfs（下载 minirootfs、并行抓包、离线安装、系统配置）
# 用法: sudo ./scripts/01-build-rootfs.sh <arch>
source "$(dirname "$0")/lib.sh"

ARCH=${1:?用法: $0 <arch>}
need_root

R="$WORK/build/$ARCH"
mkdir -p "$WORK/dl" "$WORK/repo/$ARCH" "$R"

TARBALL="$WORK/dl/alpine-minirootfs-$ALPINE_VER-$ARCH.tar.gz"
if [ ! -f "$TARBALL" ]; then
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
printf '%s\n%s\n' "$MIRROR/$ALPINE_BRANCH/main" "$MIRROR/$ALPINE_BRANCH/community" \
    > "$R/etc/apk/repositories"

mep "更新索引"
chroot "$R" /sbin/apk update 2>&1 | tail -1

PKGS=$(grep -vE '^\s*(#|$)' "$REPO/config/packages.txt" | tr '\n' ' ')
# GUI=1 时叠加超轻量 X 桌面，默认构建不受影响
if [ "${GUI:-0}" = 1 ]; then
    DESKTOP=${DESKTOP:-fluxbox}
    GUI_PKGS="$REPO/config/packages-gui-$DESKTOP.txt"
    [ -f "$GUI_PKGS" ] || die "未知桌面 DESKTOP=$DESKTOP（可用: $(ls "$REPO"/config/packages-gui-*.txt | sed 's/.*packages-gui-//; s/\.txt//' | tr '\n' ' ')）"
    PKGS="$PKGS $(grep -vE '^\s*(#|$)' "$REPO/config/packages-gui.txt" | tr '\n' ' ')"
    PKGS="$PKGS $(grep -vE '^\s*(#|$)' "$GUI_PKGS" | tr '\n' ' ')"
fi
mep "解析依赖"
# shellcheck disable=SC2086
chroot "$R" /sbin/apk add --simulate $PKGS 2>&1 \
    | sed -n 's/.*Installing \([^ ]*\) (\(.*\)).*/\1 \2/p' > "/tmp/lp-pkg-$ARCH.txt"
ok "需要 $(wc -l < "/tmp/lp-pkg-$ARCH.txt") 个包"

fetch_packages "$ARCH" "/tmp/lp-pkg-$ARCH.txt" "$WORK/repo/$ARCH"

mep "离线安装到 rootfs"
# 只安装本次解析出的包：repo 缓存里可能残留旧版本/已从 packages.txt 移除的包，
# 直接 cp *.apk 会把它们一起装进 rootfs。
rm -rf "$R/tmp/repo"; mkdir -p "$R/tmp/repo"
while read -r n v; do
    [ -z "$n" ] && continue
    [ -f "$WORK/repo/$ARCH/$n-$v.apk" ] || die "缓存缺少 $n $v ($ARCH)"
    cp "$WORK/repo/$ARCH/$n-$v.apk" "$R/tmp/repo/"
done < "/tmp/lp-pkg-$ARCH.txt"
chroot "$R" /bin/sh -c "cd /tmp/repo && apk add --no-network --no-progress /tmp/repo/*.apk" \
    > "/tmp/lp-install-$ARCH.log" 2>&1 || true
grep -q 'error' "/tmp/lp-install-$ARCH.log" && \
    ! grep -qE 'grub-[0-9.]+-r[0-9]+\.trigger' "/tmp/lp-install-$ARCH.log" && {
        tail -5 "/tmp/lp-install-$ARCH.log"; die "安装失败"; }
tail -1 "/tmp/lp-install-$ARCH.log"
rm -rf "$R/tmp/repo" "$R/var/cache/apk"/*

mep "系统配置"
bash "$REPO/scripts/configure-rootfs.sh" "$R" "$ARCH"

ok "rootfs 完成 $(du -sh "$R" | cut -f1)  $R"
