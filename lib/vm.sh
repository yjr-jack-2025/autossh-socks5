#!/bin/bash

create_vm() {
    local vm_name="$1"
    local tags="${2:-${CONFIG[TAGS]}}"
    local region="${3:-${CONFIG[REGION]}}"
    local size="${4:-${CONFIG[SIZE]}}"
    local image="${5:-${CONFIG[IMAGE]}}"
    local ssh_port="${6:-${CONFIG[SSH_PORT]}}"
    local local_port="${7:-0}"
    local ssh_key_ids="${8:-${CONFIG[DO_SSH_KEY_IDS]}}"

    vm_name=$(sanitize_param "$vm_name")
    tags=$(sanitize_param "$tags")
    region=$(sanitize_param "$region")
    size=$(sanitize_param "$size")
    image=$(sanitize_param "$image")
    ssh_port=$(sanitize_port "$ssh_port")
    ssh_port="${ssh_port:-${CONFIG[SSH_PORT]}}"
    local_port=$(sanitize_port "$local_port")
    local_port="${local_port:-0}"
    ssh_key_ids=$(sanitize_list "$ssh_key_ids")

    debug_log "开始创建虚拟机: name=$vm_name, tags=$tags, region=$region, size=$size, image=$image, ssh_port=$ssh_port, local_port=$local_port, ssh_key_ids=$ssh_key_ids"

    local missing_configs=()
    [[ -z "$region" ]] && missing_configs+=("REGION")
    [[ -z "$size" ]] && missing_configs+=("SIZE")
    [[ -z "$image" ]] && missing_configs+=("IMAGE")
    [[ -z "$ssh_key_ids" ]] && missing_configs+=("DO_SSH_KEY_IDS")

    if [[ ${#missing_configs[@]} -gt 0 ]]; then
        log "ERROR" "创建虚拟机缺少必需配置项: ${missing_configs[*]}"
        if [[ " ${missing_configs[*]} " == *" IMAGE "* ]]; then
            log "ERROR" "请在配置文件中设置 IMAGE，或执行 autossh-socks5 create <name> --image <slug>。可先运行 autossh-socks5 images 查询可用 slug。"
        fi
        return 1
    fi

    local_port=$(allocate_local_port "$vm_name" "$local_port")
    [[ $? -ne 0 ]] && return 1

    log "INFO" "开始创建虚拟机: $vm_name"
    log "INFO" "配置: 区域=$region, 型号=$size, 镜像=$image, SSH端口=$ssh_port, 本地端口=$local_port, SSH密钥数=$(printf '%s' "$ssh_key_ids" | tr ',' '\n' | wc -l)"

    local temp_dir="$RUNTIME_DIR/$vm_name"
    temp_dir=$(sanitize_path "$temp_dir")
    run_command "创建临时目录" "mkdir -p '$temp_dir'" fatal

    local private_key="$temp_dir/id_ed25519"
    private_key=$(sanitize_path "$private_key")
    if [[ ! -f "$AUTOSSH_SOCKS5_KEY_PATH" ]]; then
        log "ERROR" "SSH密钥不存在: $AUTOSSH_SOCKS5_KEY_PATH"
        return 1
    fi
    run_command "复制SSH密钥" "cp '$AUTOSSH_SOCKS5_KEY_PATH' '$private_key'" fatal
    run_command "设置密钥权限" "chmod 600 '$private_key'" fatal

    log "INFO" "正在创建Droplet..."
    local droplet_id
    droplet_id=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- \
        doctl compute droplet create "$vm_name" \
        --region "$region" \
        --size "$size" \
        --image "$image" \
        --ssh-keys "$ssh_key_ids" \
        --tag-names "$tags" \
        --format ID --no-header 2>&1) || {
            log "ERROR" "创建Droplet失败: $droplet_id"
            return 1
        }

    debug_log "Droplet创建响应: $droplet_id"
    droplet_id=$(printf '%s' "$droplet_id" | tr -d '\n')
    droplet_id=$(sanitize_param "$droplet_id")

    log "SUCCESS" "Droplet创建成功，ID: $droplet_id"

    local ip=""
    local i
    for i in {1..30}; do
        debug_log "等待IP分配，尝试 $i/30"
        ip=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- \
            doctl compute droplet get "$droplet_id" \
            --template '{{.PublicIPv4}}' 2>&1 | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true)
        ip=$(sanitize_param "$ip")

        if [[ -n "$ip" ]]; then
            debug_log "获取到IP地址: $ip"
            break
        fi

        if [[ $i -eq 30 ]]; then
            log "ERROR" "无法获取Droplet IP地址"
            runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute droplet delete -f "$droplet_id" 2>/dev/null || true
            return 1
        fi

        log "INFO" "等待IP分配 ($i/30)..."
        sleep 5
    done

    log "SUCCESS" "获取到IP地址: $ip"

    wait_for_ssh "$ip" 22 "$private_key" 20 15 || {
        log "ERROR" "SSH连接失败"
        runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute droplet delete -f "$droplet_id" 2>/dev/null || true
        return 1
    }

    configure_vm "$ip" "$ssh_port" "$private_key" || {
        log "ERROR" "虚拟机配置失败"
        runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute droplet delete -f "$droplet_id" 2>/dev/null || true
        return 1
    }

    if [[ -n "${CONFIG[UPLOAD_FILES]}" ]]; then
        debug_log "准备上传默认文件: ${CONFIG[UPLOAD_FILES]}"
        upload_files "$ip" "$ssh_port" "$private_key" "${CONFIG[UPLOAD_FILES]}" || {
            log "WARNING" "文件上传失败，但虚拟机已创建"
        }
    fi

    save_vm_state "$vm_name" \
        "ID=$droplet_id" \
        "IP=$ip" \
        "REGION=$region" \
        "SIZE=$size" \
        "IMAGE=$image" \
        "TAGS=$tags" \
        "SSH_PORT=$ssh_port" \
        "LOCAL_PORT=$local_port" \
        "SSH_KEY_IDS=$ssh_key_ids" \
        "CREATED_AT=$(date +%s)" \
        "STATUS=ACTIVE"

    start_tunnel "$vm_name" "$ip" "$ssh_port" "$local_port" || {
        log "ERROR" "启动隧道失败"
        return 1
    }

    echo "$droplet_id"
}

delete_vm() {
    local vm_name="$1"
    local force="${2:-false}"

    vm_name=$(sanitize_param "$vm_name")
    force=$(sanitize_param "$force")
    force="${force,,}"

    debug_log "删除虚拟机: vm=$vm_name, force=$force"

    local state_declaration
    state_declaration=$(load_vm_state "$vm_name" 2>/dev/null) || {
        log "ERROR" "虚拟机 $vm_name 不存在"
        return 1
    }
    eval "$state_declaration"

    local droplet_id="${vm_state[ID]:-}"
    local local_port="${vm_state[LOCAL_PORT]:-}"
    local failed_steps=()
    droplet_id=$(sanitize_param "$droplet_id")
    if [[ -n "$local_port" ]] && ! local_port=$(sanitize_port "$local_port"); then
        failed_steps+=("跳过UFW规则清理（状态文件中的本地端口无效）")
        local_port=""
    fi

    debug_log "删除虚拟机信息: id=$droplet_id, local_port=$local_port"

    if [[ -z "$droplet_id" ]]; then
        log "ERROR" "无法获取虚拟机ID"
        return 1
    fi

    if [[ "$force" != "true" ]]; then
        read -rp "确定要删除虚拟机 $vm_name (ID: $droplet_id) 吗？[y/N]: " confirm
        confirm=$(sanitize_param "$confirm")
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            log "INFO" "取消删除"
            return 0
        fi
    fi

    log "INFO" "正在删除虚拟机 $vm_name..."

    stop_tunnel "$vm_name" || failed_steps+=("停止隧道")

    if [[ -n "$local_port" ]]; then
        update_ufw_rules remove "$vm_name" "$local_port" || failed_steps+=("移除UFW规则")
    fi

    run_command "删除UFW应用定义" "rm -f '$UFW_RULES_FILE.$vm_name'" warn || failed_steps+=("删除UFW应用定义")
    run_command "删除Droplet" "runuser -u '$AUTOSSH_SOCKS5_USER' -- doctl compute droplet delete -f '$droplet_id'" warn || failed_steps+=("删除Droplet（ID=$droplet_id，请核实云端状态）")
    run_command "删除状态文件" "rm -f '$STATE_DIR/$vm_name.state'" warn || failed_steps+=("删除状态文件")
    run_command "清理临时目录" "rm -rf '$RUNTIME_DIR/$vm_name'" warn || failed_steps+=("清理临时目录")
    if [[ -e "$PORT_ALLOCATION_FILE" ]]; then
        run_command "从端口分配文件中移除" "sed -i '/^${vm_name}:/d' '$PORT_ALLOCATION_FILE'" warn || failed_steps+=("移除端口分配记录")
    fi

    if (( ${#failed_steps[@]} )); then
        log "WARNING" "虚拟机 $vm_name 删除流程已执行完毕，失败项：${failed_steps[*]}"
        return 1
    fi

    log "SUCCESS" "虚拟机 $vm_name 已删除"
}

list_vms() {
    local filter_tag="${1:-}"
    filter_tag=$(sanitize_param "$filter_tag")

    debug_log "列出虚拟机: filter_tag=$filter_tag"
    log "INFO" "当前虚拟机列表:"
    echo "----------------------------------------"

    if [[ -n "$filter_tag" ]]; then
        run_command "获取DigitalOcean虚拟机列表（带过滤）" \
            "runuser -u $AUTOSSH_SOCKS5_USER -- doctl compute droplet list --tag-name '$filter_tag' --format 'ID,Name,PublicIPv4,Memory,Disk,Region,Status,Tags' 2>/dev/null || echo '无法获取Droplet列表'" \
            warn
    else
        run_command "获取DigitalOcean虚拟机列表" \
            "runuser -u $AUTOSSH_SOCKS5_USER -- doctl compute droplet list --format 'ID,Name,PublicIPv4,Memory,Disk,Region,Status,Tags' 2>/dev/null || echo '无法获取Droplet列表'" \
            warn
    fi

    echo ""
    log "INFO" "本地状态文件:"
    local state_file
    for state_file in "$STATE_DIR"/*.state; do
        if [[ -f "$state_file" ]]; then
            local vm_name
            vm_name=$(basename "$state_file" .state)
            vm_name=$(sanitize_param "$vm_name")
            local local_port=""
            if grep -q "^$vm_name:" "$PORT_ALLOCATION_FILE" 2>/dev/null; then
                local_port=$(grep "^$vm_name:" "$PORT_ALLOCATION_FILE" | cut -d: -f2)
                local_port=$(sanitize_port "$local_port")
            fi
            echo "  - $vm_name (本地端口: ${local_port:-未分配})"
        fi
    done
}

list_images() {
    local filter="${1:-}"
    filter=$(sanitize_param "$filter")

    debug_log "列出镜像: filter=$filter"
    log "INFO" "当前可用镜像列表:"
    echo "----------------------------------------"

    local command="runuser -u $AUTOSSH_SOCKS5_USER -- doctl compute image list --format 'ID,Distribution,Name,Slug,Public' 2>/dev/null"
    if [[ -n "$filter" ]]; then
        command+=" | grep -i -- '$filter'"
    fi
    command+=" || echo '无法获取镜像列表'"

    if [[ -n "$filter" ]]; then
        run_command "获取DigitalOcean镜像列表（带过滤）" "$command" warn
    else
        run_command "获取DigitalOcean镜像列表" "$command" warn
    fi
}

show_vm() {
    local vm_name="$1"
    vm_name=$(sanitize_param "$vm_name")

    debug_log "显示虚拟机详情: vm=$vm_name"

    local state_declaration
    state_declaration=$(load_vm_state "$vm_name" 2>/dev/null) || {
        log "ERROR" "虚拟机 $vm_name 不存在"
        return 1
    }
    eval "$state_declaration"

    echo -e "${GREEN}=== 虚拟机详情: $vm_name ===${NC}"
    echo "ID: ${vm_state[ID]:-未知}"
    echo "IP地址: ${vm_state[IP]:-未知}"
    echo "区域: ${vm_state[REGION]:-未知}"
    echo "型号: ${vm_state[SIZE]:-未知}"
    echo "镜像: ${vm_state[IMAGE]:-未知}"
    echo "SSH端口: ${vm_state[SSH_PORT]:-未知}"
    echo "本地端口: ${vm_state[LOCAL_PORT]:-未知}"
    echo "标签: ${vm_state[TAGS]:-未知}"
    echo "SSH密钥IDs: ${vm_state[SSH_KEY_IDS]:-未知}"
    echo "状态: ${vm_state[STATUS]:-未知}"
    echo "创建时间: $(date -d "@${vm_state[CREATED_AT]:-0}" 2>/dev/null || echo "未知")"

    if systemctl is-active "autossh-socks5-$vm_name.service" >/dev/null 2>&1; then
        echo -e "隧道服务: ${GREEN}运行中${NC}"
        echo "监听端口: ${vm_state[LOCAL_PORT]:-未知}"
        if ss -tuln 2>/dev/null | grep -q ":${vm_state[LOCAL_PORT]} "; then
            echo -e "端口状态: ${GREEN}监听中${NC}"
        else
            echo -e "端口状态: ${YELLOW}未监听${NC}"
        fi
    else
        echo -e "隧道服务: ${RED}未运行${NC}"
        local service_status
        service_status=$(systemctl status "autossh-socks5-$vm_name.service" 2>&1 | head -10 || true)
        debug_log "服务状态详情: $service_status"
    fi

    if [[ -n "${vm_state[LOCAL_PORT]:-}" ]] && ufw status 2>/dev/null | grep -q "${vm_state[LOCAL_PORT]}"; then
        echo -e "防火墙规则: ${GREEN}已配置${NC}"
    else
        echo -e "防火墙规则: ${YELLOW}未配置${NC}"
    fi

    if [[ "${CONFIG[DEBUG]}" == "true" ]]; then
        echo -e "${CYAN}=== 调试信息 ===${NC}"
        echo "状态文件: $STATE_DIR/$vm_name.state"
        echo "服务文件: /etc/systemd/system/autossh-socks5-$vm_name.service"
        echo "运行时目录: $RUNTIME_DIR/$vm_name"
    fi
}

debug_vm() {
    local vm_name="$1"
    vm_name=$(sanitize_param "$vm_name")

    echo -e "${CYAN}=== 虚拟机调试信息: $vm_name ===${NC}"
    echo ""

    echo -e "${GREEN}1. 状态文件检查:${NC}"
    local state_file="$STATE_DIR/$vm_name.state"
    state_file=$(sanitize_path "$state_file")
    if [[ -f "$state_file" ]]; then
        echo "状态文件存在: $state_file"
        echo "权限: $(ls -la "$state_file" | awk '{print $1" "$3" "$4}')"
        echo "内容:"
        cat "$state_file"
    else
        echo -e "${RED}状态文件不存在${NC}"
    fi

    echo ""
    echo -e "${GREEN}2. 端口分配检查:${NC}"
    if grep -q "^$vm_name:" "$PORT_ALLOCATION_FILE" 2>/dev/null; then
        local allocated_port
        allocated_port=$(grep "^$vm_name:" "$PORT_ALLOCATION_FILE" | cut -d: -f2)
        allocated_port=$(sanitize_port "$allocated_port")
        echo "已分配端口: $allocated_port"
        if ss -tuln 2>/dev/null | grep -q ":$allocated_port "; then
            echo -e "端口状态: ${GREEN}监听中${NC}"
        else
            echo -e "端口状态: ${RED}未监听${NC}"
        fi
    else
        echo -e "${RED}未找到端口分配记录${NC}"
    fi

    echo ""
    echo -e "${GREEN}3. Systemd服务检查:${NC}"
    local service_file="/etc/systemd/system/autossh-socks5-$vm_name.service"
    service_file=$(sanitize_path "$service_file")
    if [[ -f "$service_file" ]]; then
        echo "服务文件存在: $service_file"
        echo "服务状态:"
        systemctl status "autossh-socks5-$vm_name.service" --no-pager -l || true
    else
        echo -e "${RED}服务文件不存在${NC}"
    fi

    echo ""
    echo -e "${GREEN}4. 运行时目录检查:${NC}"
    local runtime_dir="$RUNTIME_DIR/$vm_name"
    runtime_dir=$(sanitize_path "$runtime_dir")
    if [[ -d "$runtime_dir" ]]; then
        echo "运行时目录存在: $runtime_dir"
        echo "内容:"
        ls -la "$runtime_dir" || true
    else
        echo -e "${RED}运行时目录不存在${NC}"
    fi

    echo ""
    echo -e "${GREEN}5. UFW规则检查:${NC}"
    if command -v ufw >/dev/null 2>&1; then
        echo "UFW状态:"
        ufw status | grep -A 100 '^Status:' || true
    else
        echo "UFW未安装"
    fi

    echo ""
    echo -e "${GREEN}6. 进程检查:${NC}"
    echo "相关进程:"
    ps aux | grep -E "(autossh.*$vm_name|ssh.*$vm_name)" | grep -v grep || echo "无相关进程"
}

upload_vm_files() {
    local vm_name="$1"
    local files="$2"

    vm_name=$(sanitize_param "$vm_name")
    files=$(sanitize_list "$files" sanitize_path)

    debug_log "上传文件到虚拟机: vm=$vm_name, files=$files"

    local state_declaration
    state_declaration=$(load_vm_state "$vm_name" 2>/dev/null) || {
        log "ERROR" "虚拟机 $vm_name 不存在"
        return 1
    }
    eval "$state_declaration"

    local ip="${vm_state[IP]}"
    local ssh_port="${vm_state[SSH_PORT]}"
    local private_key="$RUNTIME_DIR/$vm_name/id_ed25519"

    ip=$(sanitize_param "$ip")
    ssh_port=$(sanitize_port "$ssh_port")
    ssh_port="${ssh_port:-22}"
    private_key=$(sanitize_path "$private_key")

    if [[ ! -f "$private_key" ]]; then
        log "ERROR" "SSH密钥不存在: $private_key"
        return 1
    fi

    upload_files "$ip" "$ssh_port" "$private_key" "$files"
}

usage() {
    cat <<EOF

autossh-socks5 虚拟机管理工具

使用方法: $0 [命令] [选项]

命令:
  create <name>          创建新虚拟机
  delete <name>          删除虚拟机
  list                   列出所有虚拟机
  images                 列出可用镜像
  show <name>            查看虚拟机详情
  port <subcmd>          端口管理
  debug <name>           调试虚拟机
  upload <name> <files>  上传文件到虚拟机
  help                   显示此帮助信息

创建选项:
  -t, --tags <tags>        虚拟机标签，用逗号分隔
  -r, --region <region>    区域
  -s, --size <size>        型号
  -i, --image <image>      镜像（可先用 images 查询可用 slug）
  -p, --ssh-port <port>    SSH端口
  -l, --local-port <port>  本地SOCKS5端口 (0=自动分配)
  -k, --ssh-keys <ids>     SSH密钥IDs，用逗号分隔（覆盖配置）
  --debug                  启用调试模式

端口管理子命令:
  list                   列出已分配的端口
  check <port>           检查端口是否可用
  test [port]            测试端口分配

上传选项:
  upload <name> <files>  上传文件到虚拟机（多个文件用逗号分隔）

调试命令:
  debug <name>           显示虚拟机的详细调试信息

配置:
  主配置文件: $CONFIG_FILE
  状态目录: $STATE_DIR
  端口分配文件: $PORT_ALLOCATION_FILE
  日志文件: $LOG_FILE
EOF
}

create_vm_wrapper() {
    local vm_name="$1"
    shift

    local tags=""
    local region=""
    local size=""
    local image=""
    local ssh_port=""
    local local_port=0
    local ssh_key_ids=""
    local upload_files_arg=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -t|--tags)
                tags="$2"
                shift 2
                ;;
            -r|--region)
                region="$2"
                shift 2
                ;;
            -s|--size)
                size="$2"
                shift 2
                ;;
            -i|--image)
                image="$2"
                shift 2
                ;;
            -p|--ssh-port)
                ssh_port="$2"
                shift 2
                ;;
            -l|--local-port)
                local_port="$2"
                shift 2
                ;;
            -k|--ssh-keys)
                ssh_key_ids="$2"
                shift 2
                ;;
            --debug)
                CONFIG[DEBUG]="true"
                shift
                ;;
            -f|--upload-files)
                upload_files_arg="$2"
                shift 2
                ;;
            *)
                log "WARNING" "未知参数: $1"
                shift
                ;;
        esac
    done

    create_vm "$vm_name" "$tags" "$region" "$size" "$image" "$ssh_port" "$local_port" "$ssh_key_ids"

    if [[ -n "$upload_files_arg" ]]; then
        local state_declaration
        state_declaration=$(load_vm_state "$vm_name" 2>/dev/null) || return 0
        eval "$state_declaration"
        upload_files "${vm_state[IP]}" "${vm_state[SSH_PORT]}" "$RUNTIME_DIR/$vm_name/id_ed25519" "$upload_files_arg"
    fi
}
