package com.guoapp

import java.io.File

private val diagnosticRun = Regex("[0-9]{1,32}")
private val summaryFile = Regex("native-[0-9]{1,32}\\.json")
private val symbol = Regex("[A-Za-z_$][A-Za-z0-9_$.]{0,95}")

internal fun methodFrame(owner: String, method: String): String? {
    val name = owner.substringAfterLast('.')
    if (!symbol.matches(name) || !symbol.matches(method)) return null
    return "$name.$method"
}

internal object DiagnosticCapture {
    private data class Target(val directory: File, val run: String)

    @Volatile private var target: Target? = null
    private var handler: Thread.UncaughtExceptionHandler? = null
    private var previous: Thread.UncaughtExceptionHandler? = null
    val enabled get() = target != null

    @Synchronized
    fun configure(dataDir: File, arguments: Map<*, *>): Boolean {
        val old = target
        target = null
        val enabled = arguments["enabled"] == true
        val clear = arguments["clear"] == true
        if (!enabled && handler != null && Thread.getDefaultUncaughtExceptionHandler() === handler) {
            Thread.setDefaultUncaughtExceptionHandler(previous)
            handler = null
            previous = null
        }
        if (!enabled && !clear) return true
        val path = arguments["directory"] as? String
        val directory = if (path.isNullOrBlank()) old?.directory ?: return !enabled else File(path).canonicalFile
        if (!directory.path.startsWith(dataDir.canonicalPath + File.separator)) return false
        if (clear && directory.exists()) {
            val files = directory.listFiles() ?: return false
            for (file in files) {
                if (summaryFile.matches(file.name) && file.isFile && !file.delete()) return false
            }
        }
        if (!enabled) return true
        val run = arguments["run"] as? String ?: return false
        if (!diagnosticRun.matches(run) || (!directory.isDirectory && !directory.mkdirs())) return false
        if (handler == null) {
            val original = Thread.getDefaultUncaughtExceptionHandler() ?: return false
            val chained = Thread.UncaughtExceptionHandler { thread, error ->
                try {
                    runCatching { record(thread, error) }
                } finally {
                    original.uncaughtException(thread, error)
                }
            }
            Thread.setDefaultUncaughtExceptionHandler(chained)
            previous = original
            handler = chained
        }
        target = Target(directory, run)
        return true
    }

    private fun record(thread: Thread, error: Throwable) {
        val current = target ?: return
        val time = System.currentTimeMillis()
        val type = error.javaClass.name.substringAfterLast('.').takeIf(symbol::matches) ?: "Throwable"
        val frames = error.stackTrace.take(5).mapNotNull { methodFrame(it.className, it.methodName) }
        val detail = (listOf(type, "tid=${thread.id}") + frames).joinToString(" ")
        val json = """{"run":"${current.run}","time":$time,"kind":"android.exception","detail":"$detail"}"""
        synchronized(this) {
            if (current !== target) return
            val file = File(current.directory, "native-${current.run}.json")
            if (file.createNewFile()) file.writeText(json)
        }
    }
}
