package com.guoapp

import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

@OptIn(UnstableApi::class)
class VideoTimingProbe(private val id: Int, private val player: ExoPlayer) : Player.Listener {
    companion object {
        private val samples = mutableListOf<String>()

        fun mark(id: Int, label: String) {
            val text = "I/GuoVideo: $id ${System.nanoTime() / 1000} $label"
            synchronized(samples) { samples.add(text) }
        }

        fun attach(messenger: BinaryMessenger, version: String) {
            synchronized(samples) {
                samples.clear()
                samples.add("I/GuoVideo: variant $version")
            }
            MethodChannel(messenger, "guoapp/timing-probe").setMethodCallHandler { call, result ->
                if (call.method == "collect") {
                    result.success(synchronized(samples) { samples.toList() })
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    private fun note(text: String) {
        mark(id, text)
    }

    init {
        note("created")
        player.addListener(this)
        player.setVideoFrameMetadataListener { ptsUs, releaseNs, _, _ ->
            note("frame $ptsUs ${releaseNs / 1000}")
        }
        player.addAnalyticsListener(object : AnalyticsListener {
            override fun onVideoDecoderInitialized(
                eventTime: AnalyticsListener.EventTime,
                decoderName: String,
                initializedTimestampMs: Long,
                initializationDurationMs: Long,
            ) {
                note("videoDecoder $decoderName $initializationDurationMs")
            }

            override fun onAudioDecoderInitialized(
                eventTime: AnalyticsListener.EventTime,
                decoderName: String,
                initializedTimestampMs: Long,
                initializationDurationMs: Long,
            ) {
                note("audioDecoder $decoderName $initializationDurationMs")
            }

            override fun onRenderedFirstFrame(
                eventTime: AnalyticsListener.EventTime,
                output: Any,
                renderTimeMs: Long,
            ) {
                val renderedUs = (System.nanoTime() - SystemClock.elapsedRealtimeNanos()) / 1000 + renderTimeMs * 1000
                note("first $renderedUs")
            }

            override fun onVideoDisabled(eventTime: AnalyticsListener.EventTime, decoderCounters: DecoderCounters) {
                decoderCounters.ensureUpdated()
                note("decoder ${decoderCounters.renderedOutputBufferCount} ${decoderCounters.droppedBufferCount} ${decoderCounters.skippedOutputBufferCount}")
            }
        })
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        note("state $playbackState ${player.currentPosition} ${player.bufferedPosition}")
    }

    override fun onTracksChanged(tracks: Tracks) {
        if (!tracks.isEmpty) note("tracks ${player.videoSize.width} ${player.videoSize.height}")
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        note("size ${videoSize.width} ${videoSize.height}")
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        note("playing $isPlaying ${player.currentPosition} ${player.bufferedPosition}")
        if (isPlaying) note("speed ${player.playbackParameters.speed}")
    }

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        note("item ${mediaItem?.mediaId} $reason")
    }
}
