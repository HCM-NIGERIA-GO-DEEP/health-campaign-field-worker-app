package com.egov.digit_downloader

/**
 * Free-space rules for one download, with no Android types so JVM unit
 * tests can run them. Mirrors `FreeSpaceRule` in the Dart package.
 */
object StorageCheck {
    /**
     * Free bytes needed for a file of [totalBytes] with [bytesOnDisk]
     * already written: [copies] × [totalBytes] + [extraBytes]. 0 when there
     * is no rule ([copies] < 1) or the size is not known.
     */
    fun neededBytes(
        totalBytes: Long,
        bytesOnDisk: Long,
        copies: Int,
        extraBytes: Long,
    ): Long {
        if (copies < 1 || totalBytes <= 0) return 0
        return (copies * totalBytes + extraBytes - bytesOnDisk).coerceAtLeast(0)
    }

    /**
     * Whether [error] or one of its causes says the disk is full. Android
     * reports a full disk as an IOException whose message (or whose
     * ErrnoException cause) reads "write failed: ENOSPC (No space left on
     * device)".
     */
    fun isOutOfSpace(error: Throwable?): Boolean {
        var current = error
        var depth = 0
        while (current != null && depth < MAX_CAUSE_DEPTH) {
            val message = current.message.orEmpty()
            if (message.contains("ENOSPC") || message.contains("No space left on device", ignoreCase = true)) {
                return true
            }
            current = current.cause
            depth++
        }
        return false
    }

    private const val MAX_CAUSE_DEPTH = 10
}
