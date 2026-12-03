import hmac
import io
import os
import re
import secrets
import socket
import time
import uuid
from datetime import datetime, timezone
from functools import wraps

import boto3
from boto3.dynamodb.conditions import Attr
from botocore.config import Config
from botocore.exceptions import ClientError
from flask import (
    Flask,
    abort,
    flash,
    g,
    redirect,
    render_template,
    request,
    session,
    url_for,
)
from PIL import Image, UnidentifiedImageError
from werkzeug.security import check_password_hash, generate_password_hash

REGION = os.environ.get("AWS_REGION", "ap-southeast-2")
BUCKET = os.environ["PHOTO_BUCKET"]
TABLE = os.environ["PHOTO_TABLE"]
USERS_TABLE = os.environ["USERS_TABLE"]
MAX_BYTES = 5 * 1024 * 1024
ALLOWED = {"jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png"}
PRESIGN_SECONDS = 600
LABEL_MIN_CONFIDENCE = 80
USERNAME_RE = re.compile(r"^[a-z0-9_.]{3,30}$")
PASSWORD_MIN = 6
LOGIN_MAX_FAILS = 5
LOGIN_LOCK_SECONDS = 15 * 60
HOSTNAME = socket.gethostname()  # cho biết máy nào sau cân bằng tải đã trả lời /health

STATUS_DONE = "HOÀN_TẤT"
STATUS_BLOCKED = "BỊ_CHẶN"

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_BYTES
app.config["SESSION_COOKIE_SAMESITE"] = "Lax"
app.config["SESSION_COOKIE_SECURE"] = True  # người dùng chỉ vào qua CloudFront (HTTPS)
app.secret_key = os.environ["FLASK_SECRET"]  # cố định, dùng chung cho mọi worker

s3 = boto3.client(
    "s3",
    region_name=REGION,
    # SigV4 + virtual-host để presigned URL trỏ thẳng endpoint vùng, tránh S3 trả 307
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)
rekognition = boto3.client("rekognition", region_name=REGION)
dynamodb = boto3.resource("dynamodb", region_name=REGION)
table = dynamodb.Table(TABLE)
users = dynamodb.Table(USERS_TABLE)


def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def presign(key):
    return s3.generate_presigned_url(
        "get_object", Params={"Bucket": BUCKET, "Key": key}, ExpiresIn=PRESIGN_SECONDS
    )


# ---------- đăng nhập ----------


def login_required(view):
    @wraps(view)
    def wrapped(*args, **kwargs):
        if not g.user:
            return redirect(url_for("login", next=request.path))
        return view(*args, **kwargs)

    return wrapped


@app.before_request
def load_user():
    g.user = session.get("user")


def csrf_token():
    if "csrf" not in session:
        session["csrf"] = secrets.token_urlsafe(32)
    return session["csrf"]


app.jinja_env.globals["csrf_token"] = csrf_token


@app.before_request
def check_csrf():
    # mọi form POST phải kèm token khớp với phiên
    if request.method == "POST":
        sent = request.form.get("csrf_token", "")
        if not sent or not hmac.compare_digest(sent, session.get("csrf", "")):
            abort(400, "Phiên làm việc đã hết hạn, hãy tải lại trang rồi thử lại.")


@app.after_request
def security_headers(resp):
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["X-Frame-Options"] = "DENY"
    resp.headers["Referrer-Policy"] = "same-origin"  # không lộ presigned URL qua Referer
    resp.headers["Cache-Control"] = "no-store"
    return resp


def record_failed_login(username, now):
    # đếm trong DynamoDB (ADD nguyên tử) để mọi máy sau cân bằng tải dùng chung bộ đếm
    fails = users.update_item(
        Key={"username": username},
        UpdateExpression="ADD failed_logins :one",
        ExpressionAttributeValues={":one": 1},
        ReturnValues="UPDATED_NEW",
    )["Attributes"]["failed_logins"]
    if fails >= LOGIN_MAX_FAILS:
        users.update_item(
            Key={"username": username},
            UpdateExpression="SET locked_until = :t REMOVE failed_logins",
            ExpressionAttributeValues={":t": now + LOGIN_LOCK_SECONDS},
        )


def safe_next(target):
    # chỉ cho chuyển hướng nội bộ
    if target and target.startswith("/") and not target.startswith("//"):
        return target
    return url_for("index")


@app.route("/register", methods=["GET", "POST"])
def register():
    if request.method == "GET":
        return render_template("register.html")
    username = request.form.get("username", "").strip().lower()
    password = request.form.get("password", "")
    if not USERNAME_RE.match(username):
        flash("Tên đăng nhập 3-30 ký tự, chỉ gồm a-z, 0-9, dấu chấm, gạch dưới.", "error")
        return render_template("register.html"), 400
    if len(password) < PASSWORD_MIN:
        flash(f"Mật khẩu tối thiểu {PASSWORD_MIN} ký tự.", "error")
        return render_template("register.html"), 400
    try:
        users.put_item(
            Item={
                "username": username,
                "password_hash": generate_password_hash(password),
                "created_at": now_iso(),
            },
            ConditionExpression="attribute_not_exists(username)",
        )
    except ClientError as e:
        if e.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        flash("Tên đăng nhập đã tồn tại.", "error")
        return render_template("register.html"), 409
    session.clear()
    session["user"] = username
    flash(f"Đã tạo tài khoản {username}.", "ok")
    return redirect(url_for("index"))


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "GET":
        return render_template("login.html", next=request.args.get("next", ""))
    username = request.form.get("username", "").strip().lower()
    password = request.form.get("password", "")
    user = users.get_item(Key={"username": username}).get("Item")
    now = int(time.time())
    next_url = request.form.get("next", "")
    if user and int(user.get("locked_until", 0)) > now:
        flash("Tài khoản tạm khóa 15 phút do đăng nhập sai nhiều lần.", "error")
        return render_template("login.html", next=next_url), 429
    if not user or not check_password_hash(user["password_hash"], password):
        if user:
            record_failed_login(username, now)
        flash("Sai tên đăng nhập hoặc mật khẩu.", "error")
        return render_template("login.html", next=next_url), 401
    if "failed_logins" in user or "locked_until" in user:
        users.update_item(
            Key={"username": username}, UpdateExpression="REMOVE failed_logins, locked_until"
        )
    session.clear()
    session["user"] = username
    return redirect(safe_next(request.form.get("next")))


@app.post("/logout")
def logout():
    session.clear()
    return redirect(url_for("login"))


# ---------- ảnh ----------


@app.errorhandler(413)
def too_large(_):
    flash("Ảnh vượt quá 5MB.", "error")
    return redirect(url_for("index")), 303


@app.get("/")
@login_required
def index():
    return render_template("index.html")


@app.post("/upload")
@login_required
def upload():
    event = request.form.get("event", "").strip()
    file = request.files.get("photo")
    if not event or not file or not file.filename:
        flash("Cần chọn ảnh và nhập tên sự kiện.", "error")
        return redirect(url_for("index"))

    ext = file.filename.rsplit(".", 1)[-1].lower() if "." in file.filename else ""
    if ext not in ALLOWED:
        flash("Chỉ nhận ảnh JPG hoặc PNG.", "error")
        return redirect(url_for("index"))

    data = file.read()
    if len(data) > MAX_BYTES:
        return too_large(None)
    try:
        with Image.open(io.BytesIO(data)) as probe:
            probe.verify()
    except (UnidentifiedImageError, OSError):
        flash("Tệp không phải ảnh hợp lệ.", "error")
        return redirect(url_for("index"))

    photo_id = str(uuid.uuid4())
    item = {
        "photo_id": photo_id,
        "owner": g.user,
        "event": event,
        "filename": file.filename,
        "created_at": now_iso(),
    }

    moderation = rekognition.detect_moderation_labels(Image={"Bytes": data})
    flagged = [m["Name"] for m in moderation.get("ModerationLabels", [])]
    if flagged:
        item.update(status=STATUS_BLOCKED, moderation_labels=flagged)
        table.put_item(Item=item)
        flash("Ảnh bị từ chối vì chứa nội dung nhạy cảm.", "error")
        return redirect(url_for("index")), 303

    detected = rekognition.detect_labels(
        Image={"Bytes": data}, MinConfidence=LABEL_MIN_CONFIDENCE
    )
    labels = [l["Name"] for l in detected.get("Labels", [])]

    thumb_buf = io.BytesIO()
    with Image.open(io.BytesIO(data)) as img:
        img = img.convert("RGB")
        img.thumbnail((300, 300))
        img.save(thumb_buf, format="JPEG", quality=85)
    thumb_buf.seek(0)

    original_key = f"original/{photo_id}.{ext}"
    thumb_key = f"thumb/{photo_id}.jpg"
    s3.put_object(Bucket=BUCKET, Key=original_key, Body=data, ContentType=ALLOWED[ext])
    s3.put_object(Bucket=BUCKET, Key=thumb_key, Body=thumb_buf, ContentType="image/jpeg")

    item.update(
        status=STATUS_DONE,
        labels=labels,
        original_key=original_key,
        thumb_key=thumb_key,
    )
    table.put_item(Item=item)
    flash("Đã tải lên. Nhãn: " + (", ".join(labels) or "không có"), "ok")
    return redirect(url_for("gallery", event=event))


@app.get("/gallery")
@login_required
def gallery():
    event = request.args.get("event", "").strip()
    label = request.args.get("label", "").strip()

    # mỗi người chỉ thấy ảnh của mình
    cond = Attr("status").eq(STATUS_DONE) & Attr("owner").eq(g.user)
    if event:
        cond = cond & Attr("event").eq(event)
    if label:
        cond = cond & Attr("labels").contains(label)

    items = []
    kwargs = {"FilterExpression": cond}
    while True:
        page = table.scan(**kwargs)
        items.extend(page.get("Items", []))
        if "LastEvaluatedKey" not in page:
            break
        kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    items.sort(key=lambda i: i.get("created_at", ""), reverse=True)
    for it in items:
        it["thumb_url"] = presign(it["thumb_key"])
        it["original_url"] = presign(it["original_key"])

    return render_template("gallery.html", items=items, event=event, label=label)


@app.post("/delete/<photo_id>")
@login_required
def delete(photo_id):
    item = table.get_item(Key={"photo_id": photo_id}).get("Item")
    if not item:
        flash("Không tìm thấy ảnh.", "error")
    elif item.get("owner") != g.user:
        abort(403)
    else:
        keys = [k for k in (item.get("original_key"), item.get("thumb_key")) if k]
        if keys:
            s3.delete_objects(Bucket=BUCKET, Delete={"Objects": [{"Key": k} for k in keys]})
        table.delete_item(Key={"photo_id": photo_id})
        flash("Đã xóa ảnh.", "ok")
    # giữ nguyên bộ lọc đang xem
    return redirect(
        url_for("gallery", event=request.form.get("event", ""), label=request.form.get("label", ""))
    )


@app.get("/health")
def health():
    return f"ok {HOSTNAME}"
