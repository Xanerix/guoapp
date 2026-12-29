package com.guoapp

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.Proxy
import java.util.concurrent.TimeUnit

@OptIn(UnstableApi::class)
internal object LoopbackHttp {
    @Volatile private var client: OkHttpClient? = null

    @Synchronized
    fun warmUp() {
        if (client != null) return
        client = try {
            OkHttpClient.Builder()
                .proxy(Proxy.NO_PROXY)
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(20, TimeUnit.SECONDS)
                .build()
        } catch (_: RuntimeException) {
            null
        } catch (_: LinkageError) {
            null
        }
    }

    fun factory(userAgent: String?, headers: Map<String, String>): DataSource.Factory? {
        val available = client ?: return null
        return DataSource.Factory {
            val calls = PlaybackCallFactory(available)
            val source = OkHttpDataSource.Factory(calls)
                .setUserAgent(userAgent)
                .setDefaultRequestProperties(headers)
                .createDataSource()
            object : DataSource by source {
                override fun open(dataSpec: DataSpec): Long = source.open(dataSpec).also(calls::opened)

                override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
                    source.read(buffer, offset, length).also(calls::read)

                override fun getResponseHeaders() = source.responseHeaders

                override fun close() {
                    try {
                        calls.cancelPartialRead()
                    } finally {
                        source.close()
                    }
                }
            }
        }
    }
}

internal class PlaybackCallFactory(private val client: Call.Factory) : Call.Factory {
    private var call: Call? = null
    private var remaining = 0L

    override fun newCall(request: Request): Call = client.newCall(request).also { call = it }

    fun opened(length: Long) {
        remaining = length
    }

    fun read(count: Int) {
        if (count == C.RESULT_END_OF_INPUT) remaining = 0L
        else if (remaining > 0) remaining -= count
    }

    fun cancelPartialRead() {
        val current = call
        call = null
        val partial = remaining > 0
        remaining = 0L
        if (partial) current?.cancel()
    }
}
