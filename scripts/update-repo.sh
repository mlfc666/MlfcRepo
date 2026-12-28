#!/usr/bin/env bash
# 把各项目的最新 release 汇总成一个 pacman 仓库（repo/<arch>/）。
#
#   scripts/update-repo.sh               # 全部项目
#   scripts/update-repo.sh vscpush       # 只处理指定项目
#
# 环境变量：
#   ARCHS   要产出的架构，默认 "x86_64 aarch64"
#   GH_TOKEN  GitHub 令牌（CI 里由 GITHUB_TOKEN 提供），公开仓库其实不强求
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

WORK="$ROOT/.work"
: "${ARCHS:=x86_64 aarch64}"
TARGETS=("$@")
FAILED=0

mkdir -p "$WORK/assets" repo/x86_64 repo/aarch64

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }

# 从包内读 pkgname，用于删除同名旧版本
pkgname_of() { bsdtar -xOf "$1" .PKGINFO 2>/dev/null | sed -n 's/^pkgname = //p'; }

# 删掉与 keep 同名的旧包（同一个包只保留最新一份，避免仓库无限膨胀）
prune_old() {
  local dir="repo/$1" keep="$2" kn pn f
  [ -f "$dir/$keep" ] || return 0
  kn=$(pkgname_of "$dir/$keep")
  [ -n "$kn" ] || return 0
  for f in "$dir"/*.pkg.tar.zst; do
    [ -e "$f" ] || continue
    [ "$f" = "$dir/$keep" ] && continue
    pn=$(pkgname_of "$f")
    if [ "$pn" = "$kn" ]; then
      rm -f "$f"
      note "- 移除旧包 $(basename "$f")"
    fi
  done
  # 循环里最后一次比较为假时函数会返回 1，set -e 会当成致命错误
  return 0
}

asset_for() { # repo tag regex
  gh release view "$2" --repo "$1" --json assets --jq '.assets[].name' | grep -E "$3" | head -1 || true
}

# 按目标架构生成一份 makepkg 配置：重打包不涉及编译，只是让产物 arch 正确
makepkg_conf() { # arch out
  cp /etc/makepkg.conf "$2"
  case "$1" in
    x86_64)  sed -i 's|^CARCH=.*|CARCH="x86_64"|; s|^CHOST=.*|CHOST="x86_64-pc-linux-gnu"|' "$2" ;;
    aarch64) sed -i 's|^CARCH=.*|CARCH="aarch64"|; s|^CHOST=.*|CHOST="aarch64-unknown-linux-gnu"|' "$2" ;;
  esac
  printf '\nSRCDEST="%s"\n' "$WORK/assets" >> "$2"
}

while IFS=$'\t' read -r name kind repo x86_re arm_re; do
  [[ -z "${name:-}" || "$name" == \#* ]] && continue
  if ((${#TARGETS[@]})) && ! printf '%s\n' "${TARGETS[@]}" | grep -qxF "$name"; then
    continue
  fi

  log "$name ($repo)"
  # 区分“确实没有 release”和“读不到仓库”：后者是令牌权限问题，不能静默跳过
  if ! tag=$(gh release view --repo "$repo" --json tagName --jq .tagName 2>&1); then
    note "读取 release 失败：$(printf '%s' "$tag" | head -2 | tr '\n' ' ')"
    FAILED=$((FAILED + 1))
    continue
  fi
  ver=${tag#v}
  note "tag=$tag"

  for arch in $ARCHS; do
    if [ "$arch" = x86_64 ]; then re=$x86_re; else re=$arm_re; fi
    # projects.tsv 里把某架构写成 - 或留空，表示上游没有该架构的资产，跳过
    if [ -z "${re:-}" ] || [ "$re" = "-" ]; then
      note "$arch: 上游无此架构资产（-）"
      continue
    fi
    asset=$(asset_for "$repo" "$tag" "$re")
    if [ -z "$asset" ]; then
      note "$arch: 无匹配资产"
      continue
    fi

    if [ "$kind" = mirror ]; then
      if [ -f "repo/$arch/$asset" ]; then
        note "$arch: 已有 $asset"
        continue
      fi
      gh release download "$tag" --repo "$repo" -p "$asset" -O "repo/$arch/$asset" --clobber \
        || { note "$arch: 下载失败 $asset"; continue; }
      # GitHub 单文件上限是 100 MiB。少数上游包用 xz 压缩，压缩率比 zstd 低，
      # 超过上限时在这里无损转成 xz -9e；包内的元数据与文件名保持不变。
      limit=104857600
      if [ "$(stat -c %s "repo/$arch/$asset")" -ge "$limit" ]; then
        note "$arch: $asset 达到 GitHub 100 MiB，重压"
        tmp="$WORK/assets/recompress-${asset}"
        mkdir -p "$WORK/assets"
        if xz -dc "repo/$arch/$asset" | xz -T0 -9e -c > "$tmp" 2>/dev/null &&
           [ "$(stat -c %s "$tmp")" -lt "$limit" ]; then
          mv -f "$tmp" "repo/$arch/$asset"
          note "$arch: 重压后 $(stat -c %s "repo/$arch/$asset") bytes"
        else
          rm -f "$tmp"
          note "$arch: 重压后仍超过上限，保留原文件"
        fi
      fi
      prune_old "$arch" "$asset"
      note "$arch: + $asset"
      continue
    fi

    # ---- pkgbuild：下载资产，生成 PKGBUILD，打包 ----
    # 版本没变就不重建：makepkg 产物带构建时间戳，重复构建会让仓库每天多一次无意义提交
    pkg=$(sed -n 's/^pkgname=//p' "packages/$name/PKGBUILD")
    if compgen -G "repo/$arch/${pkg}-${ver}-"*.pkg.tar.zst >/dev/null; then
      note "$arch: 已有 ${pkg}-${ver}，跳过重建"
      continue
    fi

    cache="$WORK/assets/$asset"
    if [ ! -f "$cache" ]; then
      gh release download "$tag" --repo "$repo" -p "$asset" -O "$cache" --clobber \
        || { note "$arch: 下载失败 $asset"; continue; }
    fi
    sha=$(sha256sum "$cache" | cut -d' ' -f1)

    build="$WORK/build/$name-$arch"
    rm -rf "$build"
    mkdir -p "$build"
    cp "packages/$name/PKGBUILD" "$build/"

    sed -i "s|^pkgver=.*|pkgver=$ver|" "$build/PKGBUILD"
    sed -i "s|^_tag=.*|_tag='$tag'|" "$build/PKGBUILD" || true
    sed -i "s|^_asset_${arch}=.*|_asset_${arch}='$asset'|" "$build/PKGBUILD" || true
    case "$arch" in
      x86_64)  sed -i "s|__SHA_X86_64__|$sha|" "$build/PKGBUILD" ;;
      aarch64) sed -i "s|__SHA_AARCH64__|$sha|" "$build/PKGBUILD" ;;
    esac

    makepkg_conf "$arch" "$build/makepkg.conf"
    ( cd "$build" && makepkg -f --nodeps --noconfirm --config makepkg.conf >/dev/null )

    for pkg in "$build"/*.pkg.tar.zst; do
      [ -e "$pkg" ] || continue
      cp -f "$pkg" "repo/$arch/"
      prune_old "$arch" "$(basename "$pkg")"
      note "$arch: + $(basename "$pkg")"
    done
  done
done < projects.tsv

# ---- 重建数据库，并生成 Pages 能直接提供的真实文件（不是符号链接）----
for arch in $ARCHS; do
  dir="repo/$arch"
  shopt -s nullglob
  pkgs=("$dir"/*.pkg.tar.zst)
  shopt -u nullglob
  ((${#pkgs[@]})) || continue

  # 包集合没变就不重建：repo-add 的产物带时间戳，重建会让仓库每天多一次提交
  fp=$(find "$dir" -maxdepth 1 -name '*.pkg.tar.zst' -printf '%f %s\n' | sort | sha256sum | cut -d' ' -f1)
  if [ -f "$dir/.db-fingerprint" ] && [ "$(cat "$dir/.db-fingerprint")" = "$fp" ] && [ -f "$dir/mlfcrepo.db" ]; then
    log "$arch 数据库无变化（${#pkgs[@]} 个包）"
    continue
  fi
  printf '%s\n' "$fp" > "$dir/.db-fingerprint"

  log "重建 $arch 数据库（${#pkgs[@]} 个包）"
  ( cd "$dir" && rm -f mlfcrepo.db mlfcrepo.files mlfcrepo.db.tar.gz mlfcrepo.files.tar.gz \
      && repo-add -q mlfcrepo.db.tar.gz ./*.pkg.tar.zst >/dev/null )
  # repo-add 把 .db 做成指向 .tar.gz 的符号链接，GitHub Pages 不会跟随，
  # 这里换成真实文件（pacman 只按 <repo>.db 的名字取，内容仍是 tar.gz）。
  rm -f "$dir/mlfcrepo.db" "$dir/mlfcrepo.files"
  cp "$dir/mlfcrepo.db.tar.gz" "$dir/mlfcrepo.db"
  cp "$dir/mlfcrepo.files.tar.gz" "$dir/mlfcrepo.files"
  rm -f "$dir/mlfcrepo.db.tar.gz" "$dir/mlfcrepo.files.tar.gz"
done

if ((FAILED > 0)); then
  printf '%d 个项目读不到 release（多半是令牌权限问题）\n' "$FAILED" >&2
  # CI 里打开 STRICT，让这种静默跳过变成明确的失败
  [ "${STRICT:-0}" = "1" ] && exit 1
fi

log "完成"
