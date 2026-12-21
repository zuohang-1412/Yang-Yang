package io.github.zuohang1412.yangyang

import io.flutter.embedding.android.FlutterFragmentActivity

import android.util.AtomicFile
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        super.configureFlutterEngine(flutterEngine)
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
