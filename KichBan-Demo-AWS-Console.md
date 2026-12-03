# Kịch bản demo EventPhoto trên giao diện web AWS (không dùng dòng lệnh)

Toàn bộ thao tác dưới đây làm bằng chuột trên AWS Console và trên trang web EventPhoto, trừ *Phần dự phòng* (sửa web tại lớp) cần SSH. Thời lượng khoảng 15–20 phút.

Tên nút ghi theo giao diện tiếng Anh của AWS Console; AWS thỉnh thoảng đổi chữ trên nút nên có thể lệch đôi chút.

## Trước khi demo (làm trước 10 phút)

1. Đăng nhập AWS Console, chọn Region **Asia Pacific (Sydney) ap-southeast-2** ở góc trên bên phải.
2. Mở sẵn các tab trình duyệt sau:

   | Tab | Đường đi trong Console |
   |---|---|
   | Web EventPhoto | https://d1jqz3oy6uhapf.cloudfront.net/ (đăng nhập sẵn một tài khoản thử) |
   | Web `/health` | https://d1jqz3oy6uhapf.cloudfront.net/health |
   | Máy chủ | EC2 ▸ Instances (lọc `Project = EventPhoto`) |
   | Bộ chia tải | EC2 ▸ Load Balancers ▸ `eventphoto-alb` ▸ tab **Resource map** |
   | Sức khỏe máy | EC2 ▸ Target Groups ▸ `eventphoto-tg` ▸ tab **Targets** |
   | Auto Scaling | EC2 ▸ Auto Scaling Groups ▸ `eventphoto-asg` ▸ tab **Activity** |
   | Kho ảnh | S3 ▸ `eventphoto-000029643784` |
   | Dữ liệu | DynamoDB ▸ Tables ▸ `eventphoto-Photos` |

3. Kiểm tra tab **Targets** có đủ **2 máy trạng thái Healthy**. Nếu chưa đủ thì chờ thêm vài phút.
4. Tải sẵn lên web 2–3 ảnh thường (phong cảnh, đồ vật) cho một sự kiện tên `Demo`.

## Phần 1. Giới thiệu kiến trúc (3 phút)

Đi từ ngoài vào trong, mỗi tab nói một câu.

1. **CloudFront ▸ Distributions ▸ E3GI2YIZPEAOG**: tab **Origins** cho thấy nguồn là ALB. Tab **Behaviors** cho thấy *Viewer protocol policy = Redirect HTTP to HTTPS*.
2. **Load Balancers ▸ eventphoto-alb ▸ Resource map**: sơ đồ có sẵn của AWS, hiện listener cổng 80 → target group → 2 máy ở 2 Availability Zone.
3. **Target Groups ▸ eventphoto-tg ▸ Targets**: 2 máy Healthy, cột *Zone* là `ap-southeast-2a` và `ap-southeast-2b`. Tab **Health checks**: đường dẫn `/health`, 15 giây một lần.
4. **Auto Scaling Groups ▸ eventphoto-asg ▸ Details**: Desired 2, Minimum 2, Maximum 3. Tab **Automatic scaling**: chính sách `eventphoto-cpu50`.
5. **EC2 ▸ AMIs**: 2 AMI `eventphoto-ami-...` (bản đang dùng và bản trước).

## Phần 2. Chức năng web và nơi dữ liệu nằm (3 phút)

1. Trên web: tải một ảnh mới, cho xem các nhãn Rekognition gắn.
2. **S3 ▸ bucket ▸ thư mục `original/` và `thumb/`**: tệp vừa tải lên xuất hiện.
3. Bấm vào một tệp ▸ sao chép **Object URL** ▸ dán sang tab mới: báo **AccessDenied**. Giải thích: kho ảnh khóa kín, chỉ xem được qua đường dẫn có chữ ký do web cấp.
4. **DynamoDB ▸ eventphoto-Photos ▸ Explore table items ▸ Run**: thấy dòng của ảnh vừa tải, có `owner`, `event`, `labels`, `status`.
5. **DynamoDB ▸ eventphoto-Users ▸ Explore table items**: cột `password_hash` là chuỗi băm, không có mật khẩu gốc.

## Phần 3. Chia tải (1 phút)

Ở tab `/health`, bấm **F5** 6–8 lần. Dòng trả về đổi qua lại giữa hai tên máy `ip-172-31-...`. Đó là ALB chia lần lượt cho hai máy.

## Phần 4. Bắt đầu tình huống xóa nhầm ảnh (làm sớm vì phải chờ 5 phút)

1. **Ghi lại giờ hiện tại** (ví dụ 14:20:00). Đây là mốc sẽ khôi phục về.
2. Chờ khoảng nửa phút, rồi trên web vào Thư viện, bấm **Xóa** một ảnh của sự kiện `Demo`.
3. Cho xem ảnh đã biến mất khỏi thư viện.

Phần khôi phục làm ở Phần 6 và 7. Trong lúc chờ, chuyển sang Phần 5.

## Phần 5. Mất một máy chủ (4 phút)

1. **EC2 ▸ Instances**: chọn **một** máy có tên `eventphoto-asg` (không chọn máy nào khác trong tài khoản).
2. **Instance state ▸ Terminate (delete) instance ▸ Terminate**.
3. Chuyển ngay sang tab `/health`, bấm F5 liên tục:
   - Trong khoảng 20 giây đầu có thể gặp vài lần lỗi 502 hoặc tải chậm.
   - Sau đó mọi lần đều trả lời, chỉ còn một tên máy.
4. Tab **Target Groups ▸ Targets** (bấm nút làm mới): máy cũ biến mất, một máy mới xuất hiện với trạng thái **Initial**, rồi **Healthy**.
5. Tab **Auto Scaling ▸ Activity**: có 2 dòng mới *Terminating EC2 instance* và *Launching a new EC2 instance*.
6. Sau khoảng 2 phút, F5 ở `/health` lại thấy hai tên máy, trong đó có một tên mới.

Số liệu nhóm đã đo ngày 30/11/2026 để đối chiếu: 6/121 yêu cầu lỗi trong khoảng 20 giây đầu, đủ hai máy sau khoảng 100 giây.

## Phần 6. Khôi phục tệp ảnh trên S3 (1 phút)

1. **S3 ▸ bucket ▸ `thumb/`**: bật công tắc **Show versions**.
2. Tệp vừa xóa hiện 2 dòng: một dòng *Type = Delete marker* (trên cùng) và một dòng là tệp `.jpg` cũ.
3. Tích chọn dòng **Delete marker** ▸ **Delete** ▸ gõ `permanently delete` ▸ **Delete objects**.
4. Làm lại với thư mục `original/`.
5. Tắt **Show versions**: tệp đã trở lại danh sách.

Lưu ý: chỉ xóa dòng **Delete marker**. Xóa nhầm dòng tệp `.jpg` là mất ảnh thật.

## Phần 7. Khôi phục dòng dữ liệu bằng PITR (5 phút, phần lớn là chờ)

Chỉ làm được khi đã qua ít nhất 5 phút kể từ lúc xóa ở Phần 4.

1. **DynamoDB ▸ Tables ▸ eventphoto-Photos ▸ tab Backups**.
2. Mục **Point-in-time recovery (PITR)** ▸ **Restore**.
3. Chọn **Specify date and time**, nhập mốc giờ đã ghi ở Phần 4 (trước lúc xóa).
4. *New table name*: `eventphoto-Photos-restore`. Các mục khác để mặc định ▸ **Restore**.
5. Chờ bảng mới chuyển sang **Active** (lần đo trước mất gần 4 phút). Trong lúc chờ có thể trình bày Phần 8.
6. Mở bảng `eventphoto-Photos-restore` ▸ **Explore table items** ▸ **Scan**, thêm bộ lọc `event` = `Demo` ▸ **Run**.
7. Bấm vào dòng của ảnh đã xóa ▸ bật **JSON view** ▸ sao chép toàn bộ nội dung. Để nguyên công tắc *View DynamoDB JSON* ở cùng một trạng thái cho cả bước này và bước 8.
8. Mở bảng `eventphoto-Photos` ▸ **Explore table items ▸ Create item** ▸ bật **JSON view** ▸ dán nội dung ▸ **Create item**.
9. Quay lại web, mở Thư viện: ảnh đã hiện lại.
10. Dọn dẹp: chọn bảng `eventphoto-Photos-restore` ▸ **Actions ▸ Delete table** ▸ xác nhận. Không xóa nhầm bảng chính (bảng chính có bật chống xóa nên nếu chọn nhầm AWS sẽ từ chối).

## Phần 8. Cho xem cấu hình sao lưu và bảo mật (3 phút, làm trong lúc chờ Phần 7)

| Nội dung | Mở ở đâu | Cái cần chỉ |
|---|---|---|
| Giữ phiên bản cũ của ảnh | S3 ▸ bucket ▸ **Properties** | *Bucket Versioning: Enabled* |
| Tự dọn phiên bản cũ | S3 ▸ bucket ▸ **Management** | Rule `expire-old-versions`, 30 ngày |
| Kho ảnh khóa kín | S3 ▸ bucket ▸ **Permissions** | *Block all public access: On*; Bucket policy `DenyInsecureTransport` |
| Sao lưu liên tục | DynamoDB ▸ bảng ▸ **Backups** | *Point-in-time recovery: On* |
| Chống xóa bảng | DynamoDB ▸ bảng ▸ **Additional settings** | *Deletion protection: On* |
| Ba chặng tường lửa | EC2 ▸ **Security Groups** ▸ `eventphoto-alb-sg`, `eventphoto-sg` ▸ **Inbound rules** | ALB chỉ nhận từ prefix list CloudFront; máy chỉ nhận cổng 80 từ nhóm của ALB |
| Quyền của máy chủ | IAM ▸ **Roles** ▸ `eventphoto-ec2-role` ▸ `eventphoto-minimal` | Chỉ đúng kho ảnh, 2 bảng, 2 hàm Rekognition |
| Không vào thẳng được ALB | Dán địa chỉ DNS của ALB vào trình duyệt | Không tải được (chỉ CloudFront vào được) |
| Cảnh báo | CloudWatch ▸ **Alarms ▸ All alarms** | `eventphoto-unhealthy-hosts`, `eventphoto-alb-5xx` |
| Biểu đồ lưu lượng | Load Balancers ▸ `eventphoto-alb` ▸ **Monitoring** | Số yêu cầu, số máy khỏe (thấy được lúc vừa mất máy) |
| Ngân sách | Billing and Cost Management ▸ **Budgets** | `eventphoto-budget` 5 USD, ngưỡng 80% và 100% |

## Phần tùy chọn. Cập nhật không gián đoạn (6 phút)

Chỉ làm nếu còn thời gian, vì thay xong hai máy mất khoảng 6 phút.

1. **Auto Scaling Groups ▸ eventphoto-asg ▸ tab Instance refresh ▸ Start instance refresh**.
2. *Minimum healthy percentage*: 100, *Maximum healthy percentage*: 150 ▸ **Start**.
3. Trong lúc chạy, F5 ở `/health`: không lần nào lỗi, tên máy đổi dần sang máy mới.
4. Tab **Targets** có lúc hiện 3 máy (thêm máy mới trước, rút máy cũ sau).

## Phần dự phòng. Giáo viên yêu cầu sửa web ngay tại lớp (5–10 phút)

Đây là phần duy nhất cần dòng lệnh, vì máy chủ chưa cài SSM nên phải vào bằng SSH. Mang **laptop của mình** (có thư mục dự án và tệp `eventphoto-key.pem`). Không chép tệp khóa sang máy của trường.

Mã đang chạy nằm trên mỗi máy chủ tại `/opt/eventphoto/app/app.py`, giao diện ở `/opt/eventphoto/app/templates/`. Bản gốc trên laptop là [app/app.py](app/app.py) và [app/templates/](app/templates/).

1. **Mở cổng SSH cho IP của trường**: EC2 ▸ **Security Groups** ▸ `eventphoto-sg` ▸ **Edit inbound rules** ▸ **Add rule**. *Type* = **SSH**, *Source* = **My IP** ▸ **Save rules**. Không xóa các rule đang có.
2. **Lấy IP hai máy**: EC2 ▸ **Instances**, lọc `eventphoto-asg`, chép **Public IPv4 address** của cả hai máy.
3. **Vào máy thứ nhất** (Git Bash, đứng trong thư mục dự án):

   ```bash
   ssh -i eventphoto-key.pem ubuntu@<IP_MÁY_1>
   sudo cp /opt/eventphoto/app/app.py /opt/eventphoto/app/app.py.bak   # sao lưu trước khi sửa
   sudo nano /opt/eventphoto/app/app.py                                # hoặc tệp trong templates/
   sudo systemctl restart eventphoto
   sudo systemctl status eventphoto                                    # phải thấy active (running)
   ```

   Nếu báo lỗi: xem lý do bằng `sudo journalctl -u eventphoto -n 30`. Muốn quay lại bản cũ thì chép `app.py.bak` đè lên `app.py` rồi restart.
4. **Đợi máy thứ nhất Healthy** trong tab **Target Groups ▸ Targets**, rồi mới làm lại bước 3 cho máy thứ hai. Sửa lần lượt để luôn còn một máy phục vụ. Nếu cả hai máy cùng hỏng, Auto Scaling có thể thay máy và phần vừa sửa sẽ mất.
5. **Xem kết quả**: mở web qua CloudFront, bấm **Ctrl+F5**. Nếu mới sửa một máy thì F5 nhiều lần sẽ lúc thấy bản mới, lúc thấy bản cũ.

Nếu không mang được laptop: dùng **EC2 ▸ Instances ▸ chọn máy ▸ Connect ▸ EC2 Instance Connect** để mở cửa sổ dòng lệnh ngay trên trình duyệt. Trước đó phải thêm vào `eventphoto-sg` một rule **SSH** có *Source* là prefix list `com.amazonaws.ap-southeast-2.ec2-instance-connect`. Cách này chưa thử trên hệ thống của nhóm, nên tập trước ở nhà.

Sau buổi học:

- Xóa rule SSH của IP trường trong `eventphoto-sg` (và rule EC2 Instance Connect nếu đã thêm).
- Phần sửa trực tiếp trên máy sẽ mất khi Auto Scaling thay máy. Muốn giữ lâu dài, sửa giống như vậy trong [app/app.py](app/app.py) trên laptop rồi làm theo mục **Phát hành mã mới** trong [README.md](README.md).

## Sau buổi demo

- Hệ thống tốn khoảng 1,8 USD mỗi ngày. Khi không cần nữa, chạy `teardown.sh` để xóa toàn bộ.
- Email cảnh báo `eventphoto-alerts` đang chờ xác nhận: mở thư "AWS Notification - Subscription Confirmation" trong hộp thư hieunm2k6@gmail.com và bấm **Confirm subscription**, nếu không sẽ không nhận được cảnh báo.
