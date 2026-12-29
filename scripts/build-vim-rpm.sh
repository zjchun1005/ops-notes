#!/bin/bash
# 用 Vim 官方原始碼打包 RPM（裝到 /opt/vim92，不動系統原本的 vim 套件）
# 在「能上網、與目標機器相同大版本和架構」的機器上執行：
#   ./build-vim-rpm.sh            # 預設版本
#   ./build-vim-rpm.sh 9.2.1611   # 指定版本
# 若已手動下載原始碼，放在同目錄並命名為 vim-<版本>.tar.gz 即可跳過下載
set -euo pipefail

VER="${1:-9.2.1617}"
[[ "$VER" =~ ^9\.2\.([0-9]{4,})$ ]] && (( 10#${BASH_REMATCH[1]} >= 1611 )) \
  || { echo "版本需為 9.2.1611 以上，例如 9.2.1617"; exit 1; }

if command -v dnf >/dev/null; then PM=dnf; elif command -v yum >/dev/null; then PM=yum; else PM=; fi
if [ -n "$PM" ]; then
  SUDO=; [ "$(id -u)" -eq 0 ] || SUDO=sudo
  $SUDO $PM install -y gcc make rpm-build ncurses-devel libacl-devel libselinux-devel curl tar gzip
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
TOP="$(mktemp -d)"; trap 'rm -rf "$TOP"' EXIT
mkdir -p "$TOP"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
SRC="$HERE/vim-$VER.tar.gz"
if [ ! -f "$SRC" ]; then
  curl -fL --retry 3 -o "$SRC.part" "https://github.com/vim/vim/archive/refs/tags/v$VER.tar.gz"
  mv "$SRC.part" "$SRC"
fi
cp "$SRC" "$TOP/SOURCES/"

cat > "$TOP/SPECS/vim92.spec" <<'SPEC'
%global debug_package %{nil}
%global _build_id_links none
%global __brp_mangle_shebangs %{nil}
%global __brp_python_bytecompile %{nil}
# runtime 裡的範例腳本不要變成安裝相依，否則離線機器裝不起來
%global __requires_exclude_from ^/opt/vim92/share/.*$
%global __provides_exclude_from ^/opt/vim92/share/.*$

Name:     vim92
Version:  %{vimver}
Release:  1%{?dist}
Summary:  Vim %{vimver} built from upstream source, installed in /opt/vim92
License:  Vim
URL:      https://github.com/vim/vim
Source0:  vim-%{version}.tar.gz

%description
Upstream Vim installed side by side with the distribution packages.
Links in /usr/local/bin make it the default vim/vi for normal users.

%prep
%setup -q -n vim-%{version}

%build
./configure --prefix=/opt/vim92 --with-features=huge --enable-gui=no \
  --without-x --without-wayland --disable-gpm --disable-libsodium --disable-pixman \
  --disable-canberra --with-compiledby="local rpm build"
make -j"$(nproc)"

%install
rm -rf %{buildroot}
make install DESTDIR=%{buildroot}
rm -rf %{buildroot}/opt/vim92/share/applications %{buildroot}/opt/vim92/share/icons
echo 'set nomodeline' > %{buildroot}/opt/vim92/share/vim/vimrc
mkdir -p %{buildroot}/usr/local/bin
for l in vim view vimdiff; do ln -s /opt/vim92/bin/$l %{buildroot}/usr/local/bin/$l; done
ln -s /opt/vim92/bin/vim %{buildroot}/usr/local/bin/vi

%files
/opt/vim92/bin
/opt/vim92/share/man
%dir /opt/vim92
%dir /opt/vim92/share
%dir /opt/vim92/share/vim
/opt/vim92/share/vim/vim92
%config(noreplace) /opt/vim92/share/vim/vimrc
/usr/local/bin/vim
/usr/local/bin/vi
/usr/local/bin/view
/usr/local/bin/vimdiff
SPEC

rpmbuild -bb --define "_topdir $TOP" --define "vimver $VER" "$TOP/SPECS/vim92.spec"
find "$TOP/RPMS" -name '*.rpm' -exec cp -v {} "$HERE/" \;
