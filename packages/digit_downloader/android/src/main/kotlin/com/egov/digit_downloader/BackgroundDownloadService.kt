package com.egov.digit_downloader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Native engine behind `BackgroundDownloadMode.systemManaged`. Runs as a
 * foreground service (not WorkManager) so the chunked-download loop has
 * direct control over the destination file and a live progress
 * notification, independent of whether Flutter is running at all — this is
 * what lets a download survive the app process being killed outright,
 * unlike the pure-Dart engine in `DigitDownloader`.
 *
 * A Kotlin port of `DigitDownloader._run` — same first-byte-then-Range-chunk-
 * then-verify shape, same [SnapshotStore]-backed resumability, same
 * already-complete fast path — so the two engines behave identically from
 * the caller's point of view, just with different survival guarantees.
 */
class BackgroundDownloadService : Service() {
    private lateinit var snapshotStore: SnapshotStore
    private lateinit var notificationManager: NotificationManager
    private val ensuredChannelIds = mutableSetOf<String>()

    override fun onCreate() {
        super.onCreate()
        snapshotStore = SnapshotStore(applicationContext)
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    }

    /** Idempotent — channels are cheap to (re)create and this may be called once per unique [NotificationConfig.channelId] seen. */
    private fun ensureChannel(config: NotificationConfig) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (!ensuredChannelIds.add(config.channelId)) return
        // IMPORTANCE_DEFAULT rather than _LOW: a silent, no-heads-up channel
        // is easy to never notice while the app is in the foreground — it's
        // genuinely posted the whole time, just unobtrusively, which reads
        // exactly like "the notification only shows after I close the app."
        val channel = NotificationChannel(config.channelId, config.channelName, config.channelImportance)
        channel.description = config.channelDescription
        notificationManager.createNotificationChannel(channel)
    }

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        val taskId = intent?.getStringExtra(EXTRA_TASK_ID)
        if (taskId == null) {
            stopIfIdle()
            return START_NOT_STICKY
        }

        when (intent.getStringExtra(EXTRA_ACTION)) {
            ACTION_START -> handleStart(intent, taskId)
            ACTION_PAUSE -> activeJobs[taskId]?.requestPause()
            ACTION_CANCEL -> activeJobs[taskId]?.requestCancel()
        }

        // START_REDELIVER_INTENT: if the OS kills this process while a job
        // is running, redeliver the same start Intent so the download picks
        // back up via the same resumable-snapshot path a manual restart
        // would use — the point of `systemManaged` in the first place.
        return START_REDELIVER_INTENT
    }

    private fun handleStart(
        intent: Intent,
        taskId: String,
    ) {
        if (activeJobs.containsKey(taskId)) return // already running — ignore duplicate start

        val spec = DownloadSpec.fromIntent(intent) ?: return
        ensureChannel(spec.notificationConfig)
        val notification = buildProgressNotification(spec.notificationConfig, 0, indeterminate = true)
        ServiceCompat.startForeground(
            this,
            notificationIdFor(taskId),
            notification,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                0
            },
        )
        primaryTaskId = taskId

        val job = DownloadJob(applicationContext.filesDir, spec, snapshotStore, ::onJobProgress, ::onJobTerminal)
        activeJobs[taskId] = job
        jobExecutor.execute(job::run)
    }

    private fun onJobProgress(
        taskId: String,
        bytesReceived: Long,
        totalBytes: Long,
        chunksTotal: Int,
        chunksCompleted: Int,
    ) {
        val config = activeJobs[taskId]?.spec?.notificationConfig
        if (config != null && config.showProgress) {
            val fraction = if (totalBytes > 0) (bytesReceived.toDouble() / totalBytes * 100).toInt() else 0
            notificationManager.notify(notificationIdFor(taskId), buildProgressNotification(config, fraction, indeterminate = totalBytes <= 0))
        }
        DownloadEventBus.emit(
            mapOf(
                "taskId" to taskId,
                "kind" to "progress",
                "bytesReceived" to bytesReceived,
                "totalBytes" to totalBytes,
                "bytesPerSecond" to 0.0,
                "chunksTotal" to chunksTotal,
                "chunksCompleted" to chunksCompleted,
            ),
        )
    }

    private fun onJobTerminal(
        taskId: String,
        event: Map<String, Any?>,
    ) {
        val config = activeJobs[taskId]?.spec?.notificationConfig ?: NotificationConfig.DEFAULT
        activeJobs.remove(taskId)
        DownloadEventBus.emit(event)

        when (event["kind"]) {
            "completed" -> {
                if (config.showCompleted) {
                    notificationManager.notify(notificationIdFor(taskId), buildTerminalNotification(config, success = true, errorText = null))
                } else {
                    notificationManager.cancel(notificationIdFor(taskId))
                }
            }
            "failed" -> {
                if (event["failureKind"] != "cancelled" && config.showFailed) {
                    val errorText = describeFailure(event)
                    notificationManager.notify(notificationIdFor(taskId), buildTerminalNotification(config, success = false, errorText = errorText))
                } else {
                    notificationManager.cancel(notificationIdFor(taskId))
                }
            }
            "paused" -> notificationManager.cancel(notificationIdFor(taskId))
        }

        stopIfIdle()
    }

    private fun describeFailure(event: Map<String, Any?>): String =
        when (event["failureKind"]) {
            "checksumMismatch" -> "Checksum did not match"
            "certificatePinningFailure" -> "Certificate did not match the pinned certificate"
            "incomplete" -> "Download stopped early"
            "insufficientStorage" -> "Not enough storage. Free up space and try again."
            else -> event["message"] as? String ?: "Network error"
        }

    private fun stopIfIdle() {
        if (activeJobs.isNotEmpty()) return
        // DETACH, not REMOVE: onJobTerminal just posted the completed/failed
        // notification under this same notification id (the one tied to
        // startForeground). REMOVE deletes whatever notification is
        // currently associated with the foreground service — which, right
        // after that notify() call, is the terminal notification itself —
        // so it would be shown and instantly deleted back-to-back. DETACH
        // ends the foreground-service association but leaves the
        // already-posted notification as a normal, dismissible one.
        // (paused / cancelled already explicitly call cancel() beforehand,
        // so DETACH is a no-op for those — nothing left to detach.)
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_DETACH)
        stopSelf()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildProgressNotification(
        config: NotificationConfig,
        progressPercent: Int,
        indeterminate: Boolean,
    ): Notification {
        val silent = !config.showProgress
        return NotificationCompat.Builder(this, config.channelId)
            .setSmallIcon(resolveIcon(config))
            .setContentTitle(if (silent) "" else config.progressTitle)
            .setContentText(if (silent) "" else if (indeterminate) "Starting…" else config.progressText.replace("{percent}", "$progressPercent"))
            .setProgress(100, progressPercent, indeterminate)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(if (silent) NotificationCompat.PRIORITY_MIN else NotificationCompat.PRIORITY_LOW)
            .build()
    }

    private fun buildTerminalNotification(
        config: NotificationConfig,
        success: Boolean,
        errorText: String?,
    ): Notification {
        val title = if (success) config.completedTitle else config.failedTitle
        val text =
            if (success) {
                config.completedText
            } else {
                config.failedText?.replace("{error}", errorText ?: "") ?: errorText
            }
        return NotificationCompat.Builder(this, config.channelId)
            .setSmallIcon(resolveIcon(config))
            .setContentTitle(title)
            .also { if (text != null) it.setContentText(text) }
            // Explicitly zeroed, not just omitted: this replaces the
            // progress notification under the same id, and simply not
            // calling setProgress() isn't reliably enough to clear the bar
            // — some Android versions/OEM renderers keep showing the last
            // progress state from the prior update unless it's zeroed out.
            .setProgress(0, 0, false)
            .setOngoing(false)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .build()
    }

    /** Resolves [NotificationConfig.smallIconResourceName] via the host app's own resources; falls back to the launcher icon. */
    private fun resolveIcon(config: NotificationConfig): Int {
        val name = config.smallIconResourceName ?: return applicationInfo.icon
        val drawableId = resources.getIdentifier(name, "drawable", packageName)
        if (drawableId != 0) return drawableId
        val mipmapId = resources.getIdentifier(name, "mipmap", packageName)
        if (mipmapId != 0) return mipmapId
        return applicationInfo.icon
    }

    private fun notificationIdFor(taskId: String) = NOTIFICATION_ID_BASE + taskId.hashCode()

    companion object {
        private const val NOTIFICATION_ID_BASE = 20260

        const val EXTRA_TASK_ID = "taskId"
        const val EXTRA_ACTION = "action"
        const val ACTION_START = "start"
        const val ACTION_PAUSE = "pause"
        const val ACTION_CANCEL = "cancel"

        private var primaryTaskId: String? = null
        private val activeJobs = ConcurrentHashMap<String, DownloadJob>()
        private val jobExecutor = Executors.newCachedThreadPool()

        fun enqueueStart(
            context: Context,
            spec: DownloadSpec,
        ) {
            val intent =
                Intent(context, BackgroundDownloadService::class.java)
                    .putExtra(EXTRA_ACTION, ACTION_START)
                    .also { spec.applyTo(it) }
            // ContextCompat falls back to startService() below API 26, where
            // Context.startForegroundService() doesn't exist.
            ContextCompat.startForegroundService(context, intent)
        }

        fun enqueuePause(
            context: Context,
            taskId: String,
        ) {
            context.startService(
                Intent(context, BackgroundDownloadService::class.java)
                    .putExtra(EXTRA_TASK_ID, taskId)
                    .putExtra(EXTRA_ACTION, ACTION_PAUSE),
            )
        }

        fun enqueueCancel(
            context: Context,
            taskId: String,
        ) {
            context.startService(
                Intent(context, BackgroundDownloadService::class.java)
                    .putExtra(EXTRA_TASK_ID, taskId)
                    .putExtra(EXTRA_ACTION, ACTION_CANCEL),
            )
        }
    }
}

/** Everything [DownloadJob] needs, parsed once from the starting [Intent]. */
data class DownloadSpec(
    val taskId: String,
    val url: String,
    val destinationPath: String?,
    val chunkCount: Int,
    val minChunkSize: Long,
    val maxRetriesPerChunk: Int,
    val expectedSha256: String?,
    val headers: Map<String, String>,
    val pinsByHost: Map<String, Set<String>>,
    val notificationConfig: NotificationConfig,
    /** [StorageCheck.neededBytes] copies; 0 = no free-space check. */
    val freeSpaceCopies: Int = 0,
    val freeSpaceExtraBytes: Long = 0,
) {
    fun applyTo(intent: Intent) {
        intent.putExtra(BackgroundDownloadService.EXTRA_TASK_ID, taskId)
        intent.putExtra("url", url)
        intent.putExtra("destinationPath", destinationPath)
        intent.putExtra("chunkCount", chunkCount)
        intent.putExtra("minChunkSize", minChunkSize)
        intent.putExtra("maxRetriesPerChunk", maxRetriesPerChunk)
        intent.putExtra("expectedSha256", expectedSha256)
        intent.putExtra("headers", JSONObject(headers as Map<*, *>).toString())
        intent.putExtra(
            "certificatePins",
            JSONObject(pinsByHost.mapValues { org.json.JSONArray(it.value.toList()) } as Map<*, *>).toString(),
        )
        intent.putExtra("notification", notificationConfigToJson(notificationConfig).toString())
        intent.putExtra("freeSpaceCopies", freeSpaceCopies)
        intent.putExtra("freeSpaceExtraBytes", freeSpaceExtraBytes)
    }

    companion object {
        fun fromIntent(intent: Intent): DownloadSpec? {
            val taskId = intent.getStringExtra(BackgroundDownloadService.EXTRA_TASK_ID) ?: return null
            val url = intent.getStringExtra("url") ?: return null
            val headersJson = intent.getStringExtra("headers")?.let { JSONObject(it) }
            val headers =
                headersJson?.keys()?.asSequence()?.associateWith { headersJson.getString(it) } ?: emptyMap()
            val pinsJson = intent.getStringExtra("certificatePins")?.let { JSONObject(it) }
            val pins =
                pinsJson?.keys()?.asSequence()?.associateWith { host ->
                    val arr = pinsJson.getJSONArray(host)
                    (0 until arr.length()).map { arr.getString(it) }.toSet()
                } ?: emptyMap()
            val notificationConfig =
                intent.getStringExtra("notification")?.let { NotificationConfig.fromJson(JSONObject(it)) } ?: NotificationConfig.DEFAULT
            return DownloadSpec(
                taskId = taskId,
                url = url,
                destinationPath = intent.getStringExtra("destinationPath"),
                chunkCount = intent.getIntExtra("chunkCount", 4),
                minChunkSize = intent.getLongExtra("minChunkSize", 1024 * 1024),
                maxRetriesPerChunk = intent.getIntExtra("maxRetriesPerChunk", 3),
                expectedSha256 = intent.getStringExtra("expectedSha256"),
                headers = headers,
                pinsByHost = pins,
                notificationConfig = notificationConfig,
                freeSpaceCopies = intent.getIntExtra("freeSpaceCopies", 0),
                freeSpaceExtraBytes = intent.getLongExtra("freeSpaceExtraBytes", 0L),
            )
        }

        private fun notificationConfigToJson(config: NotificationConfig): JSONObject =
            JSONObject().apply {
                put("channelId", config.channelId)
                put("channelName", config.channelName)
                put("channelDescription", config.channelDescription)
                put("channelImportance", config.channelImportance)
                put("smallIconResourceName", config.smallIconResourceName)
                put("showProgress", config.showProgress)
                put("progressTitle", config.progressTitle)
                put("progressText", config.progressText)
                put("showCompleted", config.showCompleted)
                put("completedTitle", config.completedTitle)
                put("completedText", config.completedText)
                put("showFailed", config.showFailed)
                put("failedTitle", config.failedTitle)
                put("failedText", config.failedText)
            }
    }
}

/**
 * A failure in our own words: only these texts go out. [isFinal]: asking
 * again does not help, so the whole download ends.
 */
private class DownloadProblem(message: String, val isFinal: Boolean = false) : IOException(message)

/** The longest wait for the next byte. The Dart engine has the same number (`stallLimit`), and a Dart test compares them. */
internal const val STALL_MILLIS = 30_000

/** The longest wait for a connection. */
internal const val CONNECT_MILLIS = 15_000

/**
 * Runs one download to completion — a Kotlin port of `DigitDownloader._run`.
 * Created fresh per [BackgroundDownloadService.handleStart] call; not
 * reused across downloads.
 */
class DownloadJob(
    private val filesDir: File,
    val spec: DownloadSpec,
    private val snapshotStore: SnapshotStorage,
    private val onProgress: (taskId: String, bytesReceived: Long, totalBytes: Long, chunksTotal: Int, chunksCompleted: Int) -> Unit,
    private val onTerminal: (taskId: String, event: Map<String, Any?>) -> Unit,
    /** The longest wait for the next byte; then the connection counts as dropped. */
    private val stallMillis: Int = STALL_MILLIS,
) {
    private val pauseRequested = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)

    /** Set by a part that got a final status: the other parts stop, nothing is deleted. */
    private val partRefused = AtomicBoolean(false)

    fun requestPause() = pauseRequested.set(true)

    fun requestCancel() = cancelRequested.set(true)

    fun run() {
        val file = File(spec.destinationPath ?: defaultDestinationPath(filesDir, spec.taskId))
        var totalBytesSeen = -1L
        try {
            val url = URL(spec.url)
            val first = firstAnswer(url)
            if (cancelRequested.get()) {
                endCancelled(file)
                return
            }
            val totalBytes = first.totalBytes
            totalBytesSeen = totalBytes
            val etag = first.etag

            val existingSnapshot = snapshotStore.read(spec.taskId)
            val canResume =
                first.partsSupported &&
                    existingSnapshot != null &&
                    existingSnapshot.fits(totalBytes, etag) &&
                    file.length() == totalBytes
            if (pauseRequested.get()) {
                val saved = existingSnapshot.takeIf { canResume }
                endPaused(saved?.chunkReceivedBytes?.sum() ?: 0, totalBytes, saved?.ranges?.size ?: 1)
                return
            }
            file.parentFile?.mkdirs()

            // Already downloaded and verified by a previous run that was
            // never consumed (mirrors the same fast path in
            // DigitDownloader._run).
            if (spec.expectedSha256 != null && file.exists() && file.length() == totalBytes) {
                if (ChecksumUtil.sha256OfFile(file) == spec.expectedSha256) {
                    snapshotStore.delete(spec.taskId)
                    onTerminal(spec.taskId, mapOf("taskId" to spec.taskId, "kind" to "completed", "filePath" to file.path))
                    return
                }
            }

            // Starting clean: first the counts, then the file. The old file's
            // space counts as free.
            if (!canResume) {
                snapshotStore.delete(spec.taskId)
                file.delete()
            }
            val bytesOnDisk = if (canResume) existingSnapshot!!.chunkReceivedBytes.sum() else 0L
            val neededBytes = StorageCheck.neededBytes(totalBytes, bytesOnDisk, spec.freeSpaceCopies, spec.freeSpaceExtraBytes)
            if (neededBytes > 0 && freeBytes(file) < neededBytes) {
                failForStorage(file, totalBytes)
                return
            }

            val ranges: List<ByteRange>
            val received: LongArray
            if (canResume) {
                ranges = existingSnapshot!!.ranges
                received = existingSnapshot.chunkReceivedBytes.copyOf()
            } else {
                val effectiveChunkCount = if (first.partsSupported) spec.chunkCount else 1
                ranges = ChunkPlanner.plan(totalBytes, effectiveChunkCount, spec.minChunkSize)
                received = LongArray(ranges.size)
                RandomAccessFile(file, "rw").use { it.setLength(totalBytes) }
                snapshotStore.write(DownloadSnapshot(spec.taskId, totalBytes, etag, ranges, received))
            }

            val receivedAtomics = Array(ranges.size) { AtomicLong(received[it]) }
            var lastPersist = System.currentTimeMillis()
            val progressLock = Any()

            fun reportProgress() {
                synchronized(progressLock) {
                    val totalReceived = receivedAtomics.sumOf { it.get() }
                    val completedChunks = ranges.indices.count { receivedAtomics[it].get() >= ranges[it].length }
                    onProgress(spec.taskId, totalReceived, totalBytes, ranges.size, completedChunks)

                    val now = System.currentTimeMillis()
                    if (now - lastPersist > 250) {
                        lastPersist = now
                        snapshotStore.write(
                            DownloadSnapshot(spec.taskId, totalBytes, etag, ranges, LongArray(ranges.size) { receivedAtomics[it].get() }),
                        )
                    }
                }
            }

            val chunkExecutor = Executors.newFixedThreadPool(ranges.size.coerceAtLeast(1))
            val failures = java.util.Collections.synchronizedList(mutableListOf<Exception>())
            try {
                val futures =
                    ranges.mapIndexed { index, range ->
                        chunkExecutor.submit {
                            try {
                                downloadRange(url, range, first.partsSupported, file, receivedAtomics[index], ::reportProgress)
                            } catch (e: Exception) {
                                failures.add(e)
                            }
                        }
                    }
                futures.forEach { it.get() }
            } finally {
                chunkExecutor.shutdown()
            }

            snapshotStore.write(
                DownloadSnapshot(spec.taskId, totalBytes, etag, ranges, LongArray(ranges.size) { receivedAtomics[it].get() }),
            )

            if (cancelRequested.get()) {
                endCancelled(file)
                return
            }

            if (failures.any { StorageCheck.isOutOfSpace(it) }) {
                failForStorage(file, totalBytes)
                return
            }

            if (failures.isNotEmpty()) {
                onTerminal(
                    spec.taskId,
                    mapOf(
                        "taskId" to spec.taskId,
                        "kind" to "failed",
                        "failureKind" to "network",
                        "message" to failureText(failures.first()),
                    ),
                )
                return
            }

            if (pauseRequested.get()) {
                endPaused(receivedAtomics.sumOf { it.get() }, totalBytes, ranges.size)
                return
            }

            if (spec.expectedSha256 != null) {
                val actual = ChecksumUtil.sha256OfFile(file)
                if (actual != spec.expectedSha256) {
                    snapshotStore.delete(spec.taskId)
                    // It can never be used: free the space instead of keeping
                    // a full copy until the next try overwrites it.
                    runCatching { file.delete() }
                    onTerminal(
                        spec.taskId,
                        mapOf(
                            "taskId" to spec.taskId,
                            "kind" to "failed",
                            "failureKind" to "checksumMismatch",
                            "expectedSha256" to spec.expectedSha256,
                            "actualSha256" to actual,
                        ),
                    )
                    return
                }
            }

            snapshotStore.delete(spec.taskId)
            onTerminal(spec.taskId, mapOf("taskId" to spec.taskId, "kind" to "completed", "filePath" to file.path))
        } catch (e: Exception) {
            if (cancelRequested.get()) {
                endCancelled(file)
                return
            }
            if (StorageCheck.isOutOfSpace(e)) {
                failForStorage(file, totalBytesSeen)
                return
            }
            onTerminal(
                spec.taskId,
                mapOf("taskId" to spec.taskId, "kind" to "failed", "failureKind" to "network", "message" to failureText(e)),
            )
        }
    }

    private fun endCancelled(file: File) {
        snapshotStore.delete(spec.taskId)
        file.delete()
        onTerminal(spec.taskId, mapOf("taskId" to spec.taskId, "kind" to "failed", "failureKind" to "cancelled"))
    }

    private fun endPaused(
        bytesReceived: Long,
        totalBytes: Long,
        chunksTotal: Int,
    ) = onTerminal(
        spec.taskId,
        mapOf(
            "taskId" to spec.taskId,
            "kind" to "paused",
            "bytesReceived" to bytesReceived,
            "totalBytes" to totalBytes,
            "chunksTotal" to chunksTotal,
            "chunksCompleted" to 0,
        ),
    )

    /** What the first answer says about the file. */
    private class FirstAnswer(val totalBytes: Long, val etag: String?, val partsSupported: Boolean)

    /**
     * Asks for one byte, not with HEAD: a signed link can allow only GET.
     * Throws when the answer is not one about a file of a known size.
     */
    private fun firstAnswer(url: URL): FirstAnswer {
        val connection = openConnection(url, "bytes=0-0")
        // Its input stream stays untouched: closing that may read the whole
        // file. disconnect() ends the answer unread.
        try {
            val status = connection.responseCode
            val totalBytes =
                when (status) {
                    HttpURLConnection.HTTP_PARTIAL -> contentRange(connection).takeIf { it.first == 0L }?.second
                    HttpURLConnection.HTTP_OK -> connection.getHeaderField("Content-Length")?.trim()?.toLongOrNull()
                    else -> throw unexpectedStatus(status)
                }
            if (connection.contentType.orEmpty().trim().startsWith("text/html", ignoreCase = true)) {
                throw DownloadProblem("The server sent a web page instead of the file")
            }
            val packed = connection.contentEncoding.equals("gzip", ignoreCase = true)
            if (totalBytes == null || totalBytes <= 0 || packed) throw DownloadProblem("The answer names no usable file size")
            return FirstAnswer(totalBytes, connection.getHeaderField("ETag"), status == HttpURLConnection.HTTP_PARTIAL)
        } finally {
            connection.disconnect()
        }
    }

    /** Start and file size of a `Content-Range`; each null when missing or unreadable (`*`). */
    private fun contentRange(connection: HttpURLConnection): Pair<Long?, Long?> {
        val match = CONTENT_RANGE.matchEntire(connection.getHeaderField("Content-Range")?.trim().orEmpty())
        return match?.groupValues?.get(1)?.toLongOrNull() to match?.groupValues?.get(2)?.toLongOrNull()
    }

    private fun unexpectedStatus(status: Int) =
        DownloadProblem("Unexpected status $status for ranged request", isFinal = status in 400..499 && status != 408 && status != 429)

    /** The text that leaves this class. Texts of other exceptions can hold the link or the server's name. */
    private fun failureText(e: Exception): String = (e as? DownloadProblem)?.message ?: "Network error (${e.javaClass.simpleName})"

    /** Free bytes where [file] is written. */
    private fun freeBytes(file: File): Long = (file.parentFile ?: file).usableSpace

    /**
     * Ends the download for lack of storage. The partial file is deleted
     * first, so its space is free again for the app's own data.
     */
    private fun failForStorage(
        file: File,
        totalBytes: Long,
    ) {
        runCatching { if (file.exists()) file.delete() }
        snapshotStore.delete(spec.taskId)
        // Without a rule the file itself must still fit once.
        val needed = StorageCheck.neededBytes(totalBytes, 0, spec.freeSpaceCopies.coerceAtLeast(1), spec.freeSpaceExtraBytes)
        onTerminal(
            spec.taskId,
            mapOf(
                "taskId" to spec.taskId,
                "kind" to "failed",
                "failureKind" to "insufficientStorage",
                "neededBytes" to (if (needed > 0) needed else null),
                "availableBytes" to freeBytes(file),
            ),
        )
    }

    /** Loads what is missing of [range]. [received] belongs to this thread: no other one changes it. */
    private fun downloadRange(
        url: URL,
        range: ByteRange,
        inParts: Boolean,
        file: File,
        received: AtomicLong,
        reportProgress: () -> Unit,
    ) {
        var failedAttempts = 0
        RandomAccessFile(file, "rw").use { raf ->
            while (received.get() < range.length && !stopRequested()) {
                if (!inParts && received.get() > 0) {
                    received.set(0)
                    reportProgress()
                }
                val before = received.get()
                val problem =
                    try {
                        fetch(url, range, inParts, raf, received, reportProgress)
                        if (received.get() >= range.length || stopRequested()) return
                        DownloadProblem("The download ended early")
                    } catch (e: Exception) {
                        e
                    }
                val isFinal = problem is DownloadProblem && problem.isFinal
                if (isFinal) partRefused.set(true)
                if (inParts && received.get() > before) failedAttempts = 0 else failedAttempts++
                if (isFinal || StorageCheck.isOutOfSpace(problem) || failedAttempts > spec.maxRetriesPerChunk) throw problem
                Thread.sleep(300L * failedAttempts.coerceAtLeast(1))
            }
        }
    }

    /** One request, from the first missing byte. Returns when the answer ends, also when it ends too early. */
    private fun fetch(
        url: URL,
        range: ByteRange,
        inParts: Boolean,
        raf: RandomAccessFile,
        received: AtomicLong,
        reportProgress: () -> Unit,
    ) {
        val start = range.start + received.get()
        val connection = openConnection(url, if (inParts) "bytes=$start-${range.endInclusive}" else null)
        try {
            val status = connection.responseCode
            if (status != (if (inParts) HttpURLConnection.HTTP_PARTIAL else HttpURLConnection.HTTP_OK)) throw unexpectedStatus(status)
            if (inParts && contentRange(connection).first != start) throw DownloadProblem("The server sent another part of the file")
            val input = connection.inputStream
            val buffer = ByteArray(64 * 1024)
            raf.seek(start)
            while (received.get() < range.length && !stopRequested()) {
                val read = input.read(buffer, 0, minOf(buffer.size.toLong(), range.length - received.get()).toInt())
                if (read == -1) return
                raf.write(buffer, 0, read)
                received.addAndGet(read.toLong())
                reportProgress()
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun stopRequested() = pauseRequested.get() || cancelRequested.get() || partRefused.get()

    /** The only place that opens a connection. [range] is null for the whole file. */
    private fun openConnection(
        url: URL,
        range: String?,
    ): HttpURLConnection {
        val connection = url.openConnection() as HttpURLConnection
        connection.connectTimeout = CONNECT_MILLIS
        connection.readTimeout = stallMillis
        spec.headers.filterKeys { !it.equals("Range", ignoreCase = true) }.forEach { (key, value) -> connection.setRequestProperty(key, value) }
        // Android asks for gzip by itself, and then hides Content-Length.
        connection.setRequestProperty("Accept-Encoding", "identity")
        if (range != null) connection.setRequestProperty("Range", range)
        if (connection is javax.net.ssl.HttpsURLConnection) {
            PinningTrustManager.applyIfConfigured(connection, spec.pinsByHost)
        }
        return connection
    }

    companion object {
        private val CONTENT_RANGE = Regex("""bytes (\d+)-\d+/(\d+|\*)""", RegexOption.IGNORE_CASE)

        /**
         * Must match `path_provider`'s Android `getApplicationSupportDirectory()`
         * exactly (`<filesDir>`, `PathProviderPlugin.java:85-87` in
         * path_provider_android 2.2.10) — the Dart engine's default
         * destination path is built from that same call, and both engines
         * need to agree on where a given taskId's file lives.
         */
        fun defaultDestinationPath(
            filesDir: File,
            taskId: String,
        ): String = File(File(filesDir, "digit_downloader"), taskId).path
    }
}
