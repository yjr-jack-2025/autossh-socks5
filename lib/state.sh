#!/bin/bash

save_vm_state() {
    local vm_name="$1"
    shift
    local state_file="$STATE_DIR/$vm_name.state"

    vm_name=$(sanitize_param "$vm_name")
    state_file=$(sanitize_path "$state_file")

    debug_log "保存虚拟机状态: vm=$vm_name, state_file=$state_file"

    rm -f "$state_file"

    local item
    for item in "$@"; do
        debug_log "状态项: $item"
        printf '%s\n' "$item" >> "$state_file"
    done

    chmod 600 "$state_file" 2>/dev/null || true
    log "INFO" "虚拟机 $vm_name 状态已保存"
}

load_vm_state() {
    local vm_name="$1"
    local state_file="$STATE_DIR/$vm_name.state"

    vm_name=$(sanitize_param "$vm_name")
    state_file=$(sanitize_path "$state_file")

    debug_log "加载虚拟机状态: vm=$vm_name, state_file=$state_file"

    if [[ ! -f "$state_file" ]]; then
        debug_log "状态文件不存在: $state_file"
        return 1
    fi

    declare -A state
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        [[ -z "$key" ]] && continue
        key=$(sanitize_param "$key")
        value=$(sanitize_param "$value")
        debug_log "加载状态项: $key=$value"
        state["$key"]="$value"
    done < "$state_file"

    declare -p state 2>/dev/null | sed "s/^declare -A state=/declare -A vm_state=/"
}
