"""仅在专用模拟器上为扫码集成测试解码当前屏幕。"""

import io
import subprocess
from http.server import BaseHTTPRequestHandler, HTTPServer

import zxingcpp
from PIL import Image


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/ios", "/android"):
            self.send_error(404)
            return
        cmd = (
            ["adb", "exec-out", "screencap", "-p"]
            if self.path == "/android"
            else ["xcrun", "simctl", "io", "booted", "screenshot", "--type=png", "-"]
        )
        image = Image.open(io.BytesIO(subprocess.check_output(cmd)))
        qr = zxingcpp.read_barcode(image)
        if not qr or not qr.text.startswith("YYP1-"):
            self.send_error(400)
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(qr.text.encode())


HTTPServer(("127.0.0.1", 18743), Handler).serve_forever()
