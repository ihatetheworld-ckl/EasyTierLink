#!/bin/zsh
set -euo pipefail

# Moonlight macOS 低延迟 + 刘海屏安全区调优脚本
# 用法: ./tune-moonlight.sh [BITRATE_KBPS] [WIDTH] [HEIGHT] [FPS]
# 默认: 30000 Kbps (30M), 2560x1600 (MacBook 刘海下方 16:10 安全区), 60 FPS

BITRATE="${1:-30000}"
WIDTH="${2:-2560}"
HEIGHT="${3:-1600}"
FPS="${4:-60}"
DOMAIN="com.moonlight-stream.Moonlight"

pkill -x Moonlight 2>/dev/null || true
sleep 1

defaults write "$DOMAIN" width -int "$WIDTH"
defaults write "$DOMAIN" height -int "$HEIGHT"
defaults write "$DOMAIN" fps -int "$FPS"
defaults write "$DOMAIN" bitrate -int "$BITRATE"
defaults write "$DOMAIN" unlockbitrate -bool true
defaults write "$DOMAIN" autoadjustbitrate -bool false

# windowmode=1: 无边框全屏，刘海安全区分辨率下可启用 macOS 原生独立全屏桌面空间（三指滑动切换）
defaults write "$DOMAIN" windowmode -int 1
# mouseacceleration=1: 远程桌面鼠标模式; 设 false 则为游戏锁鼠模式
defaults write "$DOMAIN" mouseacceleration -bool true
# capturesyskeys=0: 不截获 macOS 系统快捷键（Cmd+Tab / 触控板手势正常使用）
defaults write "$DOMAIN" capturesyskeys -int 0
# 关闭帧缓冲等待与垂直同步以降低延迟，并开启实时性能统计 HUD (Ctrl+Opt+Shift+S)
defaults write "$DOMAIN" framepacing -bool false
defaults write "$DOMAIN" vsync -bool false
defaults write "$DOMAIN" showperfoverlay -bool true

echo "Moonlight 调优参数已写入 (${WIDTH}x${HEIGHT}@${FPS}, ${BITRATE} Kbps)。"
