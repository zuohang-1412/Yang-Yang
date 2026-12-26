"""Render from displayed pixels only. Never remux any source stream."""

import base64
import io
from fractions import Fraction

import av
from PIL import Image, ImageOps
from pydantic import Field

from yangyang.identity.schema import Model


class MaskBox(Model):
    left: int = Field(ge=0, lt=10000)
    top: int = Field(ge=0, lt=10000)
    right: int = Field(gt=0, le=10000)
    bottom: int = Field(gt=0, le=10000)


class MaskFrame(Model):
    image: str


class MaskResult(Model):
    frames: list[MaskFrame]
    width: int
    height: int
    data: str
    extension: str


def encode(raw):
    return base64.b64encode(raw).decode()


def bounded(width, height):
    if not 0 < width * height <= 24000000 or max(width, height) > 10000:
        raise ValueError


def decode(raw, video, *, strict_clock=False):
    frames = []
    times = []
    if video:
        if raw[4:8] != b"ftyp":
            raise ValueError
        with av.open(io.BytesIO(raw), format="mov", options={"enable_drefs": "0"}) as src:
            if len(src.streams.video) != 1:
                raise ValueError
            stream = src.streams.video[0]
            bounded(stream.width, stream.height)
            rate = stream.average_rate or Fraction(24)
            if not 1 <= rate <= 60 or stream.frames > 150:
                raise ValueError
            for f in src.decode(stream):
                if len(frames) >= 150 or f.rotation % 90 or f.is_corrupt:
                    raise ValueError
                if strict_clock and (
                    stream.start_time != 0
                    or f.pts is None
                    or abs(f.pts * f.time_base - len(frames) / rate) > Fraction(1, 100000)
                ):
                    raise ValueError("unsupported timestamp")
                bounded(f.width, f.height)
                image = f.to_image().rotate(f.rotation, expand=True)
                image.thumbnail((640, 640))
                frames.append(image)
            if stream.frames and len(frames) != stream.frames:
                raise ValueError
        return frames, rate, "mp4"
    with Image.open(io.BytesIO(raw), formats=["JPEG", "PNG", "GIF", "WEBP"]) as src:
        bounded(*src.size)
        animated = getattr(src, "is_animated", False)
        for i in range(151):
            try:
                src.seek(i)
            except EOFError:
                break
            if i == 150 or (i + 1) * src.width * src.height > 90000000:
                raise ValueError
            image = ImageOps.exif_transpose(src.convert("RGBA"))
            limit = 640 if animated else 2048
            image.thumbnail((limit, limit))
            clean = Image.new("RGB", image.size, "white")
            clean.paste(image, mask=image.getchannel("A"))
            frames.append(clean)
            times.append(max(20, min(10000, int(src.info.get("duration", 100)))))
    return frames, times, "gif" if animated else "png"


def render(raw, video, boxes):
    frames, timing, ext = decode(raw, video)
    w, h = frames[0].size
    if any(f.size != (w, h) for f in frames):
        raise ValueError
    output = io.BytesIO()
    if boxes:
        for box in boxes:
            if box.left >= box.right or box.top >= box.bottom:
                raise ValueError
            # Round outwards and cover resampling/chroma boundaries.
            rect = (
                max(0, w * box.left // 10000 - 4),
                max(0, h * box.top // 10000 - 4),
                min(w, (w * box.right + 9999) // 10000 + 4),
                min(h, (h * box.bottom + 9999) // 10000 + 4),
            )
            for image in frames:
                image.paste((0, 0, 0), rect)
        if video:
            with av.open(output, "w", format="mp4") as dest:
                stream = dest.add_stream("libx264", rate=timing)
                stream.width, stream.height = w + w % 2, h + h % 2
                stream.pix_fmt = "yuv420p"
                stream.options = {"preset": "veryfast", "crf": "16"}
                for image in frames:
                    padded = image.crop((0, 0, stream.width, stream.height))
                    dest.mux(stream.encode(av.VideoFrame.from_image(padded)))
                dest.mux(stream.encode())
        elif ext == "gif":
            frames[0].save(
                output, "GIF", save_all=True, append_images=frames[1:], duration=timing, loop=0
            )
        else:
            frames[0].save(output, "PNG")
        if output.tell() > 12000000:
            raise ValueError
        frames, _, _ = decode(output.getvalue(), video)
        w, h = frames[0].size
    preview = []
    for image in frames:
        buf = io.BytesIO()
        image.thumbnail((480, 480) if len(frames) > 1 else (1024, 1024))
        image.save(buf, "JPEG", quality=85)
        preview.append(MaskFrame(image=encode(buf.getvalue())))
    return MaskResult(
        frames=preview, width=w, height=h, data=encode(output.getvalue()), extension=ext
    )
