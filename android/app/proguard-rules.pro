# AeroShrink release R8 / ProGuard rules
-keep class com.tbapp.aeroshrink.bridge.** { *; }
-keepclassmembers class com.tbapp.aeroshrink.bridge.** { *; }
-keep class com.tbapp.aeroshrink.billing.** { *; }
-keep class com.android.vending.billing.** { *; }
-dontwarn com.android.billingclient.**
-keep class com.tbapp.aeroshrink.engine.queue.OvernightShrinkWorker { *; }
-keep class com.tbapp.aeroshrink.service.BatchProcessingService { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugin.** { *; }

# Flutter embedding optional Play Store deferred-components references
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
-dontwarn io.flutter.plugin.**
-dontwarn android.**
