#!/bin/bash

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly MAGENTA='\033[0;35m'
readonly NC='\033[0m'

debug_log() {
    if [[ -z "${CONFIG[DEBUG]:-}" ]] || [[ "${CONFIG[DEBUG]}" != "true" ]]; then
        return 0
    fi

    local message="$1"
    local timestamp
    timestamp=$(date '+%F %T')

    echo -e "${CYAN}[$timestamp][DEBUG] $message${NC}" | tee -a "$LOG_FILE" >&2
}

log() {
    local level="$1"
    local message="$2"
    local timestamp
    timestamp=$(date '+%F %T')

    local color=""
    case "$level" in
        ERROR) color="$RED" ;;
        SUCCESS) color="$GREEN" ;;
        WARNING) color="$YELLOW" ;;
        INFO) color="$BLUE" ;;
        DEBUG) color="$CYAN" ;;
        *) color="$NC" ;;
    esac

    if [[ -n "${LOG_FILE:-}" ]]; then
        echo -e "${color}[$timestamp][$level] $message${NC}" | tee -a "$LOG_FILE" >&2
    else
        echo -e "${color}[$timestamp][$level] $message${NC}" >&2
    fi
}

run_command() {
    local description="$1"
    local cmd="$2"
    local error_level="${3:-fatal}"

    debug_log "开始执行: $description"
    debug_log "命令: $cmd"

    local output=""
    local exit_code=0
    output=$(eval "$cmd" 2>&1) || exit_code=$?

    if [[ "${CONFIG[DEBUG]:-false}" == "true" ]]; then
        echo -e "${MAGENTA}--- 执行: $description ---${NC}" >&2
        echo -e "${MAGENTA}命令: $cmd${NC}" >&2
        echo -e "${MAGENTA}输出:${NC}" >&2
        echo -e "${CYAN}$output${NC}" >&2
        echo -e "${MAGENTA}退出码: $exit_code${NC}" >&2
        echo -e "${MAGENTA}--- 结束: $description ---${NC}" >&2
    fi

    if [[ $exit_code -ne 0 ]]; then
        case "$error_level" in
            fatal)
                log "ERROR" "$description 失败: $output"
                return "$exit_code"
                ;;
            warn)
                log "WARNING" "$description 警告: $output"
                ;;
            ignore)
                debug_log "$description 忽略错误: $output"
                ;;
        esac
    fi

    if [[ -n "$output" ]] && [[ $exit_code -eq 0 ]]; then
        echo "$output"
    fi

    return "$exit_code"
}
