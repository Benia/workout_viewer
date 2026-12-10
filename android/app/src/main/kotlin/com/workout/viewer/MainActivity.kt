package com.workout.viewer

import android.content.Context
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
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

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
                            if (g > 14 && now - last > 1200) {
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
                    val f = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", f)
                    val i = Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(i)
                    result.success("ok")
                } catch (e: Exception) {
                    result.error("install", e.message, null)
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
                        val dir = DocumentFile.fromTreeUri(this, Uri.parse(call.argument<String>("uri")))
                        dir?.listFiles()?.filter { it.isFile }?.map {
                            mapOf(
                                "name" to (it.name ?: ""),
                                "uri" to it.uri.toString(),
                                "modified" to it.lastModified(),
                                "size" to it.length(),
                            )
                        } ?: emptyList<Map<String, Any>>()
                    }
                    "read" -> background(result) {
                        copyToCache(Uri.parse(call.argument<String>("uri")))
                    }
                    "write" -> background(result) {
                        val dir = DocumentFile.fromTreeUri(this, Uri.parse(call.argument<String>("tree")))
                            ?: return@background false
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
