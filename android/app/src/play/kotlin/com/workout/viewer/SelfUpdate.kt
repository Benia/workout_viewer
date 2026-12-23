package com.workout.viewer

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger

/** Google Play updates this copy itself: there is no installer code in the Play build. */
object SelfUpdate {
    fun attach(activity: Activity, messenger: BinaryMessenger) {}
    fun detach(activity: Activity) {}
}
