package io.github.zuohang1412.yangyang

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class HomeSummary : AppWidgetProvider() {
    companion object {
        private fun prefs(c: Context) = c.getSharedPreferences("summary", Context.MODE_PRIVATE)
        private fun ids(c: Context) = AppWidgetManager.getInstance(c)
            .getAppWidgetIds(ComponentName(c, HomeSummary::class.java))
        fun active(c: Context) = ids(c).isNotEmpty()
        fun publish(c: Context, data: Map<*, *>) {
            if (data.isNotEmpty() && !active(c)) return
            val expiry = (data["expires"] as? Number)?.toLong() ?: 0L
            prefs(c).edit().putLong("expires", expiry)
                .putInt("today", data["today"] as? Int ?: -1)
                .putInt("days", data["days"] as? Int ?: -1).commit()
            val alarm = c.getSystemService(AlarmManager::class.java)
            val intent = PendingIntent.getBroadcast(c, 0,
                Intent(c, HomeSummary::class.java).setAction("expire"), PendingIntent.FLAG_IMMUTABLE)
            alarm.cancel(intent)
            if (expiry > System.currentTimeMillis()) alarm.setAndAllowWhileIdle(AlarmManager.RTC, expiry, intent)
            render(c)
        }
        private fun render(c: Context) {
            val p = prefs(c)
            val expiry = p.getLong("expires", 0)
            for (id in ids(c)) {
                val days = p.getBoolean("days$id", false)
                val kind = if (days) "days" else "today"
                val n = p.getInt(kind, -1)
                val value = when {
                    expiry == 0L -> "打开更新"
                    expiry <= System.currentTimeMillis() -> "已过期 · 打开更新"
                    n < 0 -> "暂无纪念日"
                    days -> "$n 天"
                    else -> "$n 项"
                }
                val views = RemoteViews(c.packageName, R.layout.home_summary)
                views.setTextViewText(R.id.metric, if (days) "纪念日倒数" else "今日待办")
                val label = if (expiry > System.currentTimeMillis()) {
                    val end = android.text.format.DateFormat.format("HH:mm", expiry)
                    "$value\n有效至 $end"
                } else value
                views.setTextViewText(R.id.value, label)
                views.setOnClickPendingIntent(R.id.summary, PendingIntent.getActivity(c, id,
                    Intent(c, MainActivity::class.java).putExtra("homeSummary", kind)
                        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                views.setOnClickPendingIntent(R.id.mode, PendingIntent.getBroadcast(c, id,
                    Intent(c, HomeSummary::class.java).setAction("switch").putExtra("id", id),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                AppWidgetManager.getInstance(c).updateAppWidget(id, views)
            }
        }
    }
    override fun onReceive(c: Context, intent: Intent) {
        when (intent.action) {
            "switch" -> {
                val id = intent.getIntExtra("id", -1)
                if (id !in ids(c)) return
                val key = "days$id"
                prefs(c).edit().putBoolean(key, !prefs(c).getBoolean(key, false)).apply()
                render(c)
            }
            "expire" -> render(c)
            else -> super.onReceive(c, intent)
        }
    }
    override fun onUpdate(c: Context, manager: AppWidgetManager, ids: IntArray) = render(c)
    override fun onDeleted(c: Context, ids: IntArray) {
        ids.forEach { prefs(c).edit().remove("days$it").apply() }
    }
    override fun onDisabled(c: Context) = publish(c, emptyMap<String, Int>())
}
