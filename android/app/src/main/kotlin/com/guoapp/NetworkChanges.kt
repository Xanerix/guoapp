package com.guoapp

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Proxy
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class NetworkChanges(private val context: Context, messenger: BinaryMessenger) :
    ConnectivityManager.NetworkCallback() {
    private val channel = MethodChannel(messenger, "duanju/network_changes")
    private val proxyChannel = MethodChannel(messenger, "duanju/system_proxy")
    private val main = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var current: Network? = null
    private var link: LinkProperties? = null
    private var capabilities: NetworkCapabilities? = null
    private var disposed = false
    private val registered: Boolean
    private val proxyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (disposed || isInitialStickyBroadcast || intent.action != Proxy.PROXY_CHANGE_ACTION) return
            proxyChannel.invokeMethod("changed", null)
            channel.invokeMethod("changed", null)
        }
    }

    init {
        val filter = IntentFilter(Proxy.PROXY_CHANGE_ACTION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(proxyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(proxyReceiver, filter)
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasDefaultNetwork" -> result.success(runCatching { manager.activeNetwork != null }.getOrNull())
                else -> result.notImplemented()
            }
        }
        registered = runCatching {
            current = manager.activeNetwork
            current?.let {
                link = manager.getLinkProperties(it)
                capabilities = manager.getNetworkCapabilities(it)
            }
            manager.registerDefaultNetworkCallback(this)
        }.isSuccess
    }

    override fun onAvailable(network: Network) {
        if (network != current) switchTo(network)
    }

    override fun onLost(network: Network) {
        if (network == current) switchTo(null)
    }

    private fun switchTo(network: Network?) {
        current = network
        link = null
        capabilities = null
        changed()
    }

    override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
        if (network != current) return
        val previous = link
        link = properties
        if (previous == null) return
        if (previous.interfaceName != properties.interfaceName ||
            previous.dnsServers != properties.dnsServers ||
            previous.domains != properties.domains ||
            previous.httpProxy != properties.httpProxy ||
            previous.linkAddresses != properties.linkAddresses ||
            previous.routes != properties.routes ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                (previous.isPrivateDnsActive != properties.isPrivateDnsActive ||
                    previous.privateDnsServerName != properties.privateDnsServerName))
        ) changed()
    }

    override fun onCapabilitiesChanged(network: Network, value: NetworkCapabilities) {
        if (network != current) return
        val previous = capabilities
        capabilities = value
        if (previous == null) return
        if (previous.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) !=
            value.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) ||
            transports.any { previous.hasTransport(it) != value.hasTransport(it) }
        ) changed()
    }

    private fun changed() {
        main.post { if (!disposed) channel.invokeMethod("changed", null) }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        runCatching { context.unregisterReceiver(proxyReceiver) }
        if (registered) runCatching { manager.unregisterNetworkCallback(this) }
    }

    private companion object {
        val transports = intArrayOf(
            NetworkCapabilities.TRANSPORT_WIFI,
            NetworkCapabilities.TRANSPORT_CELLULAR,
            NetworkCapabilities.TRANSPORT_ETHERNET,
            NetworkCapabilities.TRANSPORT_VPN,
        )
    }
}
