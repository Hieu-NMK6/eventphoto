#!/bin/bash
# Phát hành mã trong app/ (và deploy/eventphoto.service) lên AWS, không gián đoạn web.
#
#   bash deploy/release.sh
#
# Chạy trong Git Bash, tại bất kỳ thư mục nào của dự án. Cần: đã `aws login`, có eventphoto-key.pem.
# Các bước:
#   1. Kiểm tra: tài khoản AWS, cú pháp app.py, không có instance refresh nào đang chạy
#   2. Mở SSH cho IP hiện tại nếu IP đã đổi (hỏi trước)
#   3. Chép mã lên MỘT máy, cài lại thư viện, cập nhật systemd, restart, kiểm tra /health
#      (lỗi thì tự trả máy về mã cũ và dừng)
#   4. Hỏi xác nhận, rồi đúc AMI mới từ máy đó
#   5. Tạo phiên bản launch template mới trỏ AMI mới
#   6. Instance refresh: thay lần lượt từng máy, vừa chạy vừa đo /health qua CloudFront
#   7. Hỏi có xóa AMI cũ (chỉ giữ 2 bản mới nhất) không
set -euo pipefail

cd "$(dirname "$0")/.."
export AWS_DEFAULT_REGION=ap-southeast-2 MSYS_NO_PATHCONV=1 AWS_PAGER=""

ACCOUNT=000029643784
ASG=eventphoto-asg
LT=eventphoto-lt
SG=sg-0ae25f20d092a5b74
TG_ARN=$(cat deploy/tg-arn.txt)
SITE=https://d1jqz3oy6uhapf.cloudfront.net
KEY=eventphoto-key.pem
LT_JSON=deploy/launch-template.json
SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15)

step() { echo; echo "== $* =="; }
die() { echo "LỖI: $*" >&2; exit 1; }
ask() { local a; read -r -p "$1 (y/N) " a; [[ $a == y || $a == Y ]]; }

# ---------- 1. kiểm tra trước ----------
step "1. Kiểm tra"
[ -f "$KEY" ] || die "không thấy $KEY ở thư mục dự án"
acc=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
  || die "AWS CLI chưa đăng nhập hoặc phiên đã hết hạn: chạy 'aws login' rồi chạy lại"
[ "$acc" = "$ACCOUNT" ] || die "đang ở tài khoản $acc, không phải $ACCOUNT"
python -m py_compile app/app.py || die "app.py có lỗi cú pháp"
rm -rf app/__pycache__
running=$(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG" \
  --query 'InstanceRefreshes[?Status==`InProgress`||Status==`Pending`]|length(@)' --output text)
[ "$running" = "0" ] || die "đang có instance refresh chạy dở, chờ xong rồi chạy lại"
git diff --quiet HEAD -- app deploy/eventphoto.service || echo "Lưu ý: app/ có thay đổi chưa commit (vẫn phát hành bản trên ổ đĩa)."
echo "Tài khoản $acc, vùng $AWS_DEFAULT_REGION: OK"

# chọn một máy đang healthy trong target group
ID=$(aws elbv2 describe-target-health --target-group-arn "$TG_ARN" \
  --query 'TargetHealthDescriptions[?TargetHealth.State==`healthy`]|[0].Target.Id' --output text)
[ -n "$ID" ] && [ "$ID" != "None" ] || die "không có máy healthy nào trong target group"
IP=$(aws ec2 describe-instances --instance-ids "$ID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "Máy dùng để đúc AMI: $ID ($IP)"

# ---------- 2. mở SSH cho IP hiện tại ----------
step "2. Quyền SSH"
MYIP=$(curl -s https://checkip.amazonaws.com | tr -d '[:space:]')
mapfile -t OLD < <(aws ec2 describe-security-groups --group-ids "$SG" \
  --query 'SecurityGroups[0].IpPermissions[?FromPort==`22`].IpRanges[].CidrIp' --output text | tr '\t' '\n' | sed '/^$/d')
if printf '%s\n' "${OLD[@]}" | grep -qx "$MYIP/32"; then
  echo "Cổng 22 đã mở cho $MYIP"
else
  echo "Cổng 22 đang mở cho: ${OLD[*]:-(không có)}; IP hiện tại là $MYIP"
  ask "Thay bằng $MYIP/32?" || die "cần SSH để chép mã"
  for c in "${OLD[@]}"; do aws ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$c" >/dev/null; done
  aws ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$MYIP/32" >/dev/null
  echo "Đã mở cổng 22 cho $MYIP/32 (nhớ sửa IP trong README)"
  sleep 3
fi
ssh-keygen -R "$IP" >/dev/null 2>&1 || true   # IP của EC2 hay bị tái sử dụng

# ---------- 3. chép mã lên một máy ----------
step "3. Chép mã lên $ID"
# lệnh chạy trên máy chủ; dữ liệu tar đi qua stdin của ssh
REMOTE=$(cat <<'EOF'
set -euo pipefail
D=/opt/eventphoto
B=/tmp/eventphoto-backup
sudo rm -rf "$B"; sudo mkdir -p "$B"
sudo cp -a "$D/app" "$B/app"
sudo cp -a /etc/systemd/system/eventphoto.service "$B/"
rollback() {
  echo "-> mã mới lỗi, trả về mã cũ"
  sudo journalctl -u eventphoto -n 20 --no-pager || true
  sudo rm -rf "$D/app"; sudo cp -a "$B/app" "$D/app"
  sudo cp -a "$B/eventphoto.service" /etc/systemd/system/eventphoto.service
  sudo systemctl daemon-reload; sudo systemctl restart eventphoto
  exit 1
}
sudo rm -rf "$D/app"                      # xóa hẳn để tệp đã bỏ trong máy cũng mất theo
sudo tar xz -C "$D" || rollback           # đọc mã mới từ stdin
sudo "$D/venv/bin/pip" install -q --disable-pip-version-check -r "$D/app/requirements.txt" || rollback
sudo cp "$D/deploy/eventphoto.service" /etc/systemd/system/eventphoto.service
sudo chown -R eventphoto:eventphoto "$D"
sudo systemctl daemon-reload
sudo systemctl restart eventphoto
for i in $(seq 1 15); do curl -sf localhost/health >/dev/null && break; sleep 1; done
curl -sf localhost/health >/dev/null || rollback
curl -sf -o /dev/null localhost/login || rollback
echo "-> $(curl -s localhost/health), /login trả 200"
sudo rm -rf "$B"; sync
EOF
)
tar cz --exclude=__pycache__ app deploy/eventphoto.service | ssh "${SSH_OPTS[@]}" ubuntu@"$IP" "$REMOTE" \
  || die "chép hoặc chạy mã mới trên $ID thất bại (nếu mã lỗi, máy đã được trả về mã cũ). Chưa tạo AMI, các máy khác không bị ảnh hưởng."
echo "Máy $ID đã chạy mã mới. Có thể mở $SITE (F5 vài lần, lúc ra máy mới lúc ra máy cũ) để thử trước."

# ---------- 4. đúc AMI ----------
step "4. Đúc AMI"
ask "Mã mới ổn, đúc AMI và thay toàn bộ máy?" || { echo "Dừng. Máy $ID vẫn chạy mã mới cho tới khi bị thay."; exit 0; }
NAME=eventphoto-ami-$(date +%Y%m%d-%H%M)
AMI=$(aws ec2 create-image --instance-id "$ID" --no-reboot --name "$NAME" \
  --tag-specifications 'ResourceType=image,Tags=[{Key=Project,Value=EventPhoto}]' 'ResourceType=snapshot,Tags=[{Key=Project,Value=EventPhoto}]' \
  --query ImageId --output text)
echo "Đang chờ $AMI ($NAME) sẵn sàng (thường 2-5 phút)..."
aws ec2 wait image-available --image-ids "$AMI"
echo "$AMI sẵn sàng"

# ---------- 5. launch template ----------
step "5. Launch template"
sed -i -E "s/\"ImageId\": \"ami-[0-9a-f]+\"/\"ImageId\": \"$AMI\"/" "$LT_JSON"
grep -q "\"$AMI\"" "$LT_JSON" || die "không sửa được ImageId trong $LT_JSON"
echo "$AMI" > deploy/ami-id.txt
VER=$(aws ec2 create-launch-template-version --launch-template-name "$LT" \
  --launch-template-data "file://$LT_JSON" --query LaunchTemplateVersion.VersionNumber --output text)
echo "$LT phiên bản $VER dùng $AMI"

# ---------- 6. thay máy ----------
step "6. Instance refresh"
RID=$(aws autoscaling start-instance-refresh --auto-scaling-group-name "$ASG" --strategy Rolling \
  --preferences '{"MinHealthyPercentage":100,"MaxHealthyPercentage":150,"InstanceWarmup":60}' \
  --query InstanceRefreshId --output text)
START=$(date +%s); OK=0; BAD=0
while true; do
  for _ in $(seq 1 10); do
    c=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$SITE/health" || true)
    if [ "$c" = "200" ]; then OK=$((OK + 1)); else BAD=$((BAD + 1)); echo "$(date +%T) /health trả $c"; fi
    sleep 1
  done
  read -r ST PCT < <(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG" \
    --instance-refresh-ids "$RID" --query 'InstanceRefreshes[0].[Status,PercentageComplete]' --output text)
  echo "$(date +%T) $ST ${PCT}%  (/health: $OK ổn, $BAD lỗi)"
  case "$ST" in Successful|Failed|Cancelled|RollbackSuccessful|RollbackFailed) break ;; esac
done
SECS=$(( $(date +%s) - START ))
[ "$ST" = "Successful" ] || die "instance refresh kết thúc với trạng thái $ST. Rollback: sửa ImageId trong $LT_JSON về AMI trước, tạo phiên bản launch template mới rồi chạy lại instance refresh."
echo "Xong sau $SECS giây: $OK/$((OK + BAD)) yêu cầu /health trả 200"

# ---------- 7. dọn AMI cũ ----------
step "7. AMI cũ"
mapfile -t EXTRA < <(aws ec2 describe-images --owners self --filters Name=tag:Project,Values=EventPhoto \
  --query 'reverse(sort_by(Images,&CreationDate))[2:].[ImageId,Name,BlockDeviceMappings[0].Ebs.SnapshotId]' --output text)
if [ ${#EXTRA[@]} -eq 0 ]; then
  echo "Chỉ có 2 AMI (bản mới và bản để rollback), không cần dọn."
else
  printf '  %s\n' "${EXTRA[@]}"
  if ask "Xóa vĩnh viễn ${#EXTRA[@]} AMI cũ ở trên (kèm snapshot), giữ 2 bản mới nhất?"; then
    for row in "${EXTRA[@]}"; do
      read -r OLD_AMI _ SNAP <<<"$row"
      aws ec2 deregister-image --image-id "$OLD_AMI" >/dev/null && aws ec2 delete-snapshot --snapshot-id "$SNAP" && echo "Đã xóa $OLD_AMI + $SNAP"
    done
  fi
fi

step "Hoàn tất"
cat <<EOF
AMI mới:          $AMI ($NAME)
Launch template:  $LT phiên bản $VER
Thay máy:         $SECS giây, $OK/$((OK + BAD)) yêu cầu /health trả 200
Web:              $SITE

Việc còn lại: sửa dòng AMI, launch template trong README.md, rồi commit và push
(deploy/launch-template.json và deploy/ami-id.txt đã được script cập nhật).
EOF
