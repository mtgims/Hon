package io.reader.hon

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import io.flutter.plugin.common.EventChannel

/** How full the battery is (lib/platform/battery.dart), when it changes and only while asked for. */
class Battery(private val context: Context) : EventChannel.StreamHandler {
    private var receiver: BroadcastReceiver? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        var last: List<Any>? = null
        val heard = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 0)
                if (scale <= 0 || !intent.getBooleanExtra(BatteryManager.EXTRA_PRESENT, true)) return
                val now = listOf(
                    intent.getIntExtra(BatteryManager.EXTRA_LEVEL, 0) * 100 / scale,
                    intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0,
                )
                // Android also tells of each change of voltage and temperature.
                if (now == last) return
                last = now
                events.success(now)
            }
        }
        receiver = heard
        // Answers at once with how it is now.
        context.registerReceiver(heard, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    }

    override fun onCancel(arguments: Any?) {
        receiver?.let(context::unregisterReceiver)
        receiver = null
    }
}
