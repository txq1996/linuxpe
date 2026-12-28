#!/bin/bash
# 安装 config/tools.txt 中声明的外部工具（GitHub latest Release，按架构下载并校验）
# 用法: sudo ./scripts/install-tools.sh <rootfs> <arch>
source "$(dirname "$0")/lib.sh"

R=${1:?}; ARCH=${2:?}
GUI=${GUI:-0}
LIST="$REPO/config/tools.txt"

release_arch_for() {
    case "$1" in
        x86_64)      echo amd64 ;;
        aarch64)     echo arm64 ;;
        loongarch64) echo loongarch64 ;;
        *)           die "不支持的架构 $1" ;;
    esac
}

# GitHub token：用于读取私有仓库的 latest Release；公开仓库可为空
TOKEN=${TOOLS_TOKEN:-${DIMG_TOKEN:-${GH_TOKEN:-${GITHUB_TOKEN:-}}}}

install_tool() {
    local name=$1 repo=$2 asset_tpl=$3 bins=$4 desktop=$5
    local rel_arch asset cache meta api auth=()
    rel_arch=$(release_arch_for "$ARCH")
    asset=${asset_tpl//\{arch\}/$rel_arch}
    cache="$WORK/dl/tools/$name"
    mkdir -p "$cache"

    if [ -n "$TOKEN" ]; then
        auth=(-H "Authorization: Bearer $TOKEN")
    fi

    mep "获取 $name latest ($repo / $asset)"
    meta="$cache/release.json"
    if ! curl -fsSL --max-time 60 "${auth[@]}" \
            -H 'Accept: application/vnd.github+json' \
            -o "$meta.tmp" \
            "https://api.github.com/repos/$repo/releases/latest"; then
        rm -f "$meta.tmp"
        if [ -z "$TOKEN" ] && [ "${GITHUB_ACTIONS:-}" != true ]; then
            warn "$repo 无法访问（私有仓库需设置 TOOLS_TOKEN），本地构建跳过 $name"
            return 0
        fi
        die "获取 $repo latest Release 失败：私有仓库请在 Secrets 配置 TOOLS_TOKEN"
    fi
    mv "$meta.tmp" "$meta"

    api="https://api.github.com/repos/$repo/releases/assets"
    local asset_id sums_id want=""
    asset_id=$(jq -r --arg n "$asset" '.assets[]? | select(.name==$n) | .id' "$meta" | head -n1)
    [ -n "$asset_id" ] && [ "$asset_id" != null ] || die "$repo latest Release 中没有 $asset"

    sums_id=$(jq -r '.assets[]? | select(.name=="SHA256SUMS") | .id' "$meta" | head -n1)
    if [ -n "$sums_id" ] && [ "$sums_id" != null ]; then
        curl -fsSL --max-time 60 "${auth[@]}" -H 'Accept: application/octet-stream' \
            -o "$cache/SHA256SUMS" "$api/$sums_id"
        want=$(awk -v f="$asset" '$2 == f {print $1; exit}' "$cache/SHA256SUMS")
        [ -n "$want" ] || die "$repo SHA256SUMS 中没有 $asset 的校验值"
    else
        warn "$repo Release 未提供 SHA256SUMS，跳过校验"
    fi

    if [ -n "$want" ] && [ -s "$cache/$asset" ] \
       && [ "$(sha256sum "$cache/$asset" | awk '{print $1}')" = "$want" ]; then
        ok "复用缓存 $cache/$asset"
    else
        curl -fsSL --max-time 300 "${auth[@]}" -H 'Accept: application/octet-stream' \
            -o "$cache/$asset.tmp" "$api/$asset_id" || die "下载 $repo/$asset 失败"
        if [ -n "$want" ]; then
            local got
            got=$(sha256sum "$cache/$asset.tmp" | awk '{print $1}')
            [ "$got" = "$want" ] || die "$asset 校验失败（期望 $want，实际 $got）"
        fi
        mv "$cache/$asset.tmp" "$cache/$asset"
        ok "$(du -h "$cache/$asset" | cut -f1)  $cache/$asset"
    fi

    local tmp
    tmp=$(mktemp -d)
    tar -xzf "$cache/$asset" -C "$tmp"
    install -d "$R/usr/local/bin"
    local bin src
    for bin in $bins; do
        src="$tmp/$bin"
        if [ ! -f "$src" ]; then
            src=$(find "$tmp" -maxdepth 3 -type f -name "$bin" | head -n1)
        fi
        [ -n "$src" ] && [ -f "$src" ] || die "$asset 中缺少可执行文件 $bin"
        install -m 755 "$src" "$R/usr/local/bin/$bin"
    done
    if [ -f "$tmp/LICENSE" ]; then
        install -d "$R/usr/share/licenses/$name"
        install -m 644 "$tmp/LICENSE" "$R/usr/share/licenses/$name/LICENSE"
    fi
    rm -rf "$tmp"
    ok "已安装 $name 到 /usr/local/bin（$bins）"

    if [ "$GUI" = 1 ] && [ -n "$desktop" ]; then
        local df="$REPO/config/tools/$desktop"
        [ -f "$df" ] || die "缺少桌面快捷方式模板 config/tools/$desktop"
        install -d "$R/root/Desktop" "$R/usr/share/applications"
        install -m 755 "$df" "$R/root/Desktop/$desktop"
        install -m 644 "$df" "$R/usr/share/applications/$desktop"
        ok "已创建桌面快捷方式 /root/Desktop/$desktop"
    fi
}

[ -f "$LIST" ] || die "缺少工具清单 $LIST"
while IFS='|' read -r name repo asset_tpl bins desktop; do
    name=${name%$'\r'}
    case "$name" in ''|'#'*) continue ;; esac
    [ -n "$repo" ] && [ -n "$asset_tpl" ] && [ -n "$bins" ] || die "工具清单格式错误: $name"
    install_tool "$name" "$repo" "$asset_tpl" "$bins" "$desktop"
done < "$LIST"
