#!/bin/bash

# 配置参数
VOLUME_NAME="volume-30gb"
VOLUME_SIZE="30GiB"
DROPLET_NAME="a"  # 你的 Droplet 名称
REGION="lon1"      # 你的 Droplet 所在区域

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 打印带颜色的消息
print_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# 检查 doctl 是否安装
check_doctl() {
    if ! command -v doctl &> /dev/null; then
        print_error "doctl 未安装，请先安装 DigitalOcean CLI"
        exit 1
    fi
}

# 获取 Droplet ID
get_droplet_id() {
    local droplet_id=$(doctl compute droplet list --format ID,Name --no-header | grep "^[0-9]*[[:space:]]$DROPLET_NAME$" | awk '{print $1}')
    
    if [ -z "$droplet_id" ]; then
        print_error "找不到名为 '$DROPLET_NAME' 的 Droplet"
        echo "可用的 Droplet："
        doctl compute droplet list --format ID,Name
        exit 1
    fi
    
    echo "$droplet_id"
}

# 创建卷
create_volume() {
    print_info "正在创建 ${VOLUME_SIZE} 的卷：${VOLUME_NAME}"
    
    local volume_info=$(doctl compute volume create "$VOLUME_NAME" \
        --region "$REGION" \
        --size "$VOLUME_SIZE" \
        --format ID,Name,Size,Region \
        --no-header 2>&1)
    
    if [ $? -ne 0 ]; then
        print_error "创建卷失败：$volume_info"
        exit 1
    fi
    
    local volume_id=$(echo "$volume_info" | awk '{print $1}')
    echo "$volume_id"
}

# 挂载卷到 Droplet
attach_volume() {
    local volume_id=$1
    local droplet_id=$2
    
    print_info "正在将卷挂载到 Droplet '$DROPLET_NAME' (ID: $droplet_id)"
    
    local attach_result=$(doctl compute volume-action attach "$volume_id" "$droplet_id" 2>&1)
    
    if [ $? -ne 0 ]; then
        print_error "挂载卷失败：$attach_result"
        exit 1
    fi
    
    print_info "卷已成功附加到 Droplet"
}

# 等待卷附加完成
wait_for_attachment() {
    local volume_id=$1
    local max_wait=30
    local waited=0
    
    print_info "等待卷附加完成..."
    
    while [ $waited -lt $max_wait ]; do
        local attached=$(doctl compute volume get "$volume_id" --format DropletIDs --no-header | tr -d '[]')
        if [ -n "$attached" ] && [ "$attached" != " " ]; then
            print_info "卷已附加成功"
            return 0
        fi
        sleep 2
        waited=$((waited + 2))
    done
    
    print_warning "卷附加状态检查超时，请手动验证"
    return 1
}

# 生成服务器端配置脚本
generate_server_script() {
    local volume_id=$1
    local mount_point="/mnt/${VOLUME_NAME}"
    
    cat << 'EOF' > /tmp/mount-volume.sh
#!/bin/bash

VOLUME_NAME="'$VOLUME_NAME'"
MOUNT_POINT="'$mount_point'"

# 颜色输出
GREEN='\033[0;32m'
NC='\033[0m'

echo -e "${GREEN}[INFO]${NC} 开始在服务器上配置存储卷"

# 等待设备出现
sleep 3

# 识别设备
DEVICE=$(ls /dev/disk/by-id/ | grep "DO_Volume_$VOLUME_NAME" | head -n1)
if [ -z "$DEVICE" ]; then
    echo "错误：找不到卷设备"
    exit 1
fi

DEVICE_PATH="/dev/disk/by-id/$DEVICE"
echo -e "${GREEN}[INFO]${NC} 找到设备：$DEVICE_PATH"

# 检查是否需要格式化
if blkid "$DEVICE_PATH" | grep -q "TYPE"; then
    echo -e "${GREEN}[INFO]${NC} 设备已有文件系统，跳过格式化"
else
    echo -e "${GREEN}[INFO]${NC} 正在格式化设备为 ext4..."
    sudo mkfs.ext4 -F "$DEVICE_PATH"
fi

# 创建挂载点
sudo mkdir -p "$MOUNT_POINT"

# 挂载卷
sudo mount -o discard,defaults "$DEVICE_PATH" "$MOUNT_POINT"
echo -e "${GREEN}[INFO]${NC} 卷已挂载到 $MOUNT_POINT"

# 添加到 fstab
if ! grep -q "$MOUNT_POINT" /etc/fstab; then
    echo "$DEVICE_PATH $MOUNT_POINT ext4 defaults,nofail,discard 0 0" | sudo tee -a /etc/fstab
    echo -e "${GREEN}[INFO]${NC} 已添加开机自动挂载"
fi

# 设置权限
sudo chown $USER:$USER "$MOUNT_POINT"

# 显示挂载结果
df -h "$MOUNT_POINT"

echo -e "${GREEN}[INFO]${NC} 配置完成！挂载点：$MOUNT_POINT"
EOF

    # 将脚本复制到服务器
    print_info "正在复制配置脚本到服务器..."
    scp /tmp/mount-volume.sh "$DROPLET_NAME":/tmp/mount-volume.sh
    
    # 执行服务器端脚本
    print_info "正在服务器上配置存储卷..."
    ssh "$DROPLET_NAME" "chmod +x /tmp/mount-volume.sh && /tmp/mount-volume.sh"
    
    # 清理临时文件
    rm -f /tmp/mount-volume.sh
}

# 主函数
main() {
    print_info "开始创建 ${VOLUME_SIZE} 存储卷并挂载到 $DROPLET_NAME"
    
    # 检查 doctl
    check_doctl
    
    # 获取 Droplet ID
    DROPLET_ID=$(get_droplet_id)
    print_info "找到 Droplet '$DROPLET_NAME'，ID: $DROPLET_ID"
    
    # 创建卷
    VOLUME_ID=$(create_volume)
    print_info "卷创建成功，ID: $VOLUME_ID"
    
    # 挂载卷
    attach_volume "$VOLUME_ID" "$DROPLET_ID"
    
    # 等待附加完成
    wait_for_attachment "$VOLUME_ID"
    
    # 在服务器上配置挂载
    generate_server_script "$VOLUME_ID"
    
    print_info "全部完成！卷已创建并挂载到 $DROPLET_NAME"
    print_info "挂载路径：/mnt/${VOLUME_NAME}"
}

# 运行主函数
main
