# 验证码识别 sidecar（ddddocr ONNX）
# App 侧用 CoreML/质心模板，服务端用 ddddocr 原生 Python 包（同一模型）。
# 只在 cookie 过期重登时被调用，负载极低。
from fastapi import FastAPI
from pydantic import BaseModel
import base64
import ddddocr

app = FastAPI()
ocr = ddddocr.DdddOcr(show_ad=False)


class OcrRequest(BaseModel):
    image: str  # base64 编码的验证码图片


@app.post("/ocr")
def recognize(req: OcrRequest):
    img = base64.b64decode(req.image)
    text = ocr.classification(img)
    return {"text": text or ""}


@app.get("/health")
def health():
    return {"ok": True}
