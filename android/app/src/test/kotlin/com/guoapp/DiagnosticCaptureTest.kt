package com.guoapp

import java.io.File
import java.nio.file.Files

fun main() {
    testCapture()
    testAnr()
    testTombstone()
}

private fun testCapture() {
    val original = Thread.getDefaultUncaughtExceptionHandler()
    val root = Files.createTempDirectory("diagnostic-test").toFile()
    val logs = File(root, "logs")
    val args = mapOf("directory" to logs.path, "run" to "123", "enabled" to true, "allowDump" to false)
    val thread = Thread("private thread name")
    val exception = IllegalStateException("https://private.test/?secret=123").apply {
        stackTrace = arrayOf(
            StackTraceElement("app.Player", "play", "private-file", 24),
            StackTraceElement("app.Player", "play\"\nsecret", "private-file", 33),
        )
    }
    var forwarded = 0
    val system = Thread.UncaughtExceptionHandler { t, e ->
        check(t === thread && e === exception)
        forwarded++
    }
    try {
        Thread.setDefaultUncaughtExceptionHandler(system)
        check(!DiagnosticCapture.configure(root, args + ("directory" to root.parent)))
        check(!DiagnosticCapture.configure(root, args + ("run" to "1/../2")))
        check(DiagnosticCapture.configure(root, args))
        val handler = Thread.getDefaultUncaughtExceptionHandler()
        check(DiagnosticCapture.configure(root, args))
        check(handler === Thread.getDefaultUncaughtExceptionHandler())
        val start = System.currentTimeMillis()
        handler.uncaughtException(thread, exception)
        check(forwarded == 1)
        val file = logs.listFiles()!!.single()
        check(file.name == "native-123.json")
        val json = file.readText()
        val time = json.substringAfter("\"time\":").substringBefore(',').toLong()
        check(time in start..System.currentTimeMillis())
        check(json == """{"run":"123","time":$time,"kind":"android.exception","detail":"IllegalStateException tid=${thread.id} Player.play"}""")
        handler.uncaughtException(thread, exception)
        check(forwarded == 2 && file.readText() == json)
        val unrelated = File(logs, "app.log").also { it.writeText("keep") }
        check(DiagnosticCapture.configure(root, args + mapOf("enabled" to false, "clear" to true)))
        check(Thread.getDefaultUncaughtExceptionHandler() === system && !DiagnosticCapture.enabled)
        handler.uncaughtException(thread, exception)
        check(forwarded == 3 && !file.exists() && unrelated.readText() == "keep")
        check(DiagnosticCapture.configure(root, args))
        logs.deleteRecursively()
        Thread.getDefaultUncaughtExceptionHandler().uncaughtException(thread, exception)
        check(forwarded == 4)
        val other = Thread.UncaughtExceptionHandler { _, _ -> }
        Thread.setDefaultUncaughtExceptionHandler(other)
        check(DiagnosticCapture.configure(root, mapOf("enabled" to false)))
        check(Thread.getDefaultUncaughtExceptionHandler() === other)
    } finally {
        DiagnosticCapture.configure(root, mapOf("enabled" to false))
        Thread.setDefaultUncaughtExceptionHandler(original)
        root.deleteRecursively()
    }
}

private fun testAnr() {
    val trace = """
        Cmd line: private.app
        "main" prio=5 tid=1 Native
          | group="main" sysTid=456
          native: #00 pc 00000abc  /data/private/libflutter.so (secret+0)
          at app.Player.play(private-file:321)
          at app.Player.play?secret(token)
        "user" prio=5 tid=2 Native
          at app.Secret.read(Private.kt:1)
    """.trimIndent()
    check(anrSummary(trace.byteInputStream()) == "main libflutter.so+0xabc Player.play")
    check(anrSummary(trace.replace("tid=1", "tid=12").byteInputStream()) == null)
    check(anrSummary(("x".repeat(65536) + "\n" + trace).byteInputStream()) == null)
}

private fun testTombstone() {
    fun message(field: Int, data: ByteArray): ByteArray {
        val tag = field * 8 + 2
        val header = if (tag < 128) byteArrayOf(tag.toByte()) else byteArrayOf(tag.toByte(), 1)
        check(data.size < 128)
        return header + data.size.toByte() + data
    }
    fun thread(tid: Int, frames: ByteArray) = message(16, byteArrayOf(8, tid.toByte()) + message(2, frames))
    fun frame(path: String) = message(4, byteArrayOf(8, 42, 16, 101) + message(6, path.toByteArray()))
    val trace = byteArrayOf(48, 7) + message(10, byteArrayOf(8, 11)) +
        message(14, "secret abort message".toByteArray()) + thread(2, frame("libother.so")) +
        thread(7, frame("/private/libflutter.so") + frame("user.txt") + frame("libc.so"))
    check(nativeSummary(0) { trace.inputStream() } == "signal=11 libflutter.so+0x2a libc.so+0x2a")
    check(nativeSummary(6) { error("trace missing") } == "signal=6")
    check(nativeSummary(0) { byteArrayOf(82, -1, -1).inputStream() } == null)
    check(nativeSummary(999) { null } == null)
}
