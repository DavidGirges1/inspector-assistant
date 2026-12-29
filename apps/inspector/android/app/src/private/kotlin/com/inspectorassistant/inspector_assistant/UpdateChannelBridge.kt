package com.inspectorassistant.inspector_assistant

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.Settings
import android.util.Base64
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyFactory
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.X509EncodedKeySpec
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory

/**
 * Private standalone APK updater bridge:
 * - HTTPS only, no cross-host redirects, strict timeouts
 * - ECDSA P-256 (SHA256withECDSA) manifest signature verification
 * - Disk space check before download (2x APK + 32 MiB margin)
 * - Streaming SHA-256 + exact byte length verification
 * - Package archive ID, versionCode, and signing certificate check
 * - Android FileProvider + user-confirmed ACTION_VIEW installer
 */
class UpdateChannelBridge(
    private val activity: Activity,
    private val flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler {
    private val methodChannel =
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "inspector_assistant/updater")
    private val eventChannel =
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "inspector_assistant/updater_events")
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null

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
    }

    fun dispose() {
        executor.shutdownNow()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getInstalledInfo" -> result.success(installedInfo())
            "isNetworkConnected" -> result.success(isNetworkConnected())
            "verifySignature" -> {
                val payload = call.argument<ByteArray>("payload")
                val sigB64 = call.argument<String>("signatureBase64")
                val pubB64 = call.argument<String>("publicKeySpkiBase64")
                if (payload == null || sigB64.isNullOrBlank() || pubB64.isNullOrBlank()) {
                    result.success(false)
                    return
                }
                result.success(verifyEcdsa(payload, sigB64, pubB64))
            }
            "downloadAndVerifyApk" -> {
                val url = call.argument<String>("url") ?: ""
                val authToken = call.argument<String>("authToken") ?: ""
                val expectedBytes = (call.argument<Number>("expectedBytes"))?.toLong() ?: -1L
                val expectedSha = call.argument<String>("expectedSha256")?.lowercase() ?: ""
                val expectedPkg = call.argument<String>("expectedPackageId") ?: ""
                val expectedCode = (call.argument<Number>("expectedVersionCode"))?.toLong() ?: -1L
                val expectedCert = call.argument<String>("expectedSigningCertSha256")?.lowercase() ?: ""
                val pinnedCaPem = call.argument<String>("pinnedCaPem") ?: ""
                val allowedHosts = call.argument<List<String>>("allowedHosts")
                    ?.map { it.trim().lowercase() }
                    ?.filter { it.isNotEmpty() }
                    ?.toSet()
                    ?: emptySet()
                executor.execute {
                    downloadAndVerify(
                        url, authToken, expectedBytes, expectedSha,
                        expectedPkg, expectedCode, expectedCert, pinnedCaPem, allowedHosts, result,
                    )
                }
            }
            "canRequestPackageInstalls" -> {
                val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    activity.packageManager.canRequestPackageInstalls()
                } else {
                    true
                }
                result.success(ok)
            }
            "openUnknownAppSourcesSettings" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val intent = Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:${activity.packageName}"),
                    )
                    activity.startActivity(intent)
                }
                result.success(null)
            }
            "launchInstaller" -> {
                val filePath = call.argument<String>("filePath")
                if (filePath.isNullOrBlank()) {
                    result.error("INVALID_PATH", "Update APK path is missing.", null)
                    return
                }
                launchInstaller(filePath, result)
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
        return mapOf(
            "packageId" to pkgName,
            "channel" to BuildConfig.DISTRIBUTION_CHANNEL,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to versionCode,
            "sdkInt" to Build.VERSION.SDK_INT,
            "signingCertSha256" to (certBytes?.let(::sha256Hex) ?: ""),
        )
    }

    private fun isNetworkConnected(): Boolean {
        val cm = activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    private fun verifyEcdsa(payload: ByteArray, sigB64: String, pubSpkiB64: String): Boolean = try {
        val pubDer = Base64.decode(pubSpkiB64, Base64.DEFAULT)
        val sigBytes = Base64.decode(sigB64, Base64.DEFAULT)
        val key = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(pubDer))
        val verifier = Signature.getInstance("SHA256withECDSA")
        verifier.initVerify(key)
        verifier.update(payload)
        verifier.verify(sigBytes)
    } catch (_: Exception) {
        false
    }

    private fun buildSslContext(pinnedCaPem: String): SSLContext? {
        if (pinnedCaPem.isBlank()) return null
        val cf = CertificateFactory.getInstance("X.509")
        val cert = cf.generateCertificate(
            ByteArrayInputStream(pinnedCaPem.toByteArray(Charsets.UTF_8)),
        ) as X509Certificate
        val ks = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null, null)
            setCertificateEntry("inspector_update_ca", cert)
        }
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        tmf.init(ks)
        return SSLContext.getInstance("TLS").apply { init(null, tmf.trustManagers, null) }
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }

    private fun postProgress(downloaded: Long, total: Long) {
        mainHandler.post {
            eventSink?.success(
                mapOf(
                    "type" to "progress",
                    "downloaded" to downloaded,
                    "total" to total,
                ),
            )
        }
    }

    private fun downloadAndVerify(
        urlString: String,
        authToken: String,
        expectedBytes: Long,
        expectedSha256: String,
        expectedPackageId: String,
        expectedVersionCode: Long,
        expectedSigningCertSha256: String,
        pinnedCaPem: String,
        allowedHosts: Set<String>,
        result: MethodChannel.Result,
    ) {
        val updatesDir = File(activity.cacheDir, "updates").apply { mkdirs() }
        val tempFile = File(updatesDir, "pending-update.apk.part")
        val finalFile = File(updatesDir, "pending-update.apk")
        tempFile.delete()
        var conn: HttpURLConnection? = null
        try {
            if (expectedBytes <= 0 || expectedSha256.length != 64) {
                throw IllegalArgumentException("Invalid expected artifact metadata.")
            }
            val freeBytes = StatFs(updatesDir.absolutePath).availableBytes
            val requiredBytes = expectedBytes * 2 + 32L * 1024L * 1024L
            if (freeBytes < requiredBytes) {
                throw IllegalStateException("Not enough free storage to download this update safely.")
            }
            var currentUrl = URL(urlString)
            val initialHost = currentUrl.host.lowercase()
            val sslCtx = buildSslContext(pinnedCaPem)
            val effectiveAllowed = if (allowedHosts.isEmpty()) setOf(initialHost) else allowedHosts
            var opened: HttpsURLConnection? = null
            for (hop in 0..5) {
                if (currentUrl.protocol != "https") {
                    throw SecurityException("Only HTTPS update downloads are permitted.")
                }
                if (!effectiveAllowed.contains(currentUrl.host.lowercase())) {
                    throw SecurityException("Update redirect host is not approved: ${currentUrl.host}.")
                }
                val candidate = (currentUrl.openConnection() as HttpsURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 10_000
                    readTimeout = 20_000
                    requestMethod = "GET"
                    setRequestProperty("Cache-Control", "no-store")
                    if (authToken.isNotBlank() && currentUrl.host.lowercase() == initialHost) {
                        setRequestProperty("Authorization", "Bearer $authToken")
                    }
                    sslCtx?.let { sslSocketFactory = it.socketFactory }
                }
                val code = candidate.responseCode
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                    val loc = candidate.getHeaderField("Location")
                    candidate.disconnect()
                    if (loc.isNullOrBlank()) {
                        throw IllegalStateException("Update server returned redirect without Location.")
                    }
                    currentUrl = URL(currentUrl, loc)
                    continue
                }
                if (code != HttpURLConnection.HTTP_OK) {
                    candidate.disconnect()
                    throw IllegalStateException("Update server returned HTTP $code.")
                }
                opened = candidate
                break
            }
            conn = opened ?: throw SecurityException("Update download exceeded redirect limit.")
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            var lastEmit = 0L
            val buffer = ByteArray(64 * 1024)
            conn.inputStream.use { input ->
                FileOutputStream(tempFile).use { output ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > expectedBytes) {
                            throw SecurityException("Downloaded file exceeded declared size.")
                        }
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                        val now = System.currentTimeMillis()
                        if (now - lastEmit >= 120 || total == expectedBytes) {
                            lastEmit = now
                            postProgress(total, expectedBytes)
                        }
                    }
                    output.fd.sync()
                }
            }
            if (total != expectedBytes) {
                throw SecurityException("Downloaded update was incomplete ($total of $expectedBytes bytes).")
            }
            val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
            if (actualSha != expectedSha256) {
                throw SecurityException("Downloaded update SHA-256 verification failed.")
            }
            verifyApkArchive(tempFile, expectedPackageId, expectedVersionCode, expectedSigningCertSha256)
            finalFile.delete()
            if (!tempFile.renameTo(finalFile)) {
                tempFile.copyTo(finalFile, overwrite = true)
                tempFile.delete()
            }
            mainHandler.post { result.success(finalFile.absolutePath) }
        } catch (e: Exception) {
            tempFile.delete()
            finalFile.delete()
            mainHandler.post {
                result.error(
                    "UPDATE_DOWNLOAD_FAILED",
                    e.message ?: "Update download failed.",
                    null,
                )
            }
        } finally {
            conn?.disconnect()
        }
    }

    private fun verifyApkArchive(
        apkFile: File,
        expectedPackageId: String,
        expectedVersionCode: Long,
        expectedSigningCertSha256: String,
    ) {
        val pm = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
        val pkg = pm.getPackageArchiveInfo(apkFile.absolutePath, flags)
            ?: throw SecurityException("Downloaded file is not a valid Android APK.")
        if (pkg.packageName != expectedPackageId) {
            throw SecurityException("APK package ID mismatch: ${pkg.packageName}.")
        }
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pkg.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            pkg.versionCode.toLong()
        }
        if (versionCode != expectedVersionCode) {
            throw SecurityException("APK versionCode mismatch: $versionCode.")
        }
        val certs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pkg.signingInfo?.apkContentsSigners?.map { sha256Hex(it.toByteArray()) } ?: emptyList()
        } else {
            @Suppress("DEPRECATION")
            pkg.signatures?.map { sha256Hex(it.toByteArray()) } ?: emptyList()
        }
        if (expectedSigningCertSha256.isNotBlank() && !certs.contains(expectedSigningCertSha256)) {
            throw SecurityException("APK signing certificate does not match expected key.")
        }
    }

    private fun launchInstaller(filePath: String, result: MethodChannel.Result) {
        try {
            val file = File(filePath)
            val updatesDir = File(activity.cacheDir, "updates").canonicalFile
            if (!file.exists() || !file.canonicalFile.startsWith(updatesDir)) {
                result.error("INVALID_FILE", "Verified update APK was not found.", null)
                return
            }
            val uri = FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.update_file_provider",
                file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("INSTALLER_ERROR", e.message ?: "Could not launch Android installer.", null)
        }
    }
}
