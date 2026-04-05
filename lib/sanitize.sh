#!/bin/bash

sanitize_param() {
    local param="$1"

    if [[ "$param" =~ ^[0-9]+$ ]]; then
        debug_log "DEBUG: param='$param'" >&2
        echo "$param"
        return 0
    fi

    if [[ "$param" =~ ^(true|false|TRUE|FALSE)$ ]]; then
        debug_log "DEBUG: param='$param'" >&2
        echo "${param,,}"
        return 0
    fi

    param="${param//\'/}"
    param="${param//\"/}"
    param=$(printf '%s' "$param" | tr -d '[:space:]')
    param=$(printf '%s' "$param" | tr -d '[:cntrl:]')

    debug_log "DEBUG: param='$param'" >&2
    echo "$param"
}

sanitize_port() {
    local port="$1"

    port=${port//[^0-9]/}
    debug_log "DEBUG: port='$port'" >&2

    if [[ -z "$port" ]] || [[ "$port" -lt 0 ]] || [[ "$port" -gt 65535 ]]; then
        debug_log "DEBUG: Condition triggered" >&2
        echo ""
        return 1
    fi

    echo "$port"
    return 0
}

sanitize_path() {
    local path="$1"

    path="${path//\'/}"
    path="${path//\"/}"
    path=$(printf '%s' "$path" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    path=$(printf '%s' "$path" | tr -d '\n\r\0')

    debug_log "DEBUG: path='$path'" >&2
    echo "$path"
}

sanitize_list() {
    local list_str="$1"
    local sanitizer="${2:-sanitize_param}"
    local IFS=','
    local -a cleaned_items=()

    if [[ -z "$list_str" ]]; then
        echo ""
        return 0
    fi

    for item in $list_str; do
        local cleaned_item
        cleaned_item=$("$sanitizer" "$item")
        if [[ -n "$cleaned_item" ]]; then
            cleaned_items+=("$cleaned_item")
        fi
    done

    IFS=','
    printf '%s' "${cleaned_items[*]}"
}
