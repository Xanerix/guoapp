package com.guoapp

import android.content.Context
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class ExoSurfaceViewFactory(
    private val bridgeProvider: () -> ExoPlayerBridge?,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val playerId = (params?.get("playerId") as? Number)?.toInt() ?: -1
        return ExoSurfacePlatformView(context, playerId, bridgeProvider)
    }

    companion object {
        const val VIEW_TYPE = "duanju/exo_surface_view"
    }
}

private class ExoSurfacePlatformView(
    context: Context,
    private val playerId: Int,
    private val bridgeProvider: () -> ExoPlayerBridge?,
) : PlatformView {

    private var boundSurface: Surface? = null
    private var disposed = false

    private val holderCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            attach(holder.surface)
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            val surface = holder.surface
            if (surface != null && surface !== boundSurface && surface.isValid) {
                attach(surface)
            }
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            detach(holder.surface)
        }
    }

    private val surfaceView = object : SurfaceView(context) {
        override fun onVisibilityChanged(changedView: View, visibility: Int) {
            super.onVisibilityChanged(changedView, visibility)
            if (visibility == VISIBLE && isShown) {
                attach(holder.surface)
            }
        }
    }.apply {
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        isClickable = false
        isFocusable = false
        isFocusableInTouchMode = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        holder.addCallback(holderCallback)
    }

    init {
        val surface = surfaceView.holder.surface
        if (surface != null && surface.isValid) {
            attach(surface)
        }
    }

    private fun attach(surface: Surface?) {
        if (disposed || playerId < 0 || surface == null || !surface.isValid) return
        boundSurface = surface
        bridgeProvider()?.attachSurface(playerId, surface)
    }

    private fun detach(surface: Surface?) {
        val previous = boundSurface
        boundSurface = null
        if (playerId < 0) return
        val bridge = bridgeProvider() ?: return
        if (surface != null) {
            bridge.detachSurface(playerId, surface)
        }
        if (previous != null && previous !== surface) {
            bridge.detachSurface(playerId, previous)
        }
    }

    override fun getView(): View = surfaceView

    override fun dispose() {
        if (disposed) return
        disposed = true
        surfaceView.holder.removeCallback(holderCallback)
        detach(surfaceView.holder.surface)
    }
}
