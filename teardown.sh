#!/bin/bash
# Xóa TOÀN BỘ tài nguyên EventPhoto (tag Project=EventPhoto, tên eventphoto-*).
# Chạy: bash teardown.sh        (yêu cầu gõ "yes" để xác nhận)
# Không đụng tài nguyên khác trong tài khoản (vd: instance "My test EC2", bucket hieu1010).
set -uo pipefail
export AWS_DEFAULT_REGION=ap-southeast-2 MSYS_NO_PATHCONV=1
ACCOUNT=000029643784
BUCKET=eventphoto-$ACCOUNT
TABLES="eventphoto-Photos eventphoto-Users"
ROLE=eventphoto-ec2-role
PROFILE=eventphoto-ec2-profile
KEY=eventphoto-key
BUDGET=eventphoto-budget
ASG=eventphoto-asg
LT=eventphoto-lt
ALB=eventphoto-alb
TG=eventphoto-tg
TOPIC=arn:aws:sns:ap-southeast-2:$ACCOUNT:eventphoto-alerts

echo "Sẽ xóa: CloudFront (comment eventphoto*), cảnh báo CloudWatch eventphoto-*, SNS eventphoto-alerts,"
echo "  Auto Scaling $ASG + mọi EC2 tag Project=EventPhoto, ALB $ALB, target group $TG, launch template $LT,"
echo "  AMI eventphoto-ami-* + snapshot, SG eventphoto-sg/eventphoto-alb-sg, key $KEY,"
echo "  S3 $BUCKET (mọi object và MỌI PHIÊN BẢN), DynamoDB $TABLES (kể cả sao lưu PITR), IAM $ROLE/$PROFILE, Budget $BUDGET"
read -r -p "Gõ yes để tiếp tục: " ans
[ "$ans" = "yes" ] || { echo "Hủy."; exit 1; }

echo "== 0. CloudFront (phải tắt, chờ triển khai xong rồi mới xóa được; mất 5-15 phút) =="
CF_ID=$(aws cloudfront list-distributions --query "DistributionList.Items[?starts_with(Comment,'eventphoto')].Id | [0]" --output text)
if [ -n "$CF_ID" ] && [ "$CF_ID" != "None" ]; then
  CF_TMP=$(mktemp)
  ETAG=$(aws cloudfront get-distribution-config --id "$CF_ID" --query ETag --output text)
  aws cloudfront get-distribution-config --id "$CF_ID" --query DistributionConfig --output json | sed 's/"Enabled": true/"Enabled": false/' > "$CF_TMP"
  aws cloudfront update-distribution --id "$CF_ID" --if-match "$ETAG" --distribution-config "file://$CF_TMP" --query 'Distribution.Status' --output text
  aws cloudfront wait distribution-deployed --id "$CF_ID"
  ETAG=$(aws cloudfront get-distribution --id "$CF_ID" --query ETag --output text)
  aws cloudfront delete-distribution --id "$CF_ID" --if-match "$ETAG" && echo "CloudFront $CF_ID deleted"
  rm -f "$CF_TMP"
fi
aws cloudwatch delete-alarms --alarm-names eventphoto-unhealthy-hosts eventphoto-alb-5xx && echo "alarms deleted"
aws sns delete-topic --topic-arn "$TOPIC" && echo "SNS topic deleted"

echo "== 1. Auto Scaling + EC2 =="
aws autoscaling delete-auto-scaling-group --auto-scaling-group-name "$ASG" --force-delete && echo "đã yêu cầu xóa ASG"
IDS=$(aws ec2 describe-instances --filters Name=tag:Project,Values=EventPhoto Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text)
if [ -n "$IDS" ]; then
  aws ec2 terminate-instances --instance-ids $IDS --query 'TerminatingInstances[].InstanceId' --output text
  aws ec2 wait instance-terminated --instance-ids $IDS && echo "mọi instance đã terminated"
fi
# chờ ASG biến mất hẳn rồi mới xóa launch template
while aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text | grep -q "$ASG"; do sleep 10; done
aws ec2 delete-launch-template --launch-template-name "$LT" --query 'LaunchTemplate.LaunchTemplateName' --output text

echo "== 2. ALB + target group =="
ALB_ARN=$(aws elbv2 describe-load-balancers --names "$ALB" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null)
if [ -n "$ALB_ARN" ] && [ "$ALB_ARN" != "None" ]; then
  aws elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN"
  aws elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN" && echo "ALB deleted"
fi
TG_ARN=$(aws elbv2 describe-target-groups --names "$TG" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null)
[ -n "$TG_ARN" ] && [ "$TG_ARN" != "None" ] && aws elbv2 delete-target-group --target-group-arn "$TG_ARN" && echo "target group deleted"

echo "== 3. AMI + snapshot =="
aws ec2 describe-images --owners self --filters Name=tag:Project,Values=EventPhoto --query 'Images[].[ImageId,BlockDeviceMappings[0].Ebs.SnapshotId]' --output text | while read -r AMI SNAP; do
  aws ec2 deregister-image --image-id "$AMI" && aws ec2 delete-snapshot --snapshot-id "$SNAP" && echo "$AMI + $SNAP deleted"
done

echo "== 4. Security group + key pair =="
sleep 30  # chờ ENI của ALB được giải phóng
for NAME in eventphoto-sg eventphoto-alb-sg; do   # SG máy ứng dụng tham chiếu SG của ALB nên phải xóa trước
  SG_ID=$(aws ec2 describe-security-groups --filters Name=group-name,Values=$NAME --query 'SecurityGroups[0].GroupId' --output text)
  [ "$SG_ID" != "None" ] && aws ec2 delete-security-group --group-id "$SG_ID" && echo "SG $NAME ($SG_ID) deleted"
done
aws ec2 delete-key-pair --key-name "$KEY" && echo "key pair deleted (file .pem cục bộ tự xóa nếu muốn)"

echo "== 5. S3 (bucket có versioning: phải xóa mọi phiên bản và delete marker) =="
purge() {  # $1 = Versions | DeleteMarkers
  while :; do
    BATCH=$(aws s3api list-object-versions --bucket "$BUCKET" --max-items 500 --output json --query "{Objects: $1[].{Key:Key,VersionId:VersionId}, Quiet: \`true\`}")
    echo "$BATCH" | grep -q '"Key"' || break
    aws s3api delete-objects --bucket "$BUCKET" --delete "$BATCH" >/dev/null
  done
}
purge Versions
purge DeleteMarkers
aws s3api delete-bucket --bucket "$BUCKET" && echo "bucket deleted"

echo "== 6. DynamoDB (tắt chống xóa trước) =="
for T in $TABLES; do
  aws dynamodb update-table --table-name "$T" --no-deletion-protection-enabled --query 'TableDescription.TableName' --output text
  aws dynamodb delete-table --table-name "$T" --query 'TableDescription.TableStatus' --output text
done

echo "== 7. IAM =="
aws iam remove-role-from-instance-profile --instance-profile-name "$PROFILE" --role-name "$ROLE"
aws iam delete-instance-profile --instance-profile-name "$PROFILE"
aws iam delete-role-policy --role-name "$ROLE" --policy-name eventphoto-minimal
aws iam delete-role --role-name "$ROLE" && echo "role deleted"

echo "== 8. Budget =="
aws budgets delete-budget --region us-east-1 --account-id "$ACCOUNT" --budget-name "$BUDGET" && echo "budget deleted"

echo "== Kiểm tra còn sót =="
aws ec2 describe-instances --filters Name=tag:Project,Values=EventPhoto Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text
aws elbv2 describe-load-balancers --query 'LoadBalancers[?starts_with(LoadBalancerName,`eventphoto`)].LoadBalancerName' --output text
aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null && echo "bucket VẪN CÒN" || echo "bucket đã xóa"
echo "Xong."
