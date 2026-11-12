#!/bin/bash
# 01 — 构建某个架构的 rootfs（下载 minirootfs、并行抓包、离线安装、系统配置）
# 用法: sudo ./scripts/01-build-rootfs.sh <arch>
source "$(dirname "$0")/lib.sh"

ARCH=${1:?用法: $0 <arch>}
need_root

R="$WORK/build/$ARCH"
mkdir -p "$WORK/dl" "$WORK/repo/$ARCH" "$R"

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
# 镜像内的 apk 源（APK_MIRROR，默认腾讯云），与构建期下载源 MIRROR 相互独立
printf '%s\n%s\n' "$APK_MIRROR/$ALPINE_BRANCH/main" "$APK_MIRROR/$ALPINE_BRANCH/community" \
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
rm -rf "$R/tmp/repo" "$R/tmp/repo-noscripts"
mkdir -p "$R/tmp/repo" "$R/tmp/repo-noscripts"
while read -r n v; do
    [ -z "$n" ] && continue
    [ -f "$WORK/repo/$ARCH/$n-$v.apk" ] || die "缓存缺少 $n $v ($ARCH)"
    case "$n" in
        grub|grub-efi|grub-bios) cp "$WORK/repo/$ARCH/$n-$v.apk" "$R/tmp/repo-noscripts/" ;;
        *) cp "$WORK/repo/$ARCH/$n-$v.apk" "$R/tmp/repo/" ;;
    esac
done < "/tmp/lp-pkg-$ARCH.txt"
chroot "$R" /bin/sh -c "cd /tmp/repo && apk add --no-network --no-progress /tmp/repo/*.apk" \
    > "/tmp/lp-install-$ARCH.log" 2>&1 || true

# grub 的 trigger 会跑 grub-probe，chroot 里没有块设备必然失败；apk 会把 grub
# 记成 broken，之后在 PE 里每次 apk 操作都固定报一行 "1 error"，apk fix 也会
# 一直想把 grub 重装。所以 grub 单独装，跳过它的脚本（EFI 由 03 用 grub-mkimage
# 生成，运行期用不到这些 trigger）。
chroot "$R" /bin/sh -c "cd /tmp/repo-noscripts && apk add --scripts=no --no-network --no-progress /tmp/repo-noscripts/*.apk" \
    >> "/tmp/lp-install-$ARCH.log" 2>&1 || true
LOG="/tmp/lp-install-$ARCH.log"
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
rm -rf "$R/tmp/repo" "$R/tmp/repo-noscripts" "$R/var/cache/apk"/*

# apk add <本地.apk> 会把 "名字><校验和" 写进 world，而那些 .apk 装完就删了，
# 之后在 PE 里每次 apk 操作都会因为找不到对应文件默默记一次 "1 error"。
# 按 packages.txt 的显式清单重写成普通名字。
: > "$R/etc/apk/world"
for p in $(printf '%s\n' $PKGS | sort -u); do
    printf '%s\n\n' "$p" >> "$R/etc/apk/world"
done

mep "系统配置"
bash "$REPO/scripts/configure-rootfs.sh" "$R" "$ARCH"

ok "rootfs 完成 $(du -sh "$R" | cut -f1)  $R"
