#!/bin/bash
# 安装 config/tools.txt 中声明的外部工具（GitHub latest Release）
# 用法: sudo ./scripts/install-tools.sh <rootfs> <arch>
source "$(dirname "$0")/lib.sh"

R=${1:?}; ARCH=${2:?}
GUI=${GUI:-0}

case "$ARCH" in
    x86_64)      REL_ARCH=amd64 ;;
    aarch64)     REL_ARCH=arm64 ;;
    loongarch64) REL_ARCH=loongarch64 ;;
    *)           die "不支持的架构 $ARCH" ;;
esac

while IFS='|' read -r name repo asset_tpl bins desktop; do
    case "$name" in ''|'#'*) continue ;; esac
    asset=${asset_tpl//\{arch\}/$REL_ARCH}
    cache="$WORK/dl/tools/$name"
    base="https://github.com/$repo/releases/download/latest"
    mkdir -p "$cache"

    mep "安装 $name latest ($asset)"
    curl -fsSL --max-time 60 -o "$cache/SHA256SUMS" "$base/SHA256SUMS"
    want=$(awk -v f="$asset" '$2 == f {print $1; exit}' "$cache/SHA256SUMS")
    [ -n "$want" ] || die "$repo SHA256SUMS 中没有 $asset"

    if [ -s "$cache/$asset" ] && [ "$(sha256sum "$cache/$asset" | awk '{print $1}')" = "$want" ]; then
        ok "复用缓存 $cache/$asset"
    else
        curl -fsSL --max-time 300 -o "$cache/$asset.tmp" "$base/$asset"
        [ "$(sha256sum "$cache/$asset.tmp" | awk '{print $1}')" = "$want" ] || die "$asset 校验失败"
        mv "$cache/$asset.tmp" "$cache/$asset"
        ok "$(du -h "$cache/$asset" | cut -f1)  $cache/$asset"
    fi

    tmp=$(mktemp -d)
    tar -xzf "$cache/$asset" -C "$tmp"
    install -d "$R/usr/local/bin" "$R/usr/share/licenses/$name"
    for bin in $bins; do
        [ -f "$tmp/$bin" ] || die "$asset 中缺少 $bin"
        install -m 755 "$tmp/$bin" "$R/usr/local/bin/$bin"
    done
    install -m 644 "$tmp/LICENSE" "$R/usr/share/licenses/$name/LICENSE"
    rm -rf "$tmp"

    if [ "$GUI" = 1 ] && [ -n "$desktop" ]; then
        install -d "$R/root/Desktop" "$R/usr/share/applications"
        install -m 755 "$REPO/config/tools/$desktop" "$R/root/Desktop/$desktop"
        install -m 644 "$REPO/config/tools/$desktop" "$R/usr/share/applications/$desktop"
    fi
    ok "$name 已安装到 /usr/local/bin"
done < "$REPO/config/tools.txt"
