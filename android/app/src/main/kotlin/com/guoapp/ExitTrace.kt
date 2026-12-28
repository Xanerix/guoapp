package com.guoapp

import java.io.DataInputStream
import java.io.InputStream

private const val MAX_FRAMES = 5
private val moduleName = Regex("lib[A-Za-z0-9_+.-]{1,60}\\.so")

private fun nativeFrame(path: String, offset: Long): String? {
    val module = path.substringAfterLast('/')
    if (!moduleName.matches(module) || offset !in 0..0xffffffffL) return null
    return "$module+0x${offset.toString(16)}"
}

internal fun anrSummary(input: InputStream): String? {
    val reader = input.bufferedReader()
    val line = StringBuilder()
    val frames = mutableListOf<String>()
    var main = false
    for (i in 0 until 65536) {
        val c = reader.read()
        if (c < 0) break
        if (c != 10) {
            if (line.length < 512) line.append(c.toChar())
            continue
        }
        val text = line.toString().trim()
        line.clear()
        if (!main) {
            main = text.startsWith("\"main\" ") && text.contains(" tid=1 ")
            continue
        }
        if (text.isEmpty() || text.startsWith('"') || text.startsWith("-----")) break
        if (text.startsWith("at ")) {
            val name = text.substringAfter("at ").substringBefore('(')
            methodFrame(name.substringBeforeLast('.', ""), name.substringAfterLast('.'))?.let(frames::add)
        } else if (text.startsWith("native: #")) {
            val pc = text.substringAfter(" pc ", "").trimStart()
            val offset = pc.substringBefore(' ').toLongOrNull(16) ?: continue
            nativeFrame(pc.substringAfter(' ').trimStart().substringBefore(' '), offset)?.let(frames::add)
        }
        if (frames.size == MAX_FRAMES) break
    }
    return frames.takeIf { it.isNotEmpty() }?.joinToString(" ", prefix = "main ")
}

internal fun nativeSummary(status: Int, trace: () -> InputStream?): String? {
    var signal = status
    val frames = mutableListOf<String>()
    runCatching {
        trace()?.use { input ->
            val proto = TombstoneReader(DataInputStream(input.buffered()))
            var tid = 0L
            proto.fields {
                when (it) {
                    6 -> tid = proto.number()
                    10 -> proto.message { field ->
                        if (field == 1) proto.number().takeIf { n -> n in 1..64 }?.let { n -> signal = n.toInt() }
                    }
                    16 -> {
                        var key = 0L
                        proto.message { entry ->
                            if (entry == 1) key = proto.number()
                            if (entry == 2 && key == tid && tid > 0) {
                                proto.message { field ->
                                    if (field == 4 && frames.size < MAX_FRAMES) {
                                        proto.frame()?.let(frames::add)
                                    }
                                }
                            }
                        }
                        if (frames.isNotEmpty()) return@use
                    }
                }
            }
        }
    }
    if (signal in 1..64) frames.add(0, "signal=$signal")
    return frames.takeIf { it.isNotEmpty() }?.joinToString(" ")
}

private class TombstoneReader(private val input: DataInputStream) {
    private var position = 0
    private var end = 2 * 1024 * 1024
    private var wire = -1

    private fun varint(): Long {
        var value = 0L
        for (shift in 0..63 step 7) {
            require(position < end)
            val byte = input.readUnsignedByte()
            position++
            value = value or ((byte and 127).toLong() shl shift)
            if (byte < 128) return value
        }
        error("Invalid varint")
    }

    private fun length(): Int {
        val size = varint()
        require(size in 0L..(end - position).toLong())
        return size.toInt()
    }

    inline fun fields(visit: (Int) -> Unit) {
        while (position < end) {
            val tag = varint()
            wire = (tag and 7).toInt()
            val start = position
            visit((tag ushr 3).toInt())
            if (start != position) continue
            val skip = when (wire) {
                0 -> { varint(); continue }
                1 -> 8
                2 -> length()
                5 -> 4
                else -> error("Invalid wire type")
            }
            require(skip <= end - position && input.skipBytes(skip) == skip)
            position += skip
        }
    }

    fun number(): Long {
        require(wire == 0)
        return varint()
    }

    fun message(visit: (Int) -> Unit) {
        require(wire == 2)
        val parent = end
        end = length() + position
        fields(visit)
        end = parent
    }

    fun frame(): String? {
        var offset = 0L
        var path = ""
        message { field ->
            when (field) {
                1 -> offset = number()
                6 -> {
                    require(wire == 2)
                    val size = length()
                    require(size <= 1024)
                    path = ByteArray(size).also { input.readFully(it) }.decodeToString()
                    position += size
                }
            }
        }
        return nativeFrame(path, offset)
    }
}
