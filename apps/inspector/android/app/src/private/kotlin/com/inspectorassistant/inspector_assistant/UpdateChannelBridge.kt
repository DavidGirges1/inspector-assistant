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
import java.security.KeyStore
import java.util.Locale
import java.security.cert.CertificateFactory
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory

/**
 * Private standalone APK updater bridge:
 * - HTTPS only, explicitly approved redirect hosts, strict timeouts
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
    @Volatile private var disposed = false
    private data class VerifiedDownload(val file: File, val artifact: PrivateUpdateArtifact)
    // Only the exact receipt produced on this bridge can open the installer.
    // A cached APK can be recovered only by verifying it again against a fresh
    // signed release manifest.
    private var verifiedDownload: VerifiedDownload? = null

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
        disposed = true
        executor.shutdownNow()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    // This flavor has no Play update consent activity.
    fun onUpdateActivityResult(requestCode: Int, resultCode: Int) = Unit

    private fun artifactFrom(call: MethodCall) = PrivateUpdateArtifact(
        call.argument<Number>("expectedBytes")?.toLong() ?: -1L,
        call.argument<String>("expectedSha256")?.lowercase(Locale.ROOT) ?: "",
        call.argument<String>("expectedPackageId") ?: "",
        call.argument<Number>("expectedVersionCode")?.toLong() ?: -1L,
        call.argument<String>("expectedSigningCertSha256")?.lowercase(Locale.ROOT) ?: "",
    )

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
                val artifact = try { artifactFrom(call) } catch (e: Exception) {
                    result.error("UPDATE_DOWNLOAD_FAILED", e.message, null)
                    return
                }
                val url = call.argument<String>("url") ?: ""
                val token = call.argument<String>("authToken") ?: ""
                val authOrigin = call.argument<String>("authOrigin") ?: ""
                val pinnedCaPem = call.argument<String>("pinnedCaPem") ?: ""
                val allowedHosts = call.argument<List<String>>("allowedHosts")
                    ?.map { it.trim().lowercase(Locale.ROOT) }?.filter { it.isNotEmpty() }?.toSet() ?: emptySet()
                executor.execute {
                    downloadAndVerify(url, token, authOrigin, artifact, pinnedCaPem, allowedHosts, result)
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
                    try {
                        activity.startActivity(intent)
                    } catch (_: Exception) {
                        result.error("INSTALLER_ERROR", "Android install permission settings could not be opened.", null)
                        return
                    }
                }
                result.success(null)
            }
            "launchInstaller" -> {
                val filePath = call.argument<String>("filePath")
                if (filePath.isNullOrBlank()) {
                    result.error("INVALID_PATH", "Update APK path is missing.", null)
                    return
                }
                val artifact = try { artifactFrom(call) } catch (e: Exception) {
                    result.error("UPDATE_REVALIDATE_FAILED", e.message, null)
                    return
                }
                executor.execute { launchInstaller(filePath, artifact, result) }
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
            info.signingInfo?.apkContentsSigners?.singleOrNull()?.toByteArray()
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.singleOrNull()?.toByteArray()
        }
        return mapOf(
            "packageId" to pkgName,
            "channel" to BuildConfig.DISTRIBUTION_CHANNEL,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to versionCode,
            "sdkInt" to Build.VERSION.SDK_INT,
            "signingCertSha256" to (certBytes?.let { PrivateUpdateArtifact.hex(PrivateUpdateArtifact.newDigest().digest(it)) } ?: ""),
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
        PrivateUpdateArtifact.verifyManifest(payload, Base64.decode(sigB64, Base64.DEFAULT),
            Base64.decode(pubSpkiB64, Base64.DEFAULT))
    } catch (_: Exception) { false }

    private fun buildSslContext(pinnedCaPem: String): SSLContext? {
        if (pinnedCaPem.isBlank()) return null
        val cf = CertificateFactory.getInstance("X.509")
        val anchors = cf.generateCertificates(ByteArrayInputStream(pinnedCaPem.toByteArray(Charsets.UTF_8)))
        if (anchors.isEmpty()) throw SecurityException("Invalid pinned update CA.")
        val ks = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null, null)
            anchors.forEachIndexed { index, cert -> setCertificateEntry("inspector_update_ca_$index", cert) }
        }
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        tmf.init(ks)
        return SSLContext.getInstance("TLS").apply { init(null, tmf.trustManagers, null) }
    }

    private fun verifyInstalled(artifact: PrivateUpdateArtifact) {
        val installed = installedInfo()
        artifact.verifyInstalled(installed["packageId"] as String,
            installed["versionCode"] as Long, installed["signingCertSha256"] as String)
    }

    private fun authorizedUrl(url: URL, allowedHosts: Set<String>): Boolean =
        url.protocol == "https" && url.userInfo == null && url.ref == null &&
            allowedHosts.contains(url.host.lowercase(Locale.ROOT))

    private fun sameOrigin(a: URL, b: URL) = a.protocol == b.protocol &&
        a.host.equals(b.host, ignoreCase = true) &&
        (if (a.port == -1) a.defaultPort else a.port) == (if (b.port == -1) b.defaultPort else b.port)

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
        authOrigin: String,
        artifact: PrivateUpdateArtifact,
        pinnedCaPem: String,
        allowedHosts: Set<String>,
        result: MethodChannel.Result,
    ) {
        verifiedDownload = null
        val updatesDir = File(activity.cacheDir, "updates")
        // Android's archive parser may expect an .apk suffix. Never expose
        // this incomplete file to the installer.
        val tempFile = File(updatesDir, "pending-update.part.apk")
        val finalFile = File(updatesDir, "pending-update.apk")
        var conn: HttpURLConnection? = null
        try {
            if ((!updatesDir.isDirectory && !updatesDir.mkdirs()) ||
                updatesDir.canonicalFile != File(activity.cacheDir.canonicalFile, "updates")) {
                throw IllegalStateException("Private update cache is unavailable.")
            }
            tempFile.delete()
            File(updatesDir, "pending-update.apk.part").delete() // retired partial filename
            verifyInstalled(artifact)
            var currentUrl = URL(urlString)
            if (!authorizedUrl(currentUrl, allowedHosts)) throw SecurityException("Update URL is not approved.")
            // Process death or a canceled installer can leave a valid local
            // download. Reuse it only after full verification, not by filename.
            if (finalFile.isFile) {
                try {
                    artifact.verifyFile(finalFile)
                    verifyApkArchive(finalFile, artifact)
                    verifiedDownload = VerifiedDownload(finalFile.canonicalFile, artifact)
                    mainHandler.post { if (!disposed) result.success(finalFile.absolutePath) }
                    return
                } catch (_: Exception) { finalFile.delete() }
            }
            val freeBytes = StatFs(updatesDir.absolutePath).availableBytes
            val requiredBytes = artifact.bytes * 2 + 32L * 1024L * 1024L
            if (freeBytes < requiredBytes) throw IllegalStateException("Not enough free storage to download this update safely.")
            val sslCtx = buildSslContext(pinnedCaPem)
            val tokenOrigin = if (authToken.isNotBlank()) URL(authOrigin) else null
            for (hop in 0..5) {
                if (!authorizedUrl(currentUrl, allowedHosts)) throw SecurityException("Update redirect host is not approved.")
                val candidate = (currentUrl.openConnection() as HttpsURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 10_000
                    readTimeout = 20_000
                    requestMethod = "GET"
                    setRequestProperty("Cache-Control", "no-store")
                    if (tokenOrigin != null && sameOrigin(currentUrl, tokenOrigin)) {
                        setRequestProperty("Authorization", "Bearer $authToken")
                    }
                    sslCtx?.let { sslSocketFactory = it.socketFactory }
                }
                conn = candidate
                val code = candidate.responseCode
                if (code in listOf(301, 302, 303, 307, 308)) {
                    val loc = candidate.getHeaderField("Location")
                    candidate.disconnect()
                    conn = null
                    if (loc.isNullOrBlank()) throw IllegalStateException("Update redirect was incomplete.")
                    currentUrl = URL(currentUrl, loc)
                    continue
                }
                if (code != HttpURLConnection.HTTP_OK) throw IllegalStateException("Update service returned HTTP $code.")
                break
            }
            val response = conn ?: throw SecurityException("Update download exceeded redirect limit.")
            val digest = PrivateUpdateArtifact.newDigest()
            var total = 0L
            var lastEmit = 0L
            val buffer = ByteArray(64 * 1024)
            response.inputStream.use { input ->
                FileOutputStream(tempFile).use { output ->
                    while (true) {
                        if (disposed || Thread.currentThread().isInterrupted) throw InterruptedException("Update download interrupted.")
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > artifact.bytes) throw SecurityException("Downloaded file exceeded declared size.")
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                        val now = System.currentTimeMillis()
                        if (now - lastEmit >= 120 || total == artifact.bytes) {
                            lastEmit = now
                            postProgress(total, artifact.bytes)
                        }
                    }
                    output.fd.sync()
                }
            }
            if (total != artifact.bytes || PrivateUpdateArtifact.hex(digest.digest()) != artifact.sha256) {
                throw SecurityException("Downloaded update did not match the signed size and checksum.")
            }
            verifyApkArchive(tempFile, artifact)
            // Both files are on the same app-private volume. Do not publish a
            // partially copied APK or fall back to an unverified file.
            if (!tempFile.renameTo(finalFile)) throw IllegalStateException("Could not retain the verified update.")
            verifiedDownload = VerifiedDownload(finalFile.canonicalFile, artifact)
            mainHandler.post { if (!disposed) result.success(finalFile.absolutePath) }
        } catch (e: Exception) {
            tempFile.delete()
            finalFile.delete()
            verifiedDownload = null
            mainHandler.post { if (!disposed) result.error("UPDATE_DOWNLOAD_FAILED", e.message ?: "Update download failed.", null) }
        } finally {
            conn?.disconnect()
        }
    }

    private fun verifyApkArchive(apkFile: File, artifact: PrivateUpdateArtifact) {
        val pm = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) PackageManager.GET_SIGNING_CERTIFICATES else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
        val pkg = pm.getPackageArchiveInfo(apkFile.absolutePath, flags)
            ?: throw SecurityException("Downloaded file is not a valid Android APK.")
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) pkg.longVersionCode else {
            @Suppress("DEPRECATION")
            pkg.versionCode.toLong()
        }
        val signers = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) pkg.signingInfo?.apkContentsSigners else {
            @Suppress("DEPRECATION")
            pkg.signatures
        }
        val certs = signers?.map { PrivateUpdateArtifact.hex(PrivateUpdateArtifact.newDigest().digest(it.toByteArray())) }
            ?.toTypedArray() ?: emptyArray()
        artifact.verifyArchiveIdentity(pkg.packageName, versionCode, certs)
    }

    private fun launchInstaller(filePath: String, artifact: PrivateUpdateArtifact, result: MethodChannel.Result) {
        val receipt = verifiedDownload
        try {
            val expected = File(activity.cacheDir, "updates/pending-update.apk").canonicalFile
            if (receipt == null || receipt.file != expected || File(filePath).canonicalFile != expected ||
                !receipt.artifact.sameArtifact(artifact)) {
                throw SecurityException("The verified update changed. Download the current update again.")
            }
            verifyInstalled(artifact)
            artifact.verifyFile(expected)
            verifyApkArchive(expected, artifact)
            mainHandler.post {
                if (disposed) return@post
                try {
                    if (activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) throw IllegalStateException("Return to the app before installing.")
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !activity.packageManager.canRequestPackageInstalls()) {
                        throw SecurityException("Allow installs from Inspector Assistant in Android settings, then try again.")
                    }
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.update_file_provider", expected)
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    activity.startActivity(intent) // Android owns final install consent and verification.
                    result.success(null)
                } catch (e: Exception) {
                    result.error("INSTALLER_ERROR", e.message ?: "Could not open Android installer.", null)
                }
            }
        } catch (e: Exception) {
            verifiedDownload = null
            mainHandler.post { if (!disposed) result.error("UPDATE_REVALIDATE_FAILED", e.message ?: "Download the verified update again.", null) }
        }
    }
}
