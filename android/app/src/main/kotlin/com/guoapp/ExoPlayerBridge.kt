package com.guoapp

import android.app.ActivityManager
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Rect
import android.hardware.HardwareBuffer
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.SparseArray
import android.view.Surface
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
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
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.upstream.DefaultAllocator
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.roundToInt

private const val DEFAULT_PROGRESS_INTERVAL_MS = 500L
private const val MIN_PROGRESS_INTERVAL_MS = 100L
private const val MAX_PROGRESS_INTERVAL_MS = 5_000L

@OptIn(UnstableApi::class)
class ExoPlayerBridge(
    context: Context,
    messenger: BinaryMessenger,
    private val textures: TextureRegistry,
    private val strings: AppStrings,
) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "duanju/exoplayer")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val instances = SparseArray<ExoPlayerInstance>()
    private var nextId = 1
    private var codecsRequested = false
    private var surfaceProducerHandlesCrop: Boolean? = null

    private fun shouldUseImageReaderSurface(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val cached = surfaceProducerHandlesCrop
        if (cached != null) return !cached
        val probe = textures.createSurfaceProducer()
        val handles = probe.handlesCropAndRotation()
        probe.release()
        surfaceProducerHandlesCrop = handles
        return !handles
    }

    init {
        channel.setMethodCallHandler(::onMethodCall)
    }

    private fun preparePlayback(lowMemory: Boolean) {
        if (codecsRequested) return
        codecsRequested = true
        thread(name = "PlaybackCodecs", isDaemon = true) {
            MediaCodecUtil.warmDecoderInfoCache(MimeTypes.VIDEO_H264, false, false)
            MediaCodecUtil.warmDecoderInfoCache(MimeTypes.AUDIO_AAC, false, false)
            MediaCodecUtil.warmDecoderInfoCache(MimeTypes.VIDEO_H265, false, false)
            if (Build.VERSION.SDK_INT >= 34 && !lowMemory) {
                LoopbackHttp.warmUp()
            }
        }
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "warmUp" -> {
                if (!isLowMemoryDevice()) preparePlayback(lowMemory = false)
                result.success(null)
            }
            "create" -> {
                val id = nextId++
                val software = call.argument<Boolean>("software") == true
                val lowMemory = call.argument<Boolean>("lowMemory") == true || isLowMemoryDevice()
                preparePlayback(lowMemory)
                val useSurfaceView = false
                val instance = ExoPlayerInstance(
                    id = id,
                    context = appContext,
                    textures = textures,
                    handler = mainHandler,
                    software = software,
                    lowMemory = lowMemory,
                    useSurfaceView = useSurfaceView,
                    useImageReader = software && shouldUseImageReaderSurface(),
                    useSurfaceTexture = !software && call.argument<Boolean>("surfaceTexture") == true,
                    videoDiagnostics = call.argument<Boolean>("videoDiagnostics") == true,
                    emit = ::emitEvent,
                )
                instances.put(id, instance)
                result.success(
                    mapOf(
                        "id" to id,
                        "textureId" to instance.textureId,
                        "useSurfaceView" to instance.useSurfaceView,
                    ),
                )
            }
            "open" -> withInstance(call, result) { instance ->
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    result.error("invalid_url", strings[R.string.missing_playback_url], null)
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
                    val startMs = (call.argument<Number>("startMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                    instance.setNext(url, headers, tag, startMs)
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
                instance.stop(replacing = call.argument<Boolean>("replacing") == true)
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
            "setProgressInterval" -> withInstance(call, result) { instance ->
                val intervalMs = call.argument<Number>("intervalMs")?.toLong()
                    ?: DEFAULT_PROGRESS_INTERVAL_MS
                instance.setProgressInterval(intervalMs)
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
            result.error("missing_player", strings[R.string.missing_player], null)
            return
        }
        action(instance)
    }

    private fun emitEvent(id: Int, event: MutableMap<String, Any?>) {
        event["id"] = id
        if (Looper.myLooper() == Looper.getMainLooper()) {
            channel.invokeMethod("event", event)
        } else {
            mainHandler.post { channel.invokeMethod("event", event) }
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

    internal fun attachSurface(playerId: Int, surface: Surface) {
        instances.get(playerId)?.attachSurface(surface)
    }

    internal fun detachSurface(playerId: Int, surface: Surface) {
        instances.get(playerId)?.detachSurface(surface)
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
    val useSurfaceView: Boolean,
    useImageReader: Boolean,
    useSurfaceTexture: Boolean,
    videoDiagnostics: Boolean,
    private val emit: (Int, MutableMap<String, Any?>) -> Unit,
) : Player.Listener {

    private val surfaceHost: VideoSurfaceHost? =
        if (useSurfaceView) {
            null
        } else if (useSurfaceTexture) {
            SurfaceTextureHost(textures)
        } else if (useImageReader && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ImageReaderSurfaceHost(
                textures = textures,
                handler = handler,
                onCropChanged = ::emitVideoCrop,
                onFrameDelivered = ::handleSurfaceFrameDelivered,
            )
        } else {
            ProducerSurfaceHost(
                textures = textures,
                onAvailable = ::handleSurfaceAvailable,
                onCleanup = ::handleSurfaceCleanup,
            )
        }
    val textureId: Long? = surfaceHost?.textureId

    private val bytesTransferred = AtomicLong(0L)
    private var lastBytes = 0L
    private var lastSpeedAt = SystemClock.elapsedRealtime()
    private var lastSpeedBps = 0L

    private val loadControl = PlaybackLoadControl(lowMemory)
    private val transferListener = object : TransferListener {
        override fun onTransferInitializing(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
        override fun onTransferStart(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {
            loadControl.transferAtMs = if (isNetwork) SystemClock.elapsedRealtime() else C.TIME_UNSET
        }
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

    private val defaultSources = sourceFactory(emptyMap())

    private val player: ExoPlayer
    private var activeSurface: Surface? = null
    private var needsSurface = true
    private var disposed = false
    private var progressIntervalMs = DEFAULT_PROGRESS_INTERVAL_MS
    private var lastPositionMs = -1L
    private var lastBufferedMs = -1L
    private var lastDurationMs = -1L
    private var lastVideoWidth = 0
    private var lastVideoHeight = 0
    private var lastVideoRotation = 0
    private var currentTag: String? = null
    private var nextTag: String? = null
    private var nextStartMs = 0L
    private var hasPlayableVideoTrack = false
    private var unsupportedVideoReported = false
    private var videoFrameObserved = false
    private var renderedCountersRef: DecoderCounters? = null
    private var renderedFramesBaseline = 0
    private var firstFrameWatchdogArmed = false

    private val firstFrameWatchdog = Runnable {
        firstFrameWatchdogArmed = false
        if (disposed ||
            videoFrameObserved ||
            !hasPlayableVideoTrack ||
            needsSurface ||
            !player.isPlaying ||
            player.playbackState != Player.STATE_READY
        ) {
            return@Runnable
        }
        if (hasNewRenderedFrame()) {
            videoFrameObserved = true
            return@Runnable
        }
        emit(id, mutableMapOf("type" to "error", "message" to "NO_VIDEO_FRAME_RENDERED"))
    }

    private val progressPoller = object : Runnable {
        override fun run() {
            if (disposed) return
            emitProgress(force = false)
            if (shouldPollProgress()) {
                handler.postDelayed(this, progressIntervalMs)
            }
        }
    }

    init {
        val renderersFactory = DefaultRenderersFactory(context)
            .setEnableDecoderFallback(true)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF)
            .forceEnableMediaCodecAsynchronousQueueing()
        if (software) {
            renderersFactory.setMediaCodecSelector(SoftwarePreferredCodecSelector)
        }
        player = ExoPlayer.Builder(context, renderersFactory)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(defaultSources)
            .setVideoChangeFrameRateStrategy(C.VIDEO_CHANGE_FRAME_RATE_STRATEGY_ONLY_IF_SEAMLESS)
            .build()

        if (videoDiagnostics) {
            val output = when (surfaceHost) {
                is SurfaceTextureHost -> "SurfaceTexture"
                is ImageReaderSurfaceHost -> "ImageReader"
                is ProducerSurfaceHost -> "SurfaceProducer"
                null -> "SurfaceView"
            }
            val diagnostics = ExoVideoDiagnostics(output, surfaceHost?.handlesCropAndRotation ?: true) { message ->
                if (!disposed) emit(id, hashMapOf("type" to "videoDiagnostic", "message" to message))
            }
            player.addAnalyticsListener(diagnostics)
            player.setVideoFrameMetadataListener(diagnostics)
        }
        val initialSurface = surfaceHost?.surface
        if (initialSurface != null) {
            activeSurface = initialSurface
            player.setVideoSurface(initialSurface)
            needsSurface = false
        } else {
            needsSurface = true
        }
        player.addListener(this)
    }

    fun open(url: String, headers: Map<String, String>, startMs: Long, play: Boolean, tag: String?) {
        if (disposed) return
        resetVideoTrackState()
        surfaceHost?.resetCrop()
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        lastVideoWidth = 0
        lastVideoHeight = 0
        lastVideoRotation = 0
        currentTag = tag
        nextTag = null
        nextStartMs = 0L
        player.setMediaSource(mediaSource(url, headers, tag), startMs)
        player.playWhenReady = play
        player.prepare()
        handler.removeCallbacks(stopIdle)
        emit(
            id,
            hashMapOf(
                "type" to "state",
                "playing" to play,
                "completed" to false,
                "buffering" to true,
                "positionMs" to startMs,
                "bufferedMs" to startMs,
                "durationMs" to 0L,
            ),
        )
        updateProgressPolling()
    }

    fun setNext(url: String, headers: Map<String, String>, tag: String?, startMs: Long) {
        if (disposed || player.mediaItemCount == 0) return
        nextTag = tag
        nextStartMs = startMs.coerceAtLeast(0L)
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
        player.addMediaSource(mediaSource(url, headers, tag))
    }

    fun clearNext() {
        nextTag = null
        nextStartMs = 0L
        if (disposed || player.mediaItemCount <= 1) return
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
    }

    fun advanceNext(play: Boolean): Boolean {
        if (disposed || !player.hasNextMediaItem()) return false
        val nextIndex = player.nextMediaItemIndex
        val startMs = nextStartMs
        nextStartMs = 0L
        nextTag = null
        if (startMs > 0L) {
            player.seekTo(nextIndex, startMs)
        } else {
            player.seekToNextMediaItem()
        }
        player.playWhenReady = play
        if (player.playbackState == Player.STATE_IDLE) {
            player.prepare()
        }
        emitProgress(force = true)
        updateProgressPolling()
        return true
    }

    fun play() {
        if (disposed) return
        val wasPlaying = player.isPlaying
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0L)
        }
        player.playWhenReady = true
        player.play()
        if (wasPlaying == player.isPlaying) {
            emitProgress(force = true)
            updateProgressPolling()
        }
    }

    fun pause() {
        if (disposed) return
        val wasPlaying = player.isPlaying
        player.pause()
        if (wasPlaying == player.isPlaying) {
            emitProgress(force = true)
            updateProgressPolling()
        }
    }

    private val stopIdle = Runnable {
        if (!disposed && player.mediaItemCount == 0) player.stop()
    }

    fun stop(replacing: Boolean = false) {
        if (disposed) return
        handler.removeCallbacks(progressPoller)
        handler.removeCallbacks(stopIdle)
        resetVideoTrackState()
        val state = player.playbackState
        if (replacing && !lowMemory && (state == Player.STATE_READY || state == Player.STATE_BUFFERING)) {
            handler.postDelayed(stopIdle, 1_000L)
        } else {
            player.stop()
        }
        player.clearMediaItems()
        currentTag = null
        nextTag = null
        nextStartMs = 0L
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        emit(
            id,
            hashMapOf(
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
        updateProgressPolling()
    }

    fun setRate(rate: Float) {
        if (disposed) return
        player.playbackParameters = PlaybackParameters(rate)
        emit(id, hashMapOf("type" to "rate", "rate" to rate.toDouble()))
    }

    fun setVolume(volume: Float) {
        if (disposed) return
        player.volume = (volume / 100f).coerceIn(0f, 1f)
        emit(id, hashMapOf("type" to "volume", "volume" to volume.toDouble()))
    }

    fun setProgressInterval(intervalMs: Long) {
        if (disposed) return
        progressIntervalMs = intervalMs.coerceIn(MIN_PROGRESS_INTERVAL_MS, MAX_PROGRESS_INTERVAL_MS)
        updateProgressPolling()
    }

    fun attachSurface(surface: Surface) {
        if (disposed || !useSurfaceView || !surface.isValid) return
        if (activeSurface === surface) return
        activeSurface = surface
        needsSurface = false
        player.setVideoSurface(surface)
        updateFirstFrameWatchdog()
    }

    fun detachSurface(surface: Surface) {
        if (disposed || !useSurfaceView) return
        if (activeSurface !== surface) return
        cancelFirstFrameWatchdog()
        activeSurface = null
        needsSurface = true
        player.clearVideoSurface(surface)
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
            "renderedFrames" to (decoder?.renderedOutputBufferCount ?: 0),
        )
    }

    private fun sourceFactory(
        headers: Map<String, String>,
        loopbackMp4: Boolean = false,
    ): DefaultMediaSourceFactory {
        var userAgent: String? = null
        val filtered = LinkedHashMap<String, String>()
        for ((key, value) in headers) {
            if (value.isEmpty()) continue
            if (key.equals("User-Agent", ignoreCase = true)) {
                userAgent = value
            } else {
                filtered[key] = value
            }
        }
        val http = if (loopbackMp4) {
            LoopbackHttp.factory(userAgent, filtered)
        } else {
            null
        } ?: DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setUserAgent(userAgent)
            .setDefaultRequestProperties(filtered)
        val dataSources = DefaultDataSource.Factory(context, http)
            .setTransferListener(transferListener)
        return DefaultMediaSourceFactory(dataSources)
    }

    private fun mediaSource(url: String, headers: Map<String, String>, tag: String?): MediaSource {
        val uri = if (url.startsWith("/")) Uri.fromFile(File(url)) else Uri.parse(url)
        val builder = MediaItem.Builder().setUri(uri)
        if (!tag.isNullOrEmpty()) {
            builder.setMediaId(tag)
        }
        val loopbackMp4 = Build.VERSION.SDK_INT >= 34 && !lowMemory &&
            uri.scheme == "http" && uri.host == "127.0.0.1" &&
            uri.lastPathSegment?.endsWith(".mp4", ignoreCase = true) == true
        val sources = if (headers.isEmpty() && !loopbackMp4) {
            defaultSources
        } else {
            sourceFactory(headers, loopbackMp4)
        }
        return sources.createMediaSource(builder.build())
    }

    private fun shouldPollProgress(): Boolean {
        return !disposed && (player.isPlaying || player.playbackState == Player.STATE_BUFFERING)
    }

    private fun updateProgressPolling() {
        handler.removeCallbacks(progressPoller)
        if (shouldPollProgress()) {
            handler.postDelayed(progressPoller, progressIntervalMs)
        }
    }

    private fun hasNewRenderedFrame(): Boolean {
        if (surfaceHost?.tracksFrameDelivery == true) return false
        val counters = player.videoDecoderCounters ?: return false
        return if (counters === renderedCountersRef) {
            counters.renderedOutputBufferCount > renderedFramesBaseline
        } else {
            counters.renderedOutputBufferCount > 0
        }
    }

    private fun cancelFirstFrameWatchdog() {
        if (firstFrameWatchdogArmed) {
            handler.removeCallbacks(firstFrameWatchdog)
            firstFrameWatchdogArmed = false
        }
    }

    private fun resetVideoTrackState() {
        cancelFirstFrameWatchdog()
        hasPlayableVideoTrack = false
        unsupportedVideoReported = false
        videoFrameObserved = false
        val counters = player.videoDecoderCounters
        renderedCountersRef = counters
        renderedFramesBaseline = counters?.renderedOutputBufferCount ?: 0
    }

    private fun updateFirstFrameWatchdog() {
        if (disposed ||
            videoFrameObserved ||
            !hasPlayableVideoTrack ||
            needsSurface ||
            !player.isPlaying ||
            player.playbackState != Player.STATE_READY
        ) {
            cancelFirstFrameWatchdog()
            return
        }
        if (hasNewRenderedFrame()) {
            videoFrameObserved = true
            cancelFirstFrameWatchdog()
            return
        }
        if (!firstFrameWatchdogArmed) {
            firstFrameWatchdogArmed = true
            handler.postDelayed(firstFrameWatchdog, 4_000L)
        }
    }

    private fun isVideoTrackGroup(group: Tracks.Group): Boolean {
        if (group.type != C.TRACK_TYPE_VIDEO) return false
        for (i in 0 until group.length) {
            val mime = group.getTrackFormat(i).sampleMimeType
            if (mime == null || !mime.startsWith("image/")) return true
        }
        return false
    }

    private fun emitProgress(force: Boolean) {
        if (disposed) return
        if (!videoFrameObserved && hasPlayableVideoTrack && hasNewRenderedFrame()) {
            videoFrameObserved = true
            cancelFirstFrameWatchdog()
        }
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
            hashMapOf(
                "type" to "progress",
                "positionMs" to positionMs,
                "bufferedMs" to bufferedMs,
                "durationMs" to durationMs,
            ),
        )
    }

    private fun emitVideoCrop(left: Double, top: Double, right: Double, bottom: Double) {
        if (disposed) return
        emit(
            id,
            hashMapOf(
                "type" to "videoCrop",
                "left" to left,
                "top" to top,
                "right" to right,
                "bottom" to bottom,
            ),
        )
    }

    private fun emitVideoSize(size: VideoSize) {
        if (disposed) return
        val rawWidth = size.width
        val rawHeight = size.height
        if (rawWidth <= 0 || rawHeight <= 0) return
        var width = rawWidth
        val height = rawHeight
        val par = size.pixelWidthHeightRatio
        if (par > 0f && par != 1f) {
            width = max(1, (width * par).roundToInt())
        }
        val handlesCropAndRotation = surfaceHost?.handlesCropAndRotation ?: true
        val rotation = if (!handlesCropAndRotation) {
            val raw = player.videoFormat?.rotationDegrees ?: 0
            if (raw == 0 || raw == 90 || raw == 180 || raw == 270) raw else 0
        } else {
            0
        }
        surfaceHost?.setSize(rawWidth, rawHeight)
        if (width == lastVideoWidth && height == lastVideoHeight && rotation == lastVideoRotation) {
            return
        }
        lastVideoWidth = width
        lastVideoHeight = height
        lastVideoRotation = rotation
        sendVideoSize(width, height, rotation)
    }

    private fun sendVideoSize(width: Int, height: Int, rotation: Int) {
        emit(
            id,
            hashMapOf(
                "type" to "videoSize",
                "width" to width,
                "height" to height,
                "rotation" to rotation,
            ),
        )
    }

    private fun sendPreopenLayout(tracks: Tracks) {
        if (player.playWhenReady || lastVideoWidth != 0) return
        val selected = tracks.groups.singleOrNull { it.type == C.TRACK_TYPE_VIDEO && it.isSelected } ?: return
        if (selected.length != 1) return
        val format = selected.getTrackFormat(0)
        if (format.width <= 0 || format.height <= 0 || format.rotationDegrees != 0 ||
            format.pixelWidthHeightRatio != 1f || format.sampleMimeType?.startsWith("video/") != true
        ) return
        sendVideoSize(format.width, format.height, 0)
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (disposed) return
        val buffering = playbackState == Player.STATE_BUFFERING
        val completed = playbackState == Player.STATE_ENDED && player.mediaItemCount > 0
        emitProgress(force = true)
        emit(
            id,
            hashMapOf(
                "type" to "playbackState",
                "buffering" to buffering,
                "completed" to completed,
                "playing" to player.isPlaying,
            ),
        )
        updateProgressPolling()
        updateFirstFrameWatchdog()
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        if (disposed) return
        emit(id, hashMapOf("type" to "playing", "playing" to isPlaying))
        emitProgress(force = true)
        updateProgressPolling()
        updateFirstFrameWatchdog()
    }

    override fun onRenderedFirstFrame() {
        if (disposed || surfaceHost?.tracksFrameDelivery == true) return
        videoFrameObserved = true
        cancelFirstFrameWatchdog()
    }

    private fun handleSurfaceFrameDelivered() {
        if (disposed) return
        videoFrameObserved = true
        cancelFirstFrameWatchdog()
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        emitVideoSize(videoSize)
    }

    override fun onTracksChanged(tracks: Tracks) {
        if (disposed) return
        var hasAnyVideo = false
        var hasPlayableVideo = false
        var hasAudio = false
        val unsupportedVideoCodecs = LinkedHashSet<String>()
        for (group in tracks.groups) {
            when (group.type) {
                C.TRACK_TYPE_VIDEO -> {
                    if (!isVideoTrackGroup(group)) continue
                    hasAnyVideo = true
                    if (group.isSelected || group.isSupported(true)) {
                        hasPlayableVideo = true
                    } else {
                        for (i in 0 until group.length) {
                            group.getTrackFormat(i).sampleMimeType
                                ?.takeIf { it.isNotEmpty() }
                                ?.let { unsupportedVideoCodecs.add(it) }
                        }
                    }
                }
                C.TRACK_TYPE_AUDIO -> {
                    if (group.isSelected || group.isSupported(true)) {
                        hasAudio = true
                    }
                }
            }
        }
        hasPlayableVideoTrack = hasPlayableVideo
        if (hasAnyVideo && !hasPlayableVideo) {
            cancelFirstFrameWatchdog()
            if (!unsupportedVideoReported) {
                unsupportedVideoReported = true
                val detail = if (unsupportedVideoCodecs.isEmpty()) {
                    "UNSUPPORTED_VIDEO_TRACK"
                } else {
                    "UNSUPPORTED_VIDEO_TRACK: ${unsupportedVideoCodecs.joinToString(",")}"
                }
                emit(id, hashMapOf("type" to "error", "message" to detail))
            }
            return
        }
        emit(
            id,
            hashMapOf(
                "type" to "tracks",
                "hasVideo" to hasPlayableVideo,
                "hasAudio" to hasAudio,
            ),
        )
        val size = player.videoSize
        if (size.width > 0 && size.height > 0) {
            emitVideoSize(size)
        } else if (hasPlayableVideo) {
            sendPreopenLayout(tracks)
        }
        updateFirstFrameWatchdog()
    }

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        if (disposed || mediaItem == null) return
        val nextItemTag = mediaItem.mediaId
        if (nextItemTag.isNotEmpty() && nextItemTag != currentTag &&
            (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK)
        ) {
            var autoSeekMs = 0L
            if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO) {
                if (nextTag == nextItemTag && nextStartMs > 0L) {
                    autoSeekMs = nextStartMs
                }
                nextTag = null
                nextStartMs = 0L
            } else if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK &&
                nextTag == nextItemTag
            ) {
                nextTag = null
                nextStartMs = 0L
            }
            currentTag = nextItemTag
            resetVideoTrackState()
            surfaceHost?.resetCrop()
            val currentIndex = player.currentMediaItemIndex
            if (currentIndex > 0) {
                player.removeMediaItems(0, currentIndex)
            }
            if (autoSeekMs > 0L) {
                val duration = player.duration
                if (duration == C.TIME_UNSET || autoSeekMs < duration - 5_000L) {
                    player.seekTo(autoSeekMs)
                }
            }
            lastPositionMs = -1L
            lastBufferedMs = -1L
            lastDurationMs = -1L
            emit(
                id,
                hashMapOf(
                    "type" to "transition",
                    "tag" to nextItemTag,
                    "auto" to (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO),
                ),
            )
            emitProgress(force = true)
            updateProgressPolling()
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
        emit(id, hashMapOf("type" to "error", "message" to detail))
    }

    private fun handleSurfaceAvailable() {
        if (disposed || !needsSurface) return
        val surface = surfaceHost?.surface ?: return
        activeSurface = surface
        player.setVideoSurface(surface)
        needsSurface = false
        updateFirstFrameWatchdog()
    }

    private fun handleSurfaceCleanup() {
        if (disposed) return
        cancelFirstFrameWatchdog()
        val surface = activeSurface
        activeSurface = null
        if (surface != null) {
            player.clearVideoSurface(surface)
        } else {
            player.clearVideoSurface()
        }
        needsSurface = true
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        handler.removeCallbacks(progressPoller)
        handler.removeCallbacks(stopIdle)
        cancelFirstFrameWatchdog()
        player.removeListener(this)
        activeSurface = null
        player.clearVideoSurface()
        player.release()
        surfaceHost?.release()
    }
}

@OptIn(UnstableApi::class)
private class PlaybackLoadControl(
    lowMemory: Boolean,
    minMs: Int = if (lowMemory) 8_000 else 15_000,
    maxMs: Int = if (lowMemory) 20_000 else 35_000,
    startMs: Int = 250,
    resumeMs: Int = 1_500,
) : DefaultLoadControl(
    DefaultAllocator(true, C.DEFAULT_BUFFER_SEGMENT_SIZE),
    minMs, minMs, maxMs, maxMs,
    startMs, startMs, resumeMs, resumeMs,
    (if (lowMemory) 12 else 32) * 1024 * 1024,
    false, false,
    if (lowMemory) 5_000 else 10_000,
    true, emptyMap(),
) {
    @Volatile var transferAtMs = C.TIME_UNSET
    private val policy = PlaybackBufferPolicy()

    override fun shouldStartPlayback(parameters: LoadControl.Parameters): Boolean {
        val defaultReady = super.shouldStartPlayback(parameters)
        val transfer = transferAtMs
        if (parameters.targetLiveOffsetUs != C.TIME_UNSET || transfer == C.TIME_UNSET) return defaultReady
        val now = SystemClock.elapsedRealtime()
        val bufferedMs = (parameters.bufferedDurationUs / (1000.0 * parameters.playbackSpeed)).toLong()
        return if (parameters.rebuffering) {
            defaultReady || policy.canResume(now, parameters.lastRebufferRealtimeMs, bufferedMs)
        } else {
            policy.canStart(defaultReady, parameters.playbackPositionUs, now - transfer, bufferedMs)
        }
    }
}

private sealed interface VideoSurfaceHost {
    val textureId: Long
    val surface: Surface?
    val handlesCropAndRotation: Boolean
    val tracksFrameDelivery: Boolean
    fun setSize(width: Int, height: Int)
    fun resetCrop()
    fun release()
}

private class SurfaceTextureHost(textures: TextureRegistry) : VideoSurfaceHost {
    private val entry = textures.createSurfaceTexture()
    override val textureId = entry.id()
    override val surface = Surface(entry.surfaceTexture())
    override val handlesCropAndRotation = true
    override val tracksFrameDelivery = false

    override fun setSize(width: Int, height: Int) {
        entry.surfaceTexture().setDefaultBufferSize(width, height)
    }

    override fun resetCrop() {}

    override fun release() {
        surface.release()
        entry.release()
    }
}

private class ProducerSurfaceHost(
    textures: TextureRegistry,
    private val onAvailable: () -> Unit,
    private val onCleanup: () -> Unit,
) : VideoSurfaceHost, TextureRegistry.SurfaceProducer.Callback {
    private val producer: TextureRegistry.SurfaceProducer = textures.createSurfaceProducer()

    init {
        producer.setCallback(this)
    }

    override val textureId: Long = producer.id()
    override val surface: Surface?
        get() = producer.surface
    override val handlesCropAndRotation: Boolean = producer.handlesCropAndRotation()
    override val tracksFrameDelivery: Boolean = false

    override fun setSize(width: Int, height: Int) {
        producer.setSize(width, height)
    }

    override fun resetCrop() {}

    override fun onSurfaceAvailable() = onAvailable()

    override fun onSurfaceCleanup() = onCleanup()

    override fun release() {
        producer.setCallback(null)
        producer.release()
    }
}

@RequiresApi(Build.VERSION_CODES.Q)
private class ImageReaderSurfaceHost(
    textures: TextureRegistry,
    handler: Handler,
    private val onCropChanged: (Double, Double, Double, Double) -> Unit,
    private val onFrameDelivered: () -> Unit,
) : VideoSurfaceHost {
    private val entry: TextureRegistry.ImageTextureEntry = textures.createImageTexture()
    private val reader: ImageReader = createImageReader()
    private val pushedImages = ArrayDeque<android.media.Image>()
    private var released = false
    private var cropDirty = true
    private var expectedWidth = 0
    private var expectedHeight = 0
    private var lastImageWidth = 0
    private var lastImageHeight = 0
    private var lastCropRect: Rect? = null
    private var lastLeft = 0.0
    private var lastTop = 0.0
    private var lastRight = 1.0
    private var lastBottom = 1.0

    init {
        reader.setOnImageAvailableListener({ currentReader ->
            val image = try {
                currentReader.acquireLatestImage()
            } catch (_: IllegalStateException) {
                null
            } ?: return@setOnImageAvailableListener
            if (released) {
                image.close()
                return@setOnImageAvailableListener
            }
            val crop = image.cropRect
            if (cropDirty ||
                image.width != lastImageWidth ||
                image.height != lastImageHeight ||
                crop != lastCropRect
            ) {
                cropDirty = false
                lastImageWidth = image.width
                lastImageHeight = image.height
                lastCropRect = Rect(crop)
                val buffer = image.hardwareBuffer
                val bufferWidth = buffer?.width ?: image.width
                val bufferHeight = buffer?.height ?: image.height
                buffer?.close()
                updateCrop(bufferWidth, bufferHeight, crop)
            }
            entry.pushImage(image)
            onFrameDelivered()
            pushedImages.addLast(image)
            while (pushedImages.size > MAX_IN_FLIGHT_IMAGES) {
                runCatching { pushedImages.removeFirst().close() }
            }
        }, handler)
    }

    override val textureId: Long = entry.id()
    override val surface: Surface
        get() = reader.surface
    override val handlesCropAndRotation: Boolean = false
    override val tracksFrameDelivery: Boolean = true

    override fun setSize(width: Int, height: Int) {
        if (expectedWidth == width && expectedHeight == height) return
        expectedWidth = width
        expectedHeight = height
        cropDirty = true
    }

    override fun resetCrop() {
        expectedWidth = 0
        expectedHeight = 0
        lastImageWidth = 0
        lastImageHeight = 0
        lastCropRect = null
        cropDirty = true
    }

    private fun updateCrop(bufferWidth: Int, bufferHeight: Int, crop: Rect) {
        if (bufferWidth <= 0 || bufferHeight <= 0) return
        var leftPx = crop.left.coerceIn(0, bufferWidth - 1)
        var topPx = crop.top.coerceIn(0, bufferHeight - 1)
        var rightPx = crop.right.coerceIn(leftPx + 1, bufferWidth)
        var bottomPx = crop.bottom.coerceIn(topPx + 1, bufferHeight)
        if (leftPx == 0 && rightPx == bufferWidth && expectedWidth in 1 until bufferWidth) {
            rightPx = expectedWidth
        }
        if (topPx == 0 && bottomPx == bufferHeight && expectedHeight in 1 until bufferHeight) {
            bottomPx = expectedHeight
        }
        val left = if (leftPx > 0) ((leftPx + 1.0) / bufferWidth).coerceIn(0.0, 0.99) else 0.0
        val top = if (topPx > 0) ((topPx + 1.0) / bufferHeight).coerceIn(0.0, 0.99) else 0.0
        val right = if (rightPx < bufferWidth) ((rightPx - 1.0) / bufferWidth).coerceIn(left + 0.01, 1.0) else 1.0
        val bottom = if (bottomPx < bufferHeight) ((bottomPx - 1.0) / bufferHeight).coerceIn(top + 0.01, 1.0) else 1.0
        if (left == lastLeft && top == lastTop && right == lastRight && bottom == lastBottom) {
            return
        }
        lastLeft = left
        lastTop = top
        lastRight = right
        lastBottom = bottom
        onCropChanged(left, top, right, bottom)
    }

    override fun release() {
        if (released) return
        released = true
        reader.setOnImageAvailableListener(null, null)
        entry.release()
        while (pushedImages.isNotEmpty()) {
            runCatching { pushedImages.removeFirst().close() }
        }
        reader.close()
    }

    private fun createImageReader(): ImageReader {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ImageReader.Builder(1, 1)
                .setMaxImages(MAX_READER_IMAGES)
                .setImageFormat(ImageFormat.PRIVATE)
                .setUsage(HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE)
                .build()
        } else {
            ImageReader.newInstance(
                1,
                1,
                ImageFormat.PRIVATE,
                MAX_READER_IMAGES,
                HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE,
            )
        }
    }

    private companion object {
        const val MAX_IN_FLIGHT_IMAGES = 4
        const val MAX_READER_IMAGES = 8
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
