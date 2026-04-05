#!/bin/bash

readonly CONFIG_FILE="/etc/autossh-socks5.conf"
readonly STATE_DIR="/var/lib/autossh_socks5/droplets"
readonly RUNTIME_DIR="/run/autossh-socks5"
readonly LOG_FILE="/var/log/autossh-manager.log"
readonly UFW_RULES_FILE="/etc/ufw/applications.d/autossh-socks5"
readonly PORT_ALLOCATION_FILE="$STATE_DIR/ports.allocated"
readonly AUTOSSH_SOCKS5_USER="autossh_socks5"
readonly AUTOSSH_SOCKS5_HOME="/var/lib/autossh_socks5"
readonly AUTOSSH_SOCKS5_KEY_PATH="$AUTOSSH_SOCKS5_HOME/.ssh/id_ed25519"

declare -gA CONFIG=(
    [DEBUG]="false"
    [REGION]=""
    [SIZE]=""
    [IMAGE]=""
    [DO_SSH_KEY_IDS]=""
    [SSH_PORT]="22"
    [LOCAL_PORT_MIN]="10000"
    [LOCAL_PORT_MAX]="20000"
    [AUTO_UFW]="true"
    [TAGS]="autossh-socks5"
    [UPLOAD_FILES]=""
    [UPLOAD_TARGET_DIR]="/root"
)

init_config_defaults() {
    CONFIG[DEBUG]="false"
    CONFIG[REGION]=""
    CONFIG[SIZE]=""
    CONFIG[IMAGE]=""
    CONFIG[DO_SSH_KEY_IDS]=""
    CONFIG[SSH_PORT]="22"
    CONFIG[LOCAL_PORT_MIN]="10000"
    CONFIG[LOCAL_PORT_MAX]="20000"
    CONFIG[AUTO_UFW]="true"
    CONFIG[TAGS]="autossh-socks5"
    CONFIG[UPLOAD_FILES]=""
    CONFIG[UPLOAD_TARGET_DIR]="/root"
}

load_config() {
    debug_log "开始加载配置文件"

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log "ERROR" "配置文件 $CONFIG_FILE 不存在"
        exit 1
    fi

    init_config_defaults

    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        [[ "$key" =~ ^[[:space:]]*# ]] && continue
        [[ -z "$key" ]] && continue

        key=$(sanitize_param "$key")
        value=$(sanitize_param "$value")

        debug_log "配置项: $key = $value"

        case "$key" in
            REGION) CONFIG[REGION]="$value" ;;
            SIZE) CONFIG[SIZE]="$value" ;;
            IMAGE) CONFIG[IMAGE]="$value" ;;
            DO_SSH_KEY_IDS) CONFIG[DO_SSH_KEY_IDS]="$value" ;;
            SSH_PORT)
                local port
                port=$(sanitize_port "$value")
                if [[ -n "$port" ]]; then
                    CONFIG[SSH_PORT]="$port"
                else
                    log "WARNING" "无效的SSH端口: $value，使用默认值22"
                    CONFIG[SSH_PORT]="22"
                fi
                ;;
            LOCAL_PORT_MIN)
                local port_min
                port_min=$(sanitize_port "$value")
                if [[ -n "$port_min" ]] && [[ "$port_min" -ge 1024 ]] && [[ "$port_min" -le 65535 ]]; then
                    CONFIG[LOCAL_PORT_MIN]="$port_min"
                else
                    log "WARNING" "无效的本地端口最小值: $value，使用默认值10000"
                    CONFIG[LOCAL_PORT_MIN]="10000"
                fi
                ;;
            LOCAL_PORT_MAX)
                local port_max
                port_max=$(sanitize_port "$value")
                if [[ -n "$port_max" ]] && [[ "$port_max" -ge "$((CONFIG[LOCAL_PORT_MIN] + 1))" ]] && [[ "$port_max" -le 65535 ]]; then
                    CONFIG[LOCAL_PORT_MAX]="$port_max"
                else
                    log "WARNING" "无效的本地端口最大值: $value，使用默认值20000"
                    CONFIG[LOCAL_PORT_MAX]="20000"
                fi
                ;;
            AUTO_UFW)
                local ufw_value
                ufw_value="${value,,}"
                if [[ "$ufw_value" == "true" ]] || [[ "$ufw_value" == "false" ]]; then
                    CONFIG[AUTO_UFW]="$ufw_value"
                else
                    log "WARNING" "无效的AUTO_UFW值: $value，使用默认值true"
                    CONFIG[AUTO_UFW]="true"
                fi
                ;;
            TAGS) CONFIG[TAGS]="$value" ;;
            DEBUG)
                local debug_value
                debug_value="${value,,}"
                if [[ "$debug_value" == "true" ]] || [[ "$debug_value" == "false" ]]; then
                    CONFIG[DEBUG]="$debug_value"
                else
                    log "WARNING" "无效的DEBUG值: $value，使用默认值false"
                    CONFIG[DEBUG]="false"
                fi
                ;;
            UPLOAD_FILES) CONFIG[UPLOAD_FILES]="$value" ;;
            UPLOAD_TARGET_DIR)
                local target_dir
                target_dir=$(sanitize_path "$value")
                if [[ -n "$target_dir" ]]; then
                    CONFIG[UPLOAD_TARGET_DIR]="$target_dir"
                fi
                ;;
            *)
                log "WARNING" "未知配置项: $key"
                ;;
        esac
    done < "$CONFIG_FILE"

    local missing_configs=()
    local required_key
    for required_key in REGION SIZE IMAGE DO_SSH_KEY_IDS; do
        if [[ -z "${CONFIG[$required_key]}" ]]; then
            missing_configs+=("$required_key")
        fi
    done

    if [[ ${#missing_configs[@]} -gt 0 ]]; then
        log "ERROR" "缺少必需配置项: ${missing_configs[*]}"
        exit 1
    fi

    debug_log "配置加载完成"
}

init_environment() {
    debug_log "初始化环境"

    run_command "创建状态目录" "mkdir -p '$STATE_DIR' '$RUNTIME_DIR' '$(dirname "$LOG_FILE")'" ignore

    if id "$AUTOSSH_SOCKS5_USER" &>/dev/null; then
        run_command "设置目录权限" "chown -R $AUTOSSH_SOCKS5_USER:$AUTOSSH_SOCKS5_USER '$STATE_DIR' '$RUNTIME_DIR' 2>/dev/null || true" warn
    fi

    if [[ ! -f "$PORT_ALLOCATION_FILE" ]]; then
        run_command "创建端口分配文件" "printf '# 已分配的端口列表\n# 格式: VM_NAME:LOCAL_PORT\n' > '$PORT_ALLOCATION_FILE'" ignore
    fi
}
