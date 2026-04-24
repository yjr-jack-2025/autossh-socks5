#!/bin/bash
set -euo pipefail

AUTOSSH_SOCKS5_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$AUTOSSH_SOCKS5_ROOT/lib/common.sh"
source "$AUTOSSH_SOCKS5_ROOT/lib/sanitize.sh"
source "$AUTOSSH_SOCKS5_ROOT/lib/config.sh"
source "$AUTOSSH_SOCKS5_ROOT/lib/state.sh"
source "$AUTOSSH_SOCKS5_ROOT/lib/remote.sh"

ACTION="create"
DROPLET_NAME=""
DROPLET_SIZE=""
REGION=""
VOLUME_NAME=""
VOLUME_SIZE=""
MOUNT_POINT=""
DROPLET_ID=""
DROPLET_ACTUAL_REGION=""
DROPLET_IP=""
CONFIG_REGION=""
CONFIG_DROPLET_SIZE=""
VOLUME_ID=""
VOLUME_STATE_DIR="$AUTOSSH_SOCKS5_HOME/volumes"
VOLUME_STATE_FILE=""

init_volume_state() {
    VOLUME_STATE_DIR=$(sanitize_path "$VOLUME_STATE_DIR")
    VOLUME_STATE_FILE=$(sanitize_path "$VOLUME_STATE_DIR/$VOLUME_NAME.state")

    mkdir -p "$VOLUME_STATE_DIR"
    chmod 700 "$VOLUME_STATE_DIR" 2>/dev/null || true
}

resolve_volume_device_path() {
    local device_name="DO_Volume_$VOLUME_NAME"
    local device_path="/dev/disk/by-id/$device_name"
    local scsi_device_path="/dev/disk/by-id/scsi-0$device_name"

    if [[ -e "$device_path" ]]; then
        printf '%s\n' "$device_path"
        return 0
    fi

    if [[ -e "$scsi_device_path" ]]; then
        printf '%s\n' "$scsi_device_path"
        return 0
    fi

    printf '%s\n' "$scsi_device_path"
}

save_volume_state() {
    local status="$1"
    local volume_id="${2:-}"
    local state_file
    local device_path

    status=$(sanitize_param "$status")
    volume_id=$(sanitize_param "$volume_id")
    state_file=$(sanitize_path "$VOLUME_STATE_FILE")
    device_path=$(sanitize_path "$(resolve_volume_device_path)")

    if [[ -z "$state_file" ]]; then
        log "ERROR" "无法确定 volume 状态文件路径"
        exit 1
    fi

    rm -f "$state_file"

    printf '%s\n' "NAME=$VOLUME_NAME" >> "$state_file"
    printf '%s\n' "ID=$volume_id" >> "$state_file"
    printf '%s\n' "SIZE=$VOLUME_SIZE" >> "$state_file"
    printf '%s\n' "REGION=$REGION" >> "$state_file"
    printf '%s\n' "ATTACHED_TO_DROPLET_NAME=$DROPLET_NAME" >> "$state_file"
    printf '%s\n' "ATTACHED_TO_DROPLET_ID=$DROPLET_ID" >> "$state_file"
    printf '%s\n' "ATTACHED_TO_DROPLET_IP=$DROPLET_IP" >> "$state_file"
    printf '%s\n' "ATTACHED_TO_DROPLET_REGION=$DROPLET_ACTUAL_REGION" >> "$state_file"
    printf '%s\n' "ATTACHED_TO_DROPLET_SIZE=$DROPLET_SIZE" >> "$state_file"
    printf '%s\n' "MOUNT_POINT=$MOUNT_POINT" >> "$state_file"
    printf '%s\n' "DEVICE_PATH=$device_path" >> "$state_file"
    printf '%s\n' "STATUS=$status" >> "$state_file"
    printf '%s\n' "UPDATED_AT=$(date +%s)" >> "$state_file"

    if [[ "$status" == "CREATED" ]]; then
        printf '%s\n' "CREATED_AT=$(date +%s)" >> "$state_file"
    fi

    chmod 600 "$state_file" 2>/dev/null || true
    log "INFO" "Volume 状态已保存: $state_file"
}

usage() {
    cat <<EOF

autossh-socks5-volume.sh

使用方法:
  $0 [create] [选项]
  $0 delete [选项]

操作:
  create                      创建、附加并挂载 Volume（默认）
  delete                      卸载、分离并删除 Volume

选项:
  -n, --droplet-name <name>    Droplet 名称，默认 a
  -V, --volume-name <name>     Volume 名称，默认 <droplet-name>-volume
      --volume-size <size>     Volume 大小，例如 30GiB，默认 30GiB
      --droplet-size <size>    Droplet 型号，默认来自 /etc/autossh-socks5.conf 的 SIZE
  -r, --region <region>        Volume 区域，默认来自 /etc/autossh-socks5.conf 的 REGION
  -m, --mount-point <path>     挂载路径，默认 /mnt/<volume-name>
      --debug                  启用调试日志
  -h, --help                   显示帮助

默认值说明:
  - 配置文件固定读取: /etc/autossh-socks5.conf
  - DROPLET_NAME 默认值为 a
  - VOLUME_NAME 默认值为 <droplet-name>-volume；若同名已存在则自动追加序号
  - VOLUME_SIZE 默认值为 30GiB
  - REGION 默认来自配置文件中的 REGION
  - DROPLET_SIZE 默认来自配置文件中的 SIZE
  - 可通过 --droplet-name / --volume-name / --region / --droplet-size / --volume-size 显式覆盖
  - doctl 命令使用 $AUTOSSH_SOCKS5_USER 用户环境中的凭据
  - 如果配置中的 REGION 与目标 Droplet 实际区域不一致，将优先使用 Droplet 实际区域，以确保 Volume 可附加

示例:
  $0
  $0 create -V data-volume --volume-size 30GiB
  $0 delete -n a -V a-volume
  $0 delete -V data-volume -m /data
EOF
}

parse_args() {
    if [[ $# -gt 0 ]]; then
        case "$1" in
            create|delete)
                ACTION="$1"
                shift
                ;;
        esac
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -n|--droplet-name)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                DROPLET_NAME="$2"
                shift 2
                ;;
            -V|--volume-name)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                VOLUME_NAME="$2"
                shift 2
                ;;
            --volume-size)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                VOLUME_SIZE="$2"
                shift 2
                ;;
            --droplet-size)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                DROPLET_SIZE="$2"
                shift 2
                ;;
            -r|--region)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                REGION="$2"
                shift 2
                ;;
            -m|--mount-point)
                [[ $# -lt 2 ]] && { log "ERROR" "$1 需要参数"; exit 1; }
                MOUNT_POINT="$2"
                shift 2
                ;;
            --debug)
                CONFIG[DEBUG]="true"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                log "ERROR" "未知参数: $1"
                usage
                exit 1
                ;;
        esac
    done
}

apply_defaults() {
    CONFIG_REGION=$(sanitize_param "${CONFIG[REGION]:-}")
    CONFIG_DROPLET_SIZE=$(sanitize_param "${CONFIG[SIZE]:-}")

    DROPLET_NAME=$(sanitize_param "${DROPLET_NAME:-a}")
    VOLUME_NAME=$(sanitize_param "${VOLUME_NAME:-${DROPLET_NAME}-volume}")
    VOLUME_SIZE=$(sanitize_param "${VOLUME_SIZE:-30GiB}")
    DROPLET_SIZE=$(sanitize_param "${DROPLET_SIZE:-$CONFIG_DROPLET_SIZE}")
    REGION=$(sanitize_param "${REGION:-$CONFIG_REGION}")

    if [[ -n "$MOUNT_POINT" ]]; then
        MOUNT_POINT=$(sanitize_path "$MOUNT_POINT")
    elif [[ -n "$VOLUME_NAME" ]]; then
        MOUNT_POINT=$(sanitize_path "/mnt/$VOLUME_NAME")
    fi
}

validate_volume_size() {
    if [[ ! "$VOLUME_SIZE" =~ ^[1-9][0-9]*GiB$ ]]; then
        log "ERROR" "无效的 volume 大小: $VOLUME_SIZE。示例: 30GiB"
        exit 1
    fi
}

validate_inputs() {
    if [[ "$ACTION" == "create" ]]; then
        validate_volume_size
    fi

    [[ -z "$MOUNT_POINT" ]] && { log "ERROR" "无法确定挂载路径"; exit 1; }

    if [[ "$MOUNT_POINT" != /* ]]; then
        log "ERROR" "挂载路径必须是绝对路径: $MOUNT_POINT"
        exit 1
    fi
}

check_doctl() {
    if ! command -v doctl >/dev/null 2>&1; then
        log "ERROR" "doctl 未安装，请先安装 DigitalOcean CLI"
        exit 1
    fi

    if ! id "$AUTOSSH_SOCKS5_USER" >/dev/null 2>&1; then
        log "ERROR" "用户不存在: $AUTOSSH_SOCKS5_USER"
        exit 1
    fi

    if ! runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl account get >/dev/null 2>&1; then
        log "ERROR" "$AUTOSSH_SOCKS5_USER 用户的 doctl 未认证，请先为该用户配置可用凭据"
        exit 1
    fi
}

resolve_droplet_metadata() {
    log "INFO" "查询 Droplet: $DROPLET_NAME"

    local droplet_lines
    droplet_lines=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute droplet list --format ID,Name,PublicIPv4,Region --no-header | awk -v name="$DROPLET_NAME" '$2 == name {print}')

    if [[ -z "$droplet_lines" ]]; then
        log "ERROR" "找不到名为 '$DROPLET_NAME' 的 Droplet"
        exit 1
    fi

    local match_count
    match_count=$(printf '%s\n' "$droplet_lines" | awk 'NF {count++} END {print count+0}')
    if [[ "$match_count" -ne 1 ]]; then
        log "ERROR" "找到多个同名 Droplet: $DROPLET_NAME，请确保名称唯一"
        printf '%s\n' "$droplet_lines" >&2
        exit 1
    fi

    DROPLET_ID=$(printf '%s\n' "$droplet_lines" | awk '{print $1}')
    DROPLET_IP=$(printf '%s\n' "$droplet_lines" | awk '{print $3}')
    DROPLET_ACTUAL_REGION=$(printf '%s\n' "$droplet_lines" | awk '{print $4}')

    DROPLET_ID=$(sanitize_param "$DROPLET_ID")
    DROPLET_IP=$(sanitize_param "$DROPLET_IP")
    DROPLET_ACTUAL_REGION=$(sanitize_param "$DROPLET_ACTUAL_REGION")

    if [[ -z "$DROPLET_ID" ]]; then
        log "ERROR" "无法解析 Droplet ID"
        exit 1
    fi

    if [[ -z "$DROPLET_ACTUAL_REGION" ]]; then
        log "ERROR" "无法解析 Droplet 区域"
        exit 1
    fi
}

resolve_region() {
    local requested_region="$REGION"

    if [[ -n "$requested_region" ]] && [[ "$requested_region" != "$DROPLET_ACTUAL_REGION" ]]; then
        log "WARNING" "请求区域 $requested_region 与 Droplet 实际区域 $DROPLET_ACTUAL_REGION 不一致，改用 Droplet 实际区域"
    fi

    if [[ -z "$requested_region" ]]; then
        REGION="$DROPLET_ACTUAL_REGION"
    else
        REGION="$DROPLET_ACTUAL_REGION"
    fi

    if [[ -z "$REGION" ]]; then
        log "ERROR" "无法确定 Volume 区域"
        exit 1
    fi
}

resolve_unique_volume_name() {
    local base_volume_name="$VOLUME_NAME"
    local default_mount_point="$(sanitize_path "/mnt/$VOLUME_NAME")"
    local requested_mount_point="$MOUNT_POINT"
    local volume_lines
    local same_region_lines
    local suffix=1

    while true; do
        volume_lines=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume list --format ID,Name,Region --no-header | awk -v name="$VOLUME_NAME" '$2 == name {print}')

        if [[ -z "$volume_lines" ]]; then
            return 0
        fi

        same_region_lines=$(printf '%s\n' "$volume_lines" | awk -v region="$REGION" '$3 == region {print}')
        if [[ -z "$same_region_lines" ]]; then
            return 0
        fi

        suffix=$((suffix + 1))
        VOLUME_NAME=$(sanitize_param "${base_volume_name}-${suffix}")
        if [[ -n "$requested_mount_point" ]] && [[ "$requested_mount_point" != "$default_mount_point" ]]; then
            MOUNT_POINT="$requested_mount_point"
        else
            MOUNT_POINT=$(sanitize_path "/mnt/$VOLUME_NAME")
        fi
        VOLUME_STATE_FILE=$(sanitize_path "$VOLUME_STATE_DIR/$VOLUME_NAME.state")
        log "WARNING" "Volume 名称已存在，自动改用: $VOLUME_NAME"
    done
}

create_volume() {
    log "INFO" "正在创建 Volume: name=$VOLUME_NAME, size=$VOLUME_SIZE, region=$REGION"
    local volume_id
    volume_id=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume create "$VOLUME_NAME" \
        --region "$REGION" \
        --size "$VOLUME_SIZE" \
        --format ID \
        --no-header 2>&1) || {
            log "ERROR" "创建 Volume 失败: $volume_id"
            exit 1
        }

    volume_id=$(printf '%s' "$volume_id" | tr -d '\n')
    volume_id=$(sanitize_param "$volume_id")

    if [[ -z "$volume_id" ]]; then
        log "ERROR" "创建 Volume 后未获取到 ID"
        exit 1
    fi

    log "SUCCESS" "Volume 创建成功，ID: $volume_id"
    printf '%s\n' "$volume_id"
}

attach_volume() {
    local volume_id="$1"

    log "INFO" "正在将 Volume 附加到 Droplet: volume_id=$volume_id, droplet=$DROPLET_NAME, droplet_id=$DROPLET_ID"
    local attach_output
    attach_output=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume-action attach "$volume_id" "$DROPLET_ID" 2>&1) || {
        log "ERROR" "附加 Volume 失败: $attach_output"
        exit 1
    }

    debug_log "附加 Volume 输出: $attach_output"
    log "SUCCESS" "Volume 已提交附加请求"
}

wait_for_attachment() {
    local volume_id="$1"
    local max_wait=60
    local waited=0

    log "INFO" "等待 Volume 附加完成"

    while [[ $waited -lt $max_wait ]]; do
        local attached
        attached=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume get "$volume_id" --format DropletIDs --no-header | tr -d '[][:space:]')
        attached=$(sanitize_param "$attached")

        if [[ -n "$attached" ]]; then
            if [[ "$attached" == "$DROPLET_ID" ]] || [[ ",$attached," == *",$DROPLET_ID,"* ]]; then
                log "SUCCESS" "Volume 已附加到 Droplet"
                return 0
            fi
        fi

        sleep 2
        waited=$((waited + 2))
    done

    log "ERROR" "等待 Volume 附加超时，请手动检查"
    exit 1
}

mount_volume_remote() {
    local remote_host="$DROPLET_IP"
    local ssh_port="${CONFIG[SSH_PORT]:-22}"
    local private_key="$AUTOSSH_SOCKS5_KEY_PATH"
    local quoted_volume_name
    local quoted_mount_point

    ssh_port=$(sanitize_port "$ssh_port")
    ssh_port="${ssh_port:-22}"
    private_key=$(sanitize_path "$private_key")

    if [[ -z "$remote_host" ]]; then
        remote_host="$DROPLET_NAME"
    fi

    if [[ ! -f "$private_key" ]]; then
        log "ERROR" "SSH 私钥不存在: $private_key"
        exit 1
    fi

    quoted_volume_name=$(printf '%q' "$VOLUME_NAME")
    quoted_mount_point=$(printf '%q' "$MOUNT_POINT")

    log "INFO" "正在远端配置挂载: host=$remote_host, mount_point=$MOUNT_POINT"

    ssh -o BatchMode=yes \
        -o ConnectTimeout=15 \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR \
        -p "$ssh_port" \
        -i "$private_key" \
        root@"$remote_host" /bin/bash <<EOF
set -euo pipefail

VOLUME_NAME=$quoted_volume_name
MOUNT_POINT=$quoted_mount_point
DEVICE_PATH="/dev/disk/by-id/DO_Volume_\$VOLUME_NAME"
SCSI_DEVICE_PATH="/dev/disk/by-id/scsi-0DO_Volume_\$VOLUME_NAME"
REAL_DEVICE_PATH=""
CURRENT_SOURCE=""
UUID=""

resolve_device_path() {
    local candidate="\$1"

    if [[ ! -e "\$candidate" ]]; then
        return 1
    fi

    if command -v readlink >/dev/null 2>&1; then
        readlink -f "\$candidate"
    else
        printf '%s\n' "\$candidate"
    fi
}

wait_for_uuid() {
    local primary_device="\$1"
    local fallback_device="\$2"
    local uuid=""
    local candidate

    for _ in 1 2 3 4 5 6 7 8 9 10; do
        for candidate in "\$primary_device" "\$fallback_device"; do
            [[ -z "\$candidate" ]] && continue
            uuid=\$(blkid -s UUID -o value "\$candidate" 2>/dev/null || true)
            if [[ -n "\$uuid" ]]; then
                printf '%s\n' "\$uuid"
                return 0
            fi
        done

        if command -v udevadm >/dev/null 2>&1; then
            udevadm settle >/dev/null 2>&1 || true
        fi
        sleep 1
    done

    return 1
}

for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if [[ -e "\$DEVICE_PATH" ]]; then
        break
    fi
    if [[ -e "\$SCSI_DEVICE_PATH" ]]; then
        DEVICE_PATH="\$SCSI_DEVICE_PATH"
        break
    fi
    sleep 2
done

if [[ ! -e "\$DEVICE_PATH" ]]; then
    echo "错误: 找不到卷设备 \$DEVICE_PATH 或 \$SCSI_DEVICE_PATH" >&2
    exit 1
fi

REAL_DEVICE_PATH=\$(resolve_device_path "\$DEVICE_PATH" || true)
if [[ -z "\$REAL_DEVICE_PATH" ]]; then
    REAL_DEVICE_PATH="\$DEVICE_PATH"
fi

echo "找到设备: device_path=\$DEVICE_PATH, real_device_path=\$REAL_DEVICE_PATH"

if blkid "\$REAL_DEVICE_PATH" >/dev/null 2>&1 || blkid "\$DEVICE_PATH" >/dev/null 2>&1; then
    echo "设备已有文件系统，跳过格式化"
else
    echo "正在格式化设备为 ext4: \$REAL_DEVICE_PATH"
    mkfs.ext4 -F "\$REAL_DEVICE_PATH"
    if command -v udevadm >/dev/null 2>&1; then
        udevadm settle >/dev/null 2>&1 || true
    fi
    sleep 2
fi

mkdir -p "\$MOUNT_POINT"

if mountpoint -q "\$MOUNT_POINT"; then
    CURRENT_SOURCE=\$(findmnt -n -o SOURCE --target "\$MOUNT_POINT" || true)
    echo "挂载点已存在: \$MOUNT_POINT (source: \$CURRENT_SOURCE)"
    if [[ -n "\$CURRENT_SOURCE" ]]; then
        UUID=\$(wait_for_uuid "\$CURRENT_SOURCE" "\$REAL_DEVICE_PATH" || true)
    fi
else
    mount -o discard,defaults "\$REAL_DEVICE_PATH" "\$MOUNT_POINT"
    echo "已挂载到: \$MOUNT_POINT"
fi

if [[ -z "\$UUID" ]]; then
    UUID=\$(wait_for_uuid "\$REAL_DEVICE_PATH" "\$DEVICE_PATH" || true)
fi

if [[ -z "\$UUID" ]]; then
    echo "错误: 无法获取设备 UUID (device_path=\$DEVICE_PATH, real_device_path=\$REAL_DEVICE_PATH, current_source=\$CURRENT_SOURCE)" >&2
    exit 1
fi

fstab_entry="UUID=\$UUID \$MOUNT_POINT ext4 defaults,nofail,discard 0 0"
if grep -Fq "\$fstab_entry" /etc/fstab; then
    echo "/etc/fstab 已存在对应条目"
else
    printf '%s\n' "\$fstab_entry" >> /etc/fstab
    echo "已写入 /etc/fstab"
fi

df -h "\$MOUNT_POINT"
EOF
}

find_volume_id() {
    local volume_lines
    volume_lines=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume list --format ID,Name,Region --no-header | awk -v name="$VOLUME_NAME" -v region="$REGION" '$2 == name && $3 == region {print}')

    if [[ -z "$volume_lines" ]]; then
        log "ERROR" "找不到 Volume: $VOLUME_NAME (region: $REGION)"
        exit 1
    fi

    local match_count
    match_count=$(printf '%s\n' "$volume_lines" | awk 'NF {count++} END {print count+0}')
    if [[ "$match_count" -ne 1 ]]; then
        log "ERROR" "找到多个匹配的 Volume: $VOLUME_NAME (region: $REGION)"
        printf '%s\n' "$volume_lines" >&2
        exit 1
    fi

    VOLUME_ID=$(printf '%s\n' "$volume_lines" | awk '{print $1}')
    VOLUME_ID=$(sanitize_param "$VOLUME_ID")

    if [[ -z "$VOLUME_ID" ]]; then
        log "ERROR" "无法解析 Volume ID"
        exit 1
    fi
}

unmount_volume_remote() {
    local remote_host="$DROPLET_IP"
    local ssh_port="${CONFIG[SSH_PORT]:-22}"
    local private_key="$AUTOSSH_SOCKS5_KEY_PATH"
    local quoted_mount_point

    ssh_port=$(sanitize_port "$ssh_port")
    ssh_port="${ssh_port:-22}"
    private_key=$(sanitize_path "$private_key")

    if [[ -z "$remote_host" ]]; then
        remote_host="$DROPLET_NAME"
    fi

    if [[ ! -f "$private_key" ]]; then
        log "ERROR" "SSH 私钥不存在: $private_key"
        exit 1
    fi

    quoted_mount_point=$(printf '%q' "$MOUNT_POINT")

    log "INFO" "正在远端卸载 Volume: host=$remote_host, mount_point=$MOUNT_POINT"

    ssh -o BatchMode=yes \
        -o ConnectTimeout=15 \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR \
        -p "$ssh_port" \
        -i "$private_key" \
        root@"$remote_host" /bin/bash <<EOF
set -euo pipefail

MOUNT_POINT=$quoted_mount_point

if mountpoint -q "\$MOUNT_POINT"; then
    umount "\$MOUNT_POINT"
    echo "已卸载: \$MOUNT_POINT"
else
    echo "挂载点未挂载: \$MOUNT_POINT"
fi

if [[ -f /etc/fstab ]]; then
    tmp_fstab=$(mktemp)
    grep -v -F " \$MOUNT_POINT ext4 " /etc/fstab > "\$tmp_fstab" || true
    cat "\$tmp_fstab" > /etc/fstab
    rm -f "\$tmp_fstab"
    echo "已清理 /etc/fstab 中的挂载条目"
fi
EOF
}

detach_volume() {
    log "INFO" "正在从 Droplet 分离 Volume: volume_id=$VOLUME_ID, droplet_id=$DROPLET_ID"
    local detach_output
    detach_output=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume-action detach "$VOLUME_ID" "$DROPLET_ID" 2>&1) || {
        log "ERROR" "分离 Volume 失败: $detach_output"
        exit 1
    }

    debug_log "分离 Volume 输出: $detach_output"
    log "SUCCESS" "Volume 已提交分离请求"
}

wait_for_detachment() {
    local max_wait=60
    local waited=0

    log "INFO" "等待 Volume 分离完成"

    while [[ $waited -lt $max_wait ]]; do
        local attached
        attached=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume get "$VOLUME_ID" --format DropletIDs --no-header | tr -d '[][:space:]')
        attached=$(sanitize_param "$attached")

        if [[ -z "$attached" ]] || [[ ",$attached," != *",$DROPLET_ID,"* ]]; then
            log "SUCCESS" "Volume 已从 Droplet 分离"
            return 0
        fi

        sleep 2
        waited=$((waited + 2))
    done

    log "ERROR" "等待 Volume 分离超时，请手动检查"
    exit 1
}

delete_volume() {
    log "INFO" "正在删除 Volume: volume_id=$VOLUME_ID, volume=$VOLUME_NAME"
    local delete_output
    delete_output=$(runuser -u "$AUTOSSH_SOCKS5_USER" -- doctl compute volume delete "$VOLUME_ID" -f 2>&1) || {
        log "ERROR" "删除 Volume 失败: $delete_output"
        exit 1
    }

    debug_log "删除 Volume 输出: $delete_output"
    log "SUCCESS" "Volume 已删除"
}

cleanup_volume_state() {
    if [[ -n "$VOLUME_STATE_FILE" ]] && [[ -f "$VOLUME_STATE_FILE" ]]; then
        rm -f "$VOLUME_STATE_FILE"
        log "INFO" "已删除 Volume 状态文件: $VOLUME_STATE_FILE"
    fi
}
log_effective_config() {
    log "INFO" "最终参数: action=$ACTION, droplet=$DROPLET_NAME, droplet_id=$DROPLET_ID, droplet_size=${DROPLET_SIZE:-未设置}, droplet_region=$DROPLET_ACTUAL_REGION, volume=$VOLUME_NAME, volume_id=${VOLUME_ID:-未设置}, volume_size=$VOLUME_SIZE, region=$REGION, mount_point=$MOUNT_POINT"
}

main() {
    parse_args "$@"
    load_config
    apply_defaults
    validate_inputs
    check_doctl
    resolve_droplet_metadata
    resolve_region

    if [[ "$ACTION" == "create" ]]; then
        resolve_unique_volume_name
    fi

    init_volume_state

    if [[ "$ACTION" == "delete" ]]; then
        find_volume_id
        log_effective_config
        unmount_volume_remote
        detach_volume
        wait_for_detachment
        delete_volume
        cleanup_volume_state
        log "SUCCESS" "删除完成"
        log "INFO" "摘要: action=$ACTION, droplet=$DROPLET_NAME, region=$REGION, volume=$VOLUME_NAME, mount_point=$MOUNT_POINT"
        exit 0
    fi

    log_effective_config

    local volume_id
    volume_id=$(create_volume)
    VOLUME_ID="$volume_id"
    init_volume_state
    save_volume_state "CREATED" "$volume_id"
    attach_volume "$volume_id"
    wait_for_attachment "$volume_id"
    save_volume_state "ATTACHED" "$volume_id"
    mount_volume_remote
    save_volume_state "MOUNTED" "$volume_id"

    log "SUCCESS" "全部完成"
    log "INFO" "摘要: action=$ACTION, droplet=$DROPLET_NAME, region=$REGION, volume=$VOLUME_NAME, mount_point=$MOUNT_POINT, state_file=$VOLUME_STATE_FILE"
}

main "$@"
