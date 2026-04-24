#!/bin/bash

wait_for_ssh() {
    local ip="$1"
    local port="$2"
    local key="$3"
    local max_attempts="$4"
    local timeout="$5"

    ip=$(sanitize_param "$ip")
    port=$(sanitize_port "$port")
    key=$(sanitize_path "$key")
    max_attempts=$(sanitize_param "$max_attempts")
    timeout=$(sanitize_param "$timeout")

    debug_log "等待SSH连接: ip=$ip, port=$port, key=$key, max_attempts=$max_attempts, timeout=$timeout"
    log "INFO" "等待SSH端口 $port 就绪..."

    local i
    for i in $(seq 1 "$max_attempts"); do
        debug_log "SSH连接尝试 $i/$max_attempts"
        if ssh -o BatchMode=yes \
               -o ConnectTimeout="$timeout" \
               -o StrictHostKeyChecking=no \
               -o UserKnownHostsFile=/dev/null \
               -o LogLevel=ERROR \
               -p "$port" \
               -i "$key" \
               root@"$ip" 'echo "SSH连接成功"' >/dev/null 2>&1; then
            debug_log "SSH连接成功"
            log "SUCCESS" "SSH端口 $port 已就绪"
            return 0
        fi

        if [[ $i -eq "$max_attempts" ]]; then
            debug_log "SSH连接超时"
            log "ERROR" "SSH连接超时"
            return 1
        fi

        log "INFO" "尝试 $i/$max_attempts: SSH尚未就绪，${timeout}秒后重试..."
        sleep "$timeout"
    done
}

configure_vm() {
    local ip="$1"
    local ssh_port="$2"
    local key="$3"

    ip=$(sanitize_param "$ip")
    ssh_port=$(sanitize_port "$ssh_port")
    key=$(sanitize_path "$key")

    debug_log "配置虚拟机: ip=$ip, ssh_port=$ssh_port, key=$key"
    log "INFO" "正在配置虚拟机..."

    ssh -o BatchMode=yes \
        -o ConnectTimeout=15 \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR \
        -p 22 \
        -i "$key" \
        root@"$ip" /bin/bash <<EOF
set -e

while fuser /var/lib/dpkg/lock >/dev/null 2>&1; do
    echo "等待apt锁释放..."
    sleep 1
done
sleep 15

echo "更新软件源..."
apt-get update
apt-get install -y ufw curl git wget fail2ban p7zip-full rsync

echo "配置防火墙..."
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp comment 'SSH - temporary'
ufw allow $ssh_port/tcp comment 'SSH - permanent'
echo "y" | ufw --force enable

echo "配置SSH..."
sed -i "s/^#*Port.*/Port $ssh_port/" /etc/ssh/sshd_config
sed -i "s/^#*PasswordAuthentication.*/PasswordAuthentication no/" /etc/ssh/sshd_config
sed -i "s/^#*PermitRootLogin.*/PermitRootLogin prohibit-password/" /etc/ssh/sshd_config

cat >> /etc/ssh/sshd_config << SSHCONFIG
MaxStartups 200:50:400
MaxSessions 1024
UseDNS no
GSSAPIAuthentication no
ClientAliveInterval 60
ClientAliveCountMax 3
SSHCONFIG

echo "重启SSH服务..."
systemctl restart sshd
sleep 3

echo "移除默认SSH端口..."
if [[ "$ssh_port" != "22" ]]; then
    ufw delete allow 22/tcp
    ufw reload
fi

echo "配置自动更新..."
sed -i 's|^//Unattended-Upgrade::Remove-Unused-Dependencies "false";|Unattended-Upgrade::Remove-Unused-Dependencies "true";|' /etc/apt/apt.conf.d/50unattended-upgrades
sed -i 's|^//Unattended-Upgrade::Automatic-Reboot "false";|Unattended-Upgrade::Automatic-Reboot "true";|' /etc/apt/apt.conf.d/50unattended-upgrades

echo "创建上传目标目录..."
mkdir -p /opt/autossh

echo "=== 安装验证 ==="
which ufw && ufw status | grep -q 'active' && echo '防火墙: OK' || echo '防火墙: FAIL'
which curl && echo 'curl: OK' || echo 'curl: FAIL'
which fail2ban-client && echo 'fail2ban: OK' || echo 'fail2ban: FAIL'
echo "配置完成!"
EOF

    local exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        debug_log "SSH命令执行失败，退出码: $exit_code"
        return 1
    fi

    log "SUCCESS" "虚拟机配置完成"
}

upload_files() {
    local ip="$1"
    local port="$2"
    local key="$3"
    local files_input="$4"

    ip=$(sanitize_param "$ip")
    port=$(sanitize_port "$port")
    key=$(sanitize_path "$key")
    files_input=$(sanitize_list "$files_input" sanitize_path)

    debug_log "开始上传文件: ip=$ip, port=$port, files_input=$files_input"
    log "INFO" "正在上传文件..."

    local IFS=','
    local -a files=()
    local file_path
    for file_path in $files_input; do
        if [[ -n "$file_path" ]]; then
            files+=("$file_path")
            debug_log "添加文件: $file_path"
        fi
    done

    local target_dir="${CONFIG[UPLOAD_TARGET_DIR]}"
    target_dir=$(sanitize_path "$target_dir")

    debug_log "上传目标目录: $target_dir"
    debug_log "文件数量: ${#files[@]}"

    if [[ ${#files[@]} -eq 0 ]]; then
        log "WARNING" "没有有效的文件可上传"
        return 0
    fi

    for file_path in "${files[@]}"; do
        if [[ ! -f "$file_path" ]] && [[ ! -d "$file_path" ]]; then
            log "WARNING" "文件不存在: $file_path，跳过"
            continue
        fi

        local filename
        filename=$(basename "$file_path")
        filename=$(sanitize_param "$filename")

        debug_log "上传文件: $file_path -> $target_dir/$filename"

        if scp -o BatchMode=yes \
            -o ConnectTimeout=15 \
            -o StrictHostKeyChecking=no \
            -o LogLevel=ERROR \
            -P "$port" \
            -i "$key" \
            -r "$file_path" \
            "root@$ip:$target_dir/$filename" 2>/dev/null; then
            log "SUCCESS" "文件上传成功: $filename"

            if [[ "$filename" =~ \.(sh|bash|py|pl|rb)$ ]] || [[ "$filename" == *script* ]]; then
                ssh -o BatchMode=yes \
                    -o ConnectTimeout=15 \
                    -o StrictHostKeyChecking=no \
                    -o UserKnownHostsFile=/dev/null \
                    -o LogLevel=ERROR \
                    -p "$port" \
                    -i "$key" \
                    root@"$ip" "chmod +x '$target_dir/$filename' 2>/dev/null || true"
                debug_log "设置执行权限: $filename"
            fi
        else
            log "WARNING" "文件上传失败: $filename"
            if ! ssh -o BatchMode=yes \
                -o ConnectTimeout=5 \
                -o StrictHostKeyChecking=no \
                -o UserKnownHostsFile=/dev/null \
                -o LogLevel=ERROR \
                -p "$port" \
                -i "$key" \
                root@"$ip" "echo 'SSH连接测试'" 2>/dev/null; then
                log "ERROR" "SSH连接失败，停止上传"
                return 1
            fi
        fi
    done
}
