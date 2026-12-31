package com.guoapp

import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.video.VideoFrameMetadataListener

@OptIn(UnstableApi::class)
internal class ExoVideoDiagnostics(
    output: String,
    handlesCrop: Boolean,
    private val report: (String) -> Unit,
) : AnalyticsListener, VideoFrameMetadataListener {
    private val main = Handler(Looper.getMainLooper())
    private val surface = "surface=$output handles_crop=$handlesCrop"
    private var lastDecoder: String? = null
    private var lastInput: Format? = null
    private var lastOutput: MediaFormat? = null
    private var lastDescription: String? = null

    override fun onVideoDecoderInitialized(
        eventTime: AnalyticsListener.EventTime,
        decoderName: String,
        initializedTimestampMs: Long,
        initializationDurationMs: Long,
    ) {
        if (lastDecoder == decoderName) return
        lastDecoder = decoderName
        val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else Build.UNKNOWN
        report("$surface decoder=$decoderName model=${Build.MODEL} soc=$soc hardware=${Build.HARDWARE}")
    }

    override fun onVideoFrameAboutToBeRendered(
        presentationTimeUs: Long,
        releaseTimeNs: Long,
        format: Format,
        mediaFormat: MediaFormat?,
    ) {
        if (format === lastInput && mediaFormat === lastOutput) return
        lastInput = format
        lastOutput = mediaFormat
        val description = buildString {
            append("$surface mime=${format.sampleMimeType} input=${format.width}x${format.height}")
            append(" rotation=${format.rotationDegrees}")
            if (mediaFormat == null) {
                append(" output=unknown")
            } else {
                for (key in outputKeys) {
                    if (!mediaFormat.containsKey(key)) continue
                    val value = runCatching { mediaFormat.getInteger(key) }.getOrNull() ?: continue
                    append(" $key=$value")
                }
            }
        }
        if (description == lastDescription) return
        lastDescription = description
        main.post { report(description) }
    }

    private companion object {
        val outputKeys = listOf(
            MediaFormat.KEY_WIDTH, MediaFormat.KEY_HEIGHT, MediaFormat.KEY_STRIDE, MediaFormat.KEY_SLICE_HEIGHT,
            "crop-left", "crop-top", "crop-right", "crop-bottom",
        )
    }
}
