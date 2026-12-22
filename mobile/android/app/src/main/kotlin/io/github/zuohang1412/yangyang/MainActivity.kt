package io.github.zuohang1412.yangyang

import io.flutter.embedding.android.FlutterFragmentActivity

import android.util.AtomicFile
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build

class MainActivity : FlutterFragmentActivity() {
    private var photoReply: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (requestCode != 108) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val reply = photoReply ?: return
        photoReply = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return reply.success(null)
        if (uri.scheme != "content") return reply.error("read", null, null)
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
                    else -> reply.success(bytes)
                }
            }
        }.start()
    }

    private var permissionReply: MethodChannel.Result? = null

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grants)
        if (code == 715) {
            permissionReply?.success(getSystemService(NotificationManager::class.java).areNotificationsEnabled())
            permissionReply = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        super.configureFlutterEngine(flutterEngine)
        val manager = getSystemService(NotificationManager::class.java)
        val channel = "reminders"
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                channel, "事项提醒", NotificationManager.IMPORTANCE_DEFAULT))
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yangyang/reminders")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "journalPhoto" -> {
                        if (photoReply != null) result.error("busy", null, null)
                        else {
                            photoReply = result
                            try {
                                val action = if (Build.VERSION.SDK_INT >= 33)
                                    android.provider.MediaStore.ACTION_PICK_IMAGES
                                else android.content.Intent.ACTION_OPEN_DOCUMENT
                                startActivityForResult(android.content.Intent(action).setType("image/*"), 108)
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
                    "clear" -> { manager.cancel(715); result.success(null) }
                    "show" -> {
                        val allowed = manager.areNotificationsEnabled()
                        if (allowed) {
                            val builder = if (Build.VERSION.SDK_INT >= 26)
                                Notification.Builder(this, channel) else Notification.Builder(this)
                            manager.notify(715, builder.setSmallIcon(applicationInfo.icon)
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
