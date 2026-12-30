package io.github.zuohang1412.yangyang

import io.flutter.embedding.android.FlutterFragmentActivity

import android.provider.DocumentsContract
import android.util.AtomicFile
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build

class MainActivity : FlutterFragmentActivity() {
    private val soothing by lazy { Soothing(this) }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) soothing.stop()
    }

    private var entryId: String? = null
    private var openedEntry: String? = null

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val id = intent.getStringExtra("openEntry")
        if (id == entryId) openedEntry = id
    }

    private var pointReply: MethodChannel.Result? = null
    private var signal: android.os.CancellationSignal? = null

    private fun finishPoint(value: List<Double>? = null) {
        val reply = pointReply
        pointReply = null
        signal?.cancel()
        signal = null
        reply?.success(value)
    }

    override fun onStop() {
        finishPoint()
        super.onStop()
    }

    private fun onePoint() {
        val pending = pointReply ?: return
        val manager = getSystemService(android.location.LocationManager::class.java)
        val provider = if (Build.VERSION.SDK_INT >= 31 && manager.isProviderEnabled("fused"))
            "fused" else android.location.LocationManager.NETWORK_PROVIDER
        if (checkSelfPermission(android.Manifest.permission.ACCESS_COARSE_LOCATION) != 0 ||
            !manager.isProviderEnabled(provider)) return finishPoint()
        try {
            val stop = android.os.CancellationSignal()
            signal = stop
            androidx.core.location.LocationManagerCompat.getCurrentLocation(
                manager, provider, stop, androidx.core.content.ContextCompat.getMainExecutor(this)
            ) { point ->
                if (pending === pointReply) finishPoint(point?.let { listOf(it.latitude, it.longitude) })
            }
            window.decorView.postDelayed({ if (pending === pointReply) finishPoint() }, 15000)
        } catch (_: RuntimeException) { finishPoint() }
    }

    private var healthReply: MethodChannel.Result? = null

    @android.annotation.TargetApi(34)
    private fun health(method: String, category: String, reply: MethodChannel.Result) {
        val suffix = when(category) {
            "身高" -> "HEIGHT"
            "体重" -> "WEIGHT"
            "步数" -> "STEPS"
            "运动距离" -> "DISTANCE"
            else -> return reply.notImplemented()
        }
        val permission = "android.permission.health.READ_$suffix"
        if (method == "authorize") {
            if (healthReply != null) return reply.error("busy", null, null)
            healthReply = reply
            requestPermissions(arrayOf(permission), 736)
            return
        }
        if (method != "read") return reply.notImplemented()
        if (checkSelfPermission(permission) != 0) return reply.error("permission", null, null)
        val manager = getSystemService(android.health.connect.HealthConnectManager::class.java)
        val end = java.time.Instant.now()
        fun <T : android.health.connect.datatypes.Record> read(type: Class<T>, extract: (T) -> Pair<java.time.Instant, Double>) {
            val request = android.health.connect.ReadRecordsRequestUsingFilters.Builder(type)
                .setTimeRangeFilter(android.health.connect.TimeInstantRangeFilter.Builder()
                    .setStartTime(end.minusSeconds(604800)).setEndTime(end).build())
                .setAscending(false).setPageSize(50).build()
            manager.readRecords(request, mainExecutor, object : android.os.OutcomeReceiver<android.health.connect.ReadRecordsResponse<T>, android.health.connect.HealthConnectException> {
                override fun onError(error: android.health.connect.HealthConnectException) = reply.error("health", null, null)
                override fun onResult(result: android.health.connect.ReadRecordsResponse<T>) {
                    if (checkSelfPermission(permission) != 0) return reply.error("permission", null, null)
                    reply.success(result.records.map {
                        val (time, value) = extract(it)
                        val meta = it.metadata
                        mapOf("source" to "Health Connect · ${meta.dataOrigin.packageName}",
                            "category" to category, "id" to meta.id, "time" to time.toEpochMilli(),
                            "value" to value, "version" to meta.lastModifiedTime.toEpochMilli())
                    })
                }
            })
        }
        when(category) {
            "身高" -> read(android.health.connect.datatypes.HeightRecord::class.java) { it.time to it.height.inMeters * 100 }
            "体重" -> read(android.health.connect.datatypes.WeightRecord::class.java) { it.time to it.weight.inGrams / 1000 }
            "步数" -> read(android.health.connect.datatypes.StepsRecord::class.java) { it.startTime to it.count.toDouble() }
            "运动距离" -> read(android.health.connect.datatypes.DistanceRecord::class.java) { it.startTime to it.distance.inMeters }
        }
    }

    @Volatile private var stream: java.io.InputStream? = null
    private var video = false
    private var journalBatch = false
    private var drawingReply: MethodChannel.Result? = null
    private val drawingFile get() = File(cacheDir, "drawing/camera.jpg")

    private fun finishDrawing(ok: Boolean, failed: Boolean = false) {
        val reply = drawingReply
        drawingReply = null
        val file = drawingFile
        try {
            if (failed) return
            if (!ok) reply?.success(null)
            else if (file.length() in 1L..4194304L) reply?.success(file.readBytes())
            else reply?.error("size", null, null)
        } catch (_: Exception) {
            reply?.error("read", null, null)
        } finally {
            file.delete()
            if (failed) reply?.error("camera", null, null)
        }
    }

    private fun launchDrawingCamera() {
        try {
            val file = drawingFile
            file.parentFile?.mkdirs()
            file.delete()
            check(file.createNewFile())
            val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.drawing", file)
            val intent = android.content.Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE)
                .putExtra(android.provider.MediaStore.EXTRA_OUTPUT, uri)
                .addFlags(android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            startActivityForResult(intent, 754)
        } catch (_: Exception) {
            finishDrawing(false, true)
        }
    }

    private var photoReply: MethodChannel.Result? = null

    private var storyStream: java.io.OutputStream? = null
    private var destination: android.net.Uri? = null
    private var folder: android.net.Uri? = null
    private var choose: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (requestCode == 754) {
            finishDrawing(resultCode == RESULT_OK)
            return
        }
        if (requestCode == 109) {
            destination = data?.data?.takeIf { resultCode == RESULT_OK && it.authority == "com.android.externalstorage.documents" }
            choose?.success(destination != null)
            choose = null
            return
        }
        if (requestCode != 108) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val reply = photoReply ?: return
        val batch = journalBatch
        photoReply = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return reply.success(null)
        if (uri.scheme != "content") return reply.error("read", null, null)
        if (video) {
            Thread {
                try {
                    stream = requireNotNull(contentResolver.openInputStream(uri))
                    runOnUiThread { reply.success(true) }
                } catch (_: Exception) {
                    runOnUiThread { reply.error("read", null, null) }
                }
            }.start()
            return
        }
        Thread {
            val bytes = runCatching {
                requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                    val output = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(32768)
                    while (output.size() <= 4194304) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        output.write(buffer, 0, n)
                    }
                    output.toByteArray()
                }
            }.getOrNull()
            runOnUiThread {
                when {
                    bytes == null -> reply.error("read", null, null)
                    bytes.size > 4194304 -> reply.error("size", null, null)
                    else -> reply.success(if (batch) listOf(bytes) else bytes)
                }
            }
        }.start()
    }

    private var permissionReply: MethodChannel.Result? = null

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grants)
        if (code == 817) onePoint()
        if (code == 754) {
            if (grants.singleOrNull() == 0) launchDrawingCamera() else finishDrawing(false, true)
        }
        if (code == 736) {
            healthReply?.success(grants.singleOrNull() == 0)
            healthReply = null
        }
        if (code == 715) {
            permissionReply?.success(getSystemService(NotificationManager::class.java).areNotificationsEnabled())
            permissionReply = null
        }
    }

    private var speech: android.speech.SpeechRecognizer? = null
    private var pendingVoice: MethodChannel.Result? = null
    private fun finishVoice(text: String? = null) {
        val reply = pendingVoice
        pendingVoice = null
        val current = speech
        speech = null
        try { current?.cancel() } finally { current?.destroy() }
        reply?.success(text)
    }
    override fun onPause() {
        soothing.stop()
        finishVoice()
        super.onPause()
    }
    private fun voice(method: String, reply: MethodChannel.Result) {
        if (method == "cancel") { finishVoice(); reply.success(null); return }
        val available = Build.VERSION.SDK_INT >= 31 &&
            android.speech.SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
        if (method == "available") { reply.success(available); return }
        if (method != "listen" || !available || Build.VERSION.SDK_INT < 31 ||
            !hasWindowFocus() || pendingVoice != null) { reply.success(null); return }
        val permission = android.Manifest.permission.RECORD_AUDIO
        if (checkSelfPermission(permission) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(permission), 761)
            reply.success(null)
            return
        }
        pendingVoice = reply
        try {
            val local = android.speech.SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
            speech = local
            local.setRecognitionListener(object : android.speech.RecognitionListener {
                override fun onResults(data: android.os.Bundle?) {
                    if (speech === local) finishVoice(data?.getStringArrayList(
                        android.speech.SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull())
                }
                override fun onError(error: Int) { if (speech === local) finishVoice() }
                override fun onReadyForSpeech(params: android.os.Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rms: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onPartialResults(partial: android.os.Bundle?) {}
                override fun onEvent(type: Int, params: android.os.Bundle?) {}
            })
            local.startListening(android.content.Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                .putExtra(android.speech.RecognizerIntent.EXTRA_PREFER_OFFLINE, true))
        } catch (_: RuntimeException) { finishVoice() }
    }

    private companion object {
        val firstEngine = java.util.concurrent.atomic.AtomicBoolean(true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/soothing").setMethodCallHandler(soothing)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/home")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "active" -> result.success(HomeSummary.active(this))
                    "take" -> {
                        val kind = intent.getStringExtra("homeSummary")
                        intent.removeExtra("homeSummary")
                        result.success(kind)
                    }
                    "publish" -> {
                        HomeSummary.publish(this, call.arguments as Map<*, *>)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        if (firstEngine.getAndSet(false)) {
            for (name in listOf("growth-render", "growth-preview")) File(cacheDir, name).deleteRecursively()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/system-health").setMethodCallHandler { call, result ->
            val available = Build.VERSION.SDK_INT >= 34 &&
                getSystemService(android.health.connect.HealthConnectManager::class.java) != null
            if (call.method == "canRelease") {
                result.success(available && healthReply == null &&
                    listOf("HEIGHT", "WEIGHT", "STEPS", "DISTANCE").none {
                        checkSelfPermission("android.permission.health.READ_$it") == 0
                    })
            } else if (call.method == "available") result.success(available)
            else if (available && Build.VERSION.SDK_INT >= 34) {
                try { health(call.method, call.arguments as String, result) }
                catch (_: Exception) { healthReply = null; result.error("health", null, null) }
            } else result.error("unavailable", null, null)
        }
        // flutter_secure_storage 10.3.4 uses apply() on the default preferences.
        // Wait for pending writes off the UI thread before acknowledging a plan.
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "yangyang/voice").setMethodCallHandler { call, reply ->
            voice(call.method, reply)
        }
        MethodChannel(
            messenger, "yangyang/plan-storage",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, reply ->
            if (call.method == "flush") {
                val prefs = applicationContext.getSharedPreferences("FlutterSecureStorage", MODE_PRIVATE)
                reply.success(prefs.edit().commit())
            } else {
                reply.notImplemented()
            }
        }
        DailyJob.attach(applicationContext, flutterEngine)
        val manager = getSystemService(NotificationManager::class.java)
        manager.cancel(722)
        val channel = "reminders"
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                channel, "事项提醒", NotificationManager.IMPORTANCE_DEFAULT))
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/reminders")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "artworkCamera" -> {
                        if (drawingReply != null) result.error("busy", null, null)
                        else {
                            drawingReply = result
                            val camera = android.Manifest.permission.CAMERA
                            if (checkSelfPermission(camera) == 0) launchDrawingCamera()
                            else requestPermissions(arrayOf(camera), 754)
                        }
                    }
                    "growthMovie" -> {
                        val images = requireNotNull(call.argument<List<ByteArray>>("images"))
                        val music = requireNotNull(call.argument<ByteArray>("music"))
                        Thread {
                            val movie = runCatching { growthMovie(images, music, cacheDir) }
                            runOnUiThread {
                                movie.fold({ result.success(it) }, { result.error("render", null, null) })
                            }
                        }.start()
                    }
                    "pickStories" -> {
                        choose = result
                        startActivityForResult(android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT_TREE)
                            .putExtra(android.content.Intent.EXTRA_LOCAL_ONLY, true), 109)
                    }
                    "writeStory" -> try {
                        val tree = requireNotNull(destination)
                        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                        val dir = folder ?: requireNotNull(DocumentsContract.createDocument(contentResolver, parent,
                            DocumentsContract.Document.MIME_TYPE_DIR, "Stories-" + java.util.UUID.randomUUID())).also { folder = it }
                        val name = requireNotNull(call.argument<String>("name"))
                        val append = call.argument<Boolean>("append") == true
                        if (!append) {
                            storyStream?.close()
                            val file = requireNotNull(DocumentsContract.createDocument(contentResolver, dir, when (name) {
                                "Growth.mp4", "Copy.mp4" -> "video/mp4"
                                "Copy.pdf" -> "application/pdf"
                                "Copy.csv" -> "text/csv"
                                "Copy.html" -> "text/html"
                                "Copy.gif" -> "image/gif"
                                "Growth.png", "Copy.png" -> "image/png"
                                else -> "application/octet-stream"
                            }, name))
                            storyStream = requireNotNull(contentResolver.openOutputStream(file))
                            if (name == "Growth.png" || name.startsWith("Copy.")) {
                                val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
                                requireNotNull(storyStream).use { it.write(bytes) }
                                storyStream = null
                                requireNotNull(contentResolver.openInputStream(file)).use { input ->
                                    val buffer = ByteArray(8192)
                                    var pos = 0
                                    while (pos < bytes.size) {
                                        val count = input.read(buffer, 0, minOf(buffer.size, bytes.size - pos))
                                        check(count > 0)
                                        for (i in 0 until count) check(buffer[i] == bytes[pos++])
                                    }
                                    check(input.read() == -1)
                                }
                                result.success(null)
                                return@setMethodCallHandler
                            }
                        }
                        requireNotNull(storyStream).write(requireNotNull(call.argument<ByteArray>("bytes")))
                        result.success(null)
                    } catch (_: Exception) { result.error("save", null, null) }
                    "finishStories" -> {
                        val dir = folder
                        val closed = runCatching { storyStream?.close() }
                        storyStream = null
                        folder = null
                        destination = null
                        try {
                            if ((closed.isFailure || call.arguments != true) && dir != null) check(DocumentsContract.deleteDocument(contentResolver, dir))
                            closed.getOrThrow()
                            result.success(null)
                        } catch (_: Exception) { result.error("cleanup", null, null) }
                    }
                    "closeVideo" -> {
                        runCatching { stream?.close() }
                        stream = null
                        result.success(null)
                    }
                    "videoCover" -> Thread {
                        try {
                            val uri = android.net.Uri.parse(call.arguments as String)
                            require(uri.scheme == "http" && uri.host == "127.0.0.1")
                            val reader = android.media.MediaMetadataRetriever()
                            val bytes = try {
                                reader.setDataSource(uri.toString(), emptyMap<String, String>())
                                val mode = android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                                val frame = if (Build.VERSION.SDK_INT >= 27) {
                                    requireNotNull(reader.getScaledFrameAtTime(0L, mode, 320, 320))
                                } else {
                                    val w = reader.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                                    val h = reader.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                                    if (w !in 1..1920 || h !in 1..1920 || w * h > 2073600) {
                                        runOnUiThread { result.error("cover_size", null, null) }
                                        return@Thread
                                    }
                                    val original = requireNotNull(reader.getFrameAtTime(0L, mode))
                                    val scale = 320.0 / maxOf(320, original.width, original.height)
                                    val small = android.graphics.Bitmap.createScaledBitmap(original,
                                        maxOf(1, (original.width * scale).toInt()),
                                        maxOf(1, (original.height * scale).toInt()), true)
                                    if (small !== original) original.recycle()
                                    small
                                }
                                try {
                                    java.io.ByteArrayOutputStream().use { out ->
                                        check(frame.compress(android.graphics.Bitmap.CompressFormat.JPEG, 75, out))
                                        out.toByteArray()
                                    }
                                } finally { frame.recycle() }
                            } finally { reader.release() }
                            runOnUiThread { result.success(bytes) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("cover", null, null) }
                        }
                    }.start()
                    "readVideo" -> Thread {
                        try {
                            val input = requireNotNull(stream)
                            val data = ByteArray(131072)
                            var length = 0
                            while (length < data.size) {
                                val n = input.read(data, length, data.size - length)
                                if (n < 0) break
                                length += n
                            }
                            runOnUiThread { result.success(data.copyOf(length)) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("read", null, null) }
                        }
                    }.start()
                    "receiptOCR" -> {
                        val bytes = call.arguments as? ByteArray
                        if (bytes == null || bytes.size > 4194304) {
                            result.error("image", null, null)
                        } else Thread {
                            val text = runCatching {
                                val opts = android.graphics.BitmapFactory.Options().apply { inSampleSize = 1; inJustDecodeBounds = true }
                                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                                require(opts.outWidth in 1..16000 && opts.outHeight in 1..16000)
                                opts.inJustDecodeBounds = false
                                while (maxOf(opts.outWidth, opts.outHeight) / opts.inSampleSize > 2400) opts.inSampleSize *= 2
                                val bitmap = requireNotNull(android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts))
                                val rotation = androidx.exifinterface.media.ExifInterface(bytes.inputStream()).rotationDegrees
                                val image = com.google.mlkit.vision.common.InputImage.fromBitmap(bitmap, rotation)
                                val config = com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions.Builder().build()
                                val reader = com.google.mlkit.vision.text.TextRecognition.getClient(config)
                                try {
                                    com.google.android.gms.tasks.Tasks.await(reader.process(image)).text
                                } finally {
                                    reader.close()
                                    bitmap.recycle()
                                }
                            }.getOrNull()
                            runOnUiThread {
                                if (text == null) result.error("ocr", null, null) else result.success(text)
                            }
                        }.start()
                    }
                    "pickJournalMedia", "journalPhoto", "journalVideo", "visitText" -> {
                        if (photoReply != null) result.error("busy", null, null)
                        else {
                            journalBatch = call.method == "pickJournalMedia"
                            video = call.method == "journalVideo"
                            photoReply = result
                            try {
                                val text = call.method == "visitText"
                                val action = if (!text && Build.VERSION.SDK_INT >= 33)
                                    android.provider.MediaStore.ACTION_PICK_IMAGES
                                else android.content.Intent.ACTION_OPEN_DOCUMENT
                                startActivityForResult(android.content.Intent(action).setType(if (text) "text/plain" else if (video) "video/*" else "image/*"), 108)
                            } catch (_: Exception) {
                                photoReply = null
                                result.error("read", null, null)
                            }
                        }
                    }
                    "space" -> {
                        val root = File(applicationInfo.dataDir)
                        Thread {
                            val values = runCatching {
                                val used = root.walkTopDown()
                                    .onEnter { !android.system.OsConstants.S_ISLNK(android.system.Os.lstat(it.path).st_mode) }
                                    .onFail { _, error -> throw error }
                                    .filter { it.isFile }.sumOf { it.length() }
                                listOf(root.usableSpace, used)
                            }.getOrNull()
                            runOnUiThread { result.success(values) }
                        }.start()
                    }
                    "takeCardKey" -> {
                        val key = intent.getStringExtra("cardKey")
                        intent.removeExtra("cardKey")
                        result.success(key)
                    }
                    "setCard" -> result.success(CourseAlarms(this, true).set(
                        call.argument<String>("id") ?: "", call.argument<Number>("dueMs")?.toLong() ?: 0))
                    "deliveredCards" -> result.success(manager.activeNotifications
                        .filter { it.id == 728 }.mapNotNull { it.tag })
                    "cardReminders" -> result.success(CourseAlarms(this, true).pending())
                    "clearCards" -> { CourseAlarms(this, true).clear(); result.success(null) }
                    "setCourse" -> result.success(CourseAlarms(this).set(
                        call.argument<String>("id") ?: "", call.argument<Number>("dueMs")?.toLong() ?: 0))
                    "courseRegistrations" -> result.success(CourseAlarms(this).registrations())
                    "courseReminders" -> result.success(CourseAlarms(this).pending())
                    "onePoint" -> {
                        finishPoint()
                        pointReply = result
                        val permission = android.Manifest.permission.ACCESS_COARSE_LOCATION
                        if (checkSelfPermission(permission) == 0) onePoint()
                        else requestPermissions(arrayOf(permission), 817)
                    }
                    "clearAppointment" -> { AppointmentAlerts(this).clear(); result.success(null) }
                    "appointmentStatus" -> result.success(AppointmentAlerts(this).status())
                    "showAppointment" -> result.success(AppointmentAlerts(this).submit(
                        call.argument<Boolean>("silent") ?: true, call.argument<Number>("end")?.toLong() ?: 0))
                    "clearCourses" -> { CourseAlarms(this).clear(); result.success(null) }
                    "removeEntry" -> {
                        if (entryId == call.argument<String>("id")) {
                            manager.cancel(722)
                            entryId = null
                            openedEntry = null
                        }
                        result.success(true)
                    }
                    "consumeEntry" -> {
                        val match = openedEntry != null && openedEntry == call.argument<String>("id")
                        if (match) openedEntry = null
                        result.success(match)
                    }
                    "postEntry" -> {
                        val id = call.argument<String>("id")!!
                        if (Build.VERSION.SDK_INT < 26 || !manager.areNotificationsEnabled()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val key = "lock_shortcut"
                        manager.createNotificationChannel(NotificationChannel(
                            key, "锁屏快捷入口", NotificationManager.IMPORTANCE_LOW))
                        if (manager.getNotificationChannel(key).importance == NotificationManager.IMPORTANCE_NONE) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val launch = android.content.Intent(this, MainActivity::class.java)
                            .putExtra("openEntry", id).addFlags(android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        val action = android.app.PendingIntent.getActivity(this, 722, launch,
                            android.app.PendingIntent.FLAG_CANCEL_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE)
                        val timer = call.argument<Boolean>("timer") == true
                        val ttl = call.argument<Number>("deadline")!!.toLong() - System.currentTimeMillis()
                        if (ttl <= 0) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val item = Notification.Builder(this, key)
                            .setSmallIcon(applicationInfo.icon).setContentTitle("秧秧")
                            .setContentText(if (timer) "计时中" else "解锁查看")
                            .setShowWhen(false).setVisibility(Notification.VISIBILITY_PUBLIC)
                            .setTimeoutAfter(ttl)
                            .setContentIntent(action).setAutoCancel(true)
                            .setLocalOnly(timer)
                        if (!timer) {
                            val open = Notification.Action.Builder(null as android.graphics.drawable.Icon?, "在手机打开", action).build()
                            item.extend(Notification.WearableExtender().addAction(open))
                        }
                        entryId = id
                        openedEntry = null
                        manager.notify(722, item.build())
                        result.success(true)
                    }
                    "authorized" -> result.success(manager.areNotificationsEnabled())
                    "request" -> {
                        if (Build.VERSION.SDK_INT >= 33 && !manager.areNotificationsEnabled()) {
                            permissionReply?.success(false)
                            permissionReply = result
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 715)
                            return@setMethodCallHandler
                        }
                        result.success(manager.areNotificationsEnabled())
                    }
                    "clear" -> { manager.cancel(715); manager.cancel(716); manager.cancel(717); result.success(null) }
                    "clearDate" -> { manager.cancel(716); result.success(null) }
                    "clearLocal" -> { manager.cancel(717); result.success(null) }
                    "show", "showDate", "showLocal" -> {
                        val allowed = manager.areNotificationsEnabled()
                        if (allowed) {
                            val builder = if (Build.VERSION.SDK_INT >= 26)
                                Notification.Builder(this, channel) else Notification.Builder(this)
                            if (call.method == "showLocal") {
                                val open = android.content.Intent(this, MainActivity::class.java)
                                    .addFlags(android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                                builder.setAutoCancel(true).setContentIntent(
                                    android.app.PendingIntent.getActivity(this, 717, open, android.app.PendingIntent.FLAG_IMMUTABLE)
                                )
                            }
                            manager.notify(if (call.method == "showLocal") 717 else if (call.method == "showDate") 716 else 715, builder.setSmallIcon(applicationInfo.icon)
                                .setContentTitle("秧秧").setContentText("有新提醒，请打开应用查看")
                                .setVisibility(Notification.VISIBILITY_SECRET).build())
                        }
                        result.success(allowed)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/epoch")
            .setMethodCallHandler { call, result ->
                if (call.method == "diaryDirectory") {
                    result.success(noBackupFilesDir.absolutePath)
                    return@setMethodCallHandler
                }
                val id = call.argument<String>("id")
                if (id == null || !id.matches(Regex("[a-f0-9-]{36}"))) {
                    result.error("invalid", null, null)
                    return@setMethodCallHandler
                }
                try {
                    val file = AtomicFile(File(noBackupFilesDir, id))
                    val token = call.argument<String>("token")
                    if (token != null) {
                        val stream = file.startWrite()
                        try {
                            stream.write(token.toByteArray())
                            file.finishWrite(stream)
                        } catch (e: Exception) {
                            file.failWrite(stream)
                            throw e
                        }
                    }
                    result.success(if (file.baseFile.exists()) String(file.readFully()) else null)
                } catch (e: Exception) {
                    result.error("storage", null, null)
                }
            }
    }
}

class HealthPrivacyActivity : android.app.Activity() {
    override fun onCreate(state: android.os.Bundle?) {
        super.onCreate(state)
        setContentView(android.widget.TextView(this).apply {
            setPadding(48, 120, 48, 48)
            text = "秧秧 · 系统健康隐私说明\n按本人选择读取身高、体重、步数或运动距离，供逐条核对。只在本机保存确认的记录，不上传、不共享、不用于广告或模型。可在健康连接撤销权限，已保存记录仍在本机。"
        })
    }
}
