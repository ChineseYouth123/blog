#!/bin/bash
# ============================================================
#  文档子仓库独立管理工具（完整改进版）
#  改进点：
#   1. 移除 set -e 隐式退出，关键命令显式错误处理
#   2. do_update 增加工作区检查，支持自动 stash/pop
#   3. do_commit 用 pull --rebase --autostash，避免工作区不干净失败
#   4. 撤回操作用 --force-with-lease + 落后远程检查 + 输入 YES 确认
#   5. 文件选择用数组 + git add -- 保护，修复子串误匹配/引号问题
#   6. 统一颜色/图标/辅助函数，box 菜单 + 状态行
#   7. 所有 read 加 -r，EOF 保护，空回车刷新菜单
# ============================================================

# ================= 颜色与输出 =================
if [ -t 1 ]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'
    BLUE='\033[0;34m'; CYAN='\033[0;36m'; MAGENTA='\033[0;35m'
    BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; MAGENTA=''
    BOLD=''; DIM=''; RESET=''
fi

info()  { echo -e "${CYAN}ℹ️  $*${RESET}"; }
ok()    { echo -e "${GREEN}✅ $*${RESET}"; }
warn()  { echo -e "${YELLOW}⚠️  $*${RESET}"; }
err()   { echo -e "${RED}❌ $*${RESET}"; }
title() { echo -e "\n${BOLD}${MAGENTA}━━━ $* ━━━${RESET}"; }

pause() {
    echo ""
    read -r -p "按回车键返回主菜单..." _
}

# 用法: confirm "提示语" [默认 Y 或 N]
confirm() {
    local prompt="$1" default="${2:-N}" hint ans
    if [[ "$default" =~ ^[Yy]$ ]]; then hint="(Y/n)"; else hint="(y/N)"; fi
    read -r -p "$prompt $hint " ans || return 1
    ans="${ans:-$default}"
    [[ "$ans" =~ ^[Yy]$ ]]
}

# 危险操作：必须输入 YES
confirm_danger() {
    local prompt="$1" ans
    echo -e "${RED}${BOLD}"
    echo "  ⚠️  危险操作警告：将改写提交历史并强推远程"
    echo "  可能影响其他协作者，请谨慎确认！"
    echo -e "${RESET}"
    read -r -p "$prompt 请输入 ${BOLD}YES${RESET} 确认（其他任意键取消）: " ans || return 1
    [ "$ans" = "YES" ]
}

# ================= 路径定位 =================
ORIG_SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
cd "$ORIG_SCRIPT_DIR/.."

if [ ! -e ".git" ]; then
    err "当前目录不是 Git 仓库！当前路径: $(pwd)"
    exit 1
fi

# ================= 状态行 =================
show_status_line() {
    local branch changed ahead behind
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
    changed=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    ahead=$(git rev-list --count @{u}..HEAD 2>/dev/null || echo "?")
    behind=$(git rev-list --count HEAD..@{u} 2>/dev/null || echo "?")
    echo -e "${DIM}📍 ${branch} | 未提交: ${changed} | 领先远程: ${ahead} | 落后远程: ${behind}${RESET}"
}

# ================= 功能函数 =================

# 0. 手动更新代码（含工作区检查 + 自动 stash 选项）
do_update() {
    title "从远程拉取最新代码"

    # ---- 前置检查：工作区是否干净 ----
    if [ -n "$(git status --porcelain)" ]; then
        warn "工作区有未提交的变更，无法直接执行 git pull --rebase。"
        echo ""
        echo "当前变更："
        git status --short
        echo ""
        echo "请先选择一种方式处理："
        echo "  1) 先提交这些变更（返回主菜单选 1）"
        echo "  2) 临时贮藏（git stash），拉取后自动恢复"
        echo "  3) 取消本次更新"
        local C
        read -r -p "请输入数字 (1-3): " C || { pause; return; }
        case "$C" in
            2)
                info "正在贮藏变更并拉取..."
                if ! git stash push -u -m "auto-stash before pull $(date +%F_%T)"; then
                    err "git stash 失败，已中止。"
                    pause
                    return
                fi
                if git pull --rebase origin main; then
                    ok "代码更新成功！正在恢复贮藏的变更..."
                    if git stash pop; then
                        ok "已恢复贮藏的变更。"
                    else
                        warn "恢复贮藏时出现冲突，请手动解决后执行 git stash drop。"
                    fi
                else
                    err "拉取失败，请手动处理。贮藏的变更仍保留，可用 git stash list 查看。"
                fi
                pause
                return
                ;;
            1)
                info "请返回主菜单选择 1 提交文档后再更新。"
                pause
                return
                ;;
            *)
                info "已取消更新。"
                pause
                return
                ;;
        esac
    fi

    # ---- 工作区干净，正常拉取 ----
    if git pull --rebase origin main; then
        ok "代码更新成功！"
    else
        err "更新失败，可能存在冲突。请手动解决后执行 git rebase --continue"
    fi
    pause
}

# 1. 提交文档
do_commit() {
    title "提交文档"
    info "提交前自动同步远程..."
    if ! git pull --rebase --autostash origin main; then
        err "拉取远程失败（可能冲突或网络问题），已中止提交。"
        pause
        return
    fi

    if [ -z "$(git status --porcelain)" ]; then
        info "仓库没有文件变更，无需提交。"
        pause
        return
    fi

    local COUNT
    COUNT=$(git status --porcelain | wc -l | tr -d ' ')
    title "当前有变更的文件（共 $COUNT 个）"
    git status --short
    echo "------------------------------------------"

    echo ""
    echo "请选择要提交的文件："
    echo "  1) 提交全部变更文件"
    echo "  2) 按编号选择文件"
    echo "  3) 手动输入文件路径（空格分隔）"
    echo "  4) 取消提交"
    local FILE_CHOICE
    read -r -p "请输入数字 (1-4): " FILE_CHOICE || { pause; return; }

    local -a TO_ADD=()
    case "$FILE_CHOICE" in
        1)
            git add -A .
            ok "已暂存全部变更文件。"
            ;;
        2)
            local -a CHANGED=()
            mapfile -t CHANGED < <(git status --porcelain | sed 's/^...//')
            local i
            for i in "${!CHANGED[@]}"; do
                printf "  %2d) %s\n" $((i+1)) "${CHANGED[$i]}"
            done
            local SEL
            read -r -p "输入编号（空格分隔，如 1 3 5），或 a 全选: " SEL || { pause; return; }
            if [ "$SEL" = "a" ] || [ "$SEL" = "A" ]; then
                git add -A .
                ok "已暂存全部变更文件。"
            else
                local n
                for n in $SEL; do
                    if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le "${#CHANGED[@]}" ]; then
                        TO_ADD+=("${CHANGED[$((n-1))]}")
                    else
                        warn "忽略无效编号: $n"
                    fi
                done
                if [ ${#TO_ADD[@]} -eq 0 ]; then
                    err "未选择任何有效文件，已取消。"
                    pause
                    return
                fi
                git add -- "${TO_ADD[@]}"
                ok "已暂存 ${#TO_ADD[@]} 个文件。"
            fi
            ;;
        3)
            local FILES
            read -r -p "请输入文件路径（多个用空格分隔）: " FILES || { pause; return; }
            if [ -z "$FILES" ]; then
                err "未输入文件路径，已取消。"
                pause
                return
            fi
            local -a INPUT_ARR=() VALID=()
            read -ra INPUT_ARR <<< "$FILES"
            local f
            for f in "${INPUT_ARR[@]}"; do
                if git status --porcelain -- "$f" | grep -q .; then
                    VALID+=("$f")
                else
                    warn "不在变更列表中，已忽略: $f"
                fi
            done
            if [ ${#VALID[@]} -eq 0 ]; then
                err "无有效文件，已取消。"
                pause
                return
            fi
            git add -- "${VALID[@]}"
            ok "已暂存 ${#VALID[@]} 个文件。"
            ;;
        *)
            info "已取消提交。"
            pause
            return
            ;;
    esac

    if [ -z "$(git diff --cached --name-only)" ]; then
        info "暂存区为空，没有文件可提交。"
        pause
        return
    fi

    title "本次将要提交的文件"
    git diff --cached --name-only
    echo ""

    # ---- 选择提交类型 ----
    local PREFIX TYPE
    PS3=$(echo -e "${CYAN}请选择提交类型 (1-5): ${RESET}")
    select TYPE in "feat  新增内容" "docs  修改文档" "fix   修复错误" "style 排版美化" "chore 其他"; do
        if [ -n "$TYPE" ]; then
            PREFIX="${TYPE%% *}"
            break
        fi
        warn "无效的选择，请重试"
    done

    # ---- 输入修改说明 ----
    local DESC
    while true; do
        read -r -p "请输入具体的修改说明（不能为空）: " DESC || { pause; return; }
        [ -n "$DESC" ] && break
        err "说明不能为空！"
    done

    local MSG="$PREFIX: $DESC"
    echo ""
    info "准备提交的信息: $MSG"
    if ! confirm "确认要提交并推送吗？" Y; then
        info "已取消。"
        pause
        return
    fi

    echo "🚀 开始执行..."
    if ! git commit -m "$MSG"; then
        err "提交失败。"
        pause
        return
    fi
    if ! git push origin main; then
        err "推送失败，请检查远程状态或网络。"
        pause
        return
    fi
    ok "推送成功！"
    warn "请记得回到主目录执行 ./scripts/push-docs.sh 更新主仓库指针！"
    info "未选中的文件仍保留在工作区，可下次单独提交。"
    pause
}

# 2. 查看提交记录
do_view_log() {
    title "仓库最近 15 次提交"
    git log --oneline -15 --color=always
    pause
}

# 3. 撤回上一次提交
do_revert_last() {
    title "撤回上一次提交"
    info "撤回前先同步远程状态..."
    git fetch origin main > /dev/null 2>&1 || true

    local behind
    behind=$(git rev-list --count HEAD..origin/main 2>/dev/null || echo "0")
    if [ "$behind" -gt 0 ]; then
        warn "本地落后远程 $behind 个提交，请先执行更新，避免覆盖他人提交。"
        pause
        return
    fi

    echo "此操作会 git reset --hard HEAD~1 + git push --force-with-lease"
    echo "将抹除最近一次提交，并把文件恢复到提交前状态。"
    if ! confirm_danger "确认要撤回吗？"; then
        info "已取消。"
        pause
        return
    fi

    echo "🚀 执行中..."
    if ! git reset --hard HEAD~1; then
        err "重置失败。"
        pause
        return
    fi
    if ! git push origin main --force-with-lease; then
        err "强推失败（可能远程已有新提交），请检查后重试。"
        pause
        return
    fi
    ok "撤回成功！文件已恢复，且未产生新的 commit。"
    pause
}

# 4. 撤回特定提交
do_revert_specific() {
    title "撤回特定提交"
    info "撤回前先同步远程状态..."
    git fetch origin main > /dev/null 2>&1 || true

    git log --oneline -15 --color=always
    local COMMIT_HASH
    read -r -p "请输入你想撤回的 commit hash (前7位即可): " COMMIT_HASH || { pause; return; }

    if [ -z "$COMMIT_HASH" ]; then
        err "未输入哈希，已取消。"
        pause
        return
    fi
    if ! git rev-parse --verify --quiet "${COMMIT_HASH}^{commit}" > /dev/null; then
        err "无效的 commit hash: $COMMIT_HASH"
        pause
        return
    fi

    echo "将直接重置到提交: $COMMIT_HASH"
    echo "此操作会抹除该提交之后的所有历史，并将文件恢复到该提交状态！"
    if ! confirm_danger "确认继续吗？"; then
        info "已取消。"
        pause
        return
    fi

    echo "🚀 执行中..."
    if ! git reset --hard "$COMMIT_HASH"; then
        err "重置失败。"
        pause
        return
    fi
    if ! git push origin main --force-with-lease; then
        err "强推失败（可能远程已有新提交），请检查后重试。"
        pause
        return
    fi
    ok "已成功重置到该提交，后续记录已抹除。"
    pause
}

# 5. 运行同级目录下的 geshihua.js
do_format() {
    title "运行 geshihua.js 格式化"
    if ! command -v node &> /dev/null; then
        err "未找到 Node.js！请先安装 Node.js。"
        pause
        return
    fi

    local JS_FILE="$ORIG_SCRIPT_DIR/geshihua.js"
    if [ ! -f "$JS_FILE" ]; then
        err "找不到 $JS_FILE 文件，请检查路径！"
        pause
        return
    fi

    echo "▶ 正在执行 geshihua.js 格式化文档..."
    echo "------------------------------------------"
    if node "$JS_FILE"; then
        echo "------------------------------------------"
        ok "格式化执行完毕！"
    else
        echo "------------------------------------------"
        err "格式化执行失败，请检查 geshihua.js 的代码逻辑。"
    fi
    pause
}

# ================= 主菜单 =================
show_menu() {
    echo ""
    echo -e "${BOLD}${BLUE}╔══════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}      ${BOLD}📝 文档子仓库独立管理工具${RESET}          ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}╠══════════════════════════════════════════╣${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${GREEN}1${RESET}. 提交文档 (自动带前缀)                 ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${GREEN}2${RESET}. 查看提交记录                           ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${YELLOW}3${RESET}. 撤回上一次提交 (彻底回退)             ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${YELLOW}4${RESET}. 撤回特定提交 (彻底回退)               ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${CYAN}5${RESET}. 手动从远程更新 (git pull)             ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${CYAN}6${RESET}. 运行 geshihua.js (格式化)             ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}║${RESET}  ${RED}7${RESET}. 退出                                   ${BOLD}${BLUE}║${RESET}"
    echo -e "${BOLD}${BLUE}╚══════════════════════════════════════════╝${RESET}"
    echo -e "${DIM}提示: 直接按 Enter 刷新菜单，Ctrl+C 退出${RESET}"
}

while true; do
    show_status_line
    show_menu
    read -r -p "请选择操作 (1-7): " CHOICE || { echo ""; echo -e "${BOLD}👋 再见！${RESET}"; exit 0; }

    case "$CHOICE" in
        "") continue ;;
        1) do_commit ;;
        2) do_view_log ;;
        3) do_revert_last ;;
        4) do_revert_specific ;;
        5) do_update ;;
        6) do_format ;;
        7)
            if [ -n "$(git status --porcelain)" ]; then
                warn "注意：还有未提交的变更"
            fi
            echo -e "${BOLD}👋 再见！${RESET}"
            exit 0
            ;;
        *) warn "无效的选项，请重新选择" ;;
    esac
done