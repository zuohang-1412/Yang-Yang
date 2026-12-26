package io.github.zuohang1412.yangyang

import android.graphics.*
import android.media.*
import java.io.File
import java.nio.ByteBuffer

internal fun growthMovie(images: List<ByteArray>, music: ByteArray, cache: File): ByteArray {
    require(images.size == 3)
    val dir = File(cache, "growth-render/" + java.util.UUID.randomUUID()).apply { check(mkdirs()) }
    val audio = File(dir, "source.m4a")
    val output = File(dir, "preview.mp4")
    val source = MediaExtractor()
    try {
        audio.writeBytes(music)
        source.setDataSource(audio.path)
        require(source.trackCount == 1)
        val track = source.getTrackFormat(0)
        require(track.getString(MediaFormat.KEY_MIME) == "audio/mp4a-latm")
        require(track.getLong(MediaFormat.KEY_DURATION) >= 9000000L)
        source.selectTrack(0)
        val mux = MediaMuxer(output.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            val sound = mux.addTrack(track)
            val codec = MediaCodec.createEncoderByType("video/avc")
            try {
                val format = MediaFormat.createVideoFormat("video/avc", 640, 640).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
                    setInteger(MediaFormat.KEY_BIT_RATE, 1800000)
                    setInteger(MediaFormat.KEY_FRAME_RATE, 10)
                    setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                }
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                run {
                    codec.start()
                    var video = -1
                    var count = 0
                    val info = MediaCodec.BufferInfo()
                    val deadline = android.os.SystemClock.elapsedRealtime() + 45000
                    fun drain(end: Boolean) {
                        while (true) {
                            check(android.os.SystemClock.elapsedRealtime() < deadline)
                            val idx = codec.dequeueOutputBuffer(info, if (end) 10000L else 1000L)
                            when (idx) {
                                MediaCodec.INFO_TRY_AGAIN_LATER -> if (!end) return
                                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                                    video = mux.addTrack(codec.outputFormat)
                                    mux.start()
                                }
                                else -> if (idx >= 0) {
                                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                                        info.presentationTimeUs = count++ * 100000L
                                        mux.writeSampleData(video, codec.getOutputBuffer(idx)!!, info)
                                    }
                                    codec.releaseOutputBuffer(idx, false)
                                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                                }
                            }
                        }
                    }
                    fun slot(): Int {
                        while (true) {
                            drain(false)
                            val idx = codec.dequeueInputBuffer(5000)
                            if (idx >= 0) return idx
                        }
                    }
                    var submitted = 0
                    for (bytes in images) {
                        val planes = yuv(bytes)
                        repeat(30) {
                            val idx = slot()
                            val image = requireNotNull(codec.getInputImage(idx))
                            image.planes.forEachIndexed { n, plane ->
                                val size = if (n == 0) 640 else 320
                                val buffer = plane.buffer
                                for (y in 0 until size) {
                                    buffer.position(y * plane.rowStride)
                                    if (plane.pixelStride == 1) {
                                        buffer.put(planes[n], y * size, size)
                                    } else {
                                        for (x in 0 until size) {
                                            buffer.put(y * plane.rowStride + x * plane.pixelStride, planes[n][y * size + x])
                                        }
                                    }
                                }
                            }
                            codec.queueInputBuffer(idx, 0, 640 * 640 * 3 / 2, submitted++ * 100000L, 0)
                        }
                    }
                    codec.queueInputBuffer(slot(), 0, 0, 9000000L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    drain(true)
                    check(count == 90)
                    val buffer = ByteBuffer.allocateDirect(262144)
                    val start = source.sampleTime
                    var last = -1L
                    while (source.sampleTime >= 0 && source.sampleTime - start < 9000000L) {
                        val pts = source.sampleTime - start
                        require(pts > last && pts - last < 100000)
                        last = pts
                        buffer.clear()
                        val n = source.readSampleData(buffer, 0)
                        require(n > 0)
                        info.set(0, n, pts, 0)
                        mux.writeSampleData(sound, buffer, info)
                        if (!source.advance()) break
                    }
                    require(last >= 8900000L)
                    mux.stop()
                }
            } finally { codec.release() }
        } finally { mux.release() }
        return output.readBytes()
    } finally {
        source.release()
        dir.deleteRecursively()
    }
}

private fun yuv(bytes: ByteArray): List<ByteArray> {
    val original = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: error("image")
    val bitmap = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
    val pixels = IntArray(640 * 640)
    try {
        val rect = RectF(0f, 0f, original.width.toFloat(), original.height.toFloat())
        val matrix = Matrix().apply {
            setRectToRect(rect, RectF(0f, 0f, 640f, 640f), Matrix.ScaleToFit.CENTER)
        }
        Canvas(bitmap).drawBitmap(original, matrix, Paint(Paint.FILTER_BITMAP_FLAG))
        bitmap.getPixels(pixels, 0, 640, 0, 0, 640, 640)
    } finally {
        bitmap.recycle()
        original.recycle()
    }
    val y = ByteArray(pixels.size)
    val u = ByteArray(pixels.size / 4)
    val v = ByteArray(u.size)
    var j = 0
    for ((i, p) in pixels.withIndex()) {
        val r = Color.red(p)
        val g = Color.green(p)
        val b = Color.blue(p)
        y[i] = (16 + ((66*r + 129*g + 25*b + 128) shr 8)).toByte()
        if (i % 2 == 0 && (i / 640) % 2 == 0) {
            u[j] = (128 + ((-38*r - 74*g + 112*b + 128) shr 8)).toByte()
            v[j++] = (128 + ((112*r - 94*g - 18*b + 128) shr 8)).toByte()
        }
    }
    return listOf(y, u, v)
}
