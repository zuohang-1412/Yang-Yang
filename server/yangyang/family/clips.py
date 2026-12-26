"""Short timeline in tenths of a second. Rebuild media without source metadata."""

import io
import wave
from array import array
from fractions import Fraction

import av
from PIL import Image, ImageOps

from .redaction import MaskFrame, MaskResult, decode, encode

RATE = 24000
TICK = RATE // 10


def soundtrack(raw, length):
    samples = array("h", [0]) * length
    with av.open(io.BytesIO(raw), format="mov", options={"enable_drefs": "0"}) as src:
        if not src.streams.audio:
            return samples
        stream = src.streams.audio[0]
        video = src.streams.video[0]
        offset = (video.start_time or 0) * video.time_base
        resampler = av.AudioResampler(format="s16", layout="mono", rate=RATE)
        total = 0
        for packet in src.demux(stream):
            for frame in packet.decode() if packet.size else [None]:
                if frame and (frame.pts is None or frame.is_corrupt):
                    raise ValueError
                for chunk in resampler.resample(frame):
                    total += chunk.samples
                    if total > 17 * RATE or chunk.pts is None:
                        raise ValueError
                    begin = round((chunk.pts * chunk.time_base - offset) * RATE)
                    audio = array("h", bytes(chunk.planes[0])[: chunk.samples * 2])
                    left, right = max(0, begin), min(length, begin + len(audio))
                    if right > left:
                        samples[left:right] = audio[left - begin : right - begin]
    return samples


def timeline(raw, part):
    video = part.source.video
    images, timing, kind = decode(raw, video, strict_clock=True)
    if not images:
        raise ValueError
    if video:
        ends = [round((i + 1) * 1000 / timing) for i in range(len(images))]
    elif kind == "png":
        ends = [1000]
    else:
        from itertools import accumulate

        ends = list(accumulate(timing))
    count = max(1, (ends[-1] + 99) // 100)
    end = part.end or count
    if end > count or end <= part.start or count > 150:
        raise ValueError
    from bisect import bisect_right

    frames = []
    audio = array("h")
    source = (
        soundtrack(raw, count * TICK)
        if video and not part.freeze
        else array("h", [0]) * count * TICK
    )
    for tick in range(part.start, end, part.speed):
        idx = min(len(images) - 1, bisect_right(ends, tick * 100))
        image = ImageOps.pad(images[idx].convert("RGB"), (320, 320))
        if part.freeze:
            return [image] * 10, array("h", [0]) * RATE
        frames.append(image)
        section = source[tick * TICK : min(tick + part.speed, end) * TICK : part.speed]
        audio.extend(section)
        audio.extend([0] * (TICK - len(section)))
    return frames, audio


def mix(samples, voice, denoise):
    narration = array("h")
    if voice:
        with wave.open(io.BytesIO(voice)) as wav:
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, RATE):
                raise ValueError
            narration = array("h", wav.readframes(len(samples)))
            if not narration:
                raise ValueError
    result = array("h")
    for i, x in enumerate(samples):
        value = x + (narration[i] if i < len(narration) else 0)
        result.append(max(-32768, min(32767, value)))
    if denoise:
        # Attenuate quiet background in 10ms windows, including voice pauses.
        for i in range(0, len(result), 240):
            if max(map(abs, result[i : i + 240])) < 900:
                for j in range(i, min(len(result), i + 240)):
                    result[j] //= 8
    return result


def movie(out, frames, sound):
    with av.open(out, "w", format="mp4") as dest:
        v = dest.add_stream("libx264", rate=10)
        v.width = v.height = 320
        v.pix_fmt = "yuv420p"
        v.options = {"preset": "veryfast", "crf": "16"}
        a = dest.add_stream("aac", rate=RATE)
        a.layout = "mono"
        for i, image in enumerate(frames):
            frame = av.VideoFrame.from_image(image)
            frame.pts = i
            frame.time_base = Fraction(1, 10)
            dest.mux(v.encode(frame))
            audio = av.AudioFrame(format="s16", layout="mono", samples=TICK)
            audio.sample_rate = RATE
            audio.pts = i * TICK
            audio.time_base = Fraction(1, RATE)
            audio.planes[0].update(sound[i * TICK : (i + 1) * TICK].tobytes())
            dest.mux(a.encode(audio))
        dest.mux(v.encode())
        dest.mux(a.encode())


def compose(job, raws, caption, voice):
    frames = []
    sound = array("h")
    for raw, part in zip(raws, job.parts, strict=True):
        images, samples = timeline(raw, part)
        if job.fade and frames:
            for n in (1, 2, 3):
                frames.append(Image.blend(frames[-n], images[0], n / 4))
            sound.extend([0] * (TICK * 3))
        frames.extend(images)
        sound.extend(samples)
        if len(frames) > 150:
            raise ValueError
    if caption:
        with Image.open(io.BytesIO(caption), formats=["PNG"]) as layer:
            if layer.size != (320, 48):
                raise ValueError
            overlay = layer.convert("RGBA")
            frames = [image.copy() for image in frames]
            for image in frames:
                image.paste(overlay, (0, 272), overlay)
    out = io.BytesIO()
    if job.gif:
        if voice:
            raise ValueError
        frames[0].save(out, "GIF", save_all=True, append_images=frames[1:], duration=100, loop=0)
    else:
        movie(out, frames, mix(sound, voice, job.denoise))
    data = out.getvalue()
    if len(data) > 12000000:
        raise ValueError
    decoded, _, _ = decode(data, not job.gif)
    preview = []
    for image in (decoded[0], decoded[-1]):
        buf = io.BytesIO()
        image.save(buf, "PNG")
        preview.append(MaskFrame(image=encode(buf.getvalue())))
    return MaskResult(
        frames=preview,
        width=320,
        height=320,
        data=encode(data),
        extension="gif" if job.gif else "mp4",
    )
