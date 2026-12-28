package com.guoapp

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File

private fun Context.memoryInfo(): ActivityManager.MemoryInfo? = runCatching {
    val manager = getSystemService(ActivityManager::class.java) ?: return null
    ActivityManager.MemoryInfo().also { manager.getMemoryInfo(it) }
}.getOrNull()

internal fun Context.diagnosticEnvironment(compatibleRendering: Boolean): Map<String, Any> = buildMap {
    put("model", Build.MODEL.take(80))
    val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else Build.UNKNOWN
    val abi = Build.SUPPORTED_ABIS.firstOrNull().orEmpty()
    put("cpu", if (soc == Build.UNKNOWN) abi else "${soc.take(64)} $abi")
    put("osVersion", "Android ${Build.VERSION.RELEASE.take(32)} (API ${Build.VERSION.SDK_INT})")
    if (compatibleRendering) put("renderer", "Flutter (Impeller disabled)")
    memoryInfo()?.let { put("totalMemoryKB", it.totalMem / 1024) }
}

internal fun Context.diagnosticResources(): Map<String, Any> = buildMap {
    memoryInfo()?.let { put("availableMemoryKB", it.availMem / 1024) }
    runCatching {
        File("/proc/self/status").forEachLine { line ->
            val key = when (line.substringBefore(':')) {
                "VmRSS" -> "rssKB"
                "Threads" -> "threads"
                else -> return@forEachLine
            }
            line.substringAfter(':').trim().takeWhile { it.isDigit() }.toLongOrNull()?.let { put(key, it) }
        }
    }
    runCatching { File("/proc/self/fd").list()?.size }.getOrNull()?.let { put("handles", it) }
}

@RequiresApi(Build.VERSION_CODES.R)
internal fun ApplicationExitInfo.diagnosticDetail(): String? {
    if (!DiagnosticCapture.enabled) return null
    return when (reason) {
        ApplicationExitInfo.REASON_CRASH_NATIVE -> nativeSummary(status) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) traceInputStream else null
        }
        ApplicationExitInfo.REASON_SIGNALED -> nativeSummary(status) { null }
        ApplicationExitInfo.REASON_ANR -> traceInputStream?.use(::anrSummary)
        else -> null
    }
}
