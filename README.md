# Hệ thống quản lý ảnh sự kiện (EventPhoto)

Flask + gunicorn trên EC2 (Auto Scaling 2 máy ở 2 AZ sau Application Load Balancer, HTTPS qua CloudFront), kiểm duyệt và gắn nhãn bằng Rekognition, lưu S3, metadata DynamoDB.

## Trạng thái hiện tại: ĐANG CHẠY (bật lại 2026-12-03 để demo)

Hệ thống chạy đủ 2 máy sau ALB, tốn khoảng 1,8 USD/ngày. Lần bật lại này mất khoảng 5 phút: 2 máy healthy sau 62 giây, CloudFront triển khai xong sau chưa tới 1 phút.

Lịch sử: tạm tắt từ 2026-11-30 21:15 đến 2026-12-03 (Auto Scaling về 0 máy, xóa ALB; chi phí lúc tắt khoảng 0,02 USD/ngày).

Tạm tắt sau khi demo xong:

```bash
aws autoscaling update-auto-scaling-group --auto-scaling-group-name eventphoto-asg --min-size 0 --desired-capacity 0
aws elbv2 delete-load-balancer --load-balancer-arn $(cut -f1 deploy/alb.txt)
```

Bật lại (đã chạy thật ngày 2026-12-03, `export AWS_DEFAULT_REGION=ap-southeast-2 MSYS_NO_PATHCONV=1`):

```bash
# 1. Tạo lại ALB + listener, gắn vào target group cũ
aws elbv2 create-load-balancer --name eventphoto-alb --type application --scheme internet-facing \
  --subnets subnet-0887a31837c563ca4 subnet-0eee6c96cedd033d3 --security-groups sg-08f1b30fabc2bfef6 \
  --tags Key=Project,Value=EventPhoto --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]' --output text > deploy/alb.txt
aws elbv2 create-listener --load-balancer-arn $(cut -f1 deploy/alb.txt) --protocol HTTP --port 80 \
  --default-actions Type=forward,TargetGroupArn=$(cat deploy/tg-arn.txt) --tags Key=Project,Value=EventPhoto
# 2. Sửa origin của CloudFront E3GI2YIZPEAOG sang DNS mới của ALB (get-distribution-config → đổi DomainName → update-distribution)
# 3. Tạo lại 2 cảnh báo CloudWatch với dimension LoadBalancer mới (app/eventphoto-alb/<id mới>)
# 4. Bật máy
aws autoscaling update-auto-scaling-group --auto-scaling-group-name eventphoto-asg --min-size 2 --desired-capacity 2
```

Mỗi lần bật lại, ID của ALB và của hai máy cùng DNS của ALB sẽ khác; địa chỉ CloudFront giữ nguyên. Sau đó sửa DNS của ALB trong `deploy/cloudfront.json` và ở mục URL web bên dưới.

## URL web

- https://d1jqz3oy6uhapf.cloudfront.net/ (tải ảnh; HTTP tự chuyển sang HTTPS)
- `/login`, `/register` – đăng nhập, đăng ký; mọi trang ảnh đều yêu cầu đăng nhập
- `/gallery` – thư viện riêng của người đang đăng nhập, lọc `?event=` và `?label=`, nút Xóa trên từng ảnh
- `/health` – trả `ok <tên máy>` (cho biết máy nào sau ALB trả lời)

ALB (`eventphoto-alb-934376091.ap-southeast-2.elb.amazonaws.com`, tạo lại 2026-12-03) chỉ nhận kết nối từ CloudFront, không truy cập thẳng được. Chặng CloudFront → ALB vẫn là HTTP (chưa có tên miền nên chưa gắn được chứng chỉ cho ALB).

Tài khoản: tên 3-30 ký tự (a-z, 0-9, . _), mật khẩu ≥ 6 ký tự, băm bằng werkzeug, lưu bảng `eventphoto-Users`. Sai mật khẩu 5 lần liên tiếp thì khóa 15 phút (bộ đếm nằm trong DynamoDB nên dùng chung cho mọi máy). Mọi form POST có token CSRF. Cookie phiên có cờ `Secure`, `HttpOnly`, `SameSite=Lax`.

## Tài nguyên (region ap-southeast-2, tag Project=EventPhoto)

| Loại | Tên / ID |
|---|---|
| Account | 000029643784 |
| CloudFront | E3GI2YIZPEAOG (`d1jqz3oy6uhapf.cloudfront.net`, không cache, chuyển HTTP → HTTPS) |
| ALB | eventphoto-alb (subnet ở ap-southeast-2a và 2b, listener HTTP 80) |
| Target group | eventphoto-tg (health check `/health` mỗi 15 giây, 2 lần liên tiếp) |
| Auto Scaling group | eventphoto-asg (min 2, max 3, health check ELB, chính sách `eventphoto-cpu50`) |
| Launch template | eventphoto-lt / lt-01498ff4e722e19d0 (phiên bản 3, t3.micro, IMDSv2 bắt buộc) |
| AMI | ami-0846b66146564d1c8 `eventphoto-ami-20261203-1525` (đang dùng, giao diện mới); ami-0d77ab316fab40dca `eventphoto-ami-20261130-v2` (bản trước, để rollback) |
| EC2 | do Auto Scaling quản lý, ID đổi mỗi lần thay máy; xem bằng lệnh ở mục Vận hành |
| Security group ALB | sg-08f1b30fabc2bfef6 `eventphoto-alb-sg` (80 chỉ từ prefix list CloudFront pl-b8a742d1) |
| Security group máy | sg-0ae25f20d092a5b74 `eventphoto-sg` (80 chỉ từ SG của ALB; 22 từ 42.117.202.4/32) |
| Key pair | eventphoto-key (file `eventphoto-key.pem`, ed25519) |
| S3 bucket | eventphoto-000029643784 (chặn public, SSE-S3, versioning, lifecycle xóa phiên bản cũ sau 30 ngày, từ chối non-TLS) |
| DynamoDB | eventphoto-Photos (khóa `photo_id`), eventphoto-Users (khóa `username`); on-demand, PITR 35 ngày, deletion protection |
| IAM role | eventphoto-ec2-role (inline policy `eventphoto-minimal`, xem `iam-policy.json`), instance profile eventphoto-ec2-profile |
| SNS | eventphoto-alerts (email hieunm2k6@gmail.com, cần bấm xác nhận trong thư) |
| CloudWatch alarm | eventphoto-unhealthy-hosts, eventphoto-alb-5xx (+ 2 alarm TargetTracking do Auto Scaling tự tạo) |
| Budget | eventphoto-budget, 5 USD/tháng, email ở 80% và 100% |

AWS tự tạo thêm service-linked role `AWSServiceRoleForAutoScaling` và `AWSServiceRoleForElasticLoadBalancing` (không tốn phí, `teardown.sh` không xóa).

Lưu ý: SCP của Organization chỉ cho phép region ap-southeast-2, nên không sao lưu chéo region được.

## Ước tính chi phí / ngày (giá on-demand Sydney, tra từ AWS Price List API ngày 2026-11-30)

| Khoản | USD/ngày |
|---|---|
| 2 × EC2 t3.micro (0,0132 USD/giờ) | 0,63 |
| ALB (0,0252 USD/giờ + LCU 0,008 USD/LCU-giờ, lưu lượng nhỏ) | ~0,61 |
| 4 × Public IPv4 (2 máy + 2 nút ALB, 0,005 USD/giờ) | 0,48 |
| 2 × EBS 8 GB gp3 (0,096 USD/GB-tháng) | 0,05 |
| Snapshot của 2 AMI (0,055 USD/GB-tháng) | ~0,01 |
| S3, DynamoDB on-demand + PITR (vài trăm ảnh) | < 0,01 |
| CloudFront, SNS, CloudWatch (trong hạn mức miễn phí) | 0 |
| Rekognition: 2 lệnh gọi/ảnh × 0,0012 USD | 0,0024 / ảnh |
| **Tổng** | **~1,8 USD/ngày (~54 USD/tháng)** |

Mức này vượt ngân sách 5 USD/tháng sau khoảng 3 ngày. Khi không demo, hạ về 0 máy và xóa ALB (hoặc chạy `teardown.sh`) để ngừng tính tiền.

## Cấu trúc mã

- `app/app.py` – Flask: `/register`, `/login`, `/logout`, `/upload`, `/gallery`, `/delete/<photo_id>`, `/health`
- `app/templates/` (`base.html` khung chung, `auth.html` bố cục đăng nhập/đăng ký, `_flashes.html` thông báo), `app/requirements.txt`
- `deploy/eventphoto.service` – systemd (user riêng, gunicorn cổng 80; secret trong `/etc/eventphoto.env`, nằm sẵn trong AMI nên mọi máy dùng chung)
- `deploy/launch-template.json`, `deploy/cloudfront.json`, `deploy/s3-lifecycle.json`, `deploy/s3-bucket-policy.json` – cấu hình đã áp dụng
- `deploy/user-data.sh` + `build-userdata.sh` – cloud-init để dựng máy từ Ubuntu trắng (dùng khi mất cả AMI)
- `iam-trust.json`, `iam-policy.json` – IAM
- `deploy/release.sh` – phát hành mã mới lên AWS (chép lên 1 máy → AMI → launch template → instance refresh)
- `teardown.sh` – xóa toàn bộ (chưa chạy)

## Vận hành

Mọi lệnh dùng `export AWS_DEFAULT_REGION=ap-southeast-2 MSYS_NO_PATHCONV=1` (Git Bash).

Xem máy đang chạy và sức khỏe:

```bash
aws ec2 describe-instances --filters Name=tag:aws:autoscaling:groupName,Values=eventphoto-asg Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone,PublicIpAddress]' --output text
aws elbv2 describe-target-health --target-group-arn $(cat deploy/tg-arn.txt) --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output text
```

Khi IP nhà mạng đổi, mở lại SSH cho IP mới (thay `IP_CŨ`):

```bash
aws ec2 revoke-security-group-ingress --group-id sg-0ae25f20d092a5b74 --protocol tcp --port 22 --cidr IP_CŨ/32
aws ec2 authorize-security-group-ingress --group-id sg-0ae25f20d092a5b74 --protocol tcp --port 22 --cidr $(curl -s https://checkip.amazonaws.com)/32
```

### Phát hành mã mới (không gián đoạn)

Máy do Auto Scaling tạo từ AMI, nên sửa mã trực tiếp trên máy sẽ mất khi máy bị thay.

Cách nhanh: sửa mã trong `app/` (hoặc `deploy/eventphoto.service`) rồi chạy `bash deploy/release.sh` trong Git Bash, sau khi `aws login`. Script kiểm tra cú pháp, mở SSH cho IP hiện tại (hỏi trước), chép mã lên một máy và tự trả về mã cũ nếu lỗi, hỏi xác nhận rồi đúc AMI, tạo phiên bản launch template, thay máy kèm đo `/health`, cuối cùng hỏi có xóa AMI cũ (giữ 2 bản). Script tự cập nhật `deploy/launch-template.json` và `deploy/ami-id.txt`; README thì sửa tay.

Các lệnh tương đương nếu làm tay:

```bash
IP=<public IP một máy trong ASG>; ID=<instance id máy đó>
tar cz --exclude=__pycache__ app deploy/eventphoto.service | ssh -i eventphoto-key.pem ubuntu@$IP \
  'sudo tar xz -C /opt/eventphoto && sudo chown -R eventphoto:eventphoto /opt/eventphoto && sudo systemctl restart eventphoto && sync'
AMI=$(aws ec2 create-image --instance-id $ID --no-reboot --name eventphoto-ami-$(date +%Y%m%d-%H%M) \
  --tag-specifications 'ResourceType=image,Tags=[{Key=Project,Value=EventPhoto}]' 'ResourceType=snapshot,Tags=[{Key=Project,Value=EventPhoto}]' --query ImageId --output text)
aws ec2 wait image-available --image-ids $AMI
# sửa ImageId trong deploy/launch-template.json thành $AMI rồi:
aws ec2 create-launch-template-version --launch-template-name eventphoto-lt --launch-template-data file://deploy/launch-template.json
aws autoscaling start-instance-refresh --auto-scaling-group-name eventphoto-asg --strategy Rolling \
  --preferences '{"MinHealthyPercentage":100,"MaxHealthyPercentage":150,"InstanceWarmup":60}'
```

Đã chạy ngày 2026-11-30: thay 2 máy trong 342 giây, 227/227 yêu cầu `/health` trả 200.
Đã chạy ngày 2026-12-03 (giao diện mới): thay 2 máy trong 369 giây, 240/240 yêu cầu `/health` qua CloudFront trả 200.

Rollback: tạo phiên bản launch template mới trỏ về AMI trước rồi chạy lại `start-instance-refresh`.

### Khôi phục

| Sự cố | Cách khôi phục | Kết quả diễn tập 2026-11-30 |
|---|---|---|
| Mất 1 máy / 1 AZ | Tự động: ALB ngừng gửi tới máy hỏng, Auto Scaling tạo máy mới từ AMI | Lỗi 6/121 yêu cầu trong ~20 giây đầu; đủ 2 máy healthy sau 101 giây |
| Xóa nhầm ảnh (tệp S3) | Gỡ delete marker: `aws s3api delete-object --bucket ... --key ... --version-id <id của delete marker>` | Hai tệp trở lại sau 15 giây |
| Xóa nhầm ảnh (bản ghi DynamoDB) | `aws dynamodb restore-table-to-point-in-time` ra bảng tạm, `get-item` rồi `put-item` vào bảng chính, xóa bảng tạm | Bảng tạm ACTIVE sau 221 giây, bản ghi trở lại sau 229 giây (cộng ~5 phút chờ PITR bao phủ thời điểm cần lấy) |
| Bản phát hành lỗi | Rollback AMI như trên | chưa diễn tập riêng (cùng cơ chế với phát hành) |
| Mất cả AMI | Dựng máy từ Ubuntu trắng bằng `deploy/user-data.out`, đóng AMI mới | chưa diễn tập |

Xem log: `ssh -i eventphoto-key.pem ubuntu@<IP> 'sudo journalctl -u eventphoto -f'`

## Xóa toàn bộ

```bash
bash teardown.sh
```
