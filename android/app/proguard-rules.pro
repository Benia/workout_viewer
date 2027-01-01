# Flutter's own engine/plugin glue (the Flutter Gradle plugin already keeps most of this,
# these are a belt-and-braces backstop so a Play/Billing/Sign-in update can't silently break).
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.**  { *; }
-keep class io.flutter.util.**  { *; }
-keep class io.flutter.view.**  { *; }
-keep class io.flutter.**  { *; }
-keep class io.flutter.plugins.**  { *; }

# Google Play Billing (subscriptions) and Play Core
-keep class com.android.billingclient.** { *; }
-keep class com.google.android.play.core.** { *; }
-dontwarn com.android.billingclient.**
-dontwarn com.google.android.play.core.**

# Google Sign-In / Play Services
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.android.gms.**

# Runkee's own method-channel handlers and the FIT/archive model classes: their field
# names are read by reflection-free but position/name-sensitive Dart <-> platform code
-keep class com.workout.viewer.** { *; }

# the page of the 3D map calls the app by name
-keepattributes *Annotation*
-keepclassmembers class * { @android.webkit.JavascriptInterface <methods>; }
