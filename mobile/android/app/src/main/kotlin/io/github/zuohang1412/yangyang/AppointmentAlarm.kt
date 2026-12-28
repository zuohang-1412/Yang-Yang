package io.github.zuohang1412.yangyang

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

class AppointmentAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val due = intent.getLongExtra("due", 0)
        val prefs = context.getSharedPreferences("appointment", Context.MODE_PRIVATE)
        if (due == 0L || prefs.getLong("due", 0) != due) return
        prefs.edit().clear().apply()
        if (System.currentTimeMillis() >= intent.getLongExtra("end", 0)) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        val silent = intent.getBooleanExtra("silent", true)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            val id = if (silent) "appointmentQuiet" else "reminders"
            if (silent) {
                manager.createNotificationChannel(NotificationChannel(id, "相约静音",
                    NotificationManager.IMPORTANCE_LOW).apply {
                    setSound(null, null)
                    enableVibration(false)
                })
                val channel = manager.getNotificationChannel(id)
                if (channel.sound != null || channel.shouldVibrate()) return
            }
            Notification.Builder(context, id)
        } else Notification.Builder(context).setDefaults(if (silent) 0 else Notification.DEFAULT_SOUND)
        manager.notify("appointment", 731, builder.setSmallIcon(context.applicationInfo.icon)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentTitle("秧秧").setContentText("有新提醒，请打开应用查看").build())
    }
}

class AppointmentAlerts(private val context: Context) {
    private val prefs = context.getSharedPreferences("appointment", Context.MODE_PRIVATE)
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val manager = context.getSystemService(NotificationManager::class.java)
    private fun handle(intent: Intent, flags: Int) = PendingIntent.getBroadcast(context, 731,
        intent, flags or PendingIntent.FLAG_IMMUTABLE)
    private fun existing() = handle(Intent(context, AppointmentAlarm::class.java), PendingIntent.FLAG_NO_CREATE)

    fun status() = when {
        prefs.contains("due") && existing() != null -> "pending"
        manager.activeNotifications.any { it.tag == "appointment" } -> "delivered"
        else -> "none"
    }

    fun clear() {
        prefs.edit().clear().apply()
        existing()?.let { alarms.cancel(it); it.cancel() }
        manager.cancel("appointment", 731)
    }

    fun submit(silent: Boolean, end: Long): Boolean {
        clear()
        val due = System.currentTimeMillis() + 4000
        if (!manager.areNotificationsEnabled() || due >= end) return false
        val intent = Intent(context, AppointmentAlarm::class.java)
            .putExtra("due", due).putExtra("silent", silent).putExtra("end", end)
        val alarm = handle(intent, PendingIntent.FLAG_UPDATE_CURRENT) ?: return false
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, due, alarm)
        prefs.edit().putLong("due", due).apply()
        return true
    }
}
