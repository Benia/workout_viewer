package com.workout.viewer

import android.app.Activity
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Runkee Lab only: installs its own updates through a PackageInstaller session. */
object SelfUpdate {
    private var receiver: BroadcastReceiver? = null
    private var sessionId = -1 // the session made here; any other status is ignored
    private var failText = "Update not installed"

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        // opened by its icon: the "is updated" notification has done its work
        (activity.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancel(UpdatedReceiver.ID)
        MethodChannel(messenger, "runkee/install").setMethodCallHandler { call, result ->
            if (call.method == "notify") {
                // texts for the notification after the update, and the permission to show it
                activity.getSharedPreferences(UpdatedReceiver.PREFS, Context.MODE_PRIVATE).edit()
                    .putString("title", call.argument<String>("title"))
                    .putString("text", call.argument<String>("text"))
                    .apply()
                val perm = "android.permission.POST_NOTIFICATIONS"
                if (Build.VERSION.SDK_INT >= 33 &&
                    activity.checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED
                ) activity.requestPermissions(arrayOf(perm), 7421)
                result.success(true)
                return@setMethodCallHandler
            }
            if (call.method != "install") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                call.argument<String>("failText")?.let { failText = it }
                if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
                    activity.startActivity(
                        Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${activity.packageName}")
                        )
                    )
                    result.success("permission")
                    return@setMethodCallHandler
                }
                install(activity, File(call.argument<String>("path")!!))
                result.success("ok")
            } catch (e: Exception) {
                result.error("install", e.message, null)
            }
        }
    }

    fun detach(activity: Activity) {
        receiver?.let { try { activity.unregisterReceiver(it) } catch (_: Exception) {} }
        receiver = null
    }

    private fun install(a: Activity, f: File) {
        val pi = a.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(a.packageName)
        if (Build.VERSION.SDK_INT >= 31) {
            // later updates from Runkee itself may go without the extra confirmation
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = pi.createSession(params)
        val session = pi.openSession(id)
        try {
            f.inputStream().use { input ->
                session.openWrite("runkee.apk", 0, f.length()).use { out ->
                    input.copyTo(out, 1 shl 16)
                    session.fsync(out)
                }
            }
            sessionId = id
            val action = "${a.packageName}.INSTALL_STATUS"
            if (receiver == null) {
                val r = statusReceiver(a)
                // closed to other apps on every Android version
                ContextCompat.registerReceiver(a, r, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
                receiver = r
            }
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= 31) flags = flags or PendingIntent.FLAG_MUTABLE
            val status = PendingIntent.getBroadcast(a, id, Intent(action).setPackage(a.packageName), flags)
            session.commit(status.intentSender)
            session.close()
        } catch (e: Exception) {
            session.abandon()
            throw e
        }
    }

    private fun statusReceiver(a: Activity) = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            if (sessionId < 0 || i.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != sessionId) return
            when (i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    @Suppress("DEPRECATION")
                    val confirm = if (Build.VERSION.SDK_INT >= 33)
                        i.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    else i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                    val safe = confirm?.let { systemInstaller(a, it) }
                    if (safe == null) fail(c, "") else try {
                        a.startActivity(safe)
                    } catch (e: Exception) {
                        fail(c, e.message ?: "")
                    }
                }
                PackageInstaller.STATUS_SUCCESS -> sessionId = -1
                else -> {
                    sessionId = -1
                    fail(c, i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "")
                }
            }
        }
    }

    /**
     * The confirmation screen, only when it belongs to a system app other than Runkee. No list
     * of package names: phone makers ship installers of their own (com.miui.packageinstaller…).
     */
    private fun systemInstaller(c: Context, i: Intent): Intent? {
        val info = c.packageManager.resolveActivity(i, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo
            ?: c.packageManager.resolveActivity(i, 0)?.activityInfo
            ?: return null
        val system = ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP
        if (info.packageName == c.packageName || !info.exported) return null
        if (info.applicationInfo.flags and system == 0) return null
        return Intent(i).apply {
            setClassName(info.packageName, info.name) // exactly the screen that was checked
            flags = Intent.FLAG_ACTIVITY_NEW_TASK // and no access grants passed along
        }
    }

    private fun fail(c: Context, why: String) =
        Toast.makeText(c, "$failText $why".trim(), Toast.LENGTH_LONG).show()
}
