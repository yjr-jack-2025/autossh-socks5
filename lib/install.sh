#!/bin/bash

declare -g AUTOSSH_USER_CREATED=false

declare -g SUDO_CALLER=""

declare -g SUDO_CALLER_HOME=""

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
    local missing_packages=()
    local missing_commands=()
    local package_names=()
    local command_name
    local package_name

    os_type=$(detect_os)

    case "$os_type" in
        debian)
            package_names=(autossh openssh-client ufw curl wget)
            ;;
        arch)
            package_names=(autossh openssh ufw curl wget)
            ;;
    esac

    for package_name in "${package_names[@]}"; do
        case "$package_name" in
            autossh)
                command_name="autossh"
                ;;
            openssh-client|openssh)
                command_name="ssh"
                ;;
            ufw)
                command_name="ufw"
                ;;
            curl)
                command_name="curl"
                ;;
            wget)
                command_name="wget"
                ;;
        esac

        if ! command -v "$command_name" &>/dev/null; then
            missing_packages+=("$package_name")
            missing_commands+=("$command_name")
        fi
    done

    if [[ ${#missing_packages[@]} -eq 0 ]]; then
        log "INFO" "系统依赖已满足，跳过安装"
        return 0
    fi

    log "WARNING" "检测到缺失系统依赖: ${missing_commands[*]}"
    if ! prompt_yes_no "是否现在安装缺失的系统依赖? [y/N] " "N"; then
        log "ERROR" "缺少必要的系统依赖: ${missing_commands[*]}"
        exit 1
    fi

    case "$os_type" in
        debian)
            log "INFO" "更新软件源..."
            apt-get update || { log "ERROR" "更新软件源失败"; exit 1; }
            log "INFO" "安装缺失软件包: ${missing_packages[*]}"
            apt-get install -y "${missing_packages[@]}" || { log "ERROR" "安装软件包失败"; exit 1; }
            ;;
        arch)
            log "INFO" "更新软件源..."
            pacman -Sy || { log "ERROR" "更新软件源失败"; exit 1; }
            log "INFO" "安装缺失软件包: ${missing_packages[*]}"
            pacman -S --noconfirm "${missing_packages[@]}" || { log "ERROR" "安装软件包失败"; exit 1; }
            ;;
    esac

    log "SUCCESS" "软件包安装完成"
}

install_doctl() {
    command -v doctl &>/dev/null && {
        log "INFO" "doctl已安装，跳过"
        return 0
    }

    log "WARNING" "检测到缺失依赖: doctl"
    if ! prompt_yes_no "是否现在下载并安装 doctl? [y/N] " "N"; then
        log "ERROR" "缺少必要依赖 doctl，安装终止"
        exit 1
    fi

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
    if id "$AUTOSSH_SOCKS5_USER" &>/dev/null; then
        AUTOSSH_USER_CREATED=false
        log "INFO" "用户$AUTOSSH_SOCKS5_USER已存在，跳过"
        return 0
    fi

    log "INFO" "创建系统用户$AUTOSSH_SOCKS5_USER..."
    useradd -r -m -d "$AUTOSSH_SOCKS5_HOME" -s /bin/bash "$AUTOSSH_SOCKS5_USER" || {
        log "ERROR" "创建用户失败"
        exit 1
    }

    AUTOSSH_USER_CREATED=true
    log "SUCCESS" "用户创建完成"
}

ensure_ssh_key_permissions() {
    local key_path="$1"

    chown "$AUTOSSH_SOCKS5_USER:$AUTOSSH_SOCKS5_USER" "$key_path" "${key_path}.pub"
    chmod 600 "$key_path"
    chmod 644 "${key_path}.pub"
}

regenerate_ssh_keys() {
    local key_path="$1"
    local key_comment="$2"

    rm -f "$key_path" "${key_path}.pub"

    log "INFO" "生成SSH密钥..."
    runuser -u "$AUTOSSH_SOCKS5_USER" -- ssh-keygen -t ed25519 -f "$key_path" -N "" -C "$key_comment" || {
        log "ERROR" "生成SSH密钥失败"
        exit 1
    }

    ensure_ssh_key_permissions "$key_path"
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
    local pub_key_path="${key_path}.pub"
    local key_comment="$AUTOSSH_SOCKS5_USER@$(hostname)"
    local private_exists=false
    local public_exists=false

    [[ -f "$key_path" ]] && private_exists=true
    [[ -f "$pub_key_path" ]] && public_exists=true

    if [[ "$private_exists" == true && "$public_exists" == true ]]; then
        ensure_ssh_key_permissions "$key_path"
        log "INFO" "复用现有SSH密钥"
        log "INFO" "公钥位置: ${pub_key_path}"
        log "INFO" "密钥指纹: $(ssh-keygen -lf "$key_path" | awk '{print $2}')"
        return 0
    fi

    if [[ "$private_exists" == true || "$public_exists" == true ]]; then
        log "WARNING" "检测到不完整的SSH密钥对，将重新生成"
        regenerate_ssh_keys "$key_path" "$key_comment"
    elif [[ "$AUTOSSH_USER_CREATED" == true ]]; then
        log "INFO" "为新用户生成SSH密钥"
        regenerate_ssh_keys "$key_path" "$key_comment"
    else
        log "INFO" "未检测到SSH密钥，生成新密钥"
        regenerate_ssh_keys "$key_path" "$key_comment"
    fi

    log "SUCCESS" "SSH密钥生成完成"
    log "INFO" "公钥位置: ${pub_key_path}"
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

    if grep -q '^DO_SSH_KEY_IDS=' "$CONFIG_FILE"; then
        if sed -i "s/^DO_SSH_KEY_IDS=.*/DO_SSH_KEY_IDS=$key_id/" "$CONFIG_FILE"; then
            log "SUCCESS" "配置文件已更新 SSH密钥ID: $key_id"
            log "INFO" "配置文件路径: $CONFIG_FILE"
            return 0
        fi
    else
        printf '\nDO_SSH_KEY_IDS=%s\n' "$key_id" >> "$CONFIG_FILE" || true
        if grep -q "^DO_SSH_KEY_IDS=$key_id$" "$CONFIG_FILE"; then
            log "SUCCESS" "配置文件已追加 SSH密钥ID: $key_id"
            log "INFO" "配置文件路径: $CONFIG_FILE"
            return 0
        fi
    fi

    log "ERROR" "更新配置文件失败"
    return 1
}

get_config_key_ids() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        return 0
    fi

    grep -E '^DO_SSH_KEY_IDS=' "$CONFIG_FILE" | tail -n 1 | cut -d'=' -f2-
}

confirm_update_config_key_id() {
    local new_key_id="$1"
    local current_key_ids

    if [[ -z "$new_key_id" ]] || [[ ! "$new_key_id" =~ ^[0-9]+$ ]]; then
        log "ERROR" "无效的SSH密钥ID: $new_key_id"
        return 1
    fi

    current_key_ids=$(get_config_key_ids)

    if [[ "$current_key_ids" == "$new_key_id" ]]; then
        log "INFO" "配置中的 DO_SSH_KEY_IDS 已是目标值，跳过写回"
        return 0
    fi

    if [[ -z "$current_key_ids" ]]; then
        if ! prompt_yes_no "是否将新上传的 SSH 密钥ID写入配置文件? [y/N]: " "N"; then
            log "INFO" "跳过写入 DO_SSH_KEY_IDS"
            return 0
        fi
    else
        log "WARNING" "检测到现有 DO_SSH_KEY_IDS=$current_key_ids"
        if ! prompt_yes_no "是否将 DO_SSH_KEY_IDS 替换为新上传的密钥ID $new_key_id? [y/N]: " "N"; then
            log "INFO" "保留现有 DO_SSH_KEY_IDS，不修改配置文件"
            return 0
        fi
    fi

    update_config_key_id "$new_key_id"
}

prompt_yes_no() {
    local prompt_message="$1"
    local default_value="${2:-N}"
    local answer

    read -rp "$prompt_message" answer
    answer="${answer:-$default_value}"
    [[ "$answer" =~ ^[Yy]$ ]]
}

render_default_config() {
    cat <<'EOF'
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
}

merge_existing_config_values() {
    local source_config="$1"
    local target_config="$2"
    local supported_keys=(DO_SSH_KEY_IDS REGION SIZE IMAGE SSH_PORT LOCAL_PORT_MIN LOCAL_PORT_MAX AUTO_UFW TAGS UPLOAD_FILES UPLOAD_TARGET_DIR DEBUG)
    local key
    local value

    for key in "${supported_keys[@]}"; do
        value=$(grep -E "^${key}=" "$source_config" | tail -n 1 | cut -d'=' -f2-)
        if [[ -n "$value" ]] || grep -q -E "^${key}=" "$source_config"; then
            sed -i "s|^${key}=.*|${key}=${value}|" "$target_config"
        fi
    done
}

write_default_config() {
    render_default_config > "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
}

ensure_config() {
    local backup_file
    local temp_file

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log "INFO" "创建配置文件..."
        write_default_config
        log "SUCCESS" "配置文件创建完成: $CONFIG_FILE"
        log "WARNING" "请检查配置文件内容"
        return 0
    fi

    log "WARNING" "配置文件已存在: $CONFIG_FILE"
    if ! prompt_yes_no "是否按新模板更新现有配置文件? [y/N]: " "N"; then
        log "INFO" "保留现有配置文件"
        return 0
    fi

    backup_file="${CONFIG_FILE}.$(date +%Y%m%d%H%M%S).bak"
    cp "$CONFIG_FILE" "$backup_file" || {
        log "ERROR" "备份配置文件失败: $backup_file"
        return 1
    }

    temp_file=$(mktemp)
    render_default_config > "$temp_file"
    merge_existing_config_values "$backup_file" "$temp_file"
    mv "$temp_file" "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"

    log "SUCCESS" "配置文件已按新模板更新: $CONFIG_FILE"
    log "INFO" "原配置备份: $backup_file"
}

upload_ssh_key() {
    local key_path="${AUTOSSH_SOCKS5_KEY_PATH}.pub"
    local key_name="$AUTOSSH_SOCKS5_USER@$(hostname)"

    if ! runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl account get &>/dev/null; then
        log "WARNING" "doctl未认证，跳过SSH密钥上传"
        log "INFO" "请先为 $AUTOSSH_SOCKS5_USER 配置可用的 doctl 凭据"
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
        confirm_update_config_key_id "$key_id"
        return 0
    fi

    log "ERROR" "SSH密钥上传失败"
    log "WARNING" "请手动上传密钥或稍后运行: sudo -u $AUTOSSH_SOCKS5_USER doctl compute ssh-key import \"$key_name\" --public-key-file \"$key_path\""
    return 1
}

resolve_sudo_caller() {
    if [[ -n "$SUDO_USER" ]] && [[ "$SUDO_USER" != "root" ]]; then
        SUDO_CALLER="$SUDO_USER"
        SUDO_CALLER_HOME=$(eval echo "~$SUDO_USER")
        return 0
    fi

    SUDO_CALLER=""
    SUDO_CALLER_HOME=""
    return 1
}

caller_doctl_config_path() {
    [[ -n "$SUDO_CALLER_HOME" ]] || return 1
    printf '%s/.config/doctl/config.yaml' "$SUDO_CALLER_HOME"
}

autossh_doctl_config_dir() {
    printf '%s/.config/doctl' "$AUTOSSH_SOCKS5_HOME"
}

caller_has_doctl_credentials() {
    local config_path

    [[ -n "$SUDO_CALLER" ]] || return 1
    config_path=$(caller_doctl_config_path) || return 1

    [[ -s "$config_path" ]] || return 1
    runuser -u "$SUDO_CALLER" -- doctl account get &>/dev/null
}

copy_caller_doctl_to_autossh() {
    local source_config
    local target_dir

    source_config=$(caller_doctl_config_path) || return 1
    target_dir=$(autossh_doctl_config_dir)

    mkdir -p "$target_dir" || return 1
    cp "$source_config" "$target_dir/config.yaml" || return 1
    chown -R "$AUTOSSH_SOCKS5_USER:$AUTOSSH_SOCKS5_USER" "$AUTOSSH_SOCKS5_HOME/.config"
    chmod 700 "$AUTOSSH_SOCKS5_HOME/.config" "$target_dir"
    chmod 600 "$target_dir/config.yaml"
}

configure_doctl_for_caller() {
    [[ -n "$SUDO_CALLER" ]] || return 1

    log "INFO" "将为 sudo 调用者 $SUDO_CALLER 配置 doctl"
    runuser -u "$SUDO_CALLER" -- doctl auth init || return 1
}

prepare_doctl_for_autossh() {
    if ! resolve_sudo_caller; then
        log "INFO" "未检测到 sudo 调用者，跳过复用调用者 doctl 凭据"
        return 0
    fi

    if caller_has_doctl_credentials; then
        log "INFO" "检测到 sudo 调用者 $SUDO_CALLER 已有可用 doctl 凭据"
        if ! prompt_yes_no "是否将 $SUDO_CALLER 的 doctl 凭据复制给 $AUTOSSH_SOCKS5_USER 使用? [y/N]: " "N"; then
            log "INFO" "跳过复制 doctl 凭据"
            return 0
        fi
    else
        log "WARNING" "sudo 调用者 $SUDO_CALLER 没有可用的 doctl 凭据"
        if ! prompt_yes_no "是否现在为 $SUDO_CALLER 配置 doctl? [y/N]: " "N"; then
            log "INFO" "跳过 doctl 配置，后续将不上传 SSH 密钥"
            return 0
        fi

        if ! configure_doctl_for_caller; then
            log "ERROR" "为 $SUDO_CALLER 配置 doctl 失败"
            return 1
        fi
    fi

    if ! caller_has_doctl_credentials; then
        log "WARNING" "$SUDO_CALLER 的 doctl 凭据仍不可用，跳过复制"
        return 0
    fi

    if ! copy_caller_doctl_to_autossh; then
        log "ERROR" "复制 doctl 凭据到 $AUTOSSH_SOCKS5_USER 失败"
        return 1
    fi

    if runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl account get &>/dev/null; then
        log "SUCCESS" "$AUTOSSH_SOCKS5_USER 已可使用 doctl"
        return 0
    fi

    log "WARNING" "$AUTOSSH_SOCKS5_USER 的 doctl 验证失败，跳过 SSH 密钥上传"
    return 1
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
    echo "  3. 管理 Volume:"
    echo "     autossh-socks5-volume --help"
    echo "     autossh-socks5-volume create -V data-volume --volume-size 30GiB"
    echo ""
    echo "  4. 查询可用镜像:"
    echo "     autossh-socks5 images"
    echo ""
    echo "  5. 查看帮助:"
    echo "     autossh-socks5 help"
    echo ""
}

install_main_script() {
    local script_path="/usr/local/bin/autossh-socks5"
    local volume_script_path="/usr/local/bin/autossh-socks5-volume"
    local install_root="/usr/local/lib/autossh-socks5"
    local runtime_script_path="$install_root/autossh-socks5-volume.sh"

    [[ ! -f "$AUTOSSH_SOCKS5_ROOT/bin/autossh-socks5" ]] && {
        log "ERROR" "找不到 bin/autossh-socks5，请确保在正确的目录运行"
        exit 1
    }

    [[ ! -f "$AUTOSSH_SOCKS5_ROOT/autossh-socks5-volume.sh" ]] && {
        log "ERROR" "找不到 autossh-socks5-volume.sh，请确保在正确的目录运行"
        exit 1
    }

    log "INFO" "安装主脚本..."
    rm -rf "$install_root"
    mkdir -p "$install_root"
    cp -r "$AUTOSSH_SOCKS5_ROOT/bin" "$AUTOSSH_SOCKS5_ROOT/lib" "$install_root/"
    cp "$AUTOSSH_SOCKS5_ROOT/autossh-socks5-volume.sh" "$runtime_script_path"
    chmod +x "$install_root/bin/autossh-socks5" "$runtime_script_path"

    cat > "$script_path" <<EOF
#!/bin/bash
set -euo pipefail
readonly AUTOSSH_SOCKS5_ROOT="$install_root"
exec "\$AUTOSSH_SOCKS5_ROOT/bin/autossh-socks5" "\$@"
EOF
    chmod +x "$script_path"

    cat > "$volume_script_path" <<EOF
#!/bin/bash
set -euo pipefail
exec "$runtime_script_path" "\$@"
EOF
    chmod +x "$volume_script_path"

    log "SUCCESS" "主脚本安装完成: $script_path"
    log "SUCCESS" "Volume 命令安装完成: $volume_script_path"
}

install_all() {
    log "INFO" "开始安装autossh-socks5..."
    echo ""

    check_root
    install_packages
    install_doctl
    create_user
    init_env
    generate_ssh_keys
    ensure_config
    prepare_doctl_for_autossh || true
    upload_ssh_key || true
    install_main_script
    show_post_install
}
