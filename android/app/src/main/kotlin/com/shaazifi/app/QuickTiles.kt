package com.shaazifi.app

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * A Quick Settings tile that opens ZashFi at one screen. It shows no router state and cannot
 * change anything by itself: the owner signs in and confirms in the app's usual dialog. When the
 * phone is locked it asks to unlock first. On Android 14+ it must use the PendingIntent form of
 * startActivityAndCollapse.
 */
abstract class ShortcutTileService(
    private val action: String,
    private val requestCode: Int,
    private val hint: String,
) : TileService() {

    override fun onStartListening() {
        val tile = qsTile ?: return
        tile.state = Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) tile.subtitle = hint
        tile.updateTile()
    }

    override fun onClick() {
        if (isLocked) unlockAndRun { open() } else open()
    }

    private fun open() {
        val intent = launchIntent(this, action)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(
                PendingIntent.getActivity(
                    this, requestCode, intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        fun launchIntent(context: Context, action: String): Intent =
            Intent(context, MainActivity::class.java).apply {
                putExtra(MainActivity.QUICK_ACTION, action)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
    }
}

/** "Pause AdGuard": opens AdGuard Home and asks to pause blocking for 10 minutes. */
class AdGuardPauseTileService : ShortcutTileService("adguard_pause", 0, "10 minutes")

/** "Guest Wi-Fi": opens the guest network screen, where its switch is. */
class GuestWifiTileService : ShortcutTileService("guest_wifi", 1, "Open to switch")
