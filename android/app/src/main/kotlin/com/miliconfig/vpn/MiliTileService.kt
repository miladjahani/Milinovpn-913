package com.miliconfig.vpn

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** Quick settings tile: toggles the VPN with the last used config. */
class MiliTileService : TileService() {

    private val listener = CoreManager.Listener { _, _ -> updateTile() }
    private val mihomoListener = MihomoStatus.Listener { _, _ -> updateTile() }

    override fun onStartListening() {
        CoreManager.addListener(listener)
        MihomoStatus.addListener(mihomoListener)
        updateTile()
    }

    override fun onStopListening() {
        CoreManager.removeListener(listener)
        MihomoStatus.removeListener(mihomoListener)
    }

    override fun onClick() {
        when {
            MihomoStatus.state == MihomoStatus.State.CONNECTED ||
                MihomoStatus.state == MihomoStatus.State.CONNECTING -> MihomoVpnService.stop(this)
            MihomoStatus.state == MihomoStatus.State.DISCONNECTING -> Unit
            CoreManager.state == CoreManager.State.CONNECTED ||
                CoreManager.state == CoreManager.State.CONNECTING -> MiliVpnService.stop(this)
            CoreManager.state == CoreManager.State.DISCONNECTING -> Unit
            else -> {
                if (VpnService.prepare(this) != null) {
                    openApp()
                } else if (MihomoCore.profileFile(this).let { it.isFile && it.length() > 0L }) {
                    MihomoVpnService.start(this)
                } else if (ConfigStore.hasConfig(this)) {
                    MiliVpnService.start(this)
                } else {
                    openApp()
                }
            }
        }
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        val mihomo = MihomoStatus.state
        val xray = CoreManager.state
        val connected = mihomo == MihomoStatus.State.CONNECTED || xray == CoreManager.State.CONNECTED
        tile.state = if (connected) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "MiliConfig"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                mihomo == MihomoStatus.State.CONNECTING || xray == CoreManager.State.CONNECTING -> "Connecting…"
                mihomo == MihomoStatus.State.DISCONNECTING || xray == CoreManager.State.DISCONNECTING -> "Disconnecting…"
                connected -> if (mihomo == MihomoStatus.State.CONNECTED) "Mihomo connected" else "Connected"
                else -> "Off"
            }
        }
        tile.updateTile()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(
                PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
