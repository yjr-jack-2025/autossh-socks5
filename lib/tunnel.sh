#!/bin/bash

start_tunnel() {
    local vm_name="$1"
    local ip="$2"
    local ssh_port="$3"
    local local_port="$4"

    vm_name=$(sanitize_param "$vm_name")
    ip=$(sanitize_param "$ip")
    ssh_port=$(sanitize_port "$ssh_port")
    local_port=$(sanitize_port "$local_port")

    if [[ -z "$local_port" ]]; then
        log "ERROR" "无效的本地端口"
        return 1
    fi

    debug_log "启动隧道: vm=$vm_name, ip=$ip, ssh_port=$ssh_port, local_port=$local_port"
    log "INFO" "正在启动SSH隧道到本地端口 $local_port..."

    update_ufw_rules add "$vm_name" "$local_port"

    local service_file="/etc/systemd/system/autossh-socks5-$vm_name.service"
    debug_log "创建systemd服务文件: $service_file"

    cat > "$service_file" <<EOF
[Unit]
Description=AutoSSH SOCKS5 Tunnel for $vm_name
After=network.target
Wants=network-online.target

[Service]
Type=simple
User=$AUTOSSH_SOCKS5_USER
Environment="AUTOSSH_GATETIME=0"
ExecStart=/usr/bin/autossh -M 0 -N \\
  -o "ServerAliveInterval 60" \\
  -o "ServerAliveCountMax 3" \\
  -o "ExitOnForwardFailure=yes" \\
  -o "StrictHostKeyChecking=no" \\
  -o "UserKnownHostsFile=/dev/null" \\
  -p $ssh_port \\
  -i $AUTOSSH_SOCKS5_KEY_PATH \\
  -D 127.0.0.1:$local_port \\
  root@$ip

ExecStop=/bin/sh -c '/usr/bin/pkill -f "autossh.*-D 127.0.0.1:$local_port.*root@$ip"'
Restart=always
RestartSec=10
StartLimitInterval=60
StartLimitBurst=5

[Install]
WantedBy=multi-user.target
EOF

    run_command "重新加载systemd" "systemctl daemon-reload" fatal
    run_command "启用隧道服务" "systemctl enable 'autossh-socks5-$vm_name.service'" warn
    run_command "启动隧道服务" "systemctl start 'autossh-socks5-$vm_name.service'" fatal

    local i
    for i in {1..10}; do
        debug_log "检查服务状态，尝试 $i/10"
        if systemctl is-active --quiet "autossh-socks5-$vm_name.service"; then
            log "SUCCESS" "隧道服务已启动: autossh-socks5-$vm_name.service (端口: $local_port)"
            sleep 2
            if ss -tuln | grep -q ":$local_port "; then
                debug_log "端口 $local_port 正在监听"
            else
                debug_log "警告: 端口 $local_port 未在监听"
            fi
            return 0
        fi
        sleep 1
    done

    local service_status
    service_status=$(systemctl status "autossh-socks5-$vm_name.service" 2>&1 || true)
    debug_log "服务状态: $service_status"

    log "ERROR" "隧道服务启动失败"
    return 1
}

stop_tunnel() {
    local vm_name="$1"
    local status=0

    vm_name=$(sanitize_param "$vm_name")

    run_command "停止隧道服务" "systemctl stop 'autossh-socks5-$vm_name.service'" warn || status=1
    run_command "禁用隧道服务" "systemctl disable 'autossh-socks5-$vm_name.service'" warn || status=1
    run_command "删除服务文件" "rm -f '/etc/systemd/system/autossh-socks5-$vm_name.service'" warn || status=1
    run_command "重新加载systemd" "systemctl daemon-reload" warn || status=1
    return "$status"
}
