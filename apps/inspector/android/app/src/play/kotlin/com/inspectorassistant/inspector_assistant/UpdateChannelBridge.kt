package com.inspectorassistant.inspector_assistant

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import com.google.android.play.core.appupdate.AppUpdateManager
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Play-channel updater using Google Play In-App Updates (flexible flow).
 * Contains NO private APK installer logic or REQUEST_INSTALL_PACKAGES usage.
 */
class UpdateChannelBridge(
    private val activity: Activity,
    private val flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler {
    private val methodChannel =
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "inspector_assistant/updater")
    private val eventChannel =
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "inspector_assistant/updater_events")
    private val appUpdateManager: AppUpdateManager = AppUpdateManagerFactory.create(activity)
    private var eventSink: EventChannel.EventSink? = null
    private val requestCode = 4812

    private val installListener = InstallStateUpdatedListener { state ->
        when (state.installStatus()) {
            InstallStatus.DOWNLOADING -> {
                eventSink?.success(
                    mapOf(
                        "type" to "progress",
                        "downloaded" to state.bytesDownloaded(),
                        "total" to state.totalBytesToDownload(),
                    ),
                )
            }
            InstallStatus.DOWNLOADED -> {
                eventSink?.success(mapOf("type" to "play_downloaded"))
            }
            InstallStatus.FAILED, InstallStatus.CANCELED -> {
                eventSink?.success(mapOf("type" to "play_failed"))
            }
            else -> Unit
        }
    }

    fun register() {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }
            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
        appUpdateManager.registerListener(installListener)
    }

    fun dispose() {
        appUpdateManager.unregisterListener(installListener)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    fun onUpdateActivityResult(code: Int, result: Int) {
        if (code != requestCode || result == Activity.RESULT_OK) return
        eventSink?.success(mapOf("type" to if (result == Activity.RESULT_CANCELED) "play_canceled" else "play_failed"))
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getInstalledInfo" -> result.success(installedInfo())
            "playCheckForUpdate" -> checkPlayUpdate(result)
            "playStartFlexibleUpdate" -> startFlexibleUpdate(result)
            "playCompleteUpdate" -> {
                if (!activity.hasWindowFocus()) {
                    result.error("PLAY_INSTALL_FAILED", "Return to the app before installing.", null)
                    return
                }
                appUpdateManager.completeUpdate()
                    .addOnSuccessListener { result.success(null) }
                    .addOnFailureListener { result.error("PLAY_INSTALL_FAILED", "Google Play could not complete the update. Try again.", null) }
            }
            else -> result.notImplemented()
        }
    }

    private fun installedInfo(): Map<String, Any> {
        val pm = activity.packageManager
        val pkgName = activity.packageName
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageInfo(pkgName, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(pkgName, PackageManager.GET_SIGNATURES)
        }
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        val certBytes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.firstOrNull()?.toByteArray()
        }
        val certSha256 = certBytes?.let {
            MessageDigest.getInstance("SHA-256").digest(it)
                .joinToString("") { b -> "%02x".format(b) }
        } ?: ""
        return mapOf(
            "packageId" to pkgName,
            "channel" to BuildConfig.DISTRIBUTION_CHANNEL,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to versionCode,
            "sdkInt" to Build.VERSION.SDK_INT,
            "signingCertSha256" to certSha256,
        )
    }

    private fun checkPlayUpdate(result: MethodChannel.Result) {
        appUpdateManager.appUpdateInfo
            .addOnSuccessListener { info ->
                when {
                    info.installStatus() == InstallStatus.DOWNLOADED ->
                        result.success(mapOf("state" to "downloaded"))
                    info.installStatus() == InstallStatus.PENDING ||
                        info.installStatus() == InstallStatus.DOWNLOADING ||
                        info.installStatus() == InstallStatus.INSTALLING ->
                        result.success(mapOf("state" to "downloading"))
                    info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE &&
                        info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE) ->
                        result.success(
                            mapOf(
                                "state" to "available",
                                "availableVersionCode" to info.availableVersionCode(),
                            ),
                        )
                    info.updateAvailability() == UpdateAvailability.UPDATE_NOT_AVAILABLE ->
                        result.success(mapOf("state" to "none"))
                    else -> result.error("PLAY_CHECK_UNAVAILABLE", "Google Play update status is unavailable.", null)
                }
            }
            .addOnFailureListener {
                // Offline/store failure is not proof that no update exists.
                result.error("PLAY_CHECK_UNAVAILABLE", "Google Play could not check for updates.", null)
            }
    }

    private fun startFlexibleUpdate(result: MethodChannel.Result) {
        appUpdateManager.appUpdateInfo
            .addOnSuccessListener { info ->
                val allowed = info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE &&
                    info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE)
                if (!allowed) {
                    result.success(false)
                    return@addOnSuccessListener
                }
                val options = AppUpdateOptions.newBuilder(AppUpdateType.FLEXIBLE).build()
                try {
                    val started = appUpdateManager.startUpdateFlowForResult(info, activity, options, requestCode)
                    result.success(started)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            .addOnFailureListener { result.success(false) }
    }
}
