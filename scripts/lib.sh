#!/bin/bash
# 公共变量与函数，由其他构建脚本 source。
# shellcheck disable=SC2034

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=${WORK:-$HOME/linuxpe-work}
OUT=${OUT:-$WORK/out}
DIST=${DIST:-$REPO/dist}

# --- Alpine 版本 -----------------------------------------------------------
# 默认跟随当前稳定版：ALPINE_BRANCH=latest-stable，构建时解析出具体分支与
# 最新的正式版号（解析后 ALPINE_BRANCH 会被改写为 v3.x，供下载与仓库路径使用）。
# 需要复现历史构建时可固定为具体分支与版本：
#   ALPINE_BRANCH=v3.24 ALPINE_VER=3.24.4
# 无法联网解析时退回 ALPINE_FALLBACK_*，保证离线也能继续。
ALPINE_BRANCH=${ALPINE_BRANCH:-latest-stable}
ALPINE_VER=${ALPINE_VER:-}
ALPINE_FALLBACK_BRANCH=${ALPINE_FALLBACK_BRANCH:-v3.24}
ALPINE_FALLBACK_VER=${ALPINE_FALLBACK_VER:-3.24.4}

# --- 软件源 ----------------------------------------------------------------
# MIRROR     构建期下载（minirootfs、APKINDEX、apk 包）使用。
# APK_MIRROR 写入镜像的 /etc/apk/repositories，决定成品内 apk 的默认源。
# 两者可分别覆盖，例如海外 CI 用官方 CDN 构建、成品仍指向国内镜像。
MIRROR=${MIRROR:-https://mirrors.cloud.tencent.com/alpine}
FALLBACK_MIRROR=${FALLBACK_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
APK_MIRROR=${APK_MIRROR:-https://mirrors.cloud.tencent.com/alpine}

ARCHES=${ARCHES:-"x86_64 aarch64 loongarch64"}
ZSTD_LEVEL=${ZSTD_LEVEL:-19}

# 三个架构的 GRUB target 与 EFI 文件名
target_for() {
    case "$1" in
        x86_64)      echo x86_64-efi ;;
        aarch64)     echo arm64-efi ;;
        loongarch64) echo loongarch64-efi ;;
        *)           return 1 ;;
    esac
}

efi_name_for() {
    case "$1" in
        x86_64)      echo BOOTX64.EFI ;;
        aarch64)     echo BOOTAA64.EFI ;;
        loongarch64) echo BOOTLOONGARCH64.EFI ;;
        *)           return 1 ;;
    esac
}

# 输出辅助：mep 打步骤标题，ok / warn / die 打结果
mep()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ok\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m err\033[0m %s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" = 0 ] || die "需要 root，请用 sudo 运行"; }

# apk 自带下载器在大包上速率极低（实测 146M 内核包只有几十 KB/s），
# 因此不用 apk 下载，改为解析 APKINDEX 后用 curl 并行抓取。
fetch_packages() {
    local arch=$1 list=$2 dest=$3 jobs=${4:-16}
    local base="$MIRROR/$ALPINE_BRANCH"
    mkdir -p "$dest" /tmp/lp-idx

    for r in main community; do
        [ -f "/tmp/lp-idx/$r.tgz" ] && [ "$(stat -c %Y "/tmp/lp-idx/$r.tgz")" -gt $(( $(date +%s) - 86400 )) ] || {
            curl -sL --max-time 90 -o "/tmp/lp-idx/$r.tgz" "$base/$r/$arch/APKINDEX.tar.gz" \
                || curl -sL --max-time 90 -o "/tmp/lp-idx/$r.tgz" "$FALLBACK_MIRROR/$ALPINE_BRANCH/$r/$arch/APKINDEX.tar.gz"
        }
        rm -rf "/tmp/lp-idx/$r"; mkdir -p "/tmp/lp-idx/$r"
        tar -xzf "/tmp/lp-idx/$r.tgz" -C "/tmp/lp-idx/$r" 2>/dev/null
        awk -F: '/^P:/{p=$2} /^V:/{print p" "$2}' "/tmp/lp-idx/$r/APKINDEX" \
            > "/tmp/lp-idx/$arch-$r.map"
    done

    : > "/tmp/lp-urls-$arch.txt"
    local missing=0 n v repo f
    while read -r n v; do
        [ -z "$n" ] && continue
        if grep -qx "$n $v" "/tmp/lp-idx/$arch-main.map"; then repo=main
        elif grep -qx "$n $v" "/tmp/lp-idx/$arch-community.map"; then repo=community
        else echo "$n $v" >> "/tmp/lp-missing-$arch.txt"; missing=$((missing + 1)); continue; fi
        f="$n-$v.apk"
        [ -f "$dest/$f" ] && continue
        echo "$base/$repo/$arch/$f" >> "/tmp/lp-urls-$arch.txt"
    done < "$list"

    [ -s "/tmp/lp-urls-$arch.txt" ] && \
        ( cd "$dest" && xargs -a "/tmp/lp-urls-$arch.txt" -P "$jobs" -n 1 curl -sL --max-time 300 -O )

    [ "$missing" -gt 0 ] && warn "$arch 有 $missing 个包在索引里找不到（见 /tmp/lp-missing-$arch.txt）"
    ok "$arch 本地包 $(ls -1 "$dest" | wc -l) 个，$(du -sh "$dest" | cut -f1)"
}

# 解析版本：默认按 latest-stable 取当前稳定分支的最新正式版，并把分支落成具
# 体值（v3.24），因为镜像内的 /etc/apk/repositories 必须写死分支——写成
# latest-stable 会在下个大版本发布后与已安装的包错配。
# 结果缓存 6 小时，避免每次构建步骤都联网。
resolve_alpine_ver() {
    local req=${ALPINE_BRANCH} cache="$WORK/.alpine-version" \
          c_req c_branch ver src idx

    # 显式指定版本时只需反推分支（3.24.4 → v3.24）
    if [ -n "$ALPINE_VER" ]; then
        if [ "$req" = latest-stable ]; then
            ALPINE_BRANCH="v${ALPINE_VER%.*}"
        elif [ "${ALPINE_VER%.*}" != "${req#v}" ]; then
            die "ALPINE_VER=$ALPINE_VER 与 ALPINE_BRANCH=$req 不匹配"
        fi
        return 0
    fi

    if [ -s "$cache" ]; then
        read -r c_req c_branch ver < "$cache" || true
        if [ "$c_req" = "$req" ] && [ -n "$c_branch" ] && [ -n "$ver" ] \
           && [ $(( $(date +%s) - $(stat -c %Y "$cache") )) -lt 21600 ]; then
            ALPINE_BRANCH=$c_branch
            ALPINE_VER=$ver
            ok "Alpine ${ALPINE_BRANCH#v} 最新正式版 $ALPINE_VER（缓存）"
            return 0
        fi
    fi

    for src in "$MIRROR" "$FALLBACK_MIRROR"; do
        idx=$(curl -fsSL --max-time 60 "$src/$req/releases/x86_64/" 2>/dev/null) || continue
        ver=$(printf '%s\n' "$idx" \
            | sed -En 's#.*alpine-minirootfs-([0-9]+\.[0-9]+\.[0-9]+)-x86_64\.tar\.gz.*#\1#p' \
            | sort -V -u | tail -n1)
        [ -n "$ver" ] || continue
        # latest-stable 目录下只有当前分支的发布，由版本号即可反推分支
        if [ "$req" = latest-stable ]; then
            ALPINE_BRANCH="v${ver%.*}"
        else
            ALPINE_BRANCH=$req
        fi
        ALPINE_VER=$ver
        mkdir -p "$WORK" 2>/dev/null || true
        printf '%s %s %s\n' "$req" "$ALPINE_BRANCH" "$ALPINE_VER" > "$cache" 2>/dev/null || true
        ok "Alpine ${ALPINE_BRANCH#v} 最新正式版 $ALPINE_VER"
        return 0
    done

    ALPINE_BRANCH=$ALPINE_FALLBACK_BRANCH
    ALPINE_VER=$ALPINE_FALLBACK_VER
    warn "无法解析 Alpine $req 的最新版本，退回 $ALPINE_VER（可用 ALPINE_VER 显式指定）"
}

resolve_alpine_ver
