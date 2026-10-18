"""生成持久化 ECH 密钥，并只更新本服务拥有的 Cloudflare DNS 记录。"""
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import urllib.error
import urllib.parse
import urllib.request

os.umask(0o077)
domain = os.environ['DOMAIN']
public_name = os.environ['ECH_PUBLIC_NAME']
port = int(os.environ.get('HTTPS_PORT', '1896'))
for name in (domain, public_name):
    if not re.fullmatch(r'[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?', name):
        raise SystemExit('域名格式无效')
if domain == public_name or not 1 <= port <= 65535:
    raise SystemExit('ECH 外层名必须与实际域名不同，端口必须有效')
root = Path('/ech')
current = root / 'current.pem'
if not current.exists():
    subprocess.run(['openssl', 'ech', '-public_name', public_name,
                    '-out', str(root / 'current.next')], check=True)
    (root / 'current.next').replace(current)
if not (root / 'previous.pem').exists():
    shutil.copyfile(current, root / 'previous.pem')
for path in root.glob('*.pem'):
    path.chmod(0o600)
match = re.search(r'-----BEGIN ECHCONFIG-----\s*(.*?)\s*-----END ECHCONFIG-----',
                  current.read_text(), re.S)
if match is None:
    raise SystemExit('未找到公开 ECHConfigList')
config = ''.join(match.group(1).split())
base64.b64decode(config, validate=True)
(root / 'config.b64').write_text(config + '\n')
if os.environ.get('ECH_PUBLISH', '1') == '0':
    print('ECH 密钥和公开配置已准备，尚未发布 DNS。')
    raise SystemExit(0)

token = Path(os.environ['CF_DNS_API_TOKEN_FILE']).read_text().strip()
def api(method, path, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request('https://api.cloudflare.com/client/v4' + path,
                                 data=data, method=method,
                                 headers={'Authorization': 'Bearer ' + token,
                                          'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=30) as response:
            result = json.load(response)
    except urllib.error.HTTPError as error:
        # 仅输出 HTTP 状态，避免响应回显凭据。
        raise RuntimeError(f'Cloudflare API HTTP {error.code}') from None
    if not result.get('success'):
        raise RuntimeError('Cloudflare DNS 操作未成功')
    return result['result']

zone = None
labels = domain.split('.')
for offset in range(len(labels) - 1):
    matches = api('GET', '/zones?' + urllib.parse.urlencode({'name': '.'.join(labels[offset:])}))
    if matches:
        zone = matches[0]
        break
if zone is None or not public_name.endswith('.' + zone['name']):
    raise SystemExit('未找到涵盖两个域名的已授权 zone')
records_path = '/zones/' + zone['id'] + '/dns_records'
comment = 'Guardian NGINX ECH'
def records(name, kind=None):
    query = {'name': name}
    if kind:
        query['type'] = kind
    return api('GET', records_path + '?' + urllib.parse.urlencode(query))

outer_records = records(public_name)
if not outer_records:
    api('POST', records_path, {'type': 'CNAME', 'name': public_name, 'content': domain,
                              'ttl': 300, 'proxied': False, 'comment': comment})
elif not any(r['type'] in ('A', 'AAAA', 'CNAME') for r in outer_records):
    raise SystemExit('公开外层名已有其他记录，请先核对解析')

# 非标准端口按 RFC 9460 同时发布带端口前缀的 HTTPS 记录。
names = [domain] if port == 443 else [domain, f'_{port}._https.{domain}']
for name in names:
    existing = records(name, 'HTTPS')
    if any(r.get('comment') != comment for r in existing) or len(existing) > 1:
        raise SystemExit('存在其他维护者的 HTTPS 记录，拒绝覆盖：' + name)
    value = f'alpn="h2,http/1.1" ech="{config}"'
    if port != 443:
        value += f' port="{port}"'
    payload = {'type': 'HTTPS', 'name': name, 'ttl': 300, 'comment': comment,
               'data': {'priority': 1, 'target': '.', 'value': value}}
    if existing:
        if existing[0].get('data') != payload['data']:
            api('PUT', records_path + '/' + existing[0]['id'], payload)
    else:
        api('POST', records_path, payload)
print(f'ECH DNS 已同步：{domain}，公开外层名 {public_name}，端口 {port}。')
