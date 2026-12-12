#!/bin/zsh
set -euo pipefail

# 用法:
#   ./setup-easytier-mac.sh "<NETWORK_NAME>" "<NETWORK_SECRET>" [VIRTUAL_IP]
# 示例:
#   ./setup-easytier-mac.sh "my-game-net" "ChangeMeStrongSecret" "10.144.144.2"

if [[ $# -lt 2 ]]; then
  echo "用法: $0 <NETWORK_NAME> <NETWORK_SECRET> [VIRTUAL_IP]"
  exit 1
fi

NETWORK_NAME="$1"
NETWORK_SECRET="$2"
VIRTUAL_IP="${3:-10.144.144.2}"
VERSION="${EASYTIER_VERSION:-2.6.4}"

ARCH="$(uname -m)"
if [[ "$ARCH" == "arm64" ]]; then
  PKG_ARCH="aarch64"
else
  PKG_ARCH="x86_64"
fi

INSTALL_DIR="$HOME/.local/easytier"
mkdir -p "$INSTALL_DIR"
cd "$INSTALL_DIR"

URL="https://github.com/EasyTier/EasyTier/releases/download/v${VERSION}/easytier-macos-${PKG_ARCH}-v${VERSION}.zip"
echo "[1/3] 下载 EasyTier v${VERSION} (${PKG_ARCH})..."
curl -L --retry 3 --fail -o easytier-macos.zip "$URL"
unzip -o easytier-macos.zip
rm -f easytier-macos.zip

CORE_BIN="$(find "$INSTALL_DIR" -type f -name "easytier-core" | head -n 1)"
CLI_BIN="$(find "$INSTALL_DIR" -type f -name "easytier-cli" | head -n 1)"
chmod +x "$CORE_BIN" "$CLI_BIN"
xattr -cr "$INSTALL_DIR"

echo "[2/3] 校验版本: $("$CORE_BIN" --version)"

# 若本机同时运行网络代理（Fake-IP TUN），建议同时传直连 IP 与 --bind-device true
# 下面默认解析并写入两个公共协调节点与两个国内 STUN 服务器（可按需替换）
PEER_1="${PEER_1:-tcp://et1.fuis.top:11010}"
PEER_2="${PEER_2:-tcp://easytier.weiai.org.cn:11010}"

cat > "$INSTALL_DIR/start-mac.sh" <<EOF
#!/bin/zsh
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
exec "$CORE_BIN" \\
  --ipv4 $VIRTUAL_IP \\
  --hostname mac-client \\
  --network-name "$NETWORK_NAME" \\
  --network-secret "$NETWORK_SECRET" \\
  --bind-device true \\
  -p "$PEER_1" \\
  -p "$PEER_2" \\
  --stun-servers "stun.chat.bilibili.com:3478" "stun.hitv.com:3478" \\
  --latency-first true \\
  --multi-thread true
EOF
chmod 700 "$INSTALL_DIR/start-mac.sh"

echo "[3/3] 完成！启动脚本已写入: $INSTALL_DIR/start-mac.sh"
echo "接下来可在 EasyTierLink.app 中直接点击「连接」。"
