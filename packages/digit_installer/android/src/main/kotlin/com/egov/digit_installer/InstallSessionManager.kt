package com.egov.digit_installer

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.io.File
import java.io.FileInputStream
import java.io.OutputStream

/**
 * Wraps the [PackageInstaller] Session API: real-time install progress via
 * [PackageInstaller.SessionCallback], and structured success/failure via
 * [InstallResultReceiver] rather than firing an [Intent] into a black box
 * (the legacy `ACTION_VIEW` approach). No FileProvider/content URI is
 * needed — the session's own [PackageInstaller.Session.openWrite] stream is
 * written to directly.
 */
class InstallSessionManager(private val context: Context) : EventChannel.StreamHandler {

    private val packageInstaller = context.packageManager.packageInstaller
    private var sessionCallback: PackageInstaller.SessionCallback? = null

    // commitSession() now runs on the plugin's background TaskQueue thread
    // (not the main thread), but EventChannel.EventSink calls are expected
    // on the main thread — same as the existing onProgressChanged callback
    // and InstallResultReceiver, both of which already fire there. Routing
    // every emission through this Handler keeps that invariant regardless
    // of which thread triggered it.
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        val callback =
            object : PackageInstaller.SessionCallback() {
                override fun onCreated(sessionId: Int) = Unit

                override fun onBadgingChanged(sessionId: Int) = Unit

                override fun onActiveChanged(
                    sessionId: Int,
                    active: Boolean,
                ) = Unit

                override fun onProgressChanged(
                    sessionId: Int,
                    progress: Float,
                ) {
                    // Only the install share: the copy phase in
                    // commitSession() already reports the writes, and
                    // mixing both made the bar jump back and forth.
                    installPhaseProgress(progress, COPY_PHASE_WEIGHT)?.let { postProgress(sessionId, it) }
                }

                override fun onFinished(
                    sessionId: Int,
                    success: Boolean,
                ) = Unit
            }
        sessionCallback = callback
        packageInstaller.registerSessionCallback(callback)
        InstallResultReceiver.eventSink = events
    }

    private fun postProgress(
        sessionId: Int,
        fraction: Float,
    ) {
        mainHandler.post {
            InstallResultReceiver.eventSink?.success(
                mapOf(
                    "sessionId" to sessionId,
                    "kind" to "progress",
                    "progress" to fraction,
                ),
            )
        }
    }

    override fun onCancel(arguments: Any?) {
        sessionCallback?.let { packageInstaller.unregisterSessionCallback(it) }
        sessionCallback = null
        InstallResultReceiver.eventSink = null
    }

    /**
     * [silent] only takes effect on API 31+ and is meaningless unless the
     * caller has already confirmed Device Owner status — this class doesn't
     * re-check that itself, callers must gate it (see [DeviceOwnerChecker]).
     */
    fun createSession(
        sizeBytes: Long,
        silent: Boolean,
    ): Int {
        // A session left by an earlier try (its confirmation screen left
        // with Home, or the app restarted while it waited) would otherwise
        // keep a second confirmation screen alive. Only one install runs.
        for (old in packageInstaller.mySessions) abandonSession(old.sessionId)
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        if (sizeBytes > 0) params.setSize(sizeBytes)
        if (silent && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        return packageInstaller.createSession(params)
    }

    fun commitSession(
        sessionId: Int,
        apkFilePath: String,
    ) {
        val file = File(apkFilePath)
        val totalBytes = file.length()
        packageInstaller.openSession(sessionId).use { session ->
            session.openWrite("digit_installer_$sessionId", 0, totalBytes).use { out ->
                copyWithProgress(file, out, sessionId, totalBytes)
                session.fsync(out)
            }

            val intent = Intent(context, InstallResultReceiver::class.java)
            val flags =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
            val pendingIntent = PendingIntent.getBroadcast(context, sessionId, intent, flags)
            session.commit(pendingIntent.intentSender)
        }
    }

    /**
     * Copies [file] into [out] in chunks (rather than one blocking
     * [FileInputStream.copyTo] call) so progress can be reported along the
     * way — this alone can take a while for a 100+ MB APK. Reported into
     * the first [COPY_PHASE_WEIGHT] share of the overall progress range;
     * see [onProgressChanged] for the remaining share.
     */
    private fun copyWithProgress(
        file: File,
        out: OutputStream,
        sessionId: Int,
        totalBytes: Long,
    ) {
        FileInputStream(file).use { input ->
            if (totalBytes <= 0) {
                input.copyTo(out)
                return
            }
            val buffer = ByteArray(COPY_BUFFER_SIZE)
            val reportThreshold = (totalBytes / 100).coerceAtLeast(COPY_BUFFER_SIZE.toLong())
            var copiedBytes = 0L
            var lastReportedBytes = 0L
            while (true) {
                val read = input.read(buffer)
                if (read == -1) break
                out.write(buffer, 0, read)
                copiedBytes += read
                if (copiedBytes - lastReportedBytes >= reportThreshold) {
                    lastReportedBytes = copiedBytes
                    postProgress(sessionId, COPY_PHASE_WEIGHT * (copiedBytes.toFloat() / totalBytes))
                }
            }
        }
        postProgress(sessionId, COPY_PHASE_WEIGHT)
    }

    fun abandonSession(sessionId: Int) {
        InstallResultReceiver.pendingConfirmations.remove(sessionId)
        try {
            // Unlike openSession(id).abandon(), this also works for a
            // committed session that waits for the user.
            packageInstaller.abandonSession(sessionId)
        } catch (_: Exception) {
            // Session already gone (installed/abandoned) — nothing else to do.
        }
    }

    /**
     * Shows Android's confirmation screen of [sessionId] again. False when
     * the session no longer waits for the user (nothing kept, or Android
     * dropped the session), so the caller can offer the install again.
     */
    fun openConfirmation(
        sessionId: Int,
        activity: Activity?,
    ): Boolean {
        val confirmIntent = InstallResultReceiver.pendingConfirmations[sessionId] ?: return false
        if (packageInstaller.getSessionInfo(sessionId) == null) {
            InstallResultReceiver.pendingConfirmations.remove(sessionId)
            return false
        }
        mainHandler.post {
            runCatching { (activity ?: context).startActivity(confirmIntent) }
        }
        return true
    }

    fun dispose() {
        sessionCallback?.let { packageInstaller.unregisterSessionCallback(it) }
        sessionCallback = null
    }

    private companion object {
        const val COPY_BUFFER_SIZE = 64 * 1024

        /**
         * Share of the overall [0, 1] progress range spent copying the APK
         * into the session, before [PackageInstaller.Session.commit]'s own
         * verification/apply progress (the remaining share) begins.
         */
        const val COPY_PHASE_WEIGHT = 0.5f
    }
}

/**
 * Share of Android's own session progress spent on the bytes written into
 * the session (AOSP PackageInstallerSession.computeProgressLocked: writes
 * 0–0.8, install 0.8–1). The install share only moves after the user
 * confirms, so a session that waits for the user sits at exactly this value.
 */
internal const val SESSION_WRITE_SHARE = 0.8f

/**
 * Android's session [sessionProgress] as overall progress after a copy
 * phase of [copyPhaseWeight], or null while it only counts written bytes,
 * which the copy phase reports itself.
 */
internal fun installPhaseProgress(
    sessionProgress: Float,
    copyPhaseWeight: Float,
): Float? {
    if (sessionProgress <= SESSION_WRITE_SHARE) return null
    val installed = ((sessionProgress - SESSION_WRITE_SHARE) / (1f - SESSION_WRITE_SHARE)).coerceAtMost(1f)
    return copyPhaseWeight + (1f - copyPhaseWeight) * installed
}
