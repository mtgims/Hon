package io.reader.hon

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps Hon's process running while downloads are left (lib/core/background.dart): without a
 * foreground service Android freezes it soon after the screen goes off. Dart decides when; this
 * only holds the notice and a CPU wake lock.
 *
 * Android requires startForeground() after startForegroundService(), even when the downloads
 * ended meanwhile, so a stop that comes before the service started is left to onStartCommand.
 */
class KeepRunning : Service() {
    private var lock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = notice(this)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(ID, n)
        }
        starting = false
        running = true
        if (text == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (lock == null) {
            lock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "hon:downloads")
                .apply { acquire(MAX_HOLD) }
        }
        return START_NOT_STICKY
    }

    // Android 15 limits data sync services to six hours a day.
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    // Swiped away from recents: the Flutter engine is gone with the activity, nothing downloads.
    override fun onTaskRemoved(rootIntent: Intent?) = stopSelf()

    override fun onDestroy() {
        lock?.let { if (it.isHeld) it.release() }
        lock = null
        running = false
        super.onDestroy()
    }

    companion object {
        private const val ID = 1
        private const val CHANNEL = "downloads"
        private const val MAX_HOLD = 6 * 60 * 60 * 1000L

        // Touched only on the main thread (method channel and service callbacks).
        private var text: String? = null
        private var channelName = ""
        private var starting = false
        private var running = false

        /** [newText] null: nothing is left. */
        fun show(context: Context, newText: String?, newChannelName: String) {
            text = newText
            channelName = newChannelName
            val intent = Intent(context, KeepRunning::class.java)
            when {
                newText == null -> if (running) {
                    // Now, so downloads queued before onDestroy start a new one.
                    running = false
                    context.stopService(intent)
                }
                running -> context.getSystemService(NotificationManager::class.java).notify(ID, notice(context))
                !starting -> try {
                    starting = true
                    if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
                } catch (e: Exception) {
                    // Android 12+ refuses it while Hon is in the background (downloads queued by
                    // a check for new chapters): they go on for as long as Android lets Hon run.
                    starting = false
                }
            }
        }

        private fun notice(context: Context): Notification {
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager.createNotificationChannel(NotificationChannel(CHANNEL, channelName, NotificationManager.IMPORTANCE_LOW))
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val open = PendingIntent.getActivity(
                context, 0,
                context.packageManager.getLaunchIntentForPackage(context.packageName),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return builder
                .setSmallIcon(R.drawable.ic_launcher_monochrome)
                .setContentTitle(context.applicationInfo.loadLabel(context.packageManager))
                .setContentText(text ?: "")
                .setContentIntent(open)
                .setOngoing(true)
                .build()
        }
    }
}
