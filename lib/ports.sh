#!/bin/bash

port_is_available() {
    local port="$1"

    debug_log "检查端口可用性: $port"
    port=$(sanitize_port "$port")
    if [[ -z "$port" ]]; then
        debug_log "无效的端口号"
        return 1
    fi

    if [[ "$port" -lt "${CONFIG[LOCAL_PORT_MIN]}" ]] || [[ "$port" -gt "${CONFIG[LOCAL_PORT_MAX]}" ]]; then
        debug_log "端口 $port 不在允许范围内"
        return 1
    fi

    if ss -tuln 2>/dev/null | grep -q ":$port "; then
        debug_log "端口 $port 已被占用"
        return 1
    fi

    debug_log "端口 $port 可用"
    return 0
}

allocate_local_port() {
    local vm_name="$1"
    local requested_port="${2:-0}"

    vm_name=$(sanitize_param "$vm_name")
    requested_port=$(sanitize_port "$requested_port")
    requested_port="${requested_port:-0}"

    debug_log "开始分配端口，虚拟机: $vm_name, 请求端口: $requested_port"

    if grep -q "^$vm_name:" "$PORT_ALLOCATION_FILE" 2>/dev/null; then
        local allocated_port
        allocated_port=$(grep "^$vm_name:" "$PORT_ALLOCATION_FILE" | cut -d: -f2)
        allocated_port=$(sanitize_port "$allocated_port")
        if [[ -n "$allocated_port" ]]; then
            debug_log "虚拟机 $vm_name 已分配端口: $allocated_port"
            echo "$allocated_port"
            return 0
        fi
    fi

    if [[ "$requested_port" -gt 0 ]]; then
        if ! port_is_available "$requested_port"; then
            log "WARNING" "端口 $requested_port 不可用，将自动分配"
            requested_port=0
        fi
    fi

    if [[ "$requested_port" -eq 0 ]]; then
        local port
        debug_log "开始自动分配端口，范围: ${CONFIG[LOCAL_PORT_MIN]}-${CONFIG[LOCAL_PORT_MAX]}"
        for port in $(seq "${CONFIG[LOCAL_PORT_MIN]}" "${CONFIG[LOCAL_PORT_MAX]}"); do
            if port_is_available "$port" && ! grep -q ":$port$" "$PORT_ALLOCATION_FILE" 2>/dev/null; then
                requested_port="$port"
                debug_log "找到可用端口: $port"
                break
            fi
        done
    fi

    if [[ "$requested_port" -eq 0 ]]; then
        log "ERROR" "无法分配可用端口"
        return 1
    fi

    run_command "记录端口分配" "echo '$vm_name:$requested_port' >> '$PORT_ALLOCATION_FILE'" ignore
    log "SUCCESS" "为虚拟机 $vm_name 分配端口: $requested_port"
    echo "$requested_port"
}

port_management() {
    local subcmd="${1:-list}"
    local arg="${2:-}"

    subcmd=$(sanitize_param "$subcmd")
    arg=$(sanitize_param "$arg")

    debug_log "端口管理: subcmd=$subcmd, arg=$arg"

    case "$subcmd" in
        list)
            log "INFO" "已分配的端口:"
            if [[ -f "$PORT_ALLOCATION_FILE" ]]; then
                cat "$PORT_ALLOCATION_FILE"
            else
                echo "无已分配的端口"
            fi
            log "INFO" "可用端口范围: ${CONFIG[LOCAL_PORT_MIN]} - ${CONFIG[LOCAL_PORT_MAX]}"
            echo ""
            log "INFO" "系统当前监听的端口 (相关范围):"
            ss -tuln 2>/dev/null | grep -E ":(${CONFIG[LOCAL_PORT_MIN]}|[0-9]{5}) " || true
            ;;
        check)
            if [[ -z "$arg" ]]; then
                log "ERROR" "请提供端口号"
                return 1
            fi
            local port_check
            port_check=$(sanitize_port "$arg")
            if [[ -z "$port_check" ]]; then
                log "ERROR" "无效的端口号: $arg"
                return 1
            fi
            if port_is_available "$port_check"; then
                log "SUCCESS" "端口 $port_check 可用"
            else
                log "WARNING" "端口 $port_check 不可用"
                return 1
            fi
            ;;
        test)
            local test_port
            test_port=$(allocate_local_port "test_vm" "${arg:-0}" 2>/dev/null || true)
            if [[ -n "$test_port" ]]; then
                log "SUCCESS" "测试端口分配成功: $test_port"
                sed -i '/^test_vm:/d' "$PORT_ALLOCATION_FILE" 2>/dev/null || true
            else
                log "ERROR" "测试端口分配失败"
                return 1
            fi
            ;;
        *)
            log "ERROR" "未知的子命令: $subcmd"
            echo "可用子命令:"
            echo "  list    - 列出已分配的端口"
            echo "  check   - 检查端口是否可用"
            echo "  test    - 测试端口分配"
            return 1
            ;;
    esac
}
