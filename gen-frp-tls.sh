#!/bin/sh
# 生成 frps 自签 TLS 证书：frpc 用固定 CA 校验 frps 身份（transport.tls.force = true）。
#
# 用法： ./gen-frp-tls.sh [输出目录] [证书 CN]
#   ./gen-frp-tls.sh ./.volumes/frp-tls relay.example.com
#
# 产物：
#   ca.crt / ca.key        —— CA（ca.key 只用于签发，可离线保存）
#   frps.crt / frps.key    —— frps 服务端证书，SAN 含 CN 与 127.0.0.1
#
# 下发 frpc 时需要：ca.crt（配 transport.tls.trustedCaFile 或 useSystemCa）。
# 若 relay 的 443 由正规反代终结，改为让 frpc 用 useSystemCa=true 即可，无需本脚本。
set -eu

OUT=${1:-./.volumes/frp-tls}
CN=${2:-relay.example.com}

mkdir -p "$OUT"

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$OUT/ca.key" -out "$OUT/ca.crt" -days 3650 \
  -subj "/CN=frp-relay-ca"

openssl req -newkey rsa:2048 -nodes \
  -keyout "$OUT/frps.key" -out "$OUT/frps.csr" \
  -subj "/CN=$CN"

cat > "$OUT/san.cnf" <<EOF
subjectAltName=DNS:$CN,IP:127.0.0.1
EOF

openssl x509 -req -in "$OUT/frps.csr" \
  -CA "$OUT/ca.crt" -CAkey "$OUT/ca.key" -CAcreateserial \
  -out "$OUT/frps.crt" -days 3650 -extfile "$OUT/san.cnf"

rm -f "$OUT/frps.csr" "$OUT/san.cnf"
chmod 600 "$OUT/ca.key" "$OUT/frps.key"

echo "证书已生成到 $OUT"
echo "  frps.crt / frps.key —— 挂载给 frps 容器（/etc/frp/tls/）"
echo "  ca.crt              —— 下发给 frpc（transport.tls.trustedCaFile）"