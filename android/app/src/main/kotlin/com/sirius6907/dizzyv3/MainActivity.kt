package com.sirius6907.dizzyv3

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.example.playtorrio/power"
    private var wifiLock: WifiManager.WifiLock? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireLocks" -> {
                    try {
                        // 1. High-Performance Low-Latency Wi-Fi Lock
                        if (wifiLock == null) {
                            val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                            val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                            } else {
                                WifiManager.WIFI_MODE_FULL_HIGH_PERF
                            }
                            wifiLock = wifiManager?.createWifiLock(lockMode, "playtorrio:stream_wifi")?.apply {
                                setReferenceCounted(false)
                            }
                        }
                        if (wifiLock?.isHeld == false) {
                            wifiLock?.acquire()
                        }

                        // 2. Partial Wake Lock (prevents CPU sleep during streaming)
                        if (wakeLock == null) {
                            val powerManager = applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                            wakeLock = powerManager?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "playtorrio:stream_wake")?.apply {
                                setReferenceCounted(false)
                            }
                        }
                        if (wakeLock?.isHeld == false) {
                            wakeLock?.acquire(3 * 60 * 60 * 1000L) // 3 hours timeout safety
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("LOCK_ERROR", e.message, null)
                    }
                }
                "releaseLocks" -> {
                    try {
                        if (wifiLock?.isHeld == true) {
                            wifiLock?.release()
                        }
                        if (wakeLock?.isHeld == true) {
                            wakeLock?.release()
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("LOCK_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Zero-dep system share sheet (ACTION_SEND chooser).
        // Called by NativeShare.shareText; no share_plus needed.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/share").setMethodCallHandler { call, result ->
            when (call.method) {
                "shareText" -> {
                    try {
                        val text = call.argument<String>("text").orEmpty()
                        if (text.isEmpty()) {
                            result.success(false)
                        } else {
                            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, text)
                            }
                            startActivity(Intent.createChooser(sendIntent, "Share invite"))
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error("SHARE_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 18+ private mode: FLAG_SECURE blanks screenshots and the Android
        // recents thumbnail while the adult surface is on screen. Mirrors
        // PrivateModeShield.setSecure in lib/services/adult.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/secure").setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    try {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SECURE_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Phase K3: microphone foreground service — start/stop the ongoing        // call notification that keeps LiveKit alive with the screen off.
        // Phase K2/K3: background services need the engine to talk back.
        DownloadForegroundService.engine = flutterEngine
        MediaPlaybackService.engine = flutterEngine

        // Phase K1: now-playing media session. Dart owns playback and
        // publishes what is on deck; MediaPlaybackService renders it as a
        // MediaStyle notification bound to a MediaSessionCompat and sends
        // transport presses back over this same channel. This handler is the
        // only thing that ever starts the service — without it every publish
        // threw MissingPluginException, so no notification was ever shown and
        // no lock-screen / Bluetooth controls existed.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MediaPlaybackService.CH).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "show", "update", "hide" -> {
                        val hide = call.method == "hide"
                        val intent = Intent(this, MediaPlaybackService::class.java)
                            .putExtra("cmd", if (hide) "hide" else "show")
                        if (!hide) {
                            val args = call.arguments as? Map<*, *>
                            intent.putExtra("title", args?.get("title") as? String ?: "Dizzy")
                            intent.putExtra("subtitle", args?.get("subtitle") as? String)
                            intent.putExtra("playing", args?.get("playing") as? Boolean ?: false)
                            intent.putExtra(
                                "positionMs",
                                (args?.get("positionMs") as? Number)?.toLong() ?: 0L
                            )
                            intent.putExtra(
                                "durationMs",
                                (args?.get("durationMs") as? Number)?.toLong() ?: 0L
                            )
                            intent.putExtra("art", args?.get("art") as? String)
                        }
                        if (hide) {
                            // No foreground obligation on the way down, and a
                            // background startService may be refused — stopping
                            // the service still clears the notification.
                            try {
                                startService(intent)
                            } catch (_: IllegalStateException) {
                                stopService(Intent(this, MediaPlaybackService::class.java))
                            }
                        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // Android 12+ can refuse a background foreground-start. The
                // music must keep playing, so report it and let Dart retry.
                result.error("MEDIA_SERVICE", e.message, null)
            }
        }

        // Phase K2: downloads foreground service. Same shape as the media
        // handler above — Dart publishes one aggregate progress notification
        // and this is the only thing that starts the service, so without it
        // DownloadFgBridge.show() threw MissingPluginException and progress
        // never appeared outside the app.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DownloadForegroundService.CH).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "show" -> {
                        val args = call.arguments as? Map<*, *>
                        val active = (args?.get("active") as? Number)?.toInt() ?: 0
                        val percent = (args?.get("percent") as? Number)?.toInt() ?: 0
                        val label = args?.get("label") as? String ?: ""
                        if (active <= 0) {
                            stopService(Intent(this, DownloadForegroundService::class.java))
                        } else {
                            val intent = Intent(this, DownloadForegroundService::class.java)
                                .putExtra("active", active)
                                .putExtra("percent", percent)
                                .putExtra("label", label)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                        }
                        result.success(true)
                    }
                    "stop" -> {
                        stopService(Intent(this, DownloadForegroundService::class.java))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // A refused foreground start must not kill the download
                // itself; report it so Dart can retry on the next tick.
                result.error("DOWNLOAD_SERVICE", e.message, null)
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/voice").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        val room = call.argument<String>("room") ?: ""
                        val intent = Intent(this, VoiceForegroundService::class.java)
                            .putExtra(VoiceForegroundService.EXTRA_ROOM, room)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("VOICE_START", e.message, null)
                    }
                }
                "stop" -> {
                    try {
                        stopService(Intent(this, VoiceForegroundService::class.java))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("VOICE_STOP", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Staged-update install (Phase I2): hand a locally verified APK to the
        // system installer through the OTA plugin's own FileProvider (already
        // registered in the manifest) with an explicit read grant.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/install").setMethodCallHandler { call, result ->
            when (call.method) {
                // Read-only probe of a downloaded APK. Dart calls this right
                // after the sha256 check so a bad release asset is caught
                // while the UI can still say something useful.
                "inspectApk" -> {
                    try {
                        val path = call.argument<String>("path").orEmpty()
                        val expectedVersion = call.argument<String>("expectedVersion")
                        if (path.isEmpty() || !java.io.File(path).exists()) {
                            result.error("APK_MISSING", "apk_not_found", null)
                        } else {
                            val probe = probeApk(path)
                            if (probe == null) {
                                result.error("INVALID_APK", "apk_unreadable", null)
                            } else {
                                val check = checkApk(probe, expectedVersion)
                                if (check == null) {
                                    result.success(
                                        mapOf(
                                            "versionCode" to probe.versionCode,
                                            "versionName" to probe.versionName,
                                            "packageName" to probe.packageName,
                                            "certSha256" to probe.certSha256,
                                        )
                                    )
                                } else {
                                    result.error(check.code, check.message, check.details)
                                }
                            }
                        }
                    } catch (e: Exception) {
                        result.error("INSPECT_ERROR", e.message, null)
                    }
                }
                "installApk" -> {
                    try {
                        val path = call.argument<String>("path").orEmpty()
                        val expectedVersion = call.argument<String>("expectedVersion")
                        val file = java.io.File(path)
                        val probe = if (path.isEmpty() || !file.exists()) null else probeApk(path)
                        val check = if (probe == null) null else checkApk(probe, expectedVersion)
                        if (path.isEmpty() || !file.exists()) {
                            result.success(false)
                        } else if (probe == null) {
                            // Truncated / not an APK at all: the installer would
                            // open on "package not valid" with no explanation.
                            result.error("INVALID_APK", "apk_unreadable", mapOf("path" to path))
                        } else if (check != null) {
                            result.error(check.code, check.message, check.details)
                        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            // Android 8+ gates APK installs per app. Without this
                            // the system installer opens with its button disabled
                            // and the update looks stuck. Send the user to the
                            // toggle and report a reason Dart can explain.
                            try {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                            } catch (_: Exception) {}
                            result.error("PERMISSION_REQUIRED", "install_unknown_apps_off", null)
                        } else {
                            val uri = androidx.core.content.FileProvider.getUriForFile(
                                this,
                                "$packageName.ota_update_provider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Signing-cert channel: the updater reads this install's own cert fingerprint
        // and picks the matching GitHub asset (release-key vs legacy-key), so every
        // old install can update IN PLACE — no uninstall ever needed.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/signing").setMethodCallHandler { call, result ->
            when (call.method) {
                "getCertSha256" -> {
                    try {
                        result.success(selfCertSha256())
                    } catch (e: Exception) {
                        result.error("SIGN_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Device ABI list: Build.SUPPORTED_ABIS (best first). The Dart
        // updater must pick the PHONE's ABI, not Abi.current() (the
        // running VM's ABI): a 32-bit install on an arm64 phone used to
        // fetch the v7a APK.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.sirius6907.dizzyv3/device").setMethodCallHandler { call, result ->
            when (call.method) {
                "getSupportedAbis" -> {
                    try {
                        result.success(Build.SUPPORTED_ABIS.toList())
                    } catch (e: Exception) {
                        result.error("ABI_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // ── OTA pre-flight ───────────────────────────────────────────────────────
    // A published asset can be replaced out-of-band after CI uploads it. That
    // is exactly what broke v1.3.9: `Dizzy-v3-arm64-v8a.apk` was re-uploaded
    // with a non-split build (versionCode 1041) while every installed split
    // sat at 3040, so Android refused the install with
    // INSTALL_FAILED_VERSION_DOWNGRADE and the installer just said
    // "package not valid".
    //
    // Reading the downloaded APK's manifest turns that opaque failure into a
    // precise error BEFORE the system installer is opened, and stops a
    // mismatched asset from ever reaching the user's screen.

    private data class ApkProbe(
        val packageName: String?,
        val versionCode: Long,
        val versionName: String?,
        val certSha256: String?,
    )

    private data class ApkCheck(
        val code: String,
        val message: String,
        val details: Map<String, Any?>,
    )

    /** Reads package id, version and signer of an APK file without installing it. */
    private fun probeApk(path: String): ApkProbe? {
        return try {
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                @Suppress("DEPRECATION")
                PackageManager.GET_SIGNATURES
            }
            val info = packageManager.getPackageArchiveInfo(path, flags) ?: return null
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.signingInfo?.apkContentsSigners
            } else {
                @Suppress("DEPRECATION")
                info.signatures
            }
            ApkProbe(
                packageName = info.packageName,
                versionCode = versionCode,
                versionName = info.versionName,
                certSha256 = signatures?.firstOrNull()?.let { sha256Hex(it.toByteArray()) },
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    /** This install's own signing cert, or null when unavailable. */
    private fun selfCertSha256(): String? {
        val pm = applicationContext.packageManager
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageInfo(applicationContext.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                .signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(applicationContext.packageName, PackageManager.GET_SIGNATURES).signatures
        }
        return signatures?.firstOrNull()?.let { sha256Hex(it.toByteArray()) }
    }

    private fun installedVersionCode(): Long = try {
        val info = packageManager.getPackageInfo(packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    } catch (e: Exception) {
        -1L
    }

    /** Numeric triple compare, so "v1.3.9", "1.3.9" and "1.3.9+1041" agree. */
    private fun versionNamesMatch(apkVersion: String?, expected: String?): Boolean {
        if (apkVersion.isNullOrBlank() || expected.isNullOrBlank()) return true
        fun triple(v: String): List<Int> = v
            .removePrefix("v")
            .split('-').first()
            .split('+').first()
            .split('.')
            .map { it.trim().toIntOrNull() ?: 0 }
            .let { listOf(it.getOrElse(0) { 0 }, it.getOrElse(1) { 0 }, it.getOrElse(2) { 0 }) }
        return triple(apkVersion) == triple(expected)
    }

    /**
     * The gate. Returns null when the APK is safe to hand to the installer,
     * or the reason it is not.
     */
    private fun checkApk(probe: ApkProbe, expectedVersion: String?): ApkCheck? {
        if (probe.packageName != packageName) {
            return ApkCheck(
                "WRONG_PACKAGE",
                "apk_package_mismatch",
                mapOf("apkPackage" to probe.packageName, "appPackage" to packageName),
            )
        }
        val selfCert = try {
            selfCertSha256()
        } catch (_: Exception) {
            null
        }
        if (selfCert != null && probe.certSha256 != null && probe.certSha256 != selfCert) {
            // Android would fail this with INSTALL_FAILED_UPDATE_INCOMPATIBLE
            // after the user taps Install — catch it while we can explain it.
            return ApkCheck(
                "SIGNATURE_MISMATCH",
                "apk_signed_with_other_key",
                mapOf("apkCert" to probe.certSha256, "appCert" to selfCert),
            )
        }
        val installedCode = installedVersionCode()
        if (installedCode > 0 && probe.versionCode <= installedCode) {
            return ApkCheck(
                "DOWNGRADE_BLOCKED",
                "version_code_downgrade",
                mapOf(
                    "apkVersionCode" to probe.versionCode,
                    "installedVersionCode" to installedCode,
                    "apkVersionName" to probe.versionName,
                ),
            )
        }
        if (!versionNamesMatch(probe.versionName, expectedVersion)) {
            return ApkCheck(
                "VERSION_MISMATCH",
                "apk_version_name_mismatch",
                mapOf(
                    "apkVersionName" to probe.versionName,
                    "expectedVersion" to expectedVersion,
                ),
            )
        }
        return null
    }

    override fun onDestroy() {
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {}
        super.onDestroy()
    }
}