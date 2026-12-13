package com.guoapp

import android.app.Activity
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import kotlin.math.abs

internal class DockTilt(private val activity: Activity, messenger: BinaryMessenger) :
    EventChannel.StreamHandler, SensorEventListener {
    private val channel = EventChannel(messenger, "duanju/dock_tilt")
    private val manager = activity.getSystemService(SensorManager::class.java)
    private val sensor by lazy {
        manager?.getDefaultSensor(Sensor.TYPE_GRAVITY)
            ?: manager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    }
    private var sink: EventChannel.EventSink? = null
    private var resumed = false
    private var listening = false
    private var lastTime = 0L
    private var x = 0.0
    private var y = 0.0
    private var sentX = 0.0
    private var sentY = 0.0

    init {
        channel.setStreamHandler(this)
    }

    fun setResumed(value: Boolean) {
        resumed = value
        update()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        update()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        update()
    }

    private fun update() {
        val active = resumed && sink != null
        if (active == listening) return
        if (active) {
            val source = sensor ?: return
            lastTime = 0L
            listening = manager?.registerListener(this, source, 33_333) == true
        } else {
            manager?.unregisterListener(this)
            listening = false
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!listening || event.timestamp - lastTime < 30_000_000L) return
        val gx = (event.values[0] / SensorManager.GRAVITY_EARTH).toDouble()
        val gy = (event.values[1] / SensorManager.GRAVITY_EARTH).toDouble()
        val (dx, dy) = when (activity.window.decorView.display?.rotation) {
            Surface.ROTATION_90 -> -gy to gx
            Surface.ROTATION_180 -> -gx to -gy
            Surface.ROTATION_270 -> gy to -gx
            else -> gx to gy
        }
        val first = lastTime == 0L
        lastTime = event.timestamp
        val alpha = if (first) 1.0 else .24
        x += alpha * (dx.coerceIn(-1.0, 1.0) - x)
        y += alpha * (dy.coerceIn(-1.0, 1.0) - y)
        if (!first && abs(x - sentX) + abs(y - sentY) < .012) return
        sentX = x
        sentY = y
        sink?.success(listOf(x, y))
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    fun dispose() {
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
