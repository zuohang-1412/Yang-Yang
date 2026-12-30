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
        val card = intent.data?.host == "card"
        val prefs = context.getSharedPreferences(if (card) "card" else "course", Context.MODE_PRIVATE)
        val due = prefs.getLong(key, 0)
        if (due == 0L || due != intent.getLongExtra("due", 0)) return
        prefs.edit().remove(key).apply()
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled() || System.currentTimeMillis() >= due + (if (card) 86400000L else 900000L)) return
        val builder = if (Build.VERSION.SDK_INT >= 26)
            Notification.Builder(context, "reminders") else Notification.Builder(context)
        if (card) {
            val launch = Intent(context, MainActivity::class.java)
                .setAction("stock.$key")
                .putExtra("cardKey", key)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            builder.setAutoCancel(true).setContentIntent(PendingIntent.getActivity(
                context, 728, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        }
        manager.notify(key, if (card) 728 else 718, builder.setSmallIcon(context.applicationInfo.icon)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentTitle("秧秧").setContentText(if (card) "有新提醒，请打开应用查看" else "有一节课即将开始，请打开应用查看").build())
    }
}

class CourseAlarms(private val context: Context, card: Boolean = false) {
    private val scope = if (card) "card" else "course"
    private val code = if (card) 728 else 718
    private val prefs = context.getSharedPreferences(scope, Context.MODE_PRIVATE)
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val manager = context.getSystemService(NotificationManager::class.java)

    private fun handle(key: String, due: Long, flags: Int): PendingIntent? {
        val intent = Intent(context, CourseAlarm::class.java)
            .setData(Uri.parse("yangyang://$scope/$key")).putExtra("due", due)
        return PendingIntent.getBroadcast(context, code, intent, flags or PendingIntent.FLAG_IMMUTABLE)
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
        manager.activeNotifications.filter { it.id == code }.forEach { manager.cancel(it.tag, code) }
    }

    fun set(key: String, due: Long): Boolean {
        if (!key.matches(Regex("[a-f0-9]{64}"))) return false
        handle(key, 0, PendingIntent.FLAG_NO_CREATE)?.let { alarms.cancel(it); it.cancel() }
        manager.cancel(key, code)
        prefs.edit().remove(key).apply()
        if (due == 0L) return true
        if (!enabled() || due <= System.currentTimeMillis()) return false
        val alarm = handle(key, due, PendingIntent.FLAG_UPDATE_CURRENT) ?: return false
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, due, alarm)
        prefs.edit().putLong(key, due).apply()
        return true
    }
}
