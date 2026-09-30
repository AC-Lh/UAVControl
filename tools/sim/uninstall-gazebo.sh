#!/bin/bash
# =============================================================================
# uninstall-gazebo.sh —— 卸载 Gazebo Harmonic（以及可选的 ardupilot_gazebo 插件）
#
# 背景：Gazebo 是为仿真视频流（相机 → udp:5600）装的，纯 SITL 遥测仿真不需要它。
#
# 需要 root（脚本内部用 sudo；若已以 root 运行则直接用）。
#
# 默认行为（保守）：
#   1. 停掉 Gazebo / 仿真进程
#   2. purge 全部 gz-* / libgz-* / sdformat / python3-gz-* 包（约 140 MB）
#   3. 移除 OSRF apt 源与 keyring（避免日后 apt update 继续拉它的索引）
#   4. **保留** /usr/local 下的 ardupilot_gazebo 插件与模型（默认不删，见下）
#   5. **保留** ~/.gz、~/.sdformat 缓存
#
# 可选参数：
#   --purge-plugins  同时删除 /usr/local/{lib,share}/ardupilot_gazebo（约 110 MB）
#                    ⚠ 不可恢复：~/ardupilot_gazebo 源码目录已不存在，且 VM 当前
#                      访问不到 github，删掉后无法重新编译这些插件。
#   --purge-cache    同时删除 ~/.gz、~/.sdformat（约 96 MB 缓存与日志）
#   --autoremove     额外执行 apt-get autoremove --purge（先展示再执行）
#   --yes            不再交互确认
#
# 用法：
#   sudo ~/uninstall-gazebo.sh
#   sudo ~/uninstall-gazebo.sh --purge-plugins --purge-cache --autoremove --yes
# =============================================================================
set -u

PURGE_PLUGINS=0
PURGE_CACHE=0
DO_AUTOREMOVE=0
ASSUME_YES=0

for arg in "$@"; do
    case "$arg" in
        --purge-plugins) PURGE_PLUGINS=1 ;;
        --purge-cache)   PURGE_CACHE=1 ;;
        --autoremove)    DO_AUTOREMOVE=1 ;;
        --yes|-y)        ASSUME_YES=1 ;;
        --help|-h)       sed -n '2,32p' "$0"; exit 0 ;;
        *) echo "未知参数：$arg（--help 查看用法）" >&2; exit 2 ;;
    esac
done

# ---- 提权 ----
if [ "$(id -u)" = "0" ]; then
    SUDO=""
elif command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
    echo "本脚本需要 root 权限，将使用 sudo（可能提示输入密码）。"
else
    echo "✗ 需要 root 权限，且系统没有 sudo。" >&2
    exit 1
fi

confirm() { # $1=提示
    [ "$ASSUME_YES" = "1" ] && return 0
    printf "%s [y/N] " "$1"
    read -r ans
    case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

# sudo 默认把 HOME 重置为 /root（env_reset），所以凡是"调用者家目录"的路径都必须
# 显式解析 —— 否则 --purge-cache 会去删 /root/.gz（不存在），打印出来的路径也是错的。
TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
[ -n "${TARGET_HOME:-}" ] || TARGET_HOME="$HOME"
echo "目标用户家目录：$TARGET_HOME（$TARGET_USER）"
echo

FREE_BEFORE="$(df -k --output=avail / | tail -1)"

echo "=============================================================="
echo " 卸载 Gazebo Harmonic"
echo "--------------------------------------------------------------"
echo " purge 插件(/usr/local) : $([ "$PURGE_PLUGINS" = 1 ] && echo 是 || echo 否（默认保留）)"
echo " purge 缓存(~/.gz)      : $([ "$PURGE_CACHE" = 1 ] && echo 是 || echo 否（默认保留）)"
echo " apt autoremove         : $([ "$DO_AUTOREMOVE" = 1 ] && echo 是 || echo 否)"
echo "=============================================================="
echo

# ---- 1. 停进程 ----
echo "[1/7] 停止相关进程"
pkill -f 'gz sim' 2>/dev/null
pkill -f 'gz-sim' 2>/dev/null
pkill -f 'sim_vehicle\.py' 2>/dev/null
pkill -f 'bin/arducopter' 2>/dev/null
pkill -f 'mavproxy\.py' 2>/dev/null
sleep 2
if pgrep -f 'gz sim|gz-sim' >/dev/null 2>&1; then
    echo "  ! Gazebo 进程仍在，强制结束"
    pkill -9 -f 'gz sim' 2>/dev/null
    pkill -9 -f 'gz-sim' 2>/dev/null
    sleep 1
fi
echo "  ✓ 完成"

# ---- 2. 收集待卸载包 ----
echo "[2/7] 收集待卸载的软件包"
# 注意模式要写精确：'gz' 前缀会误伤 gzip，所以一律带连字符或走 lib/python3 前缀
PKGS="$(dpkg-query -W -f='${Package}\n' 2>/dev/null \
        | grep -E '^(gz-|libgz-|python3-gz-|sdformat|libsdformat|ignition-|libignition-)' \
        | sort -u | tr '\n' ' ')"
if [ -z "$PKGS" ]; then
    echo "  没有找到已安装的 gz/sdformat 包（可能已卸载）"
else
    COUNT="$(echo "$PKGS" | wc -w)"
    SIZE="$(dpkg-query -W -f='${Installed-Size} ${Package}\n' $PKGS 2>/dev/null \
            | awk '{s+=$1} END {printf "%.1f", s/1024}')"
    echo "  共 $COUNT 个包，约 ${SIZE} MB"
    if ! confirm "  确认 purge 这些包？"; then
        echo "  已取消。"; exit 0
    fi
    $SUDO apt-get purge -y $PKGS
fi

# ---- 3. 可选 autoremove ----
echo "[3/7] 清理不再需要的依赖"
if [ "$DO_AUTOREMOVE" = "1" ]; then
    echo "  --- 以下包将被 autoremove（先看清单再决定）---"
    apt-get -s autoremove --purge 2>/dev/null | sed -n '/将被【卸载】/,/^[^ ]/p' | head -40
    if confirm "  执行 autoremove --purge？"; then
        $SUDO apt-get autoremove --purge -y
    else
        echo "  已跳过。"
    fi
else
    echo "  跳过（需要时加 --autoremove）"
fi

# ---- 4. OSRF apt 源 ----
echo "[4/7] 移除 OSRF apt 源与 keyring"
if [ -f /etc/apt/sources.list.d/gazebo-stable.list ] || [ -f /usr/share/keyrings/pkgs-osrf-archive-keyring.gpg ]; then
    if confirm "  移除 gazebo-stable.list 与 pkgs-osrf keyring？"; then
        $SUDO rm -f /etc/apt/sources.list.d/gazebo-stable.list
        $SUDO rm -f /usr/share/keyrings/pkgs-osrf-archive-keyring.gpg
        $SUDO apt-get update -q
        echo "  ✓ 已移除并刷新索引"
    else
        echo "  已跳过（apt update 会继续拉 OSRF 索引）"
    fi
else
    echo "  未发现 OSRF 源文件"
fi

# ---- 5. ardupilot_gazebo 插件 ----
echo "[5/7] ardupilot_gazebo 插件与模型（/usr/local）"
if [ "$PURGE_PLUGINS" = "1" ]; then
    echo "  ⚠ 提醒：~/ardupilot_gazebo 源码已不存在且 VM 访问不到 github，"
    echo "     删除后这些插件无法重新编译，Gazebo 仿真将不可恢复。"
    if confirm "  确认删除 /usr/local/{lib,share}/ardupilot_gazebo？"; then
        $SUDO rm -rf /usr/local/lib/ardupilot_gazebo
        $SUDO rm -rf /usr/local/share/ardupilot_gazebo
        echo "  ✓ 已删除"
    else
        echo "  已跳过。"
    fi
else
    du -sh /usr/local/lib/ardupilot_gazebo /usr/local/share/ardupilot_gazebo 2>/dev/null | sed 's/^/  保留: /'
    echo "  （加 --purge-plugins 才会删除；保留不影响纯 SITL）"
fi

# ---- 6. 缓存 ----
echo "[6/7] Gazebo 缓存与日志"
if [ "$PURGE_CACHE" = "1" ]; then
    if confirm "  删除 $TARGET_HOME/.gz 与 $TARGET_HOME/.sdformat？"; then
        rm -rf "$TARGET_HOME/.gz" "$TARGET_HOME/.sdformat"
        echo "  ✓ 已删除"
    else
        echo "  已跳过。"
    fi
else
    du -sh "$TARGET_HOME/.gz" "$TARGET_HOME/.sdformat" 2>/dev/null | sed 's/^/  保留: /'
    echo "  （加 --purge-cache 才会删除）"
fi

# ---- 7. 复核 ----
echo "[7/7] 复核"
if command -v gz >/dev/null 2>&1; then
    echo "  ! gz 仍可用：$(command -v gz)"
else
    echo "  ✓ gz 命令已不存在"
fi
LEFT="$(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -cE '^(gz-|libgz-|python3-gz-|sdformat|libsdformat)')"
echo "  剩余 gz/sdformat 包：$LEFT"
FREE_AFTER="$(df -k --output=avail / | tail -1)"
echo "  释放空间：$(( (FREE_AFTER - FREE_BEFORE) / 1024 )) MB"

echo
echo "纯 SITL 仿真不受影响：  ~/start_sim.sh sitl"
echo "Gazebo 模式会明确报错：  ~/start_sim.sh gazebo"
