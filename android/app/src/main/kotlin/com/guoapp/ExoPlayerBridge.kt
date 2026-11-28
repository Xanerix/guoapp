package com.guoapp

import android.app.ActivityManager
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.SparseArray
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.roundToInt

@OptIn(UnstableApi::class)
class ExoPlayerBridge(
    context: Context,
    messenger: BinaryMessenger,
    private val textures: TextureRegistry,
) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "duanju/exoplayer")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val instances = SparseArray<ExoPlayerInstance>()
    private var nextId = 1

    init {
        channel.setMethodCallHandler(::onMethodCall)
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                val id = nextId++
                val software = call.argument<Boolean>("software") == true
                val lowMemory = call.argument<Boolean>("lowMemory") == true || isLowMemoryDevice()
                val instance = ExoPlayerInstance(
                    id = id,
                    context = appContext,
                    textures = textures,
                    handler = mainHandler,
                    software = software,
                    lowMemory = lowMemory,
                    emit = ::emitEvent,
                )
                instances.put(id, instance)
                result.success(mapOf("id" to id, "textureId" to instance.textureId))
            }
            "open" -> withInstance(call, result) { instance ->
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    result.error("invalid_url", "缺少播放地址", null)
                    return@withInstance
                }
                val headers = readHeaders(call.argument<Map<*, *>>("headers"))
                val startMs = (call.argument<Number>("startMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                val play = call.argument<Boolean>("play") != false
                val tag = call.argument<String>("tag")
                instance.open(url, headers, startMs, play, tag)
                result.success(null)
            }
            "setNext" -> withInstance(call, result) { instance ->
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    instance.clearNext()
                } else {
                    val headers = readHeaders(call.argument<Map<*, *>>("headers"))
                    val tag = call.argument<String>("tag")
                    instance.setNext(url, headers, tag)
                }
                result.success(null)
            }
            "clearNext" -> withInstance(call, result) { instance ->
                instance.clearNext()
                result.success(null)
            }
            "advanceNext" -> withInstance(call, result) { instance ->
                val play = call.argument<Boolean>("play") != false
                result.success(instance.advanceNext(play))
            }
            "play" -> withInstance(call, result) { instance ->
                instance.play()
                result.success(null)
            }
            "pause" -> withInstance(call, result) { instance ->
                instance.pause()
                result.success(null)
            }
            "stop" -> withInstance(call, result) { instance ->
                instance.stop()
                result.success(null)
            }
            "seek" -> withInstance(call, result) { instance ->
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                instance.seek(positionMs)
                result.success(null)
            }
            "setRate" -> withInstance(call, result) { instance ->
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.25f, 8f)
                instance.setRate(rate)
                result.success(null)
            }
            "setVolume" -> withInstance(call, result) { instance ->
                val volume = (call.argument<Number>("volume")?.toFloat() ?: 100f).coerceIn(0f, 100f)
                instance.setVolume(volume)
                result.success(null)
            }
            "networkSpeed" -> withInstance(call, result) { instance ->
                result.success(instance.networkSpeed())
            }
            "diagnostics" -> withInstance(call, result) { instance ->
                result.success(instance.diagnostics())
            }
            "dispose" -> {
                val id = call.argument<Int>("id")
                if (id != null) {
                    instances.get(id)?.dispose()
                    instances.remove(id)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun withInstance(
        call: MethodCall,
        result: MethodChannel.Result,
        action: (ExoPlayerInstance) -> Unit,
    ) {
        val id = call.argument<Int>("id")
        val instance = if (id != null) instances.get(id) else null
        if (instance == null) {
            result.error("missing_player", "播放器实例不存在", null)
            return
        }
        action(instance)
    }

    private fun emitEvent(id: Int, event: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            channel.invokeMethod("event", event + ("id" to id))
        } else {
            mainHandler.post { channel.invokeMethod("event", event + ("id" to id)) }
        }
    }

    private fun isLowMemoryDevice(): Boolean {
        val activity = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return activity?.isLowRamDevice ?: false
    }

    private fun readHeaders(raw: Map<*, *>?): Map<String, String> {
        if (raw == null || raw.isEmpty()) return emptyMap()
        val headers = LinkedHashMap<String, String>(raw.size)
        for ((key, value) in raw) {
            if (key != null && value != null) {
                headers[key.toString()] = value.toString()
            }
        }
        return headers
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        for (i in 0 until instances.size()) {
            instances.valueAt(i).dispose()
        }
        instances.clear()
    }
}

@OptIn(UnstableApi::class)
private class ExoPlayerInstance(
    private val id: Int,
    private val context: Context,
    textures: TextureRegistry,
    private val handler: Handler,
    private val software: Boolean,
    private val lowMemory: Boolean,
    private val emit: (Int, Map<String, Any?>) -> Unit,
) : Player.Listener, TextureRegistry.SurfaceProducer.Callback {

    private val surfaceProducer: TextureRegistry.SurfaceProducer = textures.createSurfaceProducer()
    val textureId: Long = surfaceProducer.id()

    private val bytesTransferred = AtomicLong(0L)
    private var lastBytes = 0L
    private var lastSpeedAt = SystemClock.elapsedRealtime()
    private var lastSpeedBps = 0L

    private val transferListener = object : TransferListener {
        override fun onTransferInitializing(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
        override fun onTransferStart(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
        override fun onBytesTransferred(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean,
            bytesTransferred: Int,
        ) {
            if (isNetwork && bytesTransferred > 0) {
                this@ExoPlayerInstance.bytesTransferred.addAndGet(bytesTransferred.toLong())
            }
        }
        override fun onTransferEnd(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
    }

    private val httpFactory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(20_000)
        .setTransferListener(transferListener)

    private val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
        .setTransferListener(transferListener)

    private val player: ExoPlayer
    private var needsSurface = true
    private var disposed = false
    private var lastPositionMs = -1L
    private var lastBufferedMs = -1L
    private var lastDurationMs = -1L
    private var lastVideoWidth = 0
    private var lastVideoHeight = 0
    private var lastVideoRotation = 0
    private var currentTag: String? = null

    private val progressPoller = object : Runnable {
        override fun run() {
            if (disposed) return
            emitProgress(force = false)
            if (player.playbackState == Player.STATE_READY || player.playbackState == Player.STATE_BUFFERING) {
                handler.postDelayed(this, 250L)
            }
        }
    }

    init {
        val renderersFactory = DefaultRenderersFactory(context)
            .setEnableDecoderFallback(true)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF)
        if (software) {
            renderersFactory.setMediaCodecSelector(SoftwarePreferredCodecSelector)
        }
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                if (lowMemory) 8_000 else 15_000,
                if (lowMemory) 20_000 else 35_000,
                if (lowMemory) 1_000 else 1_500,
                if (lowMemory) 2_500 else 4_000,
            )
            .setTargetBufferBytes(if (lowMemory) 12 * 1024 * 1024 else 32 * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

        player = ExoPlayer.Builder(context, renderersFactory)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSourceFactory))
            .build()

        surfaceProducer.setCallback(this)
        val surface = surfaceProducer.surface
        player.setVideoSurface(surface)
        needsSurface = surface == null
        player.addListener(this)
    }

    fun open(url: String, headers: Map<String, String>, startMs: Long, play: Boolean, tag: String?) {
        if (disposed) return
        applyHeaders(headers)
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        lastVideoWidth = 0
        lastVideoHeight = 0
        lastVideoRotation = 0
        currentTag = tag
        val item = buildMediaItem(url, tag)
        player.setMediaItem(item, startMs)
        player.playWhenReady = play
        player.prepare()
        emit(
            id,
            mapOf(
                "type" to "state",
                "playing" to play,
                "completed" to false,
                "buffering" to true,
                "positionMs" to startMs,
                "bufferedMs" to startMs,
                "durationMs" to 0L,
            ),
        )
        scheduleProgress()
    }

    fun setNext(url: String, headers: Map<String, String>, tag: String?) {
        if (disposed || player.mediaItemCount == 0) return
        applyHeaders(headers)
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
        player.addMediaItem(buildMediaItem(url, tag))
    }

    fun clearNext() {
        if (disposed || player.mediaItemCount <= 1) return
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
    }

    fun advanceNext(play: Boolean): Boolean {
        if (disposed || !player.hasNextMediaItem()) return false
        player.seekToNextMediaItem()
        player.playWhenReady = play
        if (player.playbackState == Player.STATE_IDLE) {
            player.prepare()
        }
        scheduleProgress()
        return true
    }

    fun play() {
        if (disposed) return
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0L)
        }
        player.playWhenReady = true
        player.play()
        scheduleProgress()
    }

    fun pause() {
        if (disposed) return
        player.pause()
        emitProgress(force = true)
    }

    fun stop() {
        if (disposed) return
        handler.removeCallbacks(progressPoller)
        player.stop()
        player.clearMediaItems()
        currentTag = null
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        emit(
            id,
            mapOf(
                "type" to "state",
                "playing" to false,
                "completed" to false,
                "buffering" to false,
                "positionMs" to 0L,
                "bufferedMs" to 0L,
                "durationMs" to 0L,
            ),
        )
    }

    fun seek(positionMs: Long) {
        if (disposed) return
        player.seekTo(positionMs)
        emitProgress(force = true)
    }

    fun setRate(rate: Float) {
        if (disposed) return
        player.playbackParameters = PlaybackParameters(rate)
        emit(id, mapOf("type" to "rate", "rate" to rate.toDouble()))
    }

    fun setVolume(volume: Float) {
        if (disposed) return
        player.volume = (volume / 100f).coerceIn(0f, 1f)
        emit(id, mapOf("type" to "volume", "volume" to volume.toDouble()))
    }

    fun networkSpeed(): Long {
        val now = SystemClock.elapsedRealtime()
        val total = bytesTransferred.get()
        val elapsed = now - lastSpeedAt
        if (elapsed >= 250L) {
            val delta = (total - lastBytes).coerceAtLeast(0L)
            lastSpeedBps = delta * 1000L / elapsed
            lastBytes = total
            lastSpeedAt = now
        }
        return lastSpeedBps
    }

    fun diagnostics(): Map<String, Any?> {
        val video = player.videoFormat
        val audio = player.audioFormat
        val decoder = player.videoDecoderCounters
        return mapOf(
            "backend" to "exoplayer",
            "software" to software,
            "lowMemory" to lowMemory,
            "videoCodec" to (video?.sampleMimeType ?: "none"),
            "audioCodec" to (audio?.sampleMimeType ?: "none"),
            "fps" to (video?.frameRate?.takeIf { it > 0f }?.toDouble() ?: 0.0),
            "width" to lastVideoWidth,
            "height" to lastVideoHeight,
            "droppedFrames" to (decoder?.droppedBufferCount ?: 0),
        )
    }

    private fun applyHeaders(headers: Map<String, String>) {
        if (headers.isEmpty()) return
        val filtered = LinkedHashMap<String, String>()
        var userAgent: String? = null
        for ((key, value) in headers) {
            if (value.isEmpty()) continue
            if (key.equals("User-Agent", ignoreCase = true)) {
                userAgent = value
            } else {
                filtered[key] = value
            }
        }
        if (userAgent != null) {
            httpFactory.setUserAgent(userAgent)
        }
        if (filtered.isNotEmpty()) {
            httpFactory.setDefaultRequestProperties(filtered)
        }
    }

    private fun buildMediaItem(url: String, tag: String?): MediaItem {
        val uri = if (url.startsWith("/")) Uri.fromFile(File(url)) else Uri.parse(url)
        val builder = MediaItem.Builder().setUri(uri)
        if (!tag.isNullOrEmpty()) {
            builder.setMediaId(tag)
        }
        return builder.build()
    }

    private fun scheduleProgress() {
        handler.removeCallbacks(progressPoller)
        handler.post(progressPoller)
    }

    private fun emitProgress(force: Boolean) {
        if (disposed) return
        val positionMs = player.currentPosition.coerceAtLeast(0L)
        val bufferedMs = player.bufferedPosition.coerceAtLeast(positionMs)
        val rawDuration = player.duration
        val durationMs = if (rawDuration != C.TIME_UNSET && rawDuration >= 0L) rawDuration else 0L
        if (!force &&
            positionMs == lastPositionMs &&
            bufferedMs == lastBufferedMs &&
            durationMs == lastDurationMs
        ) {
            return
        }
        lastPositionMs = positionMs
        lastBufferedMs = bufferedMs
        lastDurationMs = durationMs
        emit(
            id,
            mapOf(
                "type" to "progress",
                "positionMs" to positionMs,
                "bufferedMs" to bufferedMs,
                "durationMs" to durationMs,
            ),
        )
    }

    private fun emitVideoSize(size: VideoSize) {
        if (disposed) return
        var width = size.width
        val height = size.height
        if (width <= 0 || height <= 0) return
        val par = size.pixelWidthHeightRatio
        if (par > 0f && par != 1f) {
            width = max(1, (width * par).roundToInt())
        }
        val rotation = if (!surfaceProducer.handlesCropAndRotation()) {
            val raw = player.videoFormat?.rotationDegrees ?: 0
            if (raw == 0 || raw == 90 || raw == 180 || raw == 270) raw else 0
        } else {
            0
        }
        surfaceProducer.setSize(width, height)
        if (width == lastVideoWidth && height == lastVideoHeight && rotation == lastVideoRotation) {
            return
        }
        lastVideoWidth = width
        lastVideoHeight = height
        lastVideoRotation = rotation
        emit(
            id,
            mapOf(
                "type" to "videoSize",
                "width" to width,
                "height" to height,
                "rotation" to rotation,
            ),
        )
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (disposed) return
        val buffering = playbackState == Player.STATE_BUFFERING
        val completed = playbackState == Player.STATE_ENDED
        emitProgress(force = true)
        emit(
            id,
            mapOf(
                "type" to "playbackState",
                "buffering" to buffering,
                "completed" to completed,
                "playing" to player.isPlaying,
            ),
        )
        if (playbackState == Player.STATE_READY || playbackState == Player.STATE_BUFFERING) {
            scheduleProgress()
        } else {
            handler.removeCallbacks(progressPoller)
        }
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        if (disposed) return
        emit(id, mapOf("type" to "playing", "playing" to isPlaying))
        if (isPlaying) scheduleProgress()
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        emitVideoSize(videoSize)
    }

    override fun onTracksChanged(tracks: Tracks) {
        if (disposed) return
        var hasVideo = false
        var hasAudio = false
        for (group in tracks.groups) {
            if (!group.isSupported) continue
            when (group.type) {
                C.TRACK_TYPE_VIDEO -> hasVideo = true
                C.TRACK_TYPE_AUDIO -> hasAudio = true
            }
        }
        emit(
            id,
            mapOf(
                "type" to "tracks",
                "hasVideo" to hasVideo,
                "hasAudio" to hasAudio,
            ),
        )
        emitVideoSize(player.videoSize)
    }

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        if (disposed || mediaItem == null) return
        val nextTag = mediaItem.mediaId
        if (nextTag.isNotEmpty() && nextTag != currentTag &&
            (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK)
        ) {
            currentTag = nextTag
            val currentIndex = player.currentMediaItemIndex
            if (currentIndex > 0) {
                player.removeMediaItems(0, currentIndex)
            }
            lastPositionMs = -1L
            lastBufferedMs = -1L
            lastDurationMs = -1L
            emit(
                id,
                mapOf(
                    "type" to "transition",
                    "tag" to nextTag,
                    "auto" to (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO),
                ),
            )
            emitProgress(force = true)
        }
    }

    override fun onPlayerError(error: PlaybackException) {
        if (disposed) return
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
            player.seekToDefaultPosition()
            player.prepare()
            return
        }
        val detail = buildString {
            append(error.errorCodeName)
            error.message?.takeIf { it.isNotEmpty() }?.let {
                append(": ")
                append(it)
            }
            error.cause?.message?.takeIf { it.isNotEmpty() }?.let {
                append(" (")
                append(it)
                append(')')
            }
        }
        emit(id, mapOf("type" to "error", "message" to detail))
    }

    override fun onSurfaceAvailable() {
        if (!disposed && needsSurface) {
            player.setVideoSurface(surfaceProducer.surface)
            needsSurface = false
        }
    }

    override fun onSurfaceCleanup() {
        if (!disposed) {
            player.setVideoSurface(null)
            needsSurface = true
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        handler.removeCallbacks(progressPoller)
        player.removeListener(this)
        player.setVideoSurface(null)
        player.release()
        surfaceProducer.setCallback(null)
        surfaceProducer.release()
    }
}

@OptIn(UnstableApi::class)
private object SoftwarePreferredCodecSelector : MediaCodecSelector {
    override fun getDecoderInfos(
        mimeType: String,
        requiresSecureDecoder: Boolean,
        requiresTunnelingDecoder: Boolean,
    ): MutableList<MediaCodecInfo> {
        val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
            mimeType,
            requiresSecureDecoder,
            requiresTunnelingDecoder,
        )
        val software = all.filter { info ->
            val name = info.name.lowercase()
            name.startsWith("c2.android.") || name.startsWith("omx.google.") || info.softwareOnly
        }
        return if (software.isNotEmpty()) software.toMutableList() else all.toMutableList()
    }
}
