package com.egov.digit_downloader

import android.content.Context
import android.content.SharedPreferences
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.security.KeyStore
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito.mock
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** One request as the server saw it. [from] and [to] are the numbers of its Range header, or null. */
private class Asked(val line: String, val headers: Map<String, String>, private val socket: Socket) {
    private val range = Regex("""bytes=(\d+)-(\d+)""").matchEntire(headers["range"].orEmpty())
    val from = range?.groupValues?.get(1)?.toInt()
    val to = range?.groupValues?.get(2)?.toInt()
    val out: OutputStream = socket.getOutputStream()
    val at = System.nanoTime()

    fun head(status: Int, vararg headers: String) =
        out.write((listOf("HTTP/1.1 $status X", "Connection: close") + headers).joinToString("\r\n", postfix = "\r\n\r\n").toByteArray())

    /** The answer of a storage that supports parts. [length] below the asked length: it ends early, without an error. */
    fun part(file: ByteArray, length: Int = to!! - from!! + 1, etag: String = "\"a\"") {
        head(206, "Content-Range: bytes $from-$to/${file.size}", "Content-Length: $length", "ETag: $etag")
        out.write(file, from!!, length)
    }

    /** The connection breaks: the client reads "Connection reset". Bytes it has not read yet are lost. */
    fun reset() = socket.setSoLinger(true, 0)
}

/** A storage whose links are signed for GET: it refuses HEAD. One thread for each connection. */
private class Storage(private val socket: ServerSocket = localSocket(), private val answer: Storage.(Asked) -> Unit) {
    val asked = CopyOnWriteArrayList<Asked>()
    val link = "http://127.0.0.1:${socket.localPort}/app.apk?X-Signature=SECRET"

    /** The requests for data: all but the first one of each run. */
    val data get() = asked.filter { !(it.from == 0 && it.to == 0) }.map { it.from to it.to }

    /** Milliseconds between the requests for data. */
    fun waits() = asked.drop(1).zipWithNext { a, b -> (b.at - a.at) / 1_000_000 }

    init {
        thread(isDaemon = true) {
            while (true) {
                val client = runCatching { socket.accept() }.getOrNull() ?: break
                thread(isDaemon = true) { runCatching { client.use { serve(it) } } }
            }
        }
    }

    private fun serve(client: Socket) {
        val input = client.getInputStream().bufferedReader(Charsets.ISO_8859_1)
        val lines = generateSequence { input.readLine() }.takeWhile { it.isNotEmpty() }.toList()
        val request = Asked(lines.first(), lines.drop(1).associate { it.substringBefore(':').lowercase() to it.substringAfter(": ") }, client)
        asked.add(request)
        if (request.line.startsWith("HEAD")) request.head(403, "Content-Length: 243") else answer(request)
        request.out.flush()
    }

    fun close() = socket.close()

    companion object {
        fun localSocket() = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    }
}

private class MemoryStorage : SnapshotStorage {
    val saved = ConcurrentHashMap<String, DownloadSnapshot>()
    var onDelete: () -> Unit = {}

    override fun read(taskId: String) = saved[taskId]

    override fun write(snapshot: DownloadSnapshot) = saved.set(snapshot.taskId, snapshot)

    override fun delete(taskId: String) {
        onDelete()
        saved.remove(taskId)
    }
}

internal class DownloadJobTest {
    private val bytes = ByteArray(200_000) { (it * 31 % 251).toByte() }
    private val filesDir = Files.createTempDirectory("digit_downloader").toFile()
    private val file = File(filesDir, "digit_downloader/t")
    private val snapshots = MemoryStorage()
    private var storage: Storage? = null
    private val counts = CopyOnWriteArrayList<Long>()

    @AfterTest
    fun cleanUp() {
        storage?.close()
        filesDir.deleteRecursively()
    }

    private fun sha256(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

    private fun storage(answer: Storage.(Asked) -> Unit) = Storage(answer = answer).also { storage?.close(); storage = it }

    /** Runs one job to its end and returns its last event. */
    private fun run(
        link: String = storage!!.link,
        parts: Int = 1,
        retries: Int = 1,
        headers: Map<String, String> = emptyMap(),
        pins: Map<String, Set<String>> = emptyMap(),
        stallMillis: Int = STALL_MILLIS,
        freeSpaceCopies: Int = 0,
        onStart: (DownloadJob) -> Unit = {},
        onCount: DownloadJob.(Long) -> Unit = {},
    ): Map<String, Any?> {
        val spec = DownloadSpec("t", link, null, parts, 1, retries, sha256(bytes), headers, pins, NotificationConfig.DEFAULT, freeSpaceCopies)
        val ends = CopyOnWriteArrayList<Map<String, Any?>>()
        counts.clear()
        lateinit var job: DownloadJob
        val onProgress = { _: String, sum: Long, _: Long, _: Int, _: Int ->
            counts.add(sum)
            job.onCount(sum)
        }
        job = DownloadJob(filesDir, spec, snapshots, onProgress, { _, event -> ends.add(event) }, stallMillis)
        onStart(job)
        job.run()
        assertEquals(1, ends.size, "one last event")
        assertFalse(ends.single().toString().contains("SECRET"), "E7: no link in ${ends.single()}")
        assertFalse(ends.single()["message"].toString().contains("127.0.0.1"), "E7: no server in ${ends.single()}")
        return ends.single()
    }

    private fun assertFailed(text: String, end: Map<String, Any?>) =
        assertEquals(listOf<Any?>("failed", "network", text), listOf(end["kind"], end["failureKind"], end["message"]))

    private fun assertDone(end: Map<String, Any?>) {
        assertEquals("completed", end["kind"], "$end")
        assertContentEquals(bytes, file.readBytes())
        assertNull(snapshots.read("t"))
    }

    private fun waitUntil(what: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!what()) {
            assertTrue(System.nanoTime() < end, "waited 5 seconds in vain")
            Thread.sleep(2)
        }
    }

    /** A partial file as a stopped run leaves it: full length, two parts, [first] and [second] bytes received. */
    private fun leavePartialFile(first: Int = 60_000, second: Int = 10_000, etag: String = "\"a\"") {
        file.parentFile!!.mkdirs()
        file.writeBytes(ByteArray(200_000) { if (it < first || it in 100_000 until 100_000 + second) bytes[it] else 0 })
        val ranges = listOf(ByteRange(0, 99_999), ByteRange(100_000, 199_999))
        snapshots.write(DownloadSnapshot("t", 200_000, etag, ranges, longArrayOf(first.toLong(), second.toLong())))
    }

    /** Runs [job] and checks that the partial file and its counts stay byte for byte. */
    private fun keepsPartialFile(job: () -> Unit) {
        leavePartialFile()
        val before = file.readBytes()
        job()
        assertContentEquals(before, file.readBytes())
        assertContentEquals(longArrayOf(60_000, 10_000), snapshots.read("t")!!.chunkReceivedBytes)
    }

    // E1

    @Test
    fun e1_asksForOneByteAndThenForTheParts_withTheCallersHeaders() {
        val s = storage { it.part(bytes) }
        assertDone(run(parts = 2, headers = mapOf("X-Caller" to "yes", "Range" to "bytes=7-7", "Accept-Encoding" to "gzip")))
        assertEquals("GET" to (0 to 0), s.asked[0].line.substringBefore(' ') to (s.asked[0].from to s.asked[0].to))
        assertEquals(setOf(0 to 99_999, 100_000 to 199_999), s.data.toSet())
        assertEquals(setOf("yes"), s.asked.map { it.headers["x-caller"] }.toSet())
        assertEquals(setOf("identity"), s.asked.map { it.headers["accept-encoding"] }.toSet())
    }

    @Test
    fun e1_pinsHoldFromTheFirstRequest() {
        val store = File(filesDir, "key.p12")
        val keytool = File(System.getProperty("java.home"), "bin/keytool").path
        ProcessBuilder(
            keytool, "-genkeypair", "-alias", "a", "-keyalg", "RSA", "-dname", "CN=test", "-ext", "SAN=ip:127.0.0.1",
            "-storetype", "PKCS12", "-keystore", store.path, "-storepass", "dummy-pass",
        ).inheritIO().start().waitFor()
        val keys = KeyStore.getInstance("PKCS12").apply { store.inputStream().use { load(it, "dummy-pass".toCharArray()) } }
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, "dummy-pass".toCharArray()) }
        val tls = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        val s = Storage(tls.serverSocketFactory.createServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))) { it.part(bytes) }
        storage = s
        val link = s.link.replace("http:", "https:")

        assertEquals("failed", run(link, pins = mapOf("127.0.0.1" to setOf("00")))["kind"])
        assertEquals("failed", run(link, pins = mapOf("other.example" to setOf("00")))["kind"])
        assertEquals(0, s.asked.size, "no request leaves before the certificate is checked")
        assertDone(run(link, pins = mapOf("127.0.0.1" to setOf(sha256(keys.getCertificate("a").encoded)))))
    }

    @Test
    fun e1_a200IsClosedUnreadAndLoadedAsOneStream() {
        var sentOnFirst = 0
        var ended = false
        val s = storage {
            it.head(200, "Content-Length: ${bytes.size}")
            if (it.headers["range"] == null) return@storage it.out.write(bytes)
            try {
                for (i in bytes.indices step 1000) { // 2 seconds, unless the client closes
                    it.out.write(bytes, i, 1000)
                    it.out.flush()
                    sentOnFirst = i + 1000
                    Thread.sleep(10)
                }
            } finally {
                ended = true
            }
        }
        assertDone(run(parts = 4, headers = mapOf("range" to "bytes=7-7")))
        waitUntil { ended }
        assertTrue(ended, "the server was still sending after 5 seconds")
        assertEquals(listOf<Pair<Int?, Int?>>(null to null), s.data, "one request without Range")
        assertTrue(sentOnFirst < bytes.size / 2, "$sentOnFirst bytes were sent before the client closed")
    }

    @Test
    fun e1_withoutAUsableSizeItFails_andTouchesNoFile() {
        val answers =
            listOf<(Asked) -> Unit>(
                { it.head(206, "Content-Range: bytes 0-0/*", "Content-Length: 1") },
                { it.head(206, "Content-Length: 1") },
                { it.head(206, "Content-Range: bytes 5-5/200000", "Content-Length: 1") },
                { it.head(206, "Content-Range: bytes 0-0/0", "Content-Length: 1") },
                { it.head(206, "Content-Range: bytes 0-0/99999999999999999999", "Content-Length: 1") },
                { it.head(200) },
                { it.head(200, "Content-Length: 0") },
                { it.head(200, "Content-Length: 500", "Content-Encoding: gzip") },
            )
        for (answer in answers) {
            val s = storage { answer(it) }
            keepsPartialFile { assertFailed("The answer names no usable file size", run()) }
            assertEquals(1, s.asked.size)
        }
    }

    @Test
    fun e1_aWebPageIsNotTheFile() {
        val page = "Content-Type: text/html; charset=utf-8"
        val answers =
            listOf<(Asked) -> Unit>(
                { it.head(200, "Content-Length: 500", page) },
                { it.head(200, page) },
                { it.head(206, "Content-Range: bytes 0-0/200000", "Content-Length: 1", page) },
            )
        for (answer in answers) {
            storage { answer(it) }
            keepsPartialFile { assertFailed("The server sent a web page instead of the file", run()) }
        }
    }

    @Test
    fun e1_aRedirectIsFollowed_withOurRange() {
        val s = storage { if (it.line.contains("/app.apk")) it.head(302, "Location: /real", "Content-Length: 0") else it.part(bytes) }
        assertDone(run())
        assertEquals(listOf<Pair<Int?, Int?>>(0 to 0, 0 to 0, 0 to 199_999, 0 to 199_999), s.asked.map { it.from to it.to })
    }

    @Test
    fun e1_silenceEndsTheFirstRequest_andIsADroppedConnectionForAPart() {
        storage { Thread.sleep(4_000) }
        keepsPartialFile { assertFailed("Network error (SocketTimeoutException)", run(stallMillis = 1_000)) }

        file.delete()
        val s = storage { r ->
            if (r.to == 0 || data.size > 1) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes 0-199999/200000", "Content-Length: 200000", "ETag: \"a\"")
            r.out.write(bytes, 0, 70_000)
            r.out.flush()
            Thread.sleep(4_000)
        }
        assertDone(run(stallMillis = 1_000))
        assertEquals(listOf<Pair<Int?, Int?>>(0 to 199_999, 70_000 to 199_999), s.data)

        file.delete()
        storage { if (it.to == 0) it.part(bytes) else Thread.sleep(4_000) }
        assertFailed("Network error (SocketTimeoutException)", run(retries = 0, stallMillis = 1_000))
    }

    @Test
    fun pauseOrCancelDuringTheFirstRequest() {
        val s = storage { it.part(bytes) }
        keepsPartialFile {
            val end = run(onStart = DownloadJob::requestPause)
            assertEquals(listOf<Any?>("paused", 70_000L, 200_000L), listOf(end["kind"], end["bytesReceived"], end["totalBytes"]))
        }
        leavePartialFile(etag = "\"old\"")
        assertEquals(0L, run(onStart = DownloadJob::requestPause)["bytesReceived"], "these bytes cannot be continued")
        assertTrue(file.length() == 200_000L && snapshots.read("t") != null)
        for (refused in listOf(false, true)) {
            if (refused) storage { it.head(403, "Content-Length: 243") }
            leavePartialFile()
            assertEquals("cancelled", run(onStart = DownloadJob::requestCancel)["failureKind"])
            assertFalse(file.exists() || snapshots.read("t") != null)
        }
        val last = storage { it.part(bytes) }
        file.writeBytes(bytes) // a finished file
        assertEquals("cancelled", run(onStart = DownloadJob::requestCancel)["failureKind"])
        assertFalse(file.exists())
        assertEquals(0L, run(onStart = DownloadJob::requestPause)["bytesReceived"])
        assertFalse(file.exists() || snapshots.read("t") != null)
        assertEquals(0, s.data.size + last.data.size)

        storage { it.head(403, "Content-Length: 243") }
        keepsPartialFile { assertFailed("Unexpected status 403 for ranged request", run(onStart = DownloadJob::requestPause)) }
    }

    // E2, and a service that Android starts again with an old link

    @Test
    fun e2_anyOtherFirstAnswerEndsAtOnce_andKeepsThePartialFile() {
        for (status in listOf(204, 302, 401, 403, 404, 408, 416, 429, 500, 503)) {
            val s = storage { it.head(status, "Content-Length: 243", "ETag: \"error\"") }
            keepsPartialFile { assertFailed("Unexpected status $status for ranged request", run(retries = 3)) }
            assertEquals(1, s.asked.size, "status $status")
        }
    }

    // E3

    @Test
    fun e3_partsThatBreakGoOnAfterTheLastByte_andCountEachByteOnce() {
        val s = storage { r ->
            val first = data.count { it.second == r.to } == 1
            if (r.to == 0 || !first) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes ${r.from}-${r.to}/${bytes.size}", "Content-Length: 50000", "ETag: \"a\"")
            r.out.write(bytes, r.from!!, 20_000)
            r.out.flush()
            waitUntil { counts.lastOrNull() == 80_000L } // all four parts run at the same time, and all stand still here
            r.reset()
        }
        assertDone(run(parts = 4))
        val starts = listOf(0, 50_000, 100_000, 150_000)
        assertEquals((starts.map { it to it + 49_999 } + starts.map { it + 20_000 to it + 49_999 }).toSet(), s.data.toSet())
        assertEquals(counts.sorted(), counts.toList(), "the count never goes back")
        assertEquals(200_000L, counts.last())
    }

    @Test
    fun e3_afterABreakAndAnExpiredLink_theNextRunLoadsOnlyTheRest() {
        storage { r ->
            when (data.size) {
                0 -> r.part(bytes)
                1 -> {
                    r.head(206, "Content-Range: bytes 0-199999/200000", "Content-Length: 200000", "ETag: \"a\"")
                    r.out.write(bytes, 0, 70_000)
                    r.out.flush()
                    waitUntil { counts.lastOrNull() == 70_000L }
                    r.reset()
                }
                2 -> r.part(bytes, length = 50_000)
                else -> r.head(403, "Content-Length: 243")
            }
        }
        assertFailed("Unexpected status 403 for ranged request", run())
        assertContentEquals(longArrayOf(120_000), snapshots.read("t")!!.chunkReceivedBytes)
        assertEquals(200_000L, file.length())

        val s = storage { it.part(bytes) } // a new link
        assertDone(run())
        assertEquals(listOf<Pair<Int?, Int?>>(120_000 to 199_999), s.data)
    }

    @Test
    fun e3_afterABreak_aPausedRunGoesOnAtItsLastByte_andACancelledOneLeavesNothing() {
        fun breaksOnce() = storage { r ->
            if (r.to == 0 || data.size > 1) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes 0-199999/200000", "Content-Length: 200000", "ETag: \"a\"")
            r.out.write(bytes, 0, 70_000)
            r.out.flush()
            waitUntil { counts.lastOrNull() == 70_000L }
            r.reset()
        }
        breaksOnce()
        assertEquals("paused", run { if (it > 70_000) requestPause() }["kind"])
        val received = snapshots.read("t")!!.chunkReceivedBytes.single().toInt()
        assertTrue(received in 70_001 until 200_000, "$received")

        val s = storage { it.part(bytes) }
        assertDone(run())
        assertEquals(listOf<Pair<Int?, Int?>>(received to 199_999), s.data)

        file.delete()
        breaksOnce()
        assertEquals("cancelled", run { if (it > 70_000) requestCancel() }["failureKind"])
        assertFalse(file.exists() || snapshots.read("t") != null)
    }

    // E3b

    @Test
    fun e3b_anEarlyEndIsNotTheEnd_andOnlyARequestWithoutBytesUsesUpAnAttempt() {
        val s = storage { if (it.to == 0) it.part(bytes) else it.part(bytes, length = minOf(60_000, it.to!! - it.from!! + 1)) }
        assertDone(run(retries = 0))
        assertEquals((0..180_000 step 60_000).map { it to 199_999 }, s.data)
        assertTrue(s.waits().all { it >= 300 }, "${s.waits()}")

        file.delete()
        val empty = storage { if (it.to == 0) it.part(bytes) else it.part(bytes, length = 0) }
        assertFailed("The download ended early", run(retries = 2))
        assertEquals(3, empty.data.size)
        assertTrue(empty.waits()[0] >= 300 && empty.waits()[1] >= 600, "${empty.waits()}")
    }

    // E4

    @Test
    fun e4_aPartNeeds206AndTheRightStart() {
        val wrong =
            mapOf<String, (Asked) -> Unit>(
                "Unexpected status 200 for ranged request" to { it.head(200, "Content-Length: 200000"); it.out.write(bytes) },
                "The server sent another part of the file" to
                    { it.head(206, "Content-Range: bytes 0-199999/200000", "Content-Length: 200000"); it.out.write(bytes) },
                "The server sent another part of the file " to { it.head(206, "Content-Length: 200000"); it.out.write(bytes) },
            )
        for ((text, answer) in wrong) {
            val s = storage { if (it.to == 0) it.part(bytes) else answer(it) }
            keepsPartialFile { assertFailed(text.trim(), run(retries = 1)) }
            assertEquals(4, s.data.size, "two parts, two attempts each")
        }

        storage { r ->
            if (r.to == 0) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes ${r.from}-${r.to}/*", "Content-Length: ${r.to!! - r.from!! + 1}")
            r.out.write(bytes, r.from, r.to - r.from + 1)
        }
        assertDone(run(parts = 2)) // a part need not name the size
    }

    @Test
    fun e4_aPartNeverWritesBehindItsEnd() {
        storage { r ->
            if (r.to == 0) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes ${r.from}-199999/200000", "Content-Length: ${200_000 - r.from!!}")
            r.out.write(bytes, r.from, 200_000 - r.from)
        }
        assertDone(run(parts = 2))
        assertEquals(200_000L, counts.last())
    }

    @Test
    fun e4_oneStreamStartsAgainAtZero_andEachEarlyEndIsAnAttempt() {
        val s = storage {
            it.head(200, "Content-Length: 200000", "ETag: \"a\"")
            if (it.from == null) it.out.write(bytes, 0, if (data.size <= 1) 90_000 else 200_000)
        }
        leavePartialFile() // the first answer is 200, so this cannot be continued
        assertDone(run(retries = 1))
        assertEquals(2, s.data.size)
        val again = counts.indexOf(0L)
        assertEquals(90_000L, counts[again - 1], "the count goes back to 0")
        assertEquals(200_000L, counts.last())

        val endless = storage {
            it.head(if (data.size > 9) 403 else 200, "Content-Length: 200000") // 403: so that a missing rule fails and does not hang
            if (it.from == null) it.out.write(bytes, 0, 90_000)
        }
        file.delete()
        assertFailed("The download ended early", run(retries = 1))
        assertEquals(2, endless.data.size)

        storage { it.head(if (it.from == 0) 200 else 206, "Content-Length: 200000", "Content-Range: bytes 0-199999/200000") }
        assertFailed("Unexpected status 206 for ranged request", run(retries = 0))
    }

    // E5

    @Test
    fun e5_a4xxIsFinal_except408And429() {
        for ((status, requests) in mapOf(400 to 1, 401 to 1, 403 to 1, 404 to 1, 410 to 1, 416 to 1, 408 to 2, 429 to 2, 500 to 2, 503 to 2)) {
            val s = storage { if (it.to == 0) it.part(bytes) else it.head(status, "Content-Length: 243") }
            assertFailed("Unexpected status $status for ranged request", run(retries = 1))
            assertEquals(requests, s.data.size, "status $status")
        }
    }

    @Test
    fun e5_aRefusedPartStopsTheOthers_andKeepsTheirBytes() {
        var sent = 0
        var ended = false
        storage { r ->
            if (r.to == 0) return@storage r.part(bytes)
            if (r.from == 0) {
                waitUntil { counts.isNotEmpty() }
                return@storage r.head(403, "Content-Length: 243")
            }
            r.head(206, "Content-Range: bytes 100000-199999/200000", "Content-Length: 100000", "ETag: \"a\"")
            try {
                for (i in 100_000 until 200_000 step 1_000) { // 2 seconds, unless the client closes
                    r.out.write(bytes, i, 1_000)
                    r.out.flush()
                    sent += 1_000
                    Thread.sleep(20)
                }
            } finally {
                ended = true
            }
        }
        assertFailed("Unexpected status 403 for ranged request", run(parts = 2, retries = 3))
        val (first, second) = snapshots.read("t")!!.chunkReceivedBytes.toList()
        assertEquals(0L, first)
        assertTrue(second < 100_000, "$second")
        assertEquals(counts.last(), second, "the last bytes are saved too")
        waitUntil { ended }
        assertTrue(ended, "the server was still sending after 5 seconds")
        assertTrue(sent < 100_000, "the connection of a stopped part is closed")
    }

    @Test
    fun e5_aPartThatRanOutOfAttemptsDoesNotStopTheOthers() {
        storage { r ->
            if (r.to == 0) return@storage r.part(bytes)
            if (r.from == 0) return@storage r.head(503, "Content-Length: 243")
            r.head(206, "Content-Range: bytes 100000-199999/200000", "Content-Length: 100000", "ETag: \"a\"")
            for (i in 100_000 until 200_000 step 10_000) {
                r.out.write(bytes, i, 10_000)
                r.out.flush()
                Thread.sleep(50)
            }
        }
        assertFailed("Unexpected status 503 for ranged request", run(parts = 2, retries = 0))
        assertContentEquals(longArrayOf(0, 100_000), snapshots.read("t")!!.chunkReceivedBytes)
    }

    // E6

    @Test
    fun e6_theFolderIsTheOneOfTheDartSide() {
        assertEquals(File("/files/digit_downloader/t"), File(DownloadJob.defaultDestinationPath(File("/files"), "t")))
    }

    // E7

    @Test
    fun e7_aTextFromOutsideIsNotPassedOn() {
        assertFailed("Network error (MalformedURLException)", run(link = "files.example/app.apk?X-Signature=SECRET"))
    }

    // E8

    @Test
    fun e8_continuesOnlyWithTheSameSizeAndETag() {
        leavePartialFile()
        val same = storage { it.part(bytes) }
        assertDone(run(parts = 2))
        assertEquals(setOf(60_000 to 99_999, 110_000 to 199_999), same.data.toSet())

        val unfit =
            listOf(
                { leavePartialFile(etag = "\"old\"") },
                { leavePartialFile(first = 100_001) }, // more than its part has
                { leavePartialFile(); file.appendText("x") },
            )
        for (leave in unfit) {
            leave()
            val before = file.length()
            val lengths = mutableListOf<Long>()
            snapshots.onDelete = { lengths.add(file.length()) }
            val other = storage { it.part(bytes) }
            assertDone(run())
            assertEquals(listOf<Pair<Int?, Int?>>(0 to 199_999), other.data)
            assertEquals(before, lengths.first(), "the counts go before the file")
        }
    }

    @Test
    fun e8_countsFitOnlyTheSameFile() {
        val ranges = listOf(ByteRange(0, 99), ByteRange(100, 199))
        fun saved(etag: String?, vararg counts: Long) = DownloadSnapshot("t", 200, etag, ranges, counts)

        assertTrue(saved("a", 0, 100).fits(200, "a"))
        assertTrue(saved(null, 0, 100).fits(200, null))
        assertFalse(saved("a", 0, 100).fits(201, "a"))
        assertFalse(saved("a", 0, 100).fits(200, "b"))
        assertFalse(saved("a", 0, 100).fits(200, null))
        assertFalse(saved(null, 0, 100).fits(200, "a"))
        assertFalse(saved("a", 0, 101).fits(200, "a"))
        assertFalse(saved("a", -1, 100).fits(200, "a"))
        assertFalse(saved("a", 0).fits(200, "a"))
        assertFalse(saved("a", 0, 100, 0).fits(200, "a"))
    }

    @Test
    fun e8_forgottenCountsAreGoneAtOnce_notLater() {
        val editor = mock(SharedPreferences.Editor::class.java)
        val prefs = mock(SharedPreferences::class.java)
        val context = mock(Context::class.java)
        `when`(context.getSharedPreferences(anyString(), anyInt())).thenReturn(prefs)
        `when`(prefs.edit()).thenReturn(editor)
        `when`(editor.remove(anyString())).thenReturn(editor)

        SnapshotStore(context).delete("t")
        verify(editor).remove("snapshot.t")
        verify(editor).commit()
    }

    @Test
    fun countsAreSavedWhileAPartIsStillLoading() {
        storage { r ->
            if (r.to == 0) return@storage r.part(bytes)
            r.head(206, "Content-Range: bytes 0-199999/200000", "Content-Length: 200000", "ETag: \"a\"")
            r.out.write(bytes, 0, 70_000)
            r.out.flush()
            waitUntil { counts.lastOrNull() == 70_000L }
            r.out.write(bytes, 70_000, 130_000)
        }
        var saved = 0L
        assertDone(
            run {
                if (it == 70_000L) Thread.sleep(300)
                if (it > 70_000 && saved == 0L) saved = snapshots.read("t")!!.chunkReceivedBytes.single()
            },
        )
        assertEquals(70_000L, saved)
    }

    // Unchanged on purpose: another file, a finished file, a full disk, and which end wins

    @Test
    fun anotherFileIsRefused_andNothingOfItStays() {
        val other = bytes.copyOf()
        other[150_000]++
        storage { it.part(other) }
        val end = run(parts = 2)
        assertEquals(
            listOf<Any?>("failed", "checksumMismatch", sha256(bytes), sha256(other)),
            listOf(end["kind"], end["failureKind"], end["expectedSha256"], end["actualSha256"]),
        )
        assertFalse(file.exists())
        assertNull(snapshots.read("t"))
    }

    @Test
    fun aFinishedFileIsNotLoadedAgain() {
        val s = storage { it.part(bytes) }
        file.parentFile!!.mkdirs()
        file.writeBytes(bytes)
        assertDone(run())
        assertEquals(0, s.data.size)
    }

    @Test
    fun aFullDiskEndsAtOnce_andFreesTheSpace() {
        val s = storage { it.part(bytes) }
        val tooBig = run(freeSpaceCopies = Int.MAX_VALUE)
        assertEquals("insufficientStorage", tooBig["failureKind"])
        assertEquals(0, s.data.size)
        assertFalse(file.exists() || snapshots.read("t") != null)

        val full = run(retries = 3) { throw IOException("write failed: ENOSPC (No space left on device)") }
        assertEquals("insufficientStorage", full["failureKind"])
        assertEquals(1, s.data.size, "it is not tried again")
        assertFalse(file.exists() || snapshots.read("t") != null)
    }

    @Test
    fun whenAPartFails_cancelWinsOverTheFailure_andTheFailureOverPause() {
        for (request in listOf(DownloadJob::requestCancel, DownloadJob::requestPause)) {
            lateinit var job: DownloadJob
            storage {
                if (it.to == 0) return@storage it.part(bytes)
                request(job)
                it.head(403, "Content-Length: 243")
            }
            val end = run(onStart = { job = it })
            if (request == DownloadJob::requestPause) {
                assertFailed("Unexpected status 403 for ranged request", end)
                assertTrue(file.exists() && snapshots.read("t") != null)
            } else {
                assertEquals("cancelled", end["failureKind"])
                assertFalse(file.exists() || snapshots.read("t") != null)
            }
        }
    }
}
