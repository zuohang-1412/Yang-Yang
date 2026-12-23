"""Serve one synthetic, fully decoded 50 MiB movie on loopback for the mobile RSS test."""

import hashlib
import io
import os
import shutil
import struct
from http.server import BaseHTTPRequestHandler, HTTPServer

import av

SIZE = 50 * 1024 * 1024


def movie():
    out = io.BytesIO()
    with av.open(out, "w", format="mp4") as container:
        stream = container.add_stream("libx264", rate=24)
        stream.width, stream.height = 640, 360
        stream.pix_fmt = "yuv420p"
        stream.options = {"preset": "ultrafast", "tune": "zerolatency", "crf": "22"}
        frames = 0
        while out.tell() < SIZE - 1024 * 1024:
            frame = av.VideoFrame(stream.width, stream.height, "yuv420p")
            for plane in frame.planes:
                plane.update(os.urandom(plane.buffer_size))
            frame.pts = frames
            container.mux(stream.encode(frame))
            frames += 1
        container.mux(stream.encode())
    gap = SIZE - out.tell()
    if not 8 <= gap <= 1024 * 1024:
        raise ValueError("unexpected movie size")
    out.write(struct.pack(">I4s", gap, b"free"))
    out.write(bytes(gap - 8))
    out.seek(0)
    with av.open(out, format="mov") as decoder:
        if sum(1 for _ in decoder.decode(video=0)) != frames:
            raise ValueError("decoder mismatch")
    print(f"{frames} frames, {SIZE - gap} bytes before padding", flush=True)
    return out


def main():
    data = movie()
    checksum = hashlib.sha256(data.getbuffer()).hexdigest()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/sample.mp4":
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Length", str(SIZE))
            self.send_header("X-Video-Sha256", checksum)
            self.end_headers()
            data.seek(0)
            shutil.copyfileobj(data, self.wfile)

    with HTTPServer(("127.0.0.1", 18744), Handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
