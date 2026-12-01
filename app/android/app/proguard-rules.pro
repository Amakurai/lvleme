# Flutter embedding & plugin runtime reflection
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
-dontwarn io.flutter.plugin.**

# Keep LvLeMe Android native entrypoints, platform channels, and receivers
-keep class top.lvleme.lvleme.MainActivity { *; }
-keep class top.lvleme.lvleme.LvLeMeForegroundService { *; }
-keep class top.lvleme.lvleme.LvLeMeForegroundService$* { *; }
-keep class top.lvleme.lvleme.EmergencyAlertActivity { *; }
-keep class top.lvleme.lvleme.EmergencyAlertActivity$* { *; }
-keep class top.lvleme.lvleme.EmergencyAlarmPlayer { *; }
-keep class top.lvleme.lvleme.LvLeMeWidgetProvider { *; }
-keep class top.lvleme.lvleme.LvLeMeWidgetProvider$* { *; }
-keep class top.lvleme.lvleme.BootCompletedReceiver { *; }
-keep class top.lvleme.lvleme.VoiceMediaManager { *; }
-keep class top.lvleme.lvleme.DeviceTelemetryCollector { *; }
-keep class top.lvleme.lvleme.TelemetryLocalStore { *; }
-keep class top.lvleme.lvleme.TelemetryEventBus { *; }

# Preserve Kotlin metadata & annotations used by reflection/plugins
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-keep class kotlin.Metadata { *; }
-dontwarn kotlin.**
-dontwarn kotlinx.**

# Keep AndroidX location/widget/window compat callbacks
-keep interface androidx.core.location.LocationListenerCompat { *; }
