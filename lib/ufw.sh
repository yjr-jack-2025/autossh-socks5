#!/bin/bash

update_ufw_application() {
    local vm_name="$1"
    local local_port="$2"

    vm_name=$(sanitize_param "$vm_name")
    local_port=$(sanitize_port "$local_port")

    debug_log "更新UFW应用定义: vm=$vm_name, port=$local_port"

    cat > "$UFW_RULES_FILE.$vm_name" <<EOF
[autossh-socks5-$vm_name]
title=AutoSSH SOCKS5 Tunnel for $vm_name
description=SSH tunnel for SOCKS5 proxy on port $local_port
ports=$local_port/tcp
EOF

    if [[ -f /usr/sbin/ufw ]]; then
        debug_log "重新加载UFW应用定义"
        ufw app update "autossh-socks5-$vm_name" 2>/dev/null || true
    fi
}

update_ufw_rules() {
    local action="$1"
    local vm_name="$2"
    local local_port="$3"

    action=$(sanitize_param "$action")
    vm_name=$(sanitize_param "$vm_name")
    local_port=$(sanitize_port "$local_port")

    if [[ -z "$local_port" ]]; then
        log "ERROR" "无效的端口号"
        return 1
    fi

    debug_log "更新UFW规则: action=$action, vm=$vm_name, port=$local_port"

    [[ "${CONFIG[AUTO_UFW]}" != "true" ]] && {
        debug_log "自动UFW管理已禁用，跳过"
        return 0
    }

    case "$action" in
        add)
            debug_log "添加UFW规则: 允许端口 $local_port"
            if ufw allow "$local_port" comment "autossh-socks5-$vm_name" 2>&1; then
                log "SUCCESS" "UFW规则已添加: 允许端口 $local_port"
                update_ufw_application "$vm_name" "$local_port"
            else
                log "WARNING" "添加UFW规则失败，请手动配置"
                return 1
            fi
            ;;
        remove)
            debug_log "移除UFW规则: 端口 $local_port"
            if ufw delete allow "$local_port" 2>&1; then
                log "SUCCESS" "UFW规则已移除: 端口 $local_port"
                rm -f "$UFW_RULES_FILE.$vm_name" 2>/dev/null || true
            else
                debug_log "移除UFW规则失败，可能规则不存在"
            fi
            ;;
        *)
            log "ERROR" "未知的UFW操作: $action"
            return 1
            ;;
    esac
}
