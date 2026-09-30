#!/bin/bash
# =============================================================================
# cleanup-artifacts.sh —— 清理仿真运行残留（日志 / 备份 / 缓存 / 临时文件）
#
# 默认 **dry-run**：只打印将要删除的内容，不动任何文件。加 --yes 才真正删除。
#
# 用法：
#   ~/cleanup-artifacts.sh                    # 预览（默认）
#   ~/cleanup-artifacts.sh --all --yes        # 执行全部
#   ~/cleanup-artifacts.sh --logs --yes       # 只清日志
#   ~/cleanup-artifacts.sh --cache --yes      # 只清 ~/.cache
#
# 清理对象：
#   --logs      ~/logs/<运行目录>/、~/logs/last-run.txt、~/ 根下的 *.log、
#               以及早期遗留的 0 字节 ~/mav.tlog / mav.tlog.raw
#   --backups   ~/*.bak-*（脚本备份；当前脚本已由仓库管理）
#   --cache     ~/.cache（pip/工具缓存，可再生；与仿真无关）
#   --tmp       /tmp/ArduCopter.log（TMPDIR 修复前的旧式车辆控制台落点）
#
# **明确不碰**（这些是有价值的数据或受仓库管理的文件）：
#   ~/ardupilot/**          构建产物、飞控 BIN 飞行日志、mav.parm、地形 .DAT
#   ~/*.sh ~/sim-README.md  仓库管理的仿真脚本与说明
#   ~/.mavproxy             运行状态目录
#   Gazebo 插件与缓存       由 uninstall-gazebo.sh 的 --purge-plugins / --purge-cache 负责
# =============================================================================
set -u

DO_LOGS=0
DO_BACKUPS=0
DO_CACHE=0
DO_TMP=0
ASSUME_YES=0

if [ $# -eq 0 ]; then
    echo "未指定清理项，默认预览全部（--all）。用 --help 查看用法。"
    DO_LOGS=1; DO_BACKUPS=1; DO_CACHE=1; DO_TMP=1
fi

for arg in "$@"; do
    case "$arg" in
        --logs)    DO_LOGS=1 ;;
        --backups) DO_BACKUPS=1 ;;
        --cache)   DO_CACHE=1 ;;
        --tmp)     DO_TMP=1 ;;
        --all)     DO_LOGS=1; DO_BACKUPS=1; DO_CACHE=1; DO_TMP=1 ;;
        --yes|-y)  ASSUME_YES=1 ;;
        --help|-h) sed -n '2,30p' "$0"; exit 0 ;;
        *) echo "未知参数：$arg（--help 查看用法）" >&2; exit 2 ;;
    esac
done

# 安全闸：绝不接受空 HOME 或根目录
case "${HOME:-}" in
    ""|"/") echo "✗ HOME 异常（[$HOME]），中止。" >&2; exit 1 ;;
esac

MODE_TXT="$([ "$ASSUME_YES" = "1" ] && echo '执行删除' || echo '预览（dry-run）')"
FREE_BEFORE="$(df -k --output=avail "$HOME" | tail -1)"

echo "=============================================================="
echo " 清理仿真残留 —— $MODE_TXT"
echo " HOME=$HOME"
echo "=============================================================="

TOTAL_KB=0
DELETED=0
FAILED=0

# $1=路径 $2=说明
show_and_maybe_delete() {
    local p="$1" desc="$2"
    if [ ! -e "$p" ]; then return 0; fi

    local kb
    kb="$(du -sk "$p" 2>/dev/null | awk '{print $1}')"
    [ -n "${kb:-}" ] || kb=0
    TOTAL_KB=$((TOTAL_KB + kb))

    printf "  %-52s %8s KB  %s\n" "$p" "$kb" "$desc"
    if [ "$ASSUME_YES" = "1" ]; then
        if rm -rf -- "$p"; then
            DELETED=$((DELETED + 1))
        else
            echo "    ✗ 删除失败：$p" >&2
            FAILED=$((FAILED + 1))
        fi
    fi
}

if [ "$DO_LOGS" = "1" ]; then
    echo
    echo "[日志]"
    if [ -d "$HOME/logs" ]; then
        # 运行目录
        while IFS= read -r d; do
            [ -n "$d" ] && show_and_maybe_delete "$d" "仿真运行目录"
        done < <(find "$HOME/logs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
        show_and_maybe_delete "$HOME/logs/last-run.txt" "运行记录指针（下次启动重建）"
        # 若 logs 已空则一并移除目录本身
        if [ "$ASSUME_YES" = "1" ] && [ -d "$HOME/logs" ] && [ -z "$(ls -A "$HOME/logs" 2>/dev/null)" ]; then
            rmdir "$HOME/logs" 2>/dev/null && echo "  已移除空目录 $HOME/logs"
        fi
    else
        echo "  （无 ~/logs）"
    fi
    # 家目录根下的安装/仿真日志
    while IFS= read -r f; do
        [ -n "$f" ] && show_and_maybe_delete "$f" "历史日志"
    done < <(find "$HOME" -maxdepth 1 -type f -name '*.log' 2>/dev/null)
    # 早期遗留的 0 字节遥测日志
    for f in "$HOME/mav.tlog" "$HOME/mav.tlog.raw"; do
        [ -f "$f" ] && show_and_maybe_delete "$f" "遗留遥测日志"
    done
fi

if [ "$DO_BACKUPS" = "1" ]; then
    echo
    echo "[脚本备份]"
    found=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        found=1
        show_and_maybe_delete "$f" "旧脚本备份"
    done < <(find "$HOME" -maxdepth 1 -type f -name '*.bak-*' 2>/dev/null)
    [ "$found" = "0" ] && echo "  （无 *.bak-*）"
fi

if [ "$DO_CACHE" = "1" ]; then
    echo
    echo "[通用缓存]"
    if [ -d "$HOME/.cache" ]; then
        echo "  内容概览："
        du -sh "$HOME/.cache"/* 2>/dev/null | sed 's/^/    /' | head -10
        show_and_maybe_delete "$HOME/.cache" "pip/工具缓存（可再生）"
    else
        echo "  （无 ~/.cache）"
    fi
fi

if [ "$DO_TMP" = "1" ]; then
    echo
    echo "[临时文件]"
    if [ -f /tmp/ArduCopter.log ]; then
        show_and_maybe_delete "/tmp/ArduCopter.log" "旧式车辆控制台落点"
    else
        echo "  （无 /tmp/ArduCopter.log）"
    fi
fi

echo
echo "--------------------------------------------------------------"
if [ "$ASSUME_YES" = "1" ]; then
    FREE_AFTER="$(df -k --output=avail "$HOME" | tail -1)"
    echo "已删除 $DELETED 项，失败 $FAILED 项"
    echo "释放空间：$(( (FREE_AFTER - FREE_BEFORE) / 1024 )) MB"
else
    echo "预览合计：$(( TOTAL_KB / 1024 )) MB（未删除任何文件）"
    echo "确认无误后执行：  ~/cleanup-artifacts.sh --all --yes"
fi
echo
echo "保留项（未触碰）：~/ardupilot/**（BIN 飞行日志/mav.parm/地形/build）、"
echo "                  ~/*.sh、~/sim-README.md、~/.mavproxy"
echo "Gazebo 插件与缓存请用：sudo ~/uninstall-gazebo.sh --purge-plugins --purge-cache"
