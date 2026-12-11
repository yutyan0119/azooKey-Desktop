#!/usr/bin/env bash
# ビルド済みのエンジンをシステムに入れる。root で実行する。
#
#   Tools/build.sh
#   sudo Tools/install.sh
#   ibus restart
#
# 外すときは sudo Tools/install.sh --uninstall
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
build="$root/.build/release"
version="0.1.0"

# IBus がコンポーネントを探すのは /usr/share/ibus/component だけなので、既定の prefix は /usr
prefix="${PREFIX:-/usr}"
destdir="${DESTDIR:-}"
libexecdir="$prefix/lib/ibus-azookey"
componentdir="$prefix/share/ibus/component"
applicationsdir="$prefix/share/applications"
# GNOME の「設定」は、ibus-setup-<エンジン名>.desktop を入力ソースの設定として開く
desktopfile="ibus-setup-azookey.desktop"

if [[ "${1:-}" == "--uninstall" ]]; then
    rm -rf "$destdir$libexecdir"
    rm -f "$destdir$componentdir/azookey.xml"
    rm -f "$destdir$applicationsdir/$desktopfile"
    echo "削除しました。ibus restart で反映されます"
    exit 0
fi

if [[ ! -x "$build/ibus-engine-azookey" ]]; then
    echo "ビルド済みのエンジンがありません。先に Tools/build.sh を実行してください" >&2
    exit 1
fi

install -d "$destdir$libexecdir" "$destdir$componentdir" "$destdir$applicationsdir"
install -m 755 "$build/ibus-engine-azookey" "$destdir$libexecdir/ibus-engine-azookey"
# 設定ツールは、隣に置いたエンジンの実行ファイルを呼んで設定を読み書きする
install -m 755 "$root/setup/azookey-setup" "$destdir$libexecdir/azookey-setup"
# 辞書などのリソースは、実行ファイルと同じディレクトリから読まれる
for resources in "$build"/*.resources; do
    rm -rf "$destdir$libexecdir/$(basename "$resources")"
    cp -r "$resources" "$destdir$libexecdir/"
done
# Swift のランタイムと libllama.so を同梱する。実行ファイルの RUNPATH に $ORIGIN が入っているので、隣に置けば読まれる。
# システムのライブラリ (/lib、/usr/lib) は同梱しない
ldd "$build/ibus-engine-azookey" | awk '$2 == "=>" && $3 !~ /^\/(usr\/)?lib\// {print $3}' | while read -r library; do
    install -m 644 "$library" "$destdir$libexecdir/"
done
# Zenzai のモデルは、実行ファイルと同じディレクトリから読まれる
model="$root/.build/zenz/ggml-model-Q5_K_M.gguf"
rm -f "$destdir$libexecdir/ggml-model-Q5_K_M.gguf"
if [[ "${AZK_LINUX_ZENZAI:-1}" != "0" && -f "$model" ]]; then
    install -m 644 "$model" "$destdir$libexecdir/"
fi
sed -e "s|@LIBEXECDIR@|$libexecdir|g" -e "s|@VERSION@|$version|g" \
    "$root/data/azookey.xml.in" >"$destdir$componentdir/azookey.xml"
chmod 644 "$destdir$componentdir/azookey.xml"
sed -e "s|@LIBEXECDIR@|$libexecdir|g" \
    "$root/data/$desktopfile.in" >"$destdir$applicationsdir/$desktopfile"
chmod 644 "$destdir$applicationsdir/$desktopfile"

echo "インストールしました: $destdir$libexecdir"
echo "ibus restart のあと、設定 → キーボード → 入力ソースで「日本語 (azooKey)」を追加してください"
