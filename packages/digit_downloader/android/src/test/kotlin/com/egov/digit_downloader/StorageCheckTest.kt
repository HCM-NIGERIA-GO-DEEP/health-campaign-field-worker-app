package com.egov.digit_downloader

import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/*
 * QA case "Not enough storage for the download": the download filled the
 * disk, retried, and was reported as a lost internet connection.
 */
internal class StorageCheckTest {
    private val mb = 1024L * 1024

    @Test
    fun neededBytes_isCopiesTimesSizePlusExtra() {
        assertEquals(2 * 60 * mb + 100 * mb, StorageCheck.neededBytes(60 * mb, 0, 2, 100 * mb))
    }

    @Test
    fun neededBytes_countsBytesAlreadyOnDisk() {
        assertEquals(2 * 60 * mb + 100 * mb - 40 * mb, StorageCheck.neededBytes(60 * mb, 40 * mb, 2, 100 * mb))
    }

    @Test
    fun neededBytes_isZeroWithoutRuleOrSize() {
        assertEquals(0, StorageCheck.neededBytes(60 * mb, 0, 0, 100 * mb))
        assertEquals(0, StorageCheck.neededBytes(-1, 0, 2, 100 * mb))
        assertEquals(0, StorageCheck.neededBytes(0, 0, 2, 100 * mb))
    }

    @Test
    fun neededBytes_isNeverNegative() {
        assertEquals(0, StorageCheck.neededBytes(10, 1000, 1, 0))
    }

    @Test
    fun androidFullDiskMessage_isOutOfSpace() {
        assertTrue(StorageCheck.isOutOfSpace(IOException("write failed: ENOSPC (No space left on device)")))
    }

    @Test
    fun fullDiskCause_isOutOfSpace() {
        val wrapped = IOException("copy failed", IOException("write failed: ENOSPC (No space left on device)"))
        assertTrue(StorageCheck.isOutOfSpace(wrapped))
        assertTrue(StorageCheck.isOutOfSpace(RuntimeException(IOException("no space left on device"))))
    }

    @Test
    fun networkErrors_areNotOutOfSpace() {
        assertFalse(StorageCheck.isOutOfSpace(IOException("Connection reset")))
        assertFalse(StorageCheck.isOutOfSpace(IOException("Unexpected status 503 for ranged request")))
        assertFalse(StorageCheck.isOutOfSpace(IOException()))
        assertFalse(StorageCheck.isOutOfSpace(null))
    }
}
