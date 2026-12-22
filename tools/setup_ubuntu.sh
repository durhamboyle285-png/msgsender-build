#!/usr/bin/env bash
# 在 Ubuntu/Debian 上装好 theos 编译环境（不需要 Mac）。
# 分步执行、可重复运行：任何一步失败，重新跑一遍这个脚本就会接着往下补。
#   bash tools/setup_ubuntu.sh
# 装完直接：bash devices/iphone5s-ios12/build_and_install_5s.sh
#
# 网络不通时用本机代理（默认端口 7890，自动探测；也可以手动指定）：
#   PROXY=127.0.0.1:7890 bash tools/setup_ubuntu.sh
#   PROXY_PORT=10809    bash tools/setup_ubuntu.sh
set -euo pipefail

THEOS="${THEOS:-$HOME/theos}"
export THEOS
ARCH="$(uname -m)"

echo "==> 1/8 THEOS 写进 ~/.bashrc（后面哪一步失败都不会丢这个变量）"
if ! grep -q '^export THEOS=' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export THEOS=$HOME/theos' >> "$HOME/.bashrc"
fi
echo "    THEOS=$THEOS  ARCH=$ARCH"

echo "==> 2/8 代理：github / theos SDK 下载不通时走本机 7890"
if [[ "${PROXY:-}" == "none" ]]; then
  unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY
  PROXY=""
elif [[ -z "${PROXY:-}" ]]; then
  # 已经导出过 *_proxy 就直接复用
  if [[ -n "${https_proxy:-}" ]]; then
    PROXY="${https_proxy#*://}"
  elif [[ -n "${http_proxy:-}" ]]; then
    PROXY="${http_proxy#*://}"
  else
    # WSL2 桥接/镜像网络下 Windows 服务能用 127.0.0.1 碰到；
    # 默认 NAT 模式下要摸默认网关（Windows 主机），且 Clash 需开「局域网连接 / Allow LAN」
    hosts=(127.0.0.1)
    gw="$(ip route show default 2>/dev/null | awk '/default/{print $3; exit}' || true)"
    if [[ -n "${gw:-}" ]]; then hosts+=("$gw"); fi
    for h in "${hosts[@]}"; do
      if timeout 2 bash -c "exec 3<>/dev/tcp/$h/${PROXY_PORT:-7890}" 2>/dev/null; then
        PROXY="$h:${PROXY_PORT:-7890}"
        break
      fi
    done
  fi
fi
APT_PROXY=()
if [[ -n "${PROXY:-}" ]]; then
  export http_proxy="http://$PROXY" https_proxy="http://$PROXY" \
         all_proxy="socks5://$PROXY" HTTP_PROXY="http://$PROXY" HTTPS_PROXY="http://$PROXY" \
         no_proxy="localhost,127.0.0.1,::1,192.168.0.0/16"
  APT_PROXY=(-o "Acquire::http::Proxy=http://$PROXY" -o "Acquire::https::Proxy=http://$PROXY")
  code="$(curl -fsS --max-time 15 -o /dev/null -w '%{http_code}' https://api.github.com/zen || echo 000)"
  if [[ "$code" == "200" ]]; then
    echo "    走代理 $PROXY（github 连通正常）"
  else
    echo "    !! 代理 $PROXY 连不上 github（HTTP ${code}）。检查 Clash 是否开着、"
    echo "       WSL 默认 NAT 模式下有没有开「局域网连接 / Allow LAN」。"
    echo "       想强制用别的地址：PROXY=127.0.0.1:7890 bash tools/setup_ubuntu.sh"
    echo "       想临时不走代理：PROXY=none bash tools/setup_ubuntu.sh"
    exit 1
  fi
else
    echo "    没找到 127.0.0.1:7890 / 网关:7890，直连。需要代理就：PROXY=<ip:端口> bash tools/setup_ubuntu.sh"
fi

echo "==> 3/8 系统依赖"
sudo apt update ${APT_PROXY[@]+"${APT_PROXY[@]}"} || sudo apt update
# 前半部分是 theos 官方 Linux 安装器要求的；sshpass 用来免密登录手机；
# libtinfo6 是工具链里的 clang 依赖
TINFO_PACKAGE=libtinfo6
if ! apt-cache show libtinfo6 >/dev/null 2>&1; then
  TINFO_PACKAGE=libtinfo5 # Ubuntu 18.04
fi
sudo apt install -y ${APT_PROXY[@]+"${APT_PROXY[@]}"} sudo bash curl git ca-certificates \
  build-essential dpkg-dev fakeroot rsync perl zip libxml2 xz-utils file sshpass openssh-client "$TINFO_PACKAGE"

echo "==> 4/8 fakeroot 用 sysv 后端（个别发行版默认的 tcp 后端打包会失败）"
sudo update-alternatives --set fakeroot /usr/bin/fakeroot-sysv || true

echo "==> 5/8 theos 本体 + 子模块（orion / 私有框架头文件）"
if [ ! -f "$THEOS/makefiles/common.mk" ]; then
  if [ -d "$THEOS" ] && [ -n "$(ls -A "$THEOS" 2>/dev/null)" ]; then
    echo "    $THEOS 已存在但缺 makefiles/common.mk，尝试补齐子模块……"
    git -C "$THEOS" submodule update --init --recursive
  else
    rm -rf "$THEOS"
    git clone --recursive https://github.com/theos/theos.git "$THEOS"
  fi
else
  echo "    已存在，跳过"
fi
[ -f "$THEOS/makefiles/common.mk" ] || { echo "!! $THEOS/makefiles/common.mk 还是没有，git clone 没成功（看上面报错）"; exit 1; }

echo "==> 6/8 iOS 交叉编译工具链（约 86 MB，装过就跳过）"
if [ -x "$THEOS/toolchain/linux/iphone/bin/clang" ]; then
  echo "    已存在：$("$THEOS/toolchain/linux/iphone/bin/clang" --version | head -n1)"
else
  mkdir -p "$THEOS/toolchain"
  curl -fL --retry 3 "https://github.com/L1ghtmann/llvm-project/releases/latest/download/iOSToolchain-$ARCH.tar.xz" \
    | tar -xJ -C "$THEOS/toolchain/"
  [ -x "$THEOS/toolchain/linux/iphone/bin/clang" ] \
    || { echo "!! 工具链解压后还是没有 clang；如果是 WSL/Docker 里跑的，注意 $ARCH 是否 x86_64"; exit 1; }
fi

# The prebuilt LLVM toolchain needs glibc >=2.29 and libstdc++ >= GCC9.
# Bionic has glibc 2.27: use an isolated Focal runtime, never replace system libc.
if ! "$THEOS/toolchain/linux/iphone/bin/clang" --version >/dev/null 2>&1; then
  if [[ "$ARCH" == x86_64 ]] && grep -q 'VERSION_ID="18.04"' /etc/os-release; then
    sudo apt install -y python3
    python3 "$(dirname "$0")/setup_ubuntu18_runtime.py"
  else
    echo "!! 工具链无法启动，请检查其动态库依赖。" >&2
    exit 1
  fi
fi
"$THEOS/toolchain/linux/iphone/bin/clang" --version

echo "==> 7/8 iPhoneOS SDK（theos 官方打过补丁的，约几百 MB）"
if ls "$THEOS/sdks" 2>/dev/null | grep -q "iPhoneOS.*\.sdk"; then
  echo "    已存在：$(ls "$THEOS/sdks" | tr '\n' ' ')"
else
  mkdir -p "$THEOS/sdks"
  "$THEOS/bin/install-sdk" latest || "$THEOS/bin/install-sdk" latest
  ls "$THEOS/sdks"
fi

echo "==> 8/8 签名工具 ldid"
if command -v ldid >/dev/null 2>&1; then
  echo "    OK（PATH 里：$(command -v ldid)）"
elif [ -x "$THEOS/toolchain/linux/host/bin/ldid" ]; then
  echo "    OK（工具链自带：$THEOS/toolchain/linux/host/bin/ldid）"
  sudo ln -sf "$THEOS/toolchain/linux/host/bin/ldid" /usr/local/bin/ldid
else
  echo "    工具链里没有 ldid，从源码编一个（注意：ldid 用的是 Makefile，不是 cmake）"
  sudo apt install -y ${APT_PROXY[@]+"${APT_PROXY[@]}"} pkg-config libssl-dev libplist-dev || \
    echo "    （libplist-dev 装失败的话试 libplist-2.0-dev；缺 pkg-config 也编不过）"
  tmp="$(mktemp -d)"
  git clone --depth 1 https://github.com/ProcursusTeam/ldid.git "$tmp/ldid"
  # --depth 1 拿不到 tag，git describe 会失败，所以显式给 VERSION
  make -C "$tmp/ldid" -j"$(nproc)" VERSION=2.1.5-procursus
  sudo install -m 755 "$tmp/ldid/ldid" /usr/local/bin/ldid
  rm -rf "$tmp"
  command -v ldid >/dev/null || { echo "!! ldid 还是没装上，看上面 make 的报错"; exit 1; }
  echo "    OK：$(command -v ldid)"
fi

echo
echo "全部就绪。现在可以："
echo "  export THEOS=$THEOS        # 当前这个终端立刻生效（新终端会自动有）"
echo "  cd <项目目录> && bash devices/iphone5s-ios12/build_and_install_5s.sh"
echo "（只想打包、不装手机：bash devices/iphone5s-ios12/build_and_install_5s.sh --package-only）"
