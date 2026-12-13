#!/usr/bin/env python3
# ┌──────────────────────────────────────────────────────────────────┐
# │ gemini_mock.py — 本地假 Gemini 服务（仅开发验证用，不打进 App）       │
# │                                                                  │
# │   python3 gemini_mock.py [--port 18731]                           │
# │   App 里把 设置 › 云端 › 自定义中转 设为 http://127.0.0.1:<port>      │
# │   （或 defaults ax.cloudEndpoint），Key 随便填（例如 AIzaMOCK…）       │
# │                                                                  │
# │ 形态照抄 AXGemini/CLAUDE.md「API 形态」：                            │
# │   GET  /v1beta/models/<id>                 验证 Key                 │
# │   POST /v1beta/interactions                整段识别（steps/content/  │
# │        text/annotations word_info/usage）                           │
# │   POST /upload/v1beta/files → X-Goog-Upload-URL → POST 该地址        │
# │   DELETE /v1beta/files/<id>                                        │
# │   WS   /ws/google.ai.generativelanguage.v1beta.GenerativeService.   │
# │        BidiGenerateContent  setupComplete → interim / input         │
# │        transcription → usageMetadata → turnComplete                 │
# │                                                                  │
# │ 行为开关：GET /__mock?mode=ok|402|400|429|region|500 &delay=秒        │
# │   mode 影响 interactions 与 Live；delay 让 GET models 慢一点          │
# │   （用来截「正在测试连接」）。GET /__mock/log 看请求记录。             │
# │ 识别文字：按音频时长挑内置示例的原文（示例语音是 say 生成的，原文已知）。 │
# └──────────────────────────────────────────────────────────────────┘
import argparse, base64, hashlib, json, struct, threading, time, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

STATE = {"mode": "ok", "delay": 0.0, "log": []}
UPLOADS = {}

# ─── 内置原文：(时长秒, 文字, 说话人轮换) ────────────────────────────
TEXTS = [
    (6.96, "今天天气很好，我们一起去公园散步吧。语音识别技术正在快速发展。", False),
    (11.0, "And so, my fellow Americans, ask not what your country can do for you, ask what you can do for your country.", False),
    (13.6, "Meet the new WhisperAX for Mac. Press one key and it starts writing down what you say, right on your own computer. When you stop, it cleans up the full text, adds timestamps, and lets you export subtitles in seconds.", False),
    (16.6, "各位听众早上好，欢迎收听今天的新闻简报。国家气象中心预计，本周末北方大部分地区将迎来明显降温，最低气温可能下降八到十摄氏度，请注意添衣保暖。", False),
    (31.2, "我们下周 review 一下 roadmap，然后把 iOS 的 release notes 先发给 QA。另外 Android 那边的 crash rate 还是有点高，麻烦 Kevin 这周拉个 meeting，跟 backend 一起看一下 log。如果 hotfix 来得及的话，我们争取周五之前在 TestFlight 上发一个新的 build，下周一开始灰度。最后提醒一下，下周三的 all hands 记得提前准备好 slides。", False),
    (57.2, "好，我们开始吧。今天主要过一下新版本的上线计划。客户端这边下周三提测，服务端接口已经全部联调完了。设计这边还差 iPad 横屏的几张稿子，这周五之前能补齐。那上线时间先定在月底，如果提测顺利的话，可以提前两三天。灰度我建议先开百分之十，观察两天的崩溃率和留存，再决定要不要全量。同意。另外新功能的引导页文案，我会在下周一之前发给大家过一遍。好的，那回归测试的用例谁来整理？我来吧，我周二之前把用例整理好，放到共享文档里。行，大家有问题的话会后在群里同步，今天就先到这里，谢谢大家。", True),
]


def pick_text(seconds):
    best = min(TEXTS, key=lambda t: abs(t[0] - seconds))
    if abs(best[0] - seconds) > max(3.0, seconds * 0.15):
        return "（mock）这是一段 %.1f 秒音频的模拟识别结果。" % seconds, False
    return best[1], best[2]


def sentences(text):
    out, cur = [], ""
    for ch in text:
        cur += ch
        if ch in "。？！.?!":
            out.append(cur); cur = ""
    if cur.strip(): out.append(cur)
    return out


def words_for(text, seconds, speakers):
    """把文字切成「词」（中文按 2 字、英文按空格），按字节偏移 + 均分时间造 word_info。"""
    parts = sentences(text)
    total = max(len(text), 1)
    notes, pos_chars, byte_pos = [], 0, 0
    for si, sent in enumerate(parts):
        speaker = "spk:%d" % (si % 3) if speakers else "spk:0"
        tokens, buf = [], ""
        for ch in sent:
            buf += ch
            if ch == " " or (ord(ch) > 0x2E80 and len(buf.strip()) >= 2) or ch in "，。？！,.?!":
                tokens.append(buf); buf = ""
        if buf: tokens.append(buf)
        for tok in tokens:
            b = len(tok.encode("utf-8"))
            start = seconds * pos_chars / total
            pos_chars += len(tok)
            end = seconds * pos_chars / total
            if tok.strip():
                notes.append({"type": "word_info", "text": tok.strip(), "speaker": speaker,
                              "language_code": "cmn-Hans-CN" if any(ord(c) > 0x2E80 for c in tok) else "en-US",
                              "start_offset": "%.3fs" % start, "end_offset": "%.3fs" % end,
                              "start_index": byte_pos, "end_index": byte_pos + b})
            byte_pos += b
    return notes


def wav_seconds(raw):
    # 16 kHz mono 16-bit WAV：数据长度 / 32000
    return max(len(raw) - 44, 0) / 32000.0


# ─── 错误体 ────────────────────────────────────────────────────────

def error_for(mode):
    if mode == "402":
        return 402, {"error": {"code": "payment_required", "message": "Your prepayment credits are depleted. Please add credits in AI Studio."}}
    if mode == "400":
        return 400, [{"error": {"code": 400, "message": "API key not valid. Please pass a valid API key.", "status": "INVALID_ARGUMENT",
                                "details": [{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "API_KEY_INVALID"}]}}]
    if mode == "429":
        return 429, {"error": {"code": 429, "message": "Resource has been exhausted (e.g. check quota).", "status": "RESOURCE_EXHAUSTED",
                               "details": [{"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "3s"}]}}
    if mode == "region":
        return 400, {"error": {"code": 400, "message": "User location is not supported for the API use.", "status": "FAILED_PRECONDITION"}}
    if mode == "500":
        return 500, {"error": {"code": 500, "message": "Internal error", "status": "INTERNAL"}}
    return None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def record(self, note=""):
        STATE["log"].append("%s %s %s %s" % (time.strftime("%H:%M:%S"), self.command, self.path.split("?")[0], note))
        STATE["log"][:] = STATE["log"][-200:]

    def reply(self, status, body, headers=None):
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def keyed(self):
        return bool(self.headers.get("x-goog-api-key"))

    # ─── GET ───────────────────────────────────────────────────────

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/__mock":
            q = parse_qs(url.query)
            if "mode" in q: STATE["mode"] = q["mode"][0]
            if "delay" in q: STATE["delay"] = float(q["delay"][0])
            return self.reply(200, {"mode": STATE["mode"], "delay": STATE["delay"]})
        if url.path == "/__mock/log":
            return self.reply(200, STATE["log"])
        if self.headers.get("Upgrade", "").lower() == "websocket":
            return self.websocket()
        if url.path.startswith("/v1beta/models/"):
            self.record("validate")
            time.sleep(STATE["delay"])
            if not self.keyed() or STATE["mode"] in ("400", "region"):
                status, err = error_for(STATE["mode"] if STATE["mode"] in ("400", "region") else "400")
                return self.reply(status, err)
            name = url.path.split("/v1beta/")[1]
            return self.reply(200, {"name": name, "displayName": name, "supportedGenerationMethods": ["createInteraction"]})
        self.reply(404, {"error": {"code": 404, "message": "not found", "status": "NOT_FOUND"}})

    def do_DELETE(self):
        self.record()
        self.reply(200, {})

    # ─── POST ──────────────────────────────────────────────────────

    def do_POST(self):
        url = urlparse(self.path)
        raw = self.body()
        if url.path == "/upload/v1beta/files":
            sid = uuid.uuid4().hex[:12]
            host = self.headers.get("Host")
            self.record("upload start")
            return self.reply(200, {}, {"X-Goog-Upload-URL": "http://%s/upload/session/%s" % (host, sid)})
        if url.path.startswith("/upload/session/"):
            fid = "files/mock" + url.path.rsplit("/", 1)[1]
            UPLOADS[fid] = raw
            self.record("upload %d bytes" % len(raw))
            host = self.headers.get("Host")
            return self.reply(200, {"file": {"name": fid, "uri": "http://%s/v1beta/%s" % (host, fid), "mimeType": "audio/wav"}})
        if url.path == "/v1beta/interactions":
            return self.interaction(raw)
        self.reply(404, {"error": {"code": 404, "message": "not found"}})

    def interaction(self, raw):
        req = json.loads(raw or b"{}")
        audio = (req.get("input") or [{}])[0]
        data = base64.b64decode(audio["data"]) if "data" in audio else UPLOADS.get("files/" + audio.get("uri", "").rsplit("files/", 1)[-1], b"")
        seconds = wav_seconds(data)
        mode = STATE["mode"]
        self.record("interaction %.1fs mode=%s" % (seconds, mode))
        err = error_for(mode)
        if err: return self.reply(*err)
        time.sleep(min(0.4 + seconds * 0.03, 3))
        cfg = (req.get("generation_config") or {}).get("transcription_config") or {}
        smart = cfg.get("mode") == "smart" or (cfg.get("mode") or {}).get("type") == "smart"
        diarize = (cfg.get("mode") or {}).get("diarization_mode") == "speaker" if not smart else False
        text, speakers = pick_text(seconds)
        content = {"type": "text", "text": text}
        if not smart: content["annotations"] = words_for(text, seconds, speakers and diarize)
        out_tokens = int(len(text) * 1.2)
        self.reply(200, {"id": "interactions/mock-" + uuid.uuid4().hex[:8], "status": "completed",
                         "steps": [{"type": "model_output", "content": [content]}],
                         "usage": {"total_input_tokens": int(seconds * 25), "total_output_tokens": out_tokens}})

    # ─── WebSocket（Live）────────────────────────────────────────────

    def websocket(self):
        key = self.headers["Sec-WebSocket-Key"]
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.close_connection = True
        self.record("ws open mode=%s" % STATE["mode"])
        LiveSession(self.rfile, self.wfile).run()
        self.record("ws closed")


class LiveSession:
    """单个 Live 连接：收 PCM 帧，每 ~1.2 s 音频发一次灰字，每 ~4 s 定稿一段。"""

    def __init__(self, rfile, wfile):
        self.r, self.w = rfile, wfile
        self.bytes = 0
        self.lock = threading.Lock()
        self.text, _ = pick_text(6.96)
        self.sent = 0           # 已定稿字符数
        self.last_interim = 0

    def frame(self, opcode, payload):
        head = bytes([0x80 | opcode])
        n = len(payload)
        head += bytes([n]) if n < 126 else (bytes([126]) + struct.pack(">H", n) if n < 65536 else bytes([127]) + struct.pack(">Q", n))
        with self.lock:
            self.w.write(head + payload); self.w.flush()

    def send(self, obj):
        self.frame(1, json.dumps(obj, ensure_ascii=False).encode("utf-8"))

    def close(self, code, reason):
        self.frame(8, struct.pack(">H", code) + reason.encode("utf-8")[:120])

    def read(self):
        message, opcode = b"", None
        while True:
            h = self.r.read(2)
            if len(h) < 2: return None, None
            fin, op = h[0] & 0x80, h[0] & 0x0F
            n = h[1] & 0x7F
            if n == 126: n = struct.unpack(">H", self.r.read(2))[0]
            elif n == 127: n = struct.unpack(">Q", self.r.read(8))[0]
            mask = self.r.read(4) if h[1] & 0x80 else b"\0\0\0\0"
            data = bytes(b ^ mask[i % 4] for i, b in enumerate(self.r.read(n)))
            if op == 9: self.frame(10, data); continue
            if op == 8: return 8, data
            if op != 0: opcode = op
            message += data
            if fin: return opcode, message

    def run(self):
        while True:
            op, data = self.read()
            if op is None or op == 8: return
            msg = json.loads(data.decode("utf-8"))
            if "setup" in msg:
                err = error_for(STATE["mode"])
                if err:
                    body = err[1][0] if isinstance(err[1], list) else err[1]
                    self.close(1011 if STATE["mode"] == "402" else 1008, body["error"]["message"]); return
                self.send({"setupComplete": {}})
                continue
            rt = msg.get("realtimeInput") or {}
            if "audio" in rt:
                self.bytes += len(base64.b64decode(rt["audio"]["data"]))
                self.progress()
            if rt.get("audioStreamEnd"):
                rest = self.text[self.sent:]
                if rest: self.send({"serverContent": {"inputTranscription": {"text": rest}}})
                self.sent = len(self.text)
                sec = self.bytes / 32000.0
                self.send({"usageMetadata": {"promptTokenCount": int(sec * 25), "responseTokenCount": int(len(self.text) * 1.2)}})
                self.send({"serverContent": {"turnComplete": True}})

    def progress(self):
        sec = self.bytes / 32000.0
        heard = min(len(self.text), int(len(self.text) * sec / 6.96))
        if sec - self.last_interim >= 1.2 and heard > self.sent:
            self.last_interim = sec
            self.send({"serverContent": {"interimInputTranscription": {"text": self.text[self.sent:heard]}}})
        cut = max(self.text.rfind("。", 0, heard), self.text.rfind("，", 0, heard)) + 1
        if cut > self.sent and sec >= 2:
            self.send({"serverContent": {"inputTranscription": {"text": self.text[self.sent:cut]}}})
            self.sent = cut


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18731)
    ap.add_argument("--host", default="127.0.0.1")
    args = ap.parse_args()
    print("gemini mock on http://%s:%d" % (args.host, args.port), flush=True)
    ThreadingHTTPServer((args.host, args.port), Handler).serve_forever()
