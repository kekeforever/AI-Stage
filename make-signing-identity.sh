#!/bin/bash
# Create a stable local code-signing identity named "AI Stage Local".
# Later ./build-app.sh builds keep the same signature, so the Accessibility
# grant survives reinstalls. The private key stays in the login keychain.
set -euo pipefail

NAME="AI Stage Local"
DAYS=3650

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "这个脚本只能在 macOS 上创建登录钥匙串里的签名身份。" >&2
  exit 1
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -F "\"${NAME}\"" >/dev/null; then
  echo "已经有代码签名身份「${NAME}」。直接运行 ./build-app.sh 就会用它。"
  exit 0
fi

KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
if [[ ! -f "$KEYCHAIN" ]]; then
  KEYCHAIN="${HOME}/Library/Keychains/login.keychain"
fi

WORKDIR="$(mktemp -d)"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

cat > "${WORKDIR}/cert.conf" <<EOF
[ req ]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no
[ req_dn ]
CN = ${NAME}
[ codesign_ext ]
basicConstraints = CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${WORKDIR}/key.pem" \
  -out "${WORKDIR}/cert.pem" \
  -days "$DAYS" \
  -config "${WORKDIR}/cert.conf"

PASS="$(openssl rand -hex 16)"
openssl pkcs12 -export \
  -inkey "${WORKDIR}/key.pem" \
  -in "${WORKDIR}/cert.pem" \
  -out "${WORKDIR}/cert.p12" \
  -name "$NAME" \
  -passout "pass:${PASS}"

security import "${WORKDIR}/cert.p12" \
  -k "$KEYCHAIN" \
  -f pkcs12 \
  -P "$PASS" \
  -T /usr/bin/codesign \
  -T /usr/bin/security

# Trust this certificate for code signing only. macOS may ask you to allow the change.
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "${WORKDIR}/cert.pem"

if security find-identity -v -p codesigning 2>/dev/null | grep -F "\"${NAME}\"" >/dev/null; then
  echo "已创建「${NAME}」。接下来运行 ./build-app.sh。"
  echo "第一次用它签名安装后，在辅助功能里允许一次 AI Stage。之后同一把身份重新编译，授权会留下来。"
  echo "第一次 codesign 时钥匙串如果询问登录密码，选择始终允许。"
else
  echo "证书已导入登录钥匙串，但系统还没把它当成代码签名身份。" >&2
  echo "请打开「钥匙串访问」，找到「${NAME}」，把「代码签名」设为始终信任，然后再运行 ./build-app.sh。" >&2
  exit 1
fi
