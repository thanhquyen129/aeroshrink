package com.tbapp.aeroshrink

import android.app.Activity
import android.content.Intent
import android.content.IntentSender
import android.os.Bundle
import com.tbapp.aeroshrink.billing.BillingActivityHost
import com.tbapp.aeroshrink.billing.BillingBridge
import com.tbapp.aeroshrink.bridge.BatchQueueBridge
import com.tbapp.aeroshrink.bridge.BatchQueueHostApi
import com.tbapp.aeroshrink.bridge.BillingHostApi
import com.tbapp.aeroshrink.bridge.IntentSenderConfirmationResult
import com.tbapp.aeroshrink.bridge.MediaEngineBridge
import com.tbapp.aeroshrink.bridge.MediaEngineHostApi
import com.tbapp.aeroshrink.bridge.MediaScannerBridge
import com.tbapp.aeroshrink.bridge.MediaScannerHostApi
import com.tbapp.aeroshrink.bridge.TrashConfirmationHost
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.share.ShareTempSweeper
import com.tbapp.aeroshrink.locale.AppLocaleContextWrapper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicReference

class MainActivity : FlutterActivity(), TrashConfirmationHost {

    private var mediaEngineBridge: MediaEngineBridge? = null
    private var batchQueueBridge: BatchQueueBridge? = null
    private var mediaScannerBridge: MediaScannerBridge? = null
    private var billingBridge: BillingBridge? = null
    private val billingActivityHost = BillingActivityHost()
    private val pendingTrashCallback = AtomicReference<((IntentSenderConfirmationResult) -> Unit)?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        billingActivityHost.attach(this)
        val container = AeroShrinkEngineContainer.getInstance(applicationContext)
        container.trashHostRegistry.attach(this)
        ShareTempSweeper.sweep(applicationContext.cacheDir, container.storageGuard)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        billingActivityHost.attach(this)
        val container = AeroShrinkEngineContainer.getInstance(applicationContext)
        container.trashHostRegistry.attach(this)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, LOCALE_CHANNEL).setMethodCallHandler { call, result ->
            val prefs = applicationContext.getSharedPreferences(
                AppLocaleContextWrapper.PREFS_NAME,
                MODE_PRIVATE,
            )
            when (call.method) {
                "getSavedLocale" -> {
                    result.success(
                        prefs.getString(AppLocaleContextWrapper.KEY_OVERRIDE, AppLocaleContextWrapper.SYSTEM)
                            ?: AppLocaleContextWrapper.SYSTEM,
                    )
                }
                "setSavedLocale" -> {
                    val value = call.arguments as? String ?: AppLocaleContextWrapper.SYSTEM
                    prefs.edit().putString(AppLocaleContextWrapper.KEY_OVERRIDE, value).apply()
                    result.success(null)
                }
                "getRadarViewMode" -> {
                    result.success(prefs.getString(AppLocaleContextWrapper.KEY_RADAR_VIEW, "list") ?: "list")
                }
                "setRadarViewMode" -> {
                    val value = call.arguments as? String ?: "list"
                    val stored = if (value == "thumb") "thumb" else "list"
                    prefs.edit().putString(AppLocaleContextWrapper.KEY_RADAR_VIEW, stored).apply()
                    result.success(null)
                }
                "getThemeOverride" -> {
                    val mode = prefs.getString(KEY_THEME_OVERRIDE, "") ?: ""
                    if (mode != "light" && mode != "dark") {
                        result.success(null)
                    } else {
                        result.success(
                            mapOf(
                                "mode" to mode,
                                "expiresAtMs" to prefs.getLong(KEY_THEME_EXPIRES, 0L),
                            ),
                        )
                    }
                }
                "setThemeOverride" -> {
                    val args = call.arguments as? Map<*, *>
                    val mode = args?.get("mode") as? String
                    val expires = (args?.get("expiresAtMs") as? Number)?.toLong()
                    if (mode != "light" && mode != "dark" || expires == null) {
                        prefs.edit().remove(KEY_THEME_OVERRIDE).remove(KEY_THEME_EXPIRES).apply()
                    } else {
                        prefs.edit()
                            .putString(KEY_THEME_OVERRIDE, mode)
                            .putLong(KEY_THEME_EXPIRES, expires)
                            .apply()
                    }
                    result.success(null)
                }
                "getDeviceSummary" -> {
                    val info = packageManager.getPackageInfo(packageName, 0)
                    val versionName = info.versionName ?: "0"
                    val versionCode = if (android.os.Build.VERSION.SDK_INT >= 28) {
                        info.longVersionCode
                    } else {
                        @Suppress("DEPRECATION")
                        info.versionCode.toLong()
                    }
                    result.success(
                        mapOf(
                            "version" to "$versionName+$versionCode",
                            "os" to "Android ${android.os.Build.VERSION.RELEASE}",
                            "model" to (android.os.Build.MODEL ?: "unknown"),
                        ),
                    )
                }
                "openMailto" -> {
                    val args = call.arguments as? Map<*, *>
                    val recipient = args?.get("recipient") as? String ?: ""
                    val subject = args?.get("subject") as? String ?: ""
                    val body = args?.get("body") as? String ?: ""
                    try {
                        val intent = android.content.Intent(android.content.Intent.ACTION_SENDTO).apply {
                            data = android.net.Uri.parse("mailto:")
                            putExtra(android.content.Intent.EXTRA_EMAIL, arrayOf(recipient))
                            putExtra(android.content.Intent.EXTRA_SUBJECT, subject)
                            putExtra(android.content.Intent.EXTRA_TEXT, body)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        billingBridge?.dispose()
        val billing = BillingBridge(
            context = applicationContext,
            activityHost = billingActivityHost,
        )
        BillingHostApi.setUp(messenger, billing)
        billingBridge = billing

        mediaEngineBridge?.dispose()
        val mediaBridge = MediaEngineBridge(
            container = container,
            binaryMessenger = messenger,
        )
        MediaEngineHostApi.setUp(messenger, mediaBridge)
        mediaBridge.start()
        mediaEngineBridge = mediaBridge

        batchQueueBridge?.dispose()
        val queueBridge = BatchQueueBridge(
            applicationContext = applicationContext,
            container = container,
            binaryMessenger = messenger,
        )
        BatchQueueHostApi.setUp(messenger, queueBridge)
        queueBridge.start()
        batchQueueBridge = queueBridge

        mediaScannerBridge?.dispose()
        val scannerBridge = MediaScannerBridge(
            activity = this,
            container = container,
            binaryMessenger = messenger,
            textureRegistry = flutterEngine.renderer,
        )
        MediaScannerHostApi.setUp(messenger, scannerBridge)
        mediaScannerBridge = scannerBridge
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        mediaScannerBridge?.dispose()
        mediaScannerBridge = null
        MediaScannerHostApi.setUp(messenger, null)

        batchQueueBridge?.dispose()
        batchQueueBridge = null
        BatchQueueHostApi.setUp(messenger, null)

        mediaEngineBridge?.dispose()
        mediaEngineBridge = null
        MediaEngineHostApi.setUp(messenger, null)

        billingBridge?.dispose()
        billingBridge = null
        BillingHostApi.setUp(messenger, null)

        detachTrashHostAndDrainPending()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        billingActivityHost.detach(this)
        detachTrashHostAndDrainPending()
        super.onDestroy()
    }

    override fun launchTrashConfirmation(
        intentSender: IntentSender,
        onResult: (IntentSenderConfirmationResult) -> Unit,
    ) {
        runOnUiThread {
            if (isFinishing || isDestroyed) {
                onResult(IntentSenderConfirmationResult.UNAVAILABLE_ACTIVITY)
                return@runOnUiThread
            }
            val previous = pendingTrashCallback.getAndSet(onResult)
            if (previous != null) {
                previous(IntentSenderConfirmationResult.FAILED)
            }
            try {
                @Suppress("DEPRECATION")
                startIntentSenderForResult(
                    intentSender,
                    REQUEST_CODE_OS_TRASH,
                    null,
                    0,
                    0,
                    0,
                )
            } catch (_: Throwable) {
                val callback = pendingTrashCallback.getAndSet(null)
                callback?.invoke(IntentSenderConfirmationResult.FAILED)
            }
        }
    }

    @Deprecated("Required for FlutterActivity (Activity) IntentSender result delivery.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_CODE_OS_TRASH) {
            val callback = pendingTrashCallback.getAndSet(null)
            if (callback != null) {
                val outcome = if (resultCode == Activity.RESULT_OK) {
                    IntentSenderConfirmationResult.ALLOWED
                } else {
                    IntentSenderConfirmationResult.DENIED
                }
                callback(outcome)
            }
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == MediaScannerBridge.REQUEST_CODE_MEDIA_PERMISSION) {
            mediaScannerBridge?.attachPermissionResult(grantResults)
        }
    }

    private fun detachTrashHostAndDrainPending() {
        runCatching {
            AeroShrinkEngineContainer.getInstance(applicationContext).trashHostRegistry.detach(this)
        }
        val pending = pendingTrashCallback.getAndSet(null)
        pending?.invoke(IntentSenderConfirmationResult.UNAVAILABLE_ACTIVITY)
    }

    companion object {
        private const val REQUEST_CODE_OS_TRASH = 0x5A31
        private const val LOCALE_CHANNEL = "com.tbapp.aeroshrink/locale"
        private const val KEY_THEME_OVERRIDE = "theme_override"
        private const val KEY_THEME_EXPIRES = "theme_override_expires_at_ms"
    }
}
