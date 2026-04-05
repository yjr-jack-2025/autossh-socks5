#!/bin/bash

check_root() {
    [[ $EUID -eq 0 ]] || {
        log "ERROR" "此脚本需要root权限运行"
        exit 1
    }
}

detect_os() {
    if [[ -f /etc/arch-release ]]; then
        echo "arch"
    elif [[ -f /etc/debian_version ]] || command -v apt-get &>/dev/null; then
        echo "debian"
    else
        log "ERROR" "不支持的操作系统"
        exit 1
    fi
}

install_packages() {
    local os_type
    os_type=$(detect_os)

    case "$os_type" in
        debian)
            log "INFO" "更新软件源..."
            apt-get update || { log "ERROR" "更新软件源失败"; exit 1; }
            log "INFO" "安装必需软件包..."
            apt-get install -y autossh openssh ufw curl wget || { log "ERROR" "安装软件包失败"; exit 1; }
            ;;
        arch)
            log "INFO" "更新软件源..."
            pacman -Sy || { log "ERROR" "更新软件源失败"; exit 1; }
            log "INFO" "安装必需软件包..."
            pacman -S --noconfirm autossh openssh ufw curl wget || { log "ERROR" "安装软件包失败"; exit 1; }
            ;;
    esac

    log "SUCCESS" "软件包安装完成"
}

install_doctl() {
    command -v doctl &>/dev/null && {
        log "INFO" "doctl已安装，跳过"
        return 0
    }

    log "INFO" "安装doctl..."
    local tmp_dir="/tmp"
    local version="1.104.0"
    local archive="doctl-${version}-linux-amd64.tar.gz"

    wget -q -P "$tmp_dir" "https://github.com/digitalocean/doctl/releases/download/v${version}/${archive}" || {
        log "ERROR" "下载doctl失败"
        exit 1
    }
    tar xf "$tmp_dir/$archive" -C "$tmp_dir"
    mv "$tmp_dir/doctl" /usr/local/bin/
    chmod +x /usr/local/bin/doctl
    rm -f "$tmp_dir/$archive"

    log "SUCCESS" "doctl安装完成"
}

create_user() {
    id "$AUTOSSH_SOCKS5_USER" &>/dev/null && {
        log "INFO" "用户$AUTOSSH_SOCKS5_USER已存在，跳过"
        return 0
    }

    log "INFO" "创建系统用户$AUTOSSH_SOCKS5_USER..."
    useradd -r -m -d "$AUTOSSH_SOCKS5_HOME" -s /bin/bash "$AUTOSSH_SOCKS5_USER" || {
        log "ERROR" "创建用户失败"
        exit 1
    }

    log "SUCCESS" "用户创建完成"
}

init_env() {
    log "INFO" "创建目录结构..."

    mkdir -p "$STATE_DIR" "$AUTOSSH_SOCKS5_HOME/.ssh" "$RUNTIME_DIR" /var/log /etc/ufw/applications.d
    chown -R "$AUTOSSH_SOCKS5_USER:$AUTOSSH_SOCKS5_USER" "$AUTOSSH_SOCKS5_HOME" "$RUNTIME_DIR"
    chmod 700 "$AUTOSSH_SOCKS5_HOME/.ssh"

    log "SUCCESS" "目录创建完成"
}

generate_ssh_keys() {
    local key_path="$AUTOSSH_SOCKS5_KEY_PATH"
    local key_comment="$AUTOSSH_SOCKS5_USER@$(hostname)"

    if [[ -f "$key_path" ]]; then
        log "WARNING" "SSH密钥已存在，将覆盖现有密钥"
        rm -f "$key_path" "${key_path}.pub"
    fi

    log "INFO" "生成SSH密钥..."
    runuser -u "$AUTOSSH_SOCKS5_USER" -- ssh-keygen -t ed25519 -f "$key_path" -N "" -C "$key_comment" || {
        log "ERROR" "生成SSH密钥失败"
        exit 1
    }
    chmod 600 "$key_path"
    chmod 644 "${key_path}.pub"

    log "SUCCESS" "SSH密钥生成完成"
    log "INFO" "公钥位置: ${key_path}.pub"
    log "INFO" "密钥指纹: $(ssh-keygen -lf "$key_path" | awk '{print $2}')"
}

update_config_key_id() {
    local key_id="$1"

    if [[ -z "$key_id" ]] || [[ ! "$key_id" =~ ^[0-9]+$ ]]; then
        log "ERROR" "无效的SSH密钥ID: $key_id"
        return 1
    fi

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log "WARNING" "配置文件不存在，跳过更新: $CONFIG_FILE"
        return 0
    fi

    if sed -i "s/^DO_SSH_KEY_IDS=.*/DO_SSH_KEY_IDS=$key_id/" "$CONFIG_FILE"; then
        log "SUCCESS" "配置文件已更新 SSH密钥ID: $key_id"
        log "INFO" "配置文件路径: $CONFIG_FILE"
    else
        log "ERROR" "更新配置文件失败"
        return 1
    fi
}

upload_ssh_key() {
    local key_path="${AUTOSSH_SOCKS5_KEY_PATH}.pub"
    local key_name="$AUTOSSH_SOCKS5_USER@$(hostname)"

    if ! runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl account get &>/dev/null; then
        log "WARNING" "doctl未认证，跳过SSH密钥上传"
        log "INFO" "请稍后运行: sudo -u $AUTOSSH_SOCKS5_USER doctl auth init"
        return 1
    fi

    if [[ ! -f "$key_path" ]]; then
        log "ERROR" "SSH公钥文件不存在: $key_path"
        return 1
    fi

    local existing_key_id
    existing_key_id=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute ssh-key list --format ID,Name --no-header 2>/dev/null | grep -F "$key_name" | awk '{print $1}')

    if [[ -n "$existing_key_id" ]]; then
        log "WARNING" "检测到已存在的SSH密钥 (ID: $existing_key_id)，将删除并重新上传"
        if runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute ssh-key delete "$existing_key_id" --force &>/dev/null; then
            log "SUCCESS" "已删除旧密钥 (ID: $existing_key_id)"
        else
            log "ERROR" "删除旧密钥失败，尝试继续上传"
        fi
    fi

    log "INFO" "上传SSH密钥到DigitalOcean..."
    local key_id
    key_id=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute ssh-key import "$key_name" --public-key-file "$key_path" --format ID --no-header 2>/dev/null)

    if [[ -n "$key_id" ]] && [[ "$key_id" =~ ^[0-9]+$ ]]; then
        log "SUCCESS" "SSH密钥上传成功 (ID: $key_id)"
        log "INFO" "密钥名称: $key_name"
        update_config_key_id "$key_id"
        return 0
    fi

    log "ERROR" "SSH密钥上传失败"
    log "WARNING" "请手动上传密钥或稍后运行: sudo -u $AUTOSSH_SOCKS5_USER doctl compute ssh-key import \"$key_name\" --public-key-file \"$key_path\""
    return 1
}

create_config() {
    [[ -f "$CONFIG_FILE" ]] && {
        log "WARNING" "配置文件已存在，跳过创建"
        return 0
    }

    log "INFO" "创建配置文件..."

    cat > "$CONFIG_FILE" <<'EOF'
# autossh-socks5 配置文件
# ============================================================================

# 调试模式 (true/false)
DEBUG=false

# DigitalOcean配置
REGION=sgp1
SIZE=s-1vcpu-512mb-10gb
IMAGE=debian-12-x64

# SSH密钥ID (从DigitalOcean获取，多个用逗号分隔)
# 运行: doctl compute ssh-key list
DO_SSH_KEY_IDS=

# SSH端口 (虚拟机上的SSH端口)
SSH_PORT=22

# 本地端口范围 (SOCKS5代理监听端口)
LOCAL_PORT_MIN=10000
LOCAL_PORT_MAX=20000

# 自动配置UFW防火墙 (true/false)
AUTO_UFW=true

# 虚拟机标签
TAGS=autossh-socks5

# 默认上传文件 (可选，逗号分隔)
UPLOAD_FILES=

# 上传目标目录
UPLOAD_TARGET_DIR=/root
EOF

    chmod 600 "$CONFIG_FILE"
    log "SUCCESS" "配置文件创建完成: $CONFIG_FILE"
    log "WARNING" "请编辑配置文件并设置DO_SSH_KEY_IDS"
}

configure_doctl() {
    log "INFO" "配置doctl..."
    echo ""
    log "WARNING" "需要配置DigitalOcean API令牌"
    log "INFO" "请访问DigitalOcean控制台获取API Token"
    echo ""

    read -rp "是否现在配置doctl? [y/N]: " configure_now
    if [[ "$configure_now" =~ ^[Yy]$ ]]; then
        runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl auth init
    else
        log "INFO" "跳过doctl配置，请稍后运行: sudo -u $AUTOSSH_SOCKS5_USER doctl auth init"
    fi
}

show_post_install() {
    echo ""
    log "SUCCESS" "=========================================="
    log "SUCCESS" "autossh-socks5 安装完成!"
    log "SUCCESS" "=========================================="
    echo ""
    log "INFO" "后续步骤:"
    echo "  1. 检查配置文件 (SSH密钥ID已自动配置):"
    echo "     cat $CONFIG_FILE"
    echo ""
    echo "  2. 创建第一个虚拟机:"
    echo "     autossh-socks5 create myvm"
    echo ""
    echo "  3. 查看帮助:"
    echo "     autossh-socks5 help"
    echo ""
}

install_main_script() {
    local script_path="/usr/local/bin/autossh-socks5"
    local source_script="$AUTOSSH_SOCKS5_ROOT/autossh-socks5.sh"

    [[ ! -f "$source_script" ]] && {
        log "ERROR" "找不到autossh-socks5.sh，请确保在正确的目录运行"
        exit 1
    }

    log "INFO" "安装主脚本..."
    cp "$source_script" "$script_path"
    chmod +x "$script_path"

    log "SUCCESS" "主脚本安装完成: $script_path"
}

install_all() {
    log "INFO" "开始安装autossh-socks5..."
    echo ""

    check_root
    install_packages
    install_doctl
    create_user
    init_env
    configure_doctl
    generate_ssh_keys
    upload_ssh_key
    create_config
    install_main_script
    show_post_install
}
