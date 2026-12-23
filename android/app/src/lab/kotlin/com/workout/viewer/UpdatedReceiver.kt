package com.workout.viewer

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import java.util.Locale

/**
 * Runkee Lab only. Android closes an app to replace it and does not let it open itself again;
 * so the fresh version, once in place, puts up a notification that opens it.
 */
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) {
        if (i.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val open = c.packageManager.getLaunchIntentForPackage(c.packageName) ?: return
        val nm = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val p = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ru = Locale.getDefault().language == "ru"
        val title = p.getString("title", null) ?: if (ru) "Runkee Lab обновлён" else "Runkee Lab is updated"
        val text = p.getString("text", null) ?: if (ru) "Нажми, чтобы открыть" else "Tap to open"
        val b = if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, title, NotificationManager.IMPORTANCE_HIGH))
            Notification.Builder(c, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(c)
        }
        b.setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setContentIntent(
                PendingIntent.getActivity(c, 0, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            )
        try {
            nm.notify(ID, b.build())
        } catch (_: Exception) { // notifications not allowed
        }
    }

    companion object {
        const val PREFS = "runkee_update"
        const val ID = 6100
        private const val CHANNEL = "updated"
    }
}
