"""续期健康检查只读取时间戳，不读取或打印凭据。"""
import pathlib
import time

last_success = int(pathlib.Path('/acme/last-success').read_text())
raise SystemExit(0 if time.time() - last_success < 36 * 3600 else 1)
