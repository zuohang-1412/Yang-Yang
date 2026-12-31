package io.github.zuohang1412.yangyang

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import android.media.*
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class Soothing(private val context: Activity) : MethodChannel.MethodCallHandler {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val tracks = mutableListOf<AudioTrack>()
    private var focus: AudioManager.OnAudioFocusChangeListener? = null
    private var session = ""
    private var noisy: BroadcastReceiver? = null

    private fun watchOutput(id: String) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (session == id && intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) stop()
            }
        }
        ContextCompat.registerReceiver(context, receiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
        noisy = receiver
    }

    @Suppress("DEPRECATION")
    fun stop() {
        session = ""
        noisy?.let { context.unregisterReceiver(it) }
        noisy = null
        handler.removeCallbacksAndMessages(null)
        tracks.forEach { it.release() }
        tracks.clear()
        focus?.let { manager.abandonAudioFocus(it) }
        focus = null
    }

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: ""
        try {
            if (call.method == "attached") {
                result.success(session == id && tracks.isNotEmpty())
                return
            }
            if (call.method == "play" || call.method == "resume") {
                check(context.hasWindowFocus() && !context.isFinishing && !context.isDestroyed)
            }
            if (call.method == "play") {
                stop()
                session = id
                watchOutput(id)
                val listener = AudioManager.OnAudioFocusChangeListener {
                    if (it < 0 && session == id) stop()
                }
                focus = listener
                check(manager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
                for (wav in call.argument<List<ByteArray>>("tracks")!!) {
                    val size = wav.size - 44
                    val track = AudioTrack.Builder()
                        .setAudioFormat(AudioFormat.Builder().setSampleRate(22050)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                        .setBufferSizeInBytes(size).setTransferMode(AudioTrack.MODE_STATIC).build()
                    tracks.add(track)
                    check(track.write(wav, 44, size) == size)
                    if (call.argument<Boolean>("once") == true) {
                        track.setPlaybackPositionUpdateListener(object : AudioTrack.OnPlaybackPositionUpdateListener {
                            override fun onMarkerReached(source: AudioTrack) {
                                if (session == id && tracks.contains(source)) stop()
                            }
                            override fun onPeriodicNotification(source: AudioTrack) {}
                        }, handler)
                        check(track.setNotificationMarkerPosition(size / 2) == AudioTrack.SUCCESS)
                    } else check(track.setLoopPoints(0, size / 2, -1) == AudioTrack.SUCCESS)
                    track.setVolume(0.4f)
                }
                handler.postDelayed({ if (session == id) stop() }, call.argument<Int>("seconds")!! * 1000L)
            }
            if (session == id && id.isNotEmpty()) when (call.method) {
                "play", "resume" -> tracks.forEach { it.play() }
                "pause" -> tracks.forEach { it.pause() }
                "stop" -> stop()
            }
            result.success(tracks.count { it.playState == AudioTrack.PLAYSTATE_PLAYING })
        } catch (_: Exception) { stop(); result.success(0) }
    }
}
