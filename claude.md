Triển khai THẬT trên AWS của mình (trả lời tiếng Việt, ngắn gọn):

Sản phẩm: web "Hệ thống quản lý ảnh sự kiện", Flask + gunicorn trên EC2, không dùng Lambda.
- POST /upload (jpg/png ≤5MB, kèm tên sự kiện): Rekognition DetectModerationLabels → nếu nhạy cảm: ghi DynamoDB trạng_thái=BỊ_CHẶN, từ chối, không lưu S3. Nếu sạch: DetectLabels (≥80), Pillow thu nhỏ 300x300, lưu S3 original/ + thumb/, ghi DynamoDB HOÀN_TẤT.
- GET /gallery: Scan lọc theo nhãn/sự kiện, ảnh qua presigned URL (10 phút).

Tài nguyên (tên eventphoto-*, tag Project=EventPhoto):
- S3: 1 bucket riêng tư, chặn truy cập công khai
- DynamoDB: bảng Photos, khóa photo_id, on-demand
- IAM: 1 role cho EC2, quyền tối thiểu (S3 Put/Get bucket đó; DynamoDB Put/Get/Scan bảng đó; Rekognition DetectLabels, DetectModerationLabels)
- EC2: Ubuntu, t3.micro/t2.micro (loại thuộc Free Tier), SG mở 80; 22 chỉ IP của mình (hoặc dùng SSM)
- AWS Budget cảnh báo 5 USD

Quy tắc:
1. Bắt đầu: aws sts get-caller-identity + region, báo mình xác nhận; hỏi region, email Budget, IP.
2. Làm tuần tự S3 → DynamoDB → IAM → EC2 → Budget; mỗi bước nêu lệnh ngắn, chờ mình đồng ý rồi mới chạy.
3. Chỉ đụng tài nguyên eventphoto-*/tag Project=EventPhoto. Không in/lưu khóa. Thiếu quyền thì báo quyền cần cấp, đừng tự nâng quyền.
4. Viết app.py, HTML, requirements.txt, systemd; kiểm thử bằng ảnh thường (không dùng ảnh phản cảm).
5. Cuối: URL web, danh sách tài nguyên + ID, ước tính chi phí/ngày, teardown.sh (chưa chạy).

Bắt đầu bằng quy tắc 1.