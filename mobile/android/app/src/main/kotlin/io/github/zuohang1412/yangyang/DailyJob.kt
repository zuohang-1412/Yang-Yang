package io.github.zuohang1412.yangyang

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

class DailyJob : JobService() {
    companion object {
        private const val ID = 1015
        private var holder: FlutterEngine? = null
        private var observer: ConnectivityManager.NetworkCallback? = null

        fun attach(context: Context, engine: FlutterEngine, finish: ((Boolean) -> Unit)? = null) {
            val messenger = engine.dartExecutor.binaryMessenger
            val channel = MethodChannel(messenger, "yangyang/daily")
            val connectivity = context.getSystemService(ConnectivityManager::class.java)
            var registered: ConnectivityManager.NetworkCallback? = null
            if (finish == null) {
                observer?.let { connectivity.unregisterNetworkCallback(it) }
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        Handler(Looper.getMainLooper()).post {
                            if (observer === this) channel.invokeMethod("check", null)
                        }
                    }
                }
                registered = callback
                observer = callback
                connectivity.registerDefaultNetworkCallback(callback)
            } else {
                MethodChannel(messenger, "yangyang/epoch").setMethodCallHandler { call, result ->
                    if (call.method == "diaryDirectory") result.success(context.noBackupFilesDir.absolutePath)
                    else result.notImplemented()
                }
            }
            engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() {
                    if (holder === engine) holder = null
                    if (registered != null && observer === registered) {
                        connectivity.unregisterNetworkCallback(registered)
                        observer = null
                    }
                }
            })
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "claim" -> {
                        val free = holder == null
                        if (free) holder = engine
                        result.success(free)
                    }
                    "release" -> {
                        if (holder === engine) holder = null
                        result.success(null)
                    }
                    "network" -> {
                        val caps = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
                        result.success(when {
                            caps == null || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "offline"
                            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                                !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "wifi"
                            else -> "other"
                        })
                    }
                    "pending" -> result.success(context.getSystemService(JobScheduler::class.java).getPendingJob(ID) != null)
                    "schedule" -> {
                        val scheduler = context.getSystemService(JobScheduler::class.java)
                        if (call.arguments == true) {
                            val job = JobInfo.Builder(ID, ComponentName(context, DailyJob::class.java))
                                .setPersisted(true).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                                .setPeriodic(86400000L).build()
                            if (scheduler.schedule(job) != JobScheduler.RESULT_SUCCESS) {
                                result.error("schedule", null, null)
                                return@setMethodCallHandler
                            }
                        } else scheduler.cancel(ID)
                        result.success(null)
                    }
                    "finish" -> {
                        result.success(null)
                        finish?.invoke(call.arguments == true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private var worker: FlutterEngine? = null
    override fun onStartJob(params: JobParameters): Boolean {
        val engine = FlutterEngine(applicationContext)
        worker = engine
        attach(applicationContext, engine) { ok ->
            if (worker === engine) {
                worker = null
                jobFinished(params, !ok)
                engine.destroy()
            }
        }
        val path = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(path, "dailyMain"))
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        worker?.destroy()
        worker = null
        return true
    }
}
