#!/bin/bash
# Đóng gói app/ + deploy/eventphoto.service thành base64, nhúng vào user-data.sh → user-data.out
set -euo pipefail
cd "$(dirname "$0")/.."
PAYLOAD=$(tar cz --exclude=__pycache__ app deploy/eventphoto.service | base64 -w0)
sed "s|__PAYLOAD_B64__|$PAYLOAD|" deploy/user-data.sh > deploy/user-data.out
echo "user-data.out: $(wc -c < deploy/user-data.out) bytes (giới hạn 16384)"
