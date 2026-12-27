package io.github.zuohang1412.yangyang

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build

class CourseAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.data?.lastPathSegment ?: return
        val prefs = context.getSharedPreferences("course", Context.MODE_PRIVATE)
        val due = prefs.getLong(key, 0)
        if (due == 0L || due != intent.getLongExtra("due", 0)) return
        prefs.edit().remove(key).apply()
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled() || System.currentTimeMillis() >= due + 900000) return
        val builder = if (Build.VERSION.SDK_INT >= 26)
            Notification.Builder(context, "reminders") else Notification.Builder(context)
        manager.notify(key, 718, builder.setSmallIcon(context.applicationInfo.icon)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentTitle("秧秧").setContentText("有一节课即将开始，请打开应用查看").build())
    }
}

class CourseAlarms(private val context: Context) {
    private val prefs = context.getSharedPreferences("course", Context.MODE_PRIVATE)
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val manager = context.getSystemService(NotificationManager::class.java)

    private fun handle(key: String, due: Long, flags: Int): PendingIntent? {
        val intent = Intent(context, CourseAlarm::class.java)
            .setData(Uri.parse("yangyang://course/$key")).putExtra("due", due)
        return PendingIntent.getBroadcast(context, 718, intent, flags or PendingIntent.FLAG_IMMUTABLE)
    }

    fun registrations() = prefs.all

    private fun enabled() = manager.areNotificationsEnabled() &&
        (Build.VERSION.SDK_INT < 26 ||
            (manager.getNotificationChannel("reminders")?.importance ?: 0) > NotificationManager.IMPORTANCE_NONE)

    fun pending() = prefs.all.filter { (key, value) ->
        enabled() && value is Long && value > System.currentTimeMillis() &&
            handle(key, 0, PendingIntent.FLAG_NO_CREATE) != null
    }

    fun clear() {
        prefs.all.keys.forEach { set(it, 0) }
        manager.activeNotifications.filter { it.id == 718 }.forEach { manager.cancel(it.tag, 718) }
    }

    fun set(key: String, due: Long): Boolean {
        if (!key.matches(Regex("[a-f0-9]{64}"))) return false
        handle(key, 0, PendingIntent.FLAG_NO_CREATE)?.let { alarms.cancel(it); it.cancel() }
        manager.cancel(key, 718)
        prefs.edit().remove(key).apply()
        if (due == 0L) return true
        if (!enabled() || due <= System.currentTimeMillis()) return false
        val alarm = handle(key, due, PendingIntent.FLAG_UPDATE_CURRENT) ?: return false
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, due, alarm)
        prefs.edit().putLong(key, due).apply()
        return true
    }
}
