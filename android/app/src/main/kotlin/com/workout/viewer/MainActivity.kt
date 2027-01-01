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
import android.provider.DocumentsContract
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
import java.util.zip.GZIPInputStream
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
    private var zipStrava = false // activities.csv met: only its activities folder counts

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
            // Strava: planned routes lie beside the workouts, as the same GPX
            if (Regex("(^|.*/)routes/.*").matches(n)) continue
            if (zipStack.size == 1) { // an archive inside another one says nothing about its neighbours
                if (File(n).name == "activities.csv") zipStrava = true
                else if (zipStrava && !Regex("(^|.*/)activities/.*").matches(n)) continue
            }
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

    override fun onDestroy() {
        SelfUpdate.detach(this)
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
                if (call.method != "image" && call.method != "text") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val f = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(this, "$packageName.share", f)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = if (call.method == "text") "text/plain" else "image/png"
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

        // Runkee Lab installs its own updates; in the Play build this does nothing
        SelfUpdate.attach(this, flutterEngine.dartExecutor.binaryMessenger)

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
                        zipStrava = false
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
                        // an unreachable folder is an error, never "empty": the caller keeps what it knew
                        val at = call.argument<String>("uri")!!
                        if (call.argument<Boolean>("make") == false && !subExists(at))
                            return@background emptyList<Any>()
                        val dir = dirOf(at) ?: throw Exception("no folder")
                        childrenOf(dir).filter { !it.isDir }.map {
                            mapOf(
                                "name" to it.name,
                                "uri" to it.uri.toString(),
                                "modified" to it.modified,
                                "size" to it.size,
                            )
                        }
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
                        copyToCache(Uri.parse(call.argument<String>("uri")), call.argument<Boolean>("own") == true)
                    }
                    "write" -> background(result) {
                        val dir = dirOf(call.argument<String>("tree")!!) ?: return@background false
                        val name = call.argument<String>("name")!!
                        val old = childrenOf(dir).firstOrNull { it.name == name }
                        if (old != null) {
                            if (call.argument<Boolean>("overwrite") == true)
                                DocumentsContract.deleteDocument(contentResolver, old.uri)
                            else return@background false
                        }
                        val mime = if (name.lowercase().endsWith(".zip")) "application/zip"
                        else "application/octet-stream"
                        val f = dir.createFile(mime, name) ?: return@background false
                        try {
                            contentResolver.openOutputStream(f.uri)!!.use { out ->
                                File(call.argument<String>("path")!!).inputStream().use { it.copyTo(out) }
                            }
                        } catch (e: Exception) {
                            f.delete() // half a file is worse than none
                            throw e
                        }
                        true
                    }
                    "heads" -> background(result) {
                        val names = call.argument<List<String>>("names")!!
                        call.argument<List<String>>("uris")!!.mapIndexed { i, u ->
                            try { headOf(Uri.parse(u), names[i]) } catch (_: Exception) { null }
                        }
                    }
                    "move" -> background(result) {
                        moveFile(
                            Uri.parse(call.argument<String>("uri")),
                            call.argument<String>("name")!!,
                            dirOf(call.argument<String>("tree")!!) ?: return@background null
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private class Child(val name: String, val uri: Uri, val modified: Long, val size: Long, val isDir: Boolean)

    /** Everything in a folder with ONE query. DocumentFile asks the system four or five times
     *  per file, which took seconds in a folder with hundreds of workouts. */
    private fun childrenOf(dir: DocumentFile): List<Child> {
        val kids = DocumentsContract.buildChildDocumentsUriUsingTree(
            dir.uri, DocumentsContract.getDocumentId(dir.uri)
        )
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val out = ArrayList<Child>()
        val cur = contentResolver.query(kids, cols, null, null, null) ?: throw Exception("folder did not answer")
        cur.use { c ->
            while (c.moveToNext()) {
                out.add(
                    Child(
                        c.getString(1) ?: "",
                        // the same address DocumentFile gives, so the kept figures stay valid
                        DocumentsContract.buildDocumentUriUsingTree(dir.uri, c.getString(0)),
                        if (c.isNull(2)) 0L else c.getLong(2),
                        if (c.isNull(3)) 0L else c.getLong(3),
                        c.getString(4) == DocumentsContract.Document.MIME_TYPE_DIR,
                    )
                )
            }
        }
        return out
    }

    /** The first bytes of a workout file; of the FIT inside when it is packed. */
    private fun headOf(uri: Uri, name: String): ByteArray? {
        contentResolver.openInputStream(uri)!!.buffered().use { raw ->
            var s: InputStream = raw
            var n = name.lowercase()
            if (n.endsWith(".zip")) {
                val z = ZipInputStream(raw)
                while (true) {
                    val e = z.nextEntry ?: return ByteArray(0)
                    n = e.name.lowercase()
                    if (!e.isDirectory && Regex(".*\\.fit(\\.gz)?$").matches(n)) break
                }
                s = z
            }
            if (n.endsWith(".gz")) s = GZIPInputStream(s)
            val b = ByteArray(1024)
            var got = 0
            while (got < b.size) {
                val r = s.read(b, got, b.size - got)
                if (r < 0) break
                got += r
            }
            return b.copyOf(got)
        }
    }

    /** Copies the file into [dir] and only then, when every byte is there, deletes the old one.
     *  A name already taken gets " (2)", unless it is the same file: then only the old one goes. */
    private fun moveFile(from: Uri, name: String, dir: DocumentFile): String? {
        val bytes = contentResolver.openInputStream(from)!!.use { it.readBytes() }
        fun same(u: Uri) = contentResolver.openInputStream(u)?.use { it.readBytes().contentEquals(bytes) } == true
        val there = childrenOf(dir)
        val twin = there.firstOrNull { it.name == name && !it.isDir }
        var free = name
        if (twin == null || !same(twin.uri)) {
            val dot = name.lastIndexOf('.').let { if (it < 0) name.length else it }
            var k = 2
            while (there.any { it.name.equals(free, ignoreCase = true) })
                free = name.substring(0, dot) + " (" + k++ + ")" + name.substring(dot)
            val mime = if (free.lowercase().endsWith(".zip")) "application/zip" else "application/octet-stream"
            val f = dir.createFile(mime, free) ?: return null
            try {
                contentResolver.openOutputStream(f.uri)!!.use { it.write(bytes) }
                if (!same(f.uri)) throw Exception("copy differs")
            } catch (e: Exception) {
                f.delete()
                throw e
            }
        }
        return if (DocumentsContract.deleteDocument(contentResolver, from)) free else null
    }

    /** Is the folder "<tree>#sub=<name>" there? A plain tree always counts as there. */
    private fun subExists(s: String): Boolean {
        val i = s.indexOf("#sub=")
        if (i < 0) return true
        val root = DocumentFile.fromTreeUri(this, Uri.parse(s.substring(0, i))) ?: throw Exception("no folder")
        return childDir(root, s.substring(i + 5)) != null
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

    private val ownCopies = java.util.concurrent.atomic.AtomicInteger()

    /** [own]: a copy no one else has; whoever asked for it deletes it. */
    private fun copyToCache(uri: Uri, own: Boolean = false): String {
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
        val to = if (own) File(dir, "own_${ownCopies.incrementAndGet() % 50}").apply { mkdirs() } else dir
        val out = File(to, name.replace('/', '_'))
        contentResolver.openInputStream(uri)!!.use { input ->
            out.outputStream().use { input.copyTo(it) }
        }
        return out.absolutePath
    }
}
