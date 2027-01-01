package com.workout.viewer

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream

/**
 * The window of the 3D map: our own page (assets/map3d) in a WebView. A crash of the map's engine
 * closes this window only, the app goes on.
 */
class Map3dFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val ground = ((args as? Map<*, *>)?.get("ground") as? Number)?.toInt() ?: 0
        return Map3dView(context, messenger, viewId, ground)
    }
}

@SuppressLint("SetJavaScriptEnabled")
class Map3dView(context: Context, messenger: BinaryMessenger, id: Int, ground: Int) :
    PlatformView, MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, "runkee/map3d/$id")
    private val main = Handler(Looper.getMainLooper())
    private val assets = context.applicationContext.assets
    private val root = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset("assets/map3d/")
    private var web: WebView? = null
    private val empty = View(context)

    /** What the page says; comes on a thread of the WebView. */
    private inner class Bridge {
        @JavascriptInterface
        fun postMessage(text: String) {
            main.post { if (web != null) channel.invokeMethod("say", text) }
        }
    }

    init {
        channel.setMethodCallHandler(this)
        val w = WebView(context)
        web = w
        w.setBackgroundColor(ground)
        w.isVerticalScrollBarEnabled = false
        w.isHorizontalScrollBarEnabled = false
        w.overScrollMode = View.OVER_SCROLL_NEVER
        w.settings.apply {
            javaScriptEnabled = true
            textZoom = 100
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
        }
        w.addJavascriptInterface(Bridge(), "Runkee")
        w.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(v: WebView, r: WebResourceRequest): WebResourceResponse? {
                val url = r.url
                if (url.host != HOST) return null
                val name = url.lastPathSegment ?: ""
                return try {
                    val type = when (name.substringAfterLast('.')) {
                        "html" -> "text/html"
                        "js" -> "application/javascript"
                        "css" -> "text/css"
                        else -> "text/plain"
                    }
                    WebResourceResponse(type, "utf-8", assets.open(root + name))
                } catch (e: Exception) {
                    WebResourceResponse("text/plain", "utf-8", 404, "Not found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                }
            }

            // nothing opens inside the map
            override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean = true

            override fun onRenderProcessGone(v: WebView, d: RenderProcessGoneDetail): Boolean {
                channel.invokeMethod("say", "{\"e\":\"fail\",\"m\":\"engine gone\"}")
                close()
                return true // true: the app itself lives on
            }
        }
        w.loadUrl("https://$HOST/index.html")
    }

    override fun getView(): View = web ?: empty

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "run") {
            web?.evaluateJavascript(call.arguments as String, null)
            result.success(null)
        } else {
            result.notImplemented()
        }
    }

    private fun close() {
        val w = web ?: return
        web = null
        (w.parent as? ViewGroup)?.removeView(w)
        w.destroy()
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        close()
    }

    private companion object {
        const val HOST = "map3d.runkee.local"
    }
}
