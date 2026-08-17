#!/bin/bash

CONFIG="/usr/local/etc/xray/config.json"
BACKUP_DIR="/usr/local/etc/xray/backup"
XRAY_BIN="/usr/local/bin/xray"
SERVICE="xray"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

check_root() {
    if [ "$(id -u)" != "0" ]; then
        echo -e "${RED}错误：请使用 root 运行此脚本。${NC}"
        exit 1
    fi
}

check_dependencies() {
    for cmd in jq curl systemctl; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            echo -e "${RED}错误：缺少依赖 $cmd${NC}"
            exit 1
        fi
    done
}

install_xray() {
    echo
    echo "========================================"
    echo "          Xray 安装 / 更新"
    echo "========================================"
    echo

    # ============================================================
    # 1. 检查 Xray 是否已经安装
    # ============================================================

    if [ -x "$XRAY_BIN" ]; then

        echo "检测到 Xray 已安装。"
        echo
        echo "当前版本："
        "$XRAY_BIN" version

        echo
        read -p "是否更新 Xray 到最新稳定版？[y/N]: " UPDATE_CONFIRM

        case "$UPDATE_CONFIRM" in
            y|Y)
                ;;
            *)
                echo
                echo "已取消。"
                return 0
                ;;
        esac

        echo
        echo "正在更新 Xray..."
        echo

    else

        echo "未检测到 Xray。"
        echo
        echo "将安装最新稳定版 Xray。"
        echo

    fi

    # ============================================================
    # 2. 下载官方安装脚本
    # ============================================================

    INSTALL_URL="https://github.com/XTLS/Xray-install/raw/main/install-release.sh"
    INSTALL_SCRIPT=$(mktemp /tmp/xray-install.XXXXXX.sh)

    echo "正在下载官方安装脚本..."
    echo

    if ! curl -fL "$INSTALL_URL" -o "$INSTALL_SCRIPT"; then
        echo
        echo -e "${RED}下载 Xray 安装脚本失败。${NC}"
        rm -f "$INSTALL_SCRIPT"
        return 1
    fi

    chmod +x "$INSTALL_SCRIPT"

    echo
    echo "安装脚本：$INSTALL_SCRIPT"
    echo

    # ============================================================
    # 3. 执行安装脚本
    # ============================================================

    echo "开始执行 Xray 安装 / 更新..."
    echo

    if ! bash "$INSTALL_SCRIPT" install; then
        echo
        echo -e "${RED}Xray 安装 / 更新失败。${NC}"
        rm -f "$INSTALL_SCRIPT"
        return 1
    fi

    rm -f "$INSTALL_SCRIPT"

    # ============================================================
    # 4. 验证 Xray
    # ============================================================

    echo
    echo -e "${GREEN}Xray 安装 / 更新成功。${NC}"
    echo

    echo "正在验证 Xray..."

    if [ ! -x "$XRAY_BIN" ]; then
        echo -e "${RED}错误：Xray 安装完成，但未找到：$XRAY_BIN${NC}"
        return 1
    fi

    echo
    echo "当前 Xray 版本："
    "$XRAY_BIN" version

    # ============================================================
    # 5. 检查 systemd 服务
    # ============================================================

    echo
    echo "正在检查 Xray systemd 服务..."

    if systemctl list-unit-files 2>/dev/null | grep -q '^xray.service'; then
        echo -e "${GREEN}xray.service 已存在。${NC}"
    else
        echo -e "${YELLOW}警告：未检测到 xray.service。${NC}"
    fi

    # ============================================================
    # 6. 确保目录存在
    # ============================================================

    echo
    echo "正在检查 Xray 配置目录..."

    mkdir -p "$(dirname "$CONFIG")"
    mkdir -p "$BACKUP_DIR"

    echo "配置目录：$(dirname "$CONFIG")"
    echo "备份目录：$BACKUP_DIR"

    echo
    echo -e "${GREEN}Xray 安装 / 更新完成。${NC}"
    echo
}

get_current_config() {
    VPS2_IP=$(jq -r '.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].address' "$CONFIG")
    VPS2_PORT=$(jq -r '.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].port' "$CONFIG")
    VPS2_USER=$(jq -r '.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].users[0].user' "$CONFIG")
    VPS2_PASS=$(jq -r '.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].users[0].pass' "$CONFIG")
}

show_config() {
    get_current_config

    echo
    echo "========================================"
    echo "       当前 VPS2 SOCKS5 配置"
    echo "========================================"
    echo "IP       : $VPS2_IP"
    echo "端口     : $VPS2_PORT"
    echo "用户名   : $VPS2_USER"
    echo "密码     : $VPS2_PASS"
    echo "========================================"
    echo
}

backup_config() {
    mkdir -p "$BACKUP_DIR"

    BACKUP_FILE="$BACKUP_DIR/config-$(date '+%Y%m%d-%H%M%S').json"

    cp -a "$CONFIG" "$BACKUP_FILE"

    if [ $? -eq 0 ]; then
        echo -e "${GREEN}配置已备份：$BACKUP_FILE${NC}"
    else
        echo -e "${RED}配置备份失败，停止操作。${NC}"
        exit 1
    fi
}

test_vps2() {
    get_current_config

    echo
    echo "正在测试 VPS2 SOCKS5..."
    echo "地址：$VPS2_IP:$VPS2_PORT"
    echo

    RESULT=$(curl \
        --connect-timeout 10 \
        --max-time 30 \
        --socks5-hostname "${VPS2_USER}:${VPS2_PASS}@${VPS2_IP}:${VPS2_PORT}" \
        -sS \
        https://ip.me 2>&1)

    if [ $? -eq 0 ] && [ -n "$RESULT" ]; then
        echo -e "${GREEN}VPS2 SOCKS5 测试成功${NC}"
        echo "出口 IP：$RESULT"
    else
        echo -e "${RED}VPS2 SOCKS5 测试失败${NC}"
        echo "$RESULT"
        return 1
    fi

    echo
}

test_vps2_stability() {
    get_current_config
	
	TOTAL=20
    SUCCESS=0
    FAILED=0
    echo
    echo "========================================"
    echo "       VPS2 SOCKS5 稳定性测试"
    echo "========================================"
    echo "节点     : $VPS2_IP:$VPS2_PORT"
    echo "测试次数 : $TOTAL次"
    echo "间隔     : 1 秒"
    echo "========================================"
    echo

    for i in $(seq 1 "$TOTAL"); do
        echo -n "[$i/$TOTAL] "

        RESULT=$(curl \
            --connect-timeout 5 \
            --max-time 10 \
            --socks5-hostname "${VPS2_USER}:${VPS2_PASS}@${VPS2_IP}:${VPS2_PORT}" \
            -sS \
            https://ip.me 2>&1)

        RET=$?

        if [ "$RET" -eq 0 ] && [ -n "$RESULT" ]; then
            SUCCESS=$((SUCCESS + 1))
            echo -e "${GREEN}成功${NC} -> $RESULT"
        else
            FAILED=$((FAILED + 1))
            echo -e "${RED}失败${NC}"

            if [ -n "$RESULT" ]; then
                echo "       $RESULT"
            fi
        fi

        if [ "$i" -lt "$TOTAL" ]; then
            sleep 1
        fi
    done

    SUCCESS_RATE=$((SUCCESS * 100 / TOTAL))

    echo
    echo "========================================"
    echo "       VPS2 SOCKS5 稳定性测试结果"
    echo "========================================"
    echo "节点     : $VPS2_IP:$VPS2_PORT"
    echo "总次数   : $TOTAL"
    echo "成功次数 : $SUCCESS"
    echo "失败次数 : $FAILED"
    echo "成功率   : ${SUCCESS_RATE}%"
    echo "========================================"

    if [ "$SUCCESS" -eq "$TOTAL" ]; then
        echo -e "${GREEN}稳定性测试通过：测试$SUCCESS/全部$TOTAL 全部成功${NC}"
        echo
        return 0
    fi

    echo
    echo -e "${RED}稳定性测试未通过：存在 SOCKS5 请求失败${NC}"
    echo
    return 1
}

test_xray() {
    echo
    echo "正在检查 Xray 配置..."

    if "$XRAY_BIN" run -test -config "$CONFIG"; then
        echo -e "${GREEN}Xray 配置检查通过${NC}"
        return 0
    else
        echo -e "${RED}Xray 配置检查失败${NC}"
        return 1
    fi
}

test_chain() {
    echo
    echo "正在重新读取 Xray SOCKS5 入口配置..."

    INBOUND=$(jq -c '.inbounds[] | select(.tag=="socks-in")' "$CONFIG")

    if [ -z "$INBOUND" ]; then
        echo -e "${RED}错误：找不到 tag=socks-in 的 Xray 入站配置。${NC}"
        return 1
    fi

    XRAY_PORT=$(echo "$INBOUND" | jq -r '.port')
    XRAY_USER=$(echo "$INBOUND" | jq -r '.settings.accounts[0].user')
    XRAY_PASS=$(echo "$INBOUND" | jq -r '.settings.accounts[0].pass')

    if [ -z "$XRAY_PORT" ] || [ "$XRAY_PORT" = "null" ]; then
        echo -e "${RED}错误：无法读取 Xray SOCKS5 端口。${NC}"
        return 1
    fi

    if [ -z "$XRAY_USER" ] || [ "$XRAY_USER" = "null" ]; then
        echo -e "${RED}错误：无法读取 Xray SOCKS5 用户名。${NC}"
        return 1
    fi

    if [ -z "$XRAY_PASS" ] || [ "$XRAY_PASS" = "null" ]; then
        echo -e "${RED}错误：无法读取 Xray SOCKS5 密码。${NC}"
        return 1
    fi

    echo
    echo "========================================"
    echo "       Xray SOCKS5 入口"
    echo "========================================"
    echo "地址     : 127.0.0.1"
    echo "端口     : $XRAY_PORT"
    echo "用户名   : $XRAY_USER"
    echo "密码     : $XRAY_PASS"
    echo "========================================"
    echo

    echo "正在测试完整链路..."
    echo "VPS1 → Xray → VPS2 → Internet"
    echo

    RESULT=$(curl \
        --connect-timeout 10 \
        --max-time 30 \
        --socks5-hostname "${XRAY_USER}:${XRAY_PASS}@127.0.0.1:${XRAY_PORT}" \
        -sS \
        https://ip.me 2>&1)

    if [ $? -eq 0 ] && [ -n "$RESULT" ]; then
        echo -e "${GREEN}完整链路测试成功${NC}"
        echo "最终出口 IP：$RESULT"
    else
        echo -e "${RED}完整链路测试失败${NC}"
        echo "$RESULT"
        return 1
    fi

    echo
}

restart_xray() {
    echo
    echo "正在重启 Xray..."

    systemctl restart "$SERVICE"

    sleep 2

    if systemctl is-active --quiet "$SERVICE"; then
        echo -e "${GREEN}Xray 重启成功${NC}"
    else
        echo -e "${RED}Xray 重启失败${NC}"
        systemctl status "$SERVICE" --no-pager -l
        return 1
    fi
}

modify_config() {
    get_current_config

    echo
    echo "========================================"
    echo "       修改 VPS2 SOCKS5 配置"
    echo "========================================"
    echo "直接回车表示保持当前值。"
    echo

    read -p "VPS2 IP [$VPS2_IP]: " NEW_IP
    read -p "VPS2 端口 [$VPS2_PORT]: " NEW_PORT
    read -p "用户名 [$VPS2_USER]: " NEW_USER
    read -p "密码 [当前密码保持不变]: " NEW_PASS
    echo

    [ -z "$NEW_IP" ] && NEW_IP="$VPS2_IP"
    [ -z "$NEW_PORT" ] && NEW_PORT="$VPS2_PORT"
    [ -z "$NEW_USER" ] && NEW_USER="$VPS2_USER"
    [ -z "$NEW_PASS" ] && NEW_PASS="$VPS2_PASS"

    echo
    echo "新的配置："
    echo "IP       : $NEW_IP"
    echo "端口     : $NEW_PORT"
    echo "用户名   : $NEW_USER"
    echo "密码     : $NEW_PASS"
    echo

    read -p "确认修改？[y/N]: " CONFIRM

    case "$CONFIRM" in
        y|Y)
            ;;
        *)
            echo "已取消。"
            return
            ;;
    esac

    echo
    echo "正在备份当前配置..."

    backup_config

    if [ -z "$BACKUP_FILE" ] || [ ! -f "$BACKUP_FILE" ]; then
        echo -e "${RED}创建配置备份失败，已取消修改。${NC}"
        return 1
    fi

    echo "备份文件：$BACKUP_FILE"

    TMP_CONFIG="${CONFIG}.tmp"

    jq \
        --arg ip "$NEW_IP" \
        --arg user "$NEW_USER" \
        --arg pass "$NEW_PASS" \
        --argjson port "$NEW_PORT" \
        '(.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].address) = $ip |
         (.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].port) = $port |
         (.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].users[0].user) = $user |
         (.outbounds[] | select(.tag=="vps2-socks") | .settings.servers[0].users[0].pass) = $pass' \
        "$CONFIG" > "$TMP_CONFIG"

    if [ $? -ne 0 ] || [ ! -s "$TMP_CONFIG" ]; then
        echo -e "${RED}生成新配置失败，原配置未修改。${NC}"
        rm -f "$TMP_CONFIG"
        return 1
    fi

    mv "$TMP_CONFIG" "$CONFIG"

    echo
    echo "正在验证新配置..."

    if ! test_xray; then
        echo -e "${RED}新配置校验失败，正在恢复原配置。${NC}"

        cp -a "$BACKUP_FILE" "$CONFIG"

        echo "原配置已恢复。"
        return 1
    fi

    echo
    echo "正在测试新的 VPS2 SOCKS5..."

    if ! test_vps2; then
        echo -e "${RED}新的 VPS2 SOCKS5 无法连接。${NC}"
        echo -e "${YELLOW}正在恢复原配置。${NC}"

        cp -a "$BACKUP_FILE" "$CONFIG"

        echo "原配置已恢复。"
        return 1
    fi

    echo
    echo "新的 VPS2 SOCKS5 测试成功。"
    echo
	echo "正在进行 VPS2 SOCKS5 稳定性测试..."

	if ! test_vps2_stability; then
		echo -e "${RED}VPS2 SOCKS5 稳定性测试失败。${NC}"
		echo -e "${YELLOW}正在恢复原配置。${NC}"

		cp -a "$BACKUP_FILE" "$CONFIG"

		echo "原配置已恢复。"
		return 1
	fi

	echo
	echo -e "${GREEN}VPS2 SOCKS5 稳定性测试通过。${NC}"
	echo "正在重启 Xray..."
	
    if ! restart_xray; then
        echo -e "${RED}Xray 启动失败，正在恢复原配置。${NC}"

        cp -a "$BACKUP_FILE" "$CONFIG"

        systemctl restart "$SERVICE"

        echo "原配置已恢复。"
        return 1
    fi

    echo
    echo "正在测试完整代理链路..."

    if ! test_chain; then
        echo -e "${RED}完整代理链路测试失败。${NC}"
        echo -e "${YELLOW}正在恢复原配置。${NC}"

        cp -a "$BACKUP_FILE" "$CONFIG"

        echo "正在重新启动 Xray..."

        if ! restart_xray; then
            echo -e "${RED}恢复旧配置后 Xray 重启失败，请立即检查 Xray。${NC}"
            return 1
        fi

        echo -e "${GREEN}原配置已恢复。${NC}"
        return 1
    fi

    echo
    echo -e "${GREEN}VPS2 SOCKS5 配置修改成功。${NC}"
    echo -e "${GREEN}完整代理链路测试成功。${NC}"
}

show_status() {
    echo
    systemctl status "$SERVICE" --no-pager -l
    echo
}

show_exit_ip() {
    echo
    echo "正在获取当前最终出口 IP..."
    echo

    test_chain
}

show_menu() {
    clear

    echo "========================================"
    echo "       Xray 链式 SOCKS5 管理工具"
    echo "========================================"
    echo
    echo "  1. 查看当前 VPS2 SOCKS5 配置"
    echo "  2. 修改 VPS2 SOCKS5 配置"
    echo "  3. 测试 VPS2 SOCKS5"
    echo "  4. 测试完整代理链路"
    echo "  5. 重启 Xray"
    echo "  6. 查看 Xray 状态"
    echo "  7. 查看当前出口 IP"
    echo "  8. 查看配置备份"
	echo "  9. 安装 / 更新 Xray"
    echo "  0. 退出"
    echo
    echo "========================================"
}

show_backups() {
    echo
    echo "========================================"
    echo "          配置备份"
    echo "========================================"

    if ls "$BACKUP_DIR"/config-*.json >/dev/null 2>&1; then
        ls -lhtr "$BACKUP_DIR"/config-*.json
    else
        echo "暂无备份。"
    fi

    echo
}

main() {
    check_root
    check_dependencies

	if [ ! -x "$XRAY_BIN" ]; then
		echo -e "${YELLOW}未检测到 Xray：$XRAY_BIN${NC}"
		echo
		echo "请先使用菜单中的「9. 安装 / 更新 Xray」。"
		echo

		read -p "现在立即安装 Xray？[Y/n]: " INSTALL_CONFIRM

		case "$INSTALL_CONFIRM" in
			n|N)
				echo "已取消安装。"
				exit 1
				;;
			*)
				if ! install_xray; then
					echo -e "${RED}Xray 安装失败，程序退出。${NC}"
					exit 1
				fi
				;;
		esac
	fi

	if [ ! -f "$CONFIG" ]; then
		echo -e "${YELLOW}Xray 配置文件不存在：$CONFIG${NC}"
		echo
		echo "Xray 已安装，但当前没有 config.json。"
		echo "请先创建 Xray 配置文件后再使用链式代理功能。"
		echo
		exit 1
	fi

    while true; do
        show_menu

        read -p "请选择操作 [0-9]: " CHOICE

        case "$CHOICE" in
            1)
                show_config
                read -p "按回车继续..."
                ;;
            2)
                modify_config
                read -p "按回车继续..."
                ;;
            3)
                test_vps2
                read -p "按回车继续..."
                ;;
            4)
                test_chain
                read -p "按回车继续..."
                ;;
            5)
                restart_xray
                read -p "按回车继续..."
                ;;
            6)
                show_status
                read -p "按回车继续..."
                ;;
            7)
                show_exit_ip
                read -p "按回车继续..."
                ;;
            8)
                show_backups
                read -p "按回车继续..."
                ;;
			9)
                install_xray
                read -p "按回车继续..."
                ;;
            0)
                echo "退出。"
                exit 0
                ;;
            *)
                echo -e "${YELLOW}无效选择。${NC}"
                sleep 1
                ;;
        esac
    done
}

main
