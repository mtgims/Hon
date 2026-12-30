package io.reader.hon

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper

/** Tells whether the network Hon uses is paid by use, now and each time that changes. */
object Network {
    private var watching = false

    /** [tell] is called on the main thread. No network counts as paid by use: there is no Wi-Fi. */
    fun watch(context: Context, tell: (Boolean) -> Unit) {
        if (watching) return
        val main = Handler(Looper.getMainLooper())
        var last: Boolean? = null
        fun say(metered: Boolean) = main.post {
            if (metered != last) {
                last = metered
                tell(metered)
            }
        }
        context.getSystemService(ConnectivityManager::class.java)
            .registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: android.net.Network, caps: NetworkCapabilities) {
                    say(!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
                }

                override fun onLost(network: android.net.Network) {
                    say(true)
                }
            })
        watching = true
    }
}
