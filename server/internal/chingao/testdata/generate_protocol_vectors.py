#!/usr/bin/env python3
"""使用用户提供的 Python 签名参考与 PyCryptodome 生成离线请求向量。

用法：python3 generate_protocol_vectors.py /path/to/cg-api
仅生成合成身份数据，不发网络请求。Go 单测读取生成的 JSON，不依赖 Python。
"""
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import struct
import sys
from urllib.parse import quote, urlencode

from Crypto.Cipher import AES
from Crypto.Util.Padding import pad

reference_dir = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("provided_sign", reference_dir / "sign.py")
reference = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reference)

base_time = 1791987078000
iv = bytes(range(16))
material = b"0123456789abcdef0123456789abcdef"
secret = base64.b64encode(struct.pack(">I", 52) + iv + AES.new(reference.KEY, AES.MODE_CBC, iv).encrypt(material)).decode()
ua = "cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)"
app_key = "azk3t4jrcfm5772t"
username, password, sport_id = "fixture-student", "fixture-password", "fixture-run"
account = {"token": f"p0.p1.p2.{secret}.{base_time + 3600000}", "info": {"uid": "a+b c/中文", "xh": username, "xm": "离线测试", "xb": "2"}}
payload = json.dumps({"sportId": sport_id, "name": "离线测试+空 格", "coordinate": [{"t": base_time, "a": 30.55, "o": 104.0}], "activeTime": "00:16:34", "odometer": "3.04"}, ensure_ascii=False, separators=(",", ":"))
samples = "[9.80665,11.2345,0.1,4.987654]"

def ecb(text, key):
    return base64.b64encode(AES.new(key.encode(), AES.MODE_ECB).encrypt(pad(text.encode(), 16))).decode()

requests = []
def add(name, method, path, response, query=None, form=None, status=200, legacy_secret=None, multipart=False, sign_query=False, v1_value=None):
    timestamp = base_time + 17 * len(requests)
    query_string = urlencode(sorted((query or {}).items()), quote_via=quote)
    form = dict(form or {})
    headers = {"User-Agent": ua}
    prefix = "/cgapp" if name == "school" else "/cgapp-server"
    if legacy_secret:
        business = "".join(k + v for k, v in sorted((query or form).items()))
        sign = hashlib.md5((legacy_secret + path + business + str(timestamp) + " " + legacy_secret).encode()).hexdigest()
        extra = {"app_key": "cgsoft" if name == "school" else app_key, "timestamp": str(timestamp), "sign": sign}
        if name == "school":
            query_string = urlencode(sorted({**query, **extra}.items()), quote_via=quote)
            # 官方 m4440 头组装同样给学校发现带 v1/client（首次安装 SECRET 为空 → client 空串）。
            headers.update({"App-Key": "cgsoft", "Timestamp": str(timestamp), "Sign": sign, "V1": hashlib.md5(str(timestamp).encode()).hexdigest(), "Client": ""})
        else:
            form.update(extra)
            headers.update({"App-Key": app_key, "Timestamp": str(timestamp), "Sign": sign, "V1": hashlib.md5(str(timestamp).encode()).hexdigest(), "Client": ""})
    else:
        # 参考 compute_sign 直接拼接 query 值；POST 表单按 API.md 用明文值，先将 + 变为空格。
        if sign_query:
            signing_query = query_string
        elif method == "GET":
            signing_query = query_string
        else:
            signing_query = "&".join(k + "=" + v.replace("+", " ") for k, v in sorted(form.items()))
        signed = reference.compute_sign(secret, path + ("?" + signing_query if signing_query else ""), timestamp * 1000)
        # 官方 DeviceUtils.m4593：client 明文为全字符串 {"heap":"0","root":"0","t":"毫秒"}；
        # v1 在保存序列期间 = MD5(key_v1=里程字符串)，其余请求 = MD5(毫秒时间戳)。
        client_plain = '{"heap":"0","root":"0","t":"' + str(timestamp) + '"}'
        v1_plain = v1_value if v1_value is not None else str(timestamp)
        headers.update({"App-Key": app_key, "Cgauthorization": "p0.p1.p2", "Timestamp": signed["timestamp"], "Sign": signed["sign"], "V1": hashlib.md5(v1_plain.encode()).hexdigest(), "Client": ecb(client_plain, secret[:16])})
    body = urlencode(sorted(form.items())) if method == "POST" and not multipart else ""
    if method == "POST" and not multipart:
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    requests.append({"name": name, "timestamp_ms": timestamp, "method": method, "path": prefix + path, "query": query_string, "body": body, "headers": headers, "multipart": multipart, "http_status": status, "response": json.dumps({"code": 200, "data": response, "message": "OK"}, ensure_ascii=False, separators=(",", ":"))})

add("school", "GET", "/api/school", [{"code": "SCU", "provinceCode": 51, "randomCode": "22"}], query={"page": "-1"}, legacy_secret="6d3121b650e42855976d0f70dd2048e4")
add("login", "POST", "/api/f/v6/login", account, form={"username": username, "password": ecb(password, "6d3121b650e42855"), "version": "3.0.1", "userAgent": ua, "provinceCode": "51", "randomCode": "22"}, legacy_secret="262b6c001ea05beceb9d560be1dbf14f")
add("fields", "GET", "/api/l/v6/sporttype", [], query={"gender": "2", "uid": account["info"]["uid"]})
add("time", "GET", "/api/l/v6.1/sporttype/inSportTime", "1", query={"sportTypeId": "24"})
add("sport_id", "GET", "/api/l/v7/sportsId", sport_id)
add("records", "GET", "/api/l/v7/sportlist", [], query={"type": "1", "xh": username})
add("total", "GET", "/api/l/v6/termSportTotal", {}, query={"xh": username})
add("detail", "GET", "/api/l/v7/sport/detail", {}, query={"sportId": sport_id, "term": "2026/2027 秋 +1"})
add("prejudge","POST","/api/l/v6.1/prejudgment",[],form={"jsonsports":ecb(payload,secret[:16])})
# 保存序列期间官方 v1 = MD5(里程字符串)（UploadJsonSports.build 置入 key_v1）。
add("save","POST","/api/l/v7/savesports",[],form={"jsonsports":ecb(payload,secret[:16])},v1_value="3.04")
sensor_query = {"sensorZipFile": sport_id + ".txt", "sportId": sport_id}
add("sensor_zip","POST","/api/l/v7/upload/sensorZipFile","-1",query=sensor_query,multipart=True,sign_query=True)
add("sensor_zip_failure","POST","/api/l/v7/upload/sensorZipFile",None,query=sensor_query,multipart=True,sign_query=True,status=500)
add("sensor_form","POST","/api/l/v7/upload/sensorFile",{},form={"sensorFile":ecb(samples,secret[:16]),"sportId":sport_id})
result = {"provenance": "Python sign.py + seg1.py 与 PyCryptodome AES 独立生成；全部身份及 secret 为合成数据。", "reference_sha256": {n:hashlib.sha256((reference_dir/n).read_bytes()).hexdigest() for n in ["sign.py","seg1.py"]}, "username": username, "password": password, "payload": payload, "samples": samples, "sport_id": sport_id, "requests": requests}
out=Path(__file__).with_name("protocol-vectors.json")
out.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
print(f"生成 {len(requests)} 个离线请求向量：{out.name}")
