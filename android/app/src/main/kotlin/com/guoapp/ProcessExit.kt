package com.guoapp

internal data class ProcessExit(
    val uid: Int,
    val processName: String,
    val time: Long,
    val reason: Int,
    val status: Int,
    val pss: Long,
    val rss: Long,
    val pid: Int,
    val detail: (() -> String?)? = null,
)

internal fun lastMainProcessExit(
    exits: Sequence<ProcessExit>,
    uid: Int,
    processName: String,
    startedAt: Long,
): Map<String, Any>? {
    val exit = exits.filter {
        it.uid == uid && it.processName == processName && it.time > 0 && it.time < startedAt
    }.maxByOrNull { it.time } ?: return null
    return buildMap {
        put("time", exit.time)
        put("reason", exit.reason)
        put("status", exit.status)
        put("pss", exit.pss)
        put("rss", exit.rss)
        put("pid", exit.pid)
        runCatching { exit.detail?.invoke() }.getOrNull()?.let { put("detail", it) }
    }
}
