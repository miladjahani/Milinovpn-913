package com.miliconfig.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import io.github.oviron.libmihomo.TunInterface
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * The fifth tab's own VPN tunnel. It is deliberately separate from MiliVpnService and Xray:
 * its state, profile and lifecycle do not touch CoreManager. Android allows only one active
 * VPN, so starting this one asks the main tunnel to stop first.
 */
class MihomoVpnService : VpnService() {
    companion object {
        private const val TAG = "MihomoVpnService"
        private const val ACTION_START = "com.miliconfig.vpn.MIHOMO_START"
        private const val ACTION_STOP = "com.miliconfig.vpn.MIHOMO_STOP"
        private const val CHANNEL_ID = "miliconfig-mihomo"
        private const val NOTIFICATION_ID = 42
        private const val TUN_IPV4 = "172.19.0.1"
        private const val TUN_IPV6 = "fdfe:dcba:9876::1"

        fun start(context: Context) {
            val intent = Intent(context, MihomoVpnService::class.java).setAction(ACTION_START)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            // DISCONNECTED may be stale while a START command is waiting on the worker.
            // Always enqueue STOP so a rapid connect-then-disconnect cannot be lost.
            context.startService(
                Intent(context, MihomoVpnService::class.java).setAction(ACTION_STOP),
            )
        }
    }

    private val worker = Executors.newSingleThreadExecutor()
    private var tun: ParcelFileDescriptor? = null
    @Volatile private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var currentDefaultNetwork: Network? = null
    private var physicalNetworks: PhysicalNetworks<Network, NetworkLinkSnapshot>? = null
    @Volatile private var lastRecoveryAtMs = 0L

    private data class NetworkLinkSnapshot(
        val interfaceName: String?,
        val addresses: List<String>,
        val routes: List<String>,
        val dns: List<String>,
        val domains: String?,
        val mtu: Int,
    ) {
        constructor(properties: LinkProperties) : this(
            properties.interfaceName,
            properties.linkAddresses.map { it.toString() },
            properties.routes.map { it.toString() },
            properties.dnsServers.map { it.hostAddress ?: it.toString() },
            properties.domains,
            properties.mtu,
        )
    }

    /** The core's TUN callbacks must not implement TunInterface on the service itself:
     * VpnService.protect(int) returns a boolean while TunInterface.protect(int) is void,
     * so a single class cannot override both JVM signatures. */
    private val tunCallback = object : TunInterface {
        override fun protect(fd: Int) {
            this@MihomoVpnService.protect(fd)
        }

        override fun resolverProcess(
            protocol: Int,
            source: String,
            target: String,
            uid: Int,
        ): String = ""
    }

    @Volatile
    private var stopRequested = false
    @Volatile
    private var commandGeneration = 0L

    private fun fail(message: String) {
        if (stopRequested) return // the queued STOP command owns teardown now
        Log.e(TAG, message)
        unregisterNetworkMonitor()
        MihomoCore.stopTun()
        tun?.close()
        tun = null
        MihomoStatus.setState(MihomoStatus.State.DISCONNECTED, message)
        stopForegroundCompat()
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            val generation = ++commandGeneration
            stopRequested = true
            executeOnWorker { stopVpn(generation) }
            return START_NOT_STICKY
        }
        // A sticky-service restart or a repeated START intent must not create a
        // second TUN descriptor while the existing session is already starting/running.
        if (VpnLifecyclePolicy.hasSessionToPreserve(MihomoStatus.state.name) && !stopRequested) {
            startForegroundCompat(buildNotification(
                connected = MihomoStatus.state == MihomoStatus.State.CONNECTED,
            ))
            return START_STICKY
        }
        val generation = ++commandGeneration
        startForegroundCompat(buildNotification(connected = false))
        executeOnWorker {
            if (!VpnLifecyclePolicy.isCurrentCommand(generation, commandGeneration)) return@executeOnWorker
            stopRequested = false
            if (VpnLifecyclePolicy.shouldStart(MihomoStatus.state.name, stopRequested)) startVpn()
        }
        return START_STICKY
    }

    private fun startVpn() {
        if (!VpnLifecyclePolicy.shouldStart(MihomoStatus.state.name, stopRequested)) {
            if (stopRequested) stopSelf()
            return
        }
        MihomoStatus.setState(MihomoStatus.State.CONNECTING)
        try {
            // Android has a single TUN slot. Stop the Xray tunnel before asking for this one.
            if (CoreManager.state != CoreManager.State.DISCONNECTED) {
                MiliVpnService.stop(this)
                val deadline = System.currentTimeMillis() + 10_000
                while (CoreManager.state != CoreManager.State.DISCONNECTED &&
                    System.currentTimeMillis() < deadline
                ) {
                    Thread.sleep(100)
                }
                if (CoreManager.state != CoreManager.State.DISCONNECTED) {
                    fail("Main VPN is still connected. Stop it, then connect Mihomo.")
                    return
                }
            }

            val error = if (MihomoCore.isConfigured()) "" else MihomoCore.setup(this)
            if (error.isNotEmpty()) {
                fail(error)
                return
            }

            val tunError = establishTun()
            if (tunError.isNotEmpty()) {
                fail(tunError)
                return
            }
            if (stopRequested) return
            // Do not publish CONNECTED merely because Android created the TUN.
            // The provider must have yielded at least one actual outbound node.
            if (!MihomoCore.awaitUsableProxyNodes(shouldCancel = { stopRequested })) {
                if (stopRequested) return
                fail("Mihomo tunnel started, but no usable proxy node was loaded. Check the subscription URL, Clash output format, and provider logs, then retry.")
                return
            }
            val verification = verifyProxyTraffic()
            if (verification.isNotEmpty()) {
                fail("Mihomo tunnel is up, but end-to-end traffic verification failed: $verification")
                return
            }
            if (stopRequested) return
            MihomoStatus.setState(MihomoStatus.State.CONNECTED, nextRemark = "Mihomo · verified")
            startForegroundCompat(buildNotification(connected = true))
            registerNetworkMonitor()
        } catch (e: Exception) {
            if (!stopRequested) fail(e.message ?: e.toString())
        }
    }

    private fun stopVpn(generation: Long) {
        MihomoStatus.setState(MihomoStatus.State.DISCONNECTING)
        unregisterNetworkMonitor()
        MihomoCore.stopTun()
        tun?.close()
        tun = null
        MihomoStatus.setState(MihomoStatus.State.DISCONNECTED)
        if (VpnLifecyclePolicy.isCurrentCommand(generation, commandGeneration)) {
            stopForegroundCompat()
            stopSelf()
        }
    }

    override fun onRevoke() {
        val generation = ++commandGeneration
        stopRequested = true
        executeOnWorker { stopVpn(generation) }
    }

    override fun onDestroy() {
        ++commandGeneration
        stopRequested = true
        unregisterNetworkMonitor()
        MihomoCore.stopTun()
        tun?.close()
        tun = null
        if (MihomoStatus.state != MihomoStatus.State.DISCONNECTED) {
            MihomoStatus.setState(MihomoStatus.State.DISCONNECTED)
        }
        stopForegroundCompat()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun executeOnWorker(action: () -> Unit) {
        try {
            worker.execute(action)
        } catch (e: RejectedExecutionException) {
            Log.w(TAG, "VPN lifecycle worker is no longer available", e)
        }
    }

    /** Establish a fresh Android TUN descriptor and hand ownership to the native core. */
    private fun establishTun(): String {
        val builder = Builder()
            .setSession("MiliConfig Mihomo")
            .setMtu(1500)
            .addAddress(TUN_IPV4, 30)
            .addRoute("0.0.0.0", 0)
            .addDnsServer("1.1.1.1")
            .addDnsServer("8.8.8.8")
        builder.addAddress(TUN_IPV6, 126).addRoute("::", 0)
        try {
            // Keep the app's own control/probe sockets outside the VPN to avoid a loop.
            builder.addDisallowedApplication(packageName)
        } catch (_: Exception) {
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        builder.setConfigureIntent(openAppIntent())
        val descriptor = builder.establish()
            ?: return "Android could not establish the Mihomo VPN interface."
        tun = descriptor
        val rawFd = descriptor.detachFd()
        tun = null // Native Mihomo owns the detached descriptor.
        return MihomoCore.startTun(this, rawFd, tunCallback)
    }

    /** Watch physical (non-VPN) networks; network callbacks are serialized on [worker]. */
    private fun registerNetworkMonitor() {
        if (networkCallback != null || stopRequested) return
        val manager = getSystemService(ConnectivityManager::class.java)
        val initial = manager.allNetworks.mapNotNull { network ->
            val caps = manager.getNetworkCapabilities(network)
            if (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) != true ||
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) null
            else network to manager.getLinkProperties(network)?.let(::NetworkLinkSnapshot)
        }.toMap()
        val tracker = PhysicalNetworks(initial)
        physicalNetworks = tracker
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                dispatchNetworkEvent {
                    if (networkCallback !== this) return@dispatchNetworkEvent
                    if (tracker.available(network)) recoverAfterNetworkChange("A new internet network became available")
                }
            }

            override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
                val snapshot = NetworkLinkSnapshot(properties)
                dispatchNetworkEvent {
                    if (networkCallback !== this) return@dispatchNetworkEvent
                    if (tracker.linkChanged(network, snapshot)) recoverAfterNetworkChange("The underlying network route changed")
                }
            }

            override fun onLost(network: Network) {
                dispatchNetworkEvent {
                    if (networkCallback !== this) return@dispatchNetworkEvent
                    if (tracker.lost(network) && tracker.isEmpty()) {
                        MihomoStatus.setState(MihomoStatus.State.CONNECTING, "Waiting for an internet network")
                        startForegroundCompat(buildNotification(connected = false))
                    }
                }
            }
        }
        networkCallback = callback
        try {
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build()
            manager.registerNetworkCallback(request, callback)
            currentDefaultNetwork = manager.activeNetwork?.takeIf { active ->
                manager.getNetworkCapabilities(active)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != true
            }
            val defaultCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    if (manager.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) return
                    dispatchNetworkEvent {
                        if (defaultNetworkCallback !== this || currentDefaultNetwork == network) return@dispatchNetworkEvent
                        currentDefaultNetwork = network
                        recoverAfterNetworkChange("Android switched the default internet network")
                    }
                }

                override fun onLost(network: Network) {
                    dispatchNetworkEvent {
                        if (defaultNetworkCallback !== this || currentDefaultNetwork != network) return@dispatchNetworkEvent
                        currentDefaultNetwork = null
                        MihomoStatus.setState(MihomoStatus.State.CONNECTING, "Waiting for Android to select an internet network")
                        startForegroundCompat(buildNotification(connected = false))
                    }
                }

                override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
                    dispatchNetworkEvent {
                        if (defaultNetworkCallback !== this || currentDefaultNetwork != network) return@dispatchNetworkEvent
                        recoverAfterNetworkChange("The default network configuration changed")
                    }
                }
            }
            defaultNetworkCallback = defaultCallback
            manager.registerDefaultNetworkCallback(defaultCallback)
        } catch (e: RuntimeException) {
            networkCallback?.let { registered ->
                try { manager.unregisterNetworkCallback(registered) } catch (_: RuntimeException) { }
            }
            networkCallback = null
            defaultNetworkCallback = null
            physicalNetworks = null
            currentDefaultNetwork = null
            Log.w(TAG, "Could not monitor physical network changes", e)
        }
    }

    private fun dispatchNetworkEvent(action: () -> Unit) {
        try {
            worker.execute {
                if (!stopRequested) action()
            }
        } catch (e: java.util.concurrent.RejectedExecutionException) {
            Log.w(TAG, "Ignoring network event after service shutdown", e)
        }
    }

    private fun recoverAfterNetworkChange(reason: String) {
        if (stopRequested || MihomoStatus.state == MihomoStatus.State.DISCONNECTED ||
            MihomoStatus.state == MihomoStatus.State.DISCONNECTING) return
        val now = System.currentTimeMillis()
        if (now - lastRecoveryAtMs < 2_000L) return
        lastRecoveryAtMs = now
        // Allow Android to finish the Wi-Fi/mobile handover before recreating TUN.
        MihomoStatus.setState(MihomoStatus.State.CONNECTING, reason)
        startForegroundCompat(buildNotification(connected = false))
        try { Thread.sleep(1_200L) } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return
        }
        if (stopRequested || physicalNetworks?.isEmpty() == true) return

        var lastError = "Network recovery failed"
        for (attempt in 0 until NetworkRecoveryPolicy.MAX_ATTEMPTS) {
            if (stopRequested) return
            MihomoCore.stopTun()
            val error = try { establishTun() } catch (e: Exception) {
                e.message ?: e.toString()
            }
            if (error.isEmpty()) {
                val nodesReady = MihomoCore.awaitUsableProxyNodes(
                    timeoutMs = 12_000L,
                    shouldCancel = { stopRequested },
                )
                if (stopRequested) {
                    MihomoCore.stopTun()
                    return
                }
                val trafficError = if (nodesReady) verifyProxyTraffic() else "no usable proxy node after network handover"
                if (nodesReady && trafficError.isEmpty()) {
                    MihomoStatus.setState(MihomoStatus.State.CONNECTED, nextRemark = "Mihomo · verified")
                    startForegroundCompat(buildNotification(connected = true))
                    Log.i(TAG, "Mihomo tunnel and proxy traffic verified after network change")
                    return
                }
                lastError = if (!nodesReady) "proxy providers are not ready" else trafficError
                MihomoCore.stopTun()
            } else {
                lastError = error
            }
            MihomoCore.stopTun()
            if (attempt < NetworkRecoveryPolicy.MAX_ATTEMPTS - 1) {
                try { Thread.sleep(NetworkRecoveryPolicy.delayForAttempt(attempt)) }
                catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return
                }
            }
        }
        // Do not claim a working connection when the native TUN could not be rebound.
        fail("Network changed, but Mihomo could not restore its tunnel: $lastError")
    }

    /**
     * Verifies traffic through Mihomo's loopback mixed port. The app package is
     * excluded from its own VPN, so these requests must use an explicit HTTP proxy;
     * there is deliberately no DIRECT fallback.
     */
    private fun verifyProxyTraffic(): String {
        val proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 7892))
        fun request(url: String, method: String, body: ByteArray? = null): String {
            val connection = (URL(url).openConnection(proxy) as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 8_000
                readTimeout = 8_000
                useCaches = false
                instanceFollowRedirects = false
                setRequestProperty("Cache-Control", "no-store")
            }
            return try {
                if (body != null) {
                    connection.doOutput = true
                    connection.setRequestProperty("Content-Type", "text/plain; charset=utf-8")
                    connection.setFixedLengthStreamingMode(body.size)
                    connection.outputStream.use { it.write(body) }
                }
                val status = connection.responseCode
                val accepted = if (method == "POST") {
                    TrafficVerificationPolicy.uploadSucceeded(status)
                } else {
                    TrafficVerificationPolicy.downloadSucceeded(status)
                }
                if (accepted) "" else "$method probe returned HTTP $status"
            } catch (e: Exception) {
                "${e.javaClass.simpleName}: ${e.message ?: "proxy request failed"}"
            } finally {
                connection.disconnect()
            }
        }

        val download = request("https://www.gstatic.com/generate_204", "GET")
        if (download.isNotEmpty()) return "HTTPS download through 127.0.0.1:7892 failed ($download)"
        val upload = request(
            "https://speed.cloudflare.com/__up",
            "POST",
            "mili-vpn-probe".toByteArray(Charsets.UTF_8),
        )
        if (upload.isNotEmpty()) return "HTTPS upload through 127.0.0.1:7892 failed ($upload)"
        return ""
    }

    private fun unregisterNetworkMonitor() {
        val manager = getSystemService(ConnectivityManager::class.java)
        val callbacks = listOfNotNull(networkCallback, defaultNetworkCallback)
        networkCallback = null
        defaultNetworkCallback = null
        physicalNetworks = null
        currentDefaultNetwork = null
        callbacks.forEach { callback ->
            try { manager.unregisterNetworkCallback(callback) }
            catch (e: RuntimeException) { Log.w(TAG, "Network callback was already unregistered", e) }
        }
    }

    private fun openAppIntent(): PendingIntent {
        val intent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    @Suppress("DEPRECATION")
    private fun buildNotification(connected: Boolean): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Mihomo",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, MihomoVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("MiliConfig · Mihomo")
            .setContentText(if (connected) "Mihomo tunnel is active" else "Connecting…")
            .setSmallIcon(R.drawable.ic_stat_vpn)
            .setContentIntent(openAppIntent())
            .setOngoing(true)
            .addAction(android.R.drawable.ic_media_pause, "Stop", stop)
            .build()
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        stopForeground(STOP_FOREGROUND_REMOVE)
    }
}
