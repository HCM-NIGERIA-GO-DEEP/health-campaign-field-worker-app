package com.egov.digit_installer

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.pm.PackageInfoCompat
import java.security.MessageDigest
import java.util.zip.ZipFile

/**
 * Extracts an APK's signing-certificate SHA-256 via [PackageManager] —
 * verifying APK v2/v3 signatures requires OS-level ZIP/certificate parsing
 * that isn't feasible in pure Dart, so this is delegated to the platform.
 */
@Suppress("DEPRECATION")
class SignatureVerifier(private val context: Context) {

    fun getApkSigningCertSha256(apkFilePath: String): String? {
        val info = context.packageManager.getPackageArchiveInfo(apkFilePath, signingCertFlags())
            ?: return null
        return extractSigningCertSha256(info)
    }

    fun getInstalledSigningCertSha256(): String? {
        val info = context.packageManager.getPackageInfo(context.packageName, signingCertFlags())
        return extractSigningCertSha256(info)
    }

    /**
     * Package name, version code and signing certificate of the APK at
     * [apkFilePath], or of the installed app when it is null. Null when
     * Android cannot parse the APK.
     */
    fun getPackageIdentity(apkFilePath: String?): Map<String, Any?>? {
        val pm = context.packageManager
        val info =
            if (apkFilePath == null) {
                pm.getPackageInfo(context.packageName, signingCertFlags())
            } else {
                pm.getPackageArchiveInfo(apkFilePath, signingCertFlags())
            } ?: return null
        return mapOf(
            "packageName" to info.packageName,
            "versionCode" to PackageInfoCompat.getLongVersionCode(info),
            "signingCertSha256" to extractSigningCertSha256(info),
            // The APK's own Flutter .env, covered by its signature. Null for
            // the installed app (the running Dart code knows its own values).
            "flutterEnv" to apkFilePath?.let { readFlutterEnv(it) },
        )
    }

    private fun readFlutterEnv(apkFilePath: String): String? {
        return runCatching {
            ZipFile(apkFilePath).use { zip ->
                val entry = zip.getEntry(FLUTTER_ENV_ENTRY)
                if (entry == null || entry.size > MAX_ENV_BYTES) {
                    null
                } else {
                    zip.getInputStream(entry).bufferedReader().use { it.readText() }
                }
            }
        }.getOrNull()
    }

    private companion object {
        const val FLUTTER_ENV_ENTRY = "assets/flutter_assets/.env"
        const val MAX_ENV_BYTES = 256L * 1024
    }

    private fun signingCertFlags(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
    }

    private fun extractSigningCertSha256(info: PackageInfo): String? {
        val signature =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val signingInfo = info.signingInfo ?: return null
                val signers =
                    if (signingInfo.hasMultipleSigners()) {
                        signingInfo.apkContentsSigners
                    } else {
                        signingInfo.signingCertificateHistory
                    }
                signers?.firstOrNull()
            } else {
                info.signatures?.firstOrNull()
            } ?: return null

        val digest = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }
}
