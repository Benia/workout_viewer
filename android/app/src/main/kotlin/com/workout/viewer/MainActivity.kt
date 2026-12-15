package com.workout.viewer

import android.content.Context
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.app.PendingIntent
import android.widget.Toast
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.IntegrityTokenRequest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import android.view.WindowManager
import java.io.File
import java.io.FilterInputStream
import java.io.InputStream
import java.util.zip.ZipInputStream

/** Receives files from "Open with" / "Share", copies them to cache and hands the path to Dart. */
class MainActivity : FlutterActivity() {

    // Highest refresh rate at the current resolution (smooth scrolling on 90/120 Hz screens)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                @Suppress("DEPRECATION")
                val d = windowManager.defaultDisplay
                val cur = d.mode
                val best = d.supportedModes
                    .filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
                    .maxByOrNull { it.refreshRate }
                if (best != null) {
                    val lp = window.attributes
                    lp.preferredDisplayModeId = best.modeId
                    window.attributes = lp
                }
            } catch (_: Exception) {
            }
        }
    }

    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var pickResult: MethodChannel.Result? = null

    companion object {
        private const val PICK_TREE = 4711
        private const val PICK_ZIP = 4712
    }

    // ---- archive import: FIT files streamed out of a (nested) ZIP -----------
    private var zipPickResult: MethodChannel.Result? = null
    private var zipRaw: InputStream? = null
    private var zipStack = ArrayList<ZipInputStream>()
    private var zipRead = 0L
    private var zipSeq = 0

    private inner class Counting(i: InputStream) : FilterInputStream(i) {
        override fun read(): Int {
            val b = super.read()
            if (b >= 0) zipRead++
            return b
        }
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            val n = super.read(b, off, len)
            if (n > 0) zipRead += n
            return n
        }
    }

    private fun zipClose() {
        try { zipStack.firstOrNull()?.close() } catch (_: Exception) {}
        try { zipRaw?.close() } catch (_: Exception) {}
        zipStack = ArrayList()
        zipRaw = null
    }

    /** Up to [max] FIT files from the archive into [dir]; nested ZIPs are entered. */
    private fun zipNext(max: Int, dir: File): Map<String, Any> {
        val out = ArrayList<String>()
        while (out.size < max && zipStack.isNotEmpty()) {
            val z = zipStack.last()
            val e = z.nextEntry
            if (e == null) {
                zipStack.removeAt(zipStack.size - 1) // the outer stream stays open
                continue
            }
            if (e.isDirectory) continue
            val n = e.name.lowercase()
            if (n.endsWith(".zip")) {
                zipStack.add(ZipInputStream(z))
            } else if (Regex(".*\\.(fit|gpx|tcx)(\\.gz)?$").matches(n) ||
                File(n).name == "activities.csv") {
                // keep the original name after a counter: Strava's activities.csv refers to it
                val f = File(dir, "a${zipSeq++}_" + File(e.name).name.replace(Regex("[^A-Za-z0-9._-]"), "_"))
                f.outputStream().use { z.copyTo(it) }
                out.add(f.absolutePath)
            }
        }
        return mapOf("files" to out, "done" to zipStack.isEmpty(), "read" to zipRead)
    }

    // ---- self-update through PackageInstaller -------------------------------------------
    private val installAction get() = "$packageName.INSTALL_STATUS"
    private var installReceiver: BroadcastReceiver? = null

    private fun installApk(f: File) {
        val pi = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(packageName)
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
            if (installReceiver == null) {
                val r = object : BroadcastReceiver() {
                    override fun onReceive(c: Context, i: Intent) {
                        when (i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                                @Suppress("DEPRECATION")
                                val confirm = (if (Build.VERSION.SDK_INT >= 33)
                                    i.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                                else i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT))
                                confirm?.let { startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                            }
                            PackageInstaller.STATUS_SUCCESS -> {}
                            else -> {
                                val msg = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
                                Toast.makeText(c, "Update not installed $msg", Toast.LENGTH_LONG).show()
                            }
                        }
                    }
                }
                if (Build.VERSION.SDK_INT >= 33) {
                    registerReceiver(r, IntentFilter(installAction), Context.RECEIVER_NOT_EXPORTED)
                } else {
                    registerReceiver(r, IntentFilter(installAction))
                }
                installReceiver = r
            }
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= 31) flags = flags or PendingIntent.FLAG_MUTABLE
            val status = PendingIntent.getBroadcast(
                this, id, Intent(installAction).setPackage(packageName), flags
            )
            session.commit(status.intentSender)
            session.close()
        } catch (e: Exception) {
            session.abandon()
            throw e
        }
    }

    override fun onDestroy() {
        installReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        installReceiver = null
        super.onDestroy()
    }

    // Shake detector, listened to only while Dart subscribes (during playback)
    private var shakeListener: SensorEventListener? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/shake").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                    val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                    val acc = sm.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
                        ?: sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
                    val linear = acc.type == Sensor.TYPE_LINEAR_ACCELERATION
                    var last = 0L
                    shakeListener = object : SensorEventListener {
                        override fun onSensorChanged(e: SensorEvent) {
                            val x = e.values[0]; val y = e.values[1]; val z = e.values[2]
                            var g = Math.sqrt((x * x + y * y + z * z).toDouble())
                            if (!linear) g = Math.abs(g - 9.81)
                            val now = System.currentTimeMillis()
                            if (g > 0.8 * 9.81 && now - last > 1200) { // 0.8 g
                                last = now
                                sink.success(now)
                            }
                        }
                        override fun onAccuracyChanged(s: Sensor?, a: Int) {}
                    }
                    sm.registerListener(shakeListener, acc, SensorManager.SENSOR_DELAY_GAME)
                }

                override fun onCancel(args: Any?) {
                    val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                    shakeListener?.let { sm.unregisterListener(it) }
                    shakeListener = null
                }
            })
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/open").also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "getInitialFile") {
                    result.success(pending)
                    pending = null
                } else {
                    result.notImplemented()
                }
            }
        }
        pending = receive(intent)

        // device id for the testers' gift (stays the same when the app is reinstalled)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "id") {
                    result.success(Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: "")
                } else {
                    result.notImplemented()
                }
            }

        // Play Integrity: proves to our own Worker this is a genuine, untampered Play
        // copy before it hands out the tester gift (see worker/src/index.js checkIntegrity)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/integrity")
            .setMethodCallHandler { call, result ->
                if (call.method != "token") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val nonceArg = call.argument<String>("nonce")
                if (nonceArg == null) {
                    result.error("integrity", "no nonce", null)
                    return@setMethodCallHandler
                }
                val manager = IntegrityManagerFactory.create(this)
                manager.requestIntegrityToken(
                    IntegrityTokenRequest.builder().setNonce(nonceArg).build()
                ).addOnSuccessListener { response ->
                    result.success(response.token())
                }.addOnFailureListener { e ->
                    result.error("integrity", e.message, null)
                }
            }

        // Google Play: is a newer version waiting in the store? (Play copy only; for
        // sideloaded copies the check just fails and Dart ignores it)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/playupdate")
            .setMethodCallHandler { call, result ->
                val mgr = AppUpdateManagerFactory.create(this)
                when (call.method) {
                    "check" -> mgr.appUpdateInfo.addOnSuccessListener { info ->
                        val ok = info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE
                        result.success(if (ok) info.availableVersionCode() else 0)
                    }.addOnFailureListener { result.success(0) }
                    "start" -> mgr.appUpdateInfo.addOnSuccessListener { info ->
                        try {
                            val imm = info.isUpdateTypeAllowed(AppUpdateType.IMMEDIATE)
                            val type = if (imm) AppUpdateType.IMMEDIATE else AppUpdateType.FLEXIBLE
                            if (!imm) {
                                val l = object : InstallStateUpdatedListener {
                                    override fun onStateUpdate(state: com.google.android.play.core.install.InstallState) {
                                        if (state.installStatus() == InstallStatus.DOWNLOADED) {
                                            mgr.completeUpdate()
                                            mgr.unregisterListener(this)
                                        }
                                    }
                                }
                                mgr.registerListener(l)
                            }
                            mgr.startUpdateFlowForResult(info, this, AppUpdateOptions.newBuilder(type).build(), 7411)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }.addOnFailureListener { result.success(false) }
                    else -> result.notImplemented()
                }
            }

        // links open in the phone's own browser (never inside the app)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/url")
            .setMethodCallHandler { call, result ->
                if (call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val u = Uri.parse(call.argument<String>("url")!!)
                    if (u.scheme != "https") {
                        result.error("url", "https only", null)
                        return@setMethodCallHandler
                    }
                    startActivity(Intent(Intent.ACTION_VIEW, u).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }

        // share a picture made by the app (the VO2max card) through the system share sheet
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/share")
            .setMethodCallHandler { call, result ->
                if (call.method != "image") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val f = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(this, "$packageName.share", f)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "image/png"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = android.content.ClipData.newRawUri("", uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(send, null))
                    result.success(true)
                } catch (e: Exception) {
                    result.error("share", e.message, null)
                }
            }

        // install a downloaded update over the current app
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/install")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                        startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                        )
                        result.success("permission")
                        return@setMethodCallHandler
                    }
                    // install through an installer session: the app hands the APK over itself
                    // (the old "open the APK" way left the system installer hanging until the
                    // running app was swiped away)
                    installApk(File(call.argument<String>("path")!!))
                    result.success("ok")
                } catch (e: Exception) {
                    result.error("install", e.message, null)
                }
            }

        // archive import (Garmin data export ZIP)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/zip")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> {
                        zipPickResult = result
                        val i = Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("*/*")
                            .putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream")
                            )
                        startActivityForResult(i, PICK_ZIP)
                    }
                    "open" -> background(result) {
                        zipClose()
                        val uri = Uri.parse(call.argument<String>("uri"))
                        var size = -1L
                        var name = ""
                        contentResolver.query(uri, null, null, null, null)?.use { c ->
                            val si = c.getColumnIndex(OpenableColumns.SIZE)
                            val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                            if (c.moveToFirst()) {
                                if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                                if (ni >= 0) name = c.getString(ni) ?: ""
                            }
                        }
                        zipRead = 0
                        val raw = Counting(contentResolver.openInputStream(uri)!!.buffered(1 shl 16))
                        zipRaw = raw
                        zipStack = arrayListOf(ZipInputStream(raw))
                        mapOf("size" to size, "name" to name)
                    }
                    "next" -> background(result) {
                        val dir = File(cacheDir, "zipimport")
                        dir.mkdirs()
                        zipNext(call.argument<Int>("max") ?: 10, dir)
                    }
                    "close" -> {
                        zipClose()
                        result.success(true)
                    }
                    "keepOn" -> {
                        if (call.argument<Boolean>("on") == true)
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // user-chosen folder for workouts (Storage Access Framework)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runkee/folder")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> {
                        pickResult = result
                        val i = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        )
                        startActivityForResult(i, PICK_TREE)
                    }
                    "name" -> background(result) {
                        DocumentFile.fromTreeUri(this, Uri.parse(call.argument<String>("uri")))?.name
                    }
                    "list" -> background(result) {
                        val dir = dirOf(call.argument<String>("uri")!!)
                        dir?.listFiles()?.filter { it.isFile }?.map {
                            mapOf(
                                "name" to (it.name ?: ""),
                                "uri" to it.uri.toString(),
                                "modified" to it.lastModified(),
                                "size" to it.length(),
                            )
                        } ?: emptyList<Map<String, Any>>()
                    }
                    "subdir" -> background(result) {
                        // child folder of the tree, created when missing; its document URI
                        val dir = DocumentFile.fromTreeUri(this, Uri.parse(call.argument<String>("tree")))
                            ?: return@background null
                        val name = call.argument<String>("name")!!
                        val old = call.argument<String>("old")
                        // an old-named folder (files/keys) is renamed instead of making a new one
                        val f = childDir(dir, name)
                            ?: old?.let { o -> childDir(dir, o)?.takeIf { it.renameTo(name) } }
                            ?: dir.createDirectory(name)
                        if (f == null) null else call.argument<String>("tree") + "#sub=" + name
                    }
                    "read" -> background(result) {
                        copyToCache(Uri.parse(call.argument<String>("uri")))
                    }
                    "write" -> background(result) {
                        val dir = dirOf(call.argument<String>("tree")!!) ?: return@background false
                        val name = call.argument<String>("name")!!
                        val old = dir.findFile(name)
                        if (old != null) {
                            if (call.argument<Boolean>("overwrite") == true) old.delete()
                            else return@background false
                        }
                        val mime = if (name.lowercase().endsWith(".zip")) "application/zip"
                        else "application/octet-stream"
                        val f = dir.createFile(mime, name) ?: return@background false
                        contentResolver.openOutputStream(f.uri)!!.use { out ->
                            File(call.argument<String>("path")!!).inputStream().use { it.copyTo(out) }
                        }
                        true
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** A tree URI, or "<tree>#sub=<name>" for a folder inside it (created when missing). */
    private fun dirOf(s: String): DocumentFile? {
        val i = s.indexOf("#sub=")
        if (i < 0) return DocumentFile.fromTreeUri(this, Uri.parse(s))
        val root = DocumentFile.fromTreeUri(this, Uri.parse(s.substring(0, i))) ?: return null
        val n = s.substring(i + 5)
        return childDir(root, n) ?: root.createDirectory(n)
    }

    /** Child folder by name, ignoring case: shared storage is case-insensitive, so an exact
     *  match missed "Files" and createDirectory("files") made "files (1)", "files (2)"… */
    private fun childDir(root: DocumentFile, name: String): DocumentFile? =
        root.listFiles().firstOrNull { it.isDirectory && it.name.equals(name, ignoreCase = true) }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        Thread {
            try {
                val v = work()
                runOnUiThread { result.success(v) }
            } catch (e: Exception) {
                runOnUiThread { result.error("folder", e.message, null) }
            }
        }.start()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_ZIP) {
            zipPickResult?.success(if (resultCode == RESULT_OK) data?.data?.toString() else null)
            zipPickResult = null
            return
        }
        if (requestCode != PICK_TREE) return
        val uri = if (resultCode == RESULT_OK) data?.data else null
        if (uri != null) {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        }
        pickResult?.success(uri?.toString())
        pickResult = null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val path = receive(intent) ?: return
        channel?.invokeMethod("openFile", path)
    }

    private fun receive(intent: Intent?): String? {
        if (intent == null) return null
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
            else -> null
        }
        if (uri == null) return null
        return try {
            copyToCache(uri)
        } catch (e: Exception) {
            null
        }
    }

    private fun copyToCache(uri: Uri): String {
        var name = "shared_file"
        if (uri.scheme == "file") {
            name = File(uri.path ?: name).name
        } else {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && c.moveToFirst()) name = c.getString(idx) ?: name
            }
        }
        val dir = File(cacheDir, "incoming")
        dir.mkdirs()
        val out = File(dir, name.replace('/', '_'))
        contentResolver.openInputStream(uri)!!.use { input ->
            out.outputStream().use { input.copyTo(it) }
        }
        return out.absolutePath
    }
}
