#!/usr/bin/env python3
"""离线迁移既有证书及 ACME 账户；私钥始终只在部署机本地处理。"""
import base64
import json
import os
from pathlib import Path
import sys
import subprocess

os.umask(0o077)
source = Path(sys.argv[1])
target = Path(sys.argv[2])
state = json.loads(source.read_text())['letsencrypt']
account = state['Account']
email = account.get('Email', '')
user_id = email or 'noemail@example.com'
account_dir = target / 'acme/accounts/acme-v02.api.letsencrypt.org' / user_id
(account_dir / 'keys').mkdir(parents=True, mode=0o700, exist_ok=True)
key = base64.b64decode(account['PrivateKey'])
if key.startswith(b'-----BEGIN'):
    pem_key = key
else:
    # OpenSSL 识别 PKCS#1、SEC1、PKCS#8，避免猜测 DER 算法标签。
    pem_key = subprocess.check_output(['openssl', 'pkey', '-inform', 'DER'], input=key)
key_file = account_dir / 'keys' / (user_id + '.key')
if key_file.exists():
    raise SystemExit('目标 ACME 账户已存在，拒绝覆盖')
key_file.write_bytes(pem_key)
(account_dir / 'account.json').write_text(json.dumps({'email': email, 'registration': account['Registration']}, indent=2) + '\n')
certificates = target / 'acme/certificates'
certificates.mkdir(parents=True, mode=0o700, exist_ok=True)
for cert in state['Certificates']:
    domain = cert['domain']['main']
    if '/' in domain or '*' in domain:
        raise SystemExit('仅支持普通单域名证书')
    for ext, field in [('crt', 'certificate'), ('key', 'key')]:
        dest = certificates / (domain + '.' + ext)
        if dest.exists():
            raise SystemExit('目标证书已存在，拒绝覆盖')
        dest.write_bytes(base64.b64decode(cert[field]))
    # Traefik 不保存签发资源 URL；lego 后续 renew 会创建新订单。
    (certificates / (domain + '.json')).write_text(json.dumps({'domain': domain, 'certUrl': '', 'certStableUrl': ''}) + '\n')
for path in (target / 'acme').rglob('*'):
    path.chmod(0o700 if path.is_dir() else 0o600)
(target / 'acme/.needs-lego-migration').touch(mode=0o600)
print('已离线导入现有证书和 ACME 账户，未输出任何私钥。')
