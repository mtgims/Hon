package io.reader.hon

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.PackageInstaller
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.View
import android.view.WindowManager
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var updates: MethodChannel? = null
    private var checkup: MethodChannel? = null
    private var links: MethodChannel? = null
    /** The hon:// link Hon was started with, until Dart asks for it. */
    private var firstLink: String? = null
    private var allowing: MethodChannel.Result? = null
    private val sharedStorage = SharedStorage(this)
    private val pickFiles = PickFiles(this, sharedStorage)
    private val saveFile = SaveFile(this, pickFiles)

    // One engine for the process, so a check started without the window shares it (HonEngine).
    override fun provideFlutterEngine(context: Context): FlutterEngine = HonEngine.get(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        HonEngine.withoutWindow(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        LoginWeb.register(flutterEngine, this)
        HiddenWeb.register(flutterEngine, this)
        saveFile.register(messenger)
        sharedStorage.register(messenger)
        MethodChannel(messenger, "hon/window")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "deviceName" -> result.success(
                        android.provider.Settings.Global.getString(contentResolver, "device_name") ?: Build.MODEL)
                    "keepAwake" -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                        result.success(null)
                    }
                    "barRoom" -> result.success(
                        ViewCompat.getRootWindowInsets(window.decorView)
                            ?.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.systemBars())
                            ?.let { listOf(it.left, it.top, it.right, it.bottom) }
                    )
                    "allowNotices" -> allowNotices(result)
                    else -> result.notImplemented()
                }
            }
        // `adb shell am start -n io.reader.hon/.MainActivity --ez checkup true`: run the checkup
        // asked for in Android/data/io.reader.hon/files (lib/ui/checkup_screen.dart).
        checkup = MethodChannel(messenger, "hon/checkup")
        // hon:// links (lib/core/links.dart).
        links = MethodChannel(messenger, "hon/links").apply {
            // Dart asks once per run; a window opened again later passes its link on.
            if (linksAsked) honLink(intent)?.let { invokeMethod("open", it) } else firstLink = honLink(intent)
            setMethodCallHandler { call, result ->
                if (call.method == "initial") {
                    result.success(firstLink)
                    firstLink = null
                    linksAsked = true
                } else {
                    result.notImplemented()
                }
            }
        }
        // Self-update, see lib/core/updates.dart (AndroidTarget).
        updates = MethodChannel(messenger, "hon/update").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "permitted" -> result.success(permitted())
                    "canInstallSilently" -> result.success(Build.VERSION.SDK_INT >= 31 && permitted())
                    "metered" -> result.success(
                        (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).isActiveNetworkMetered
                    )
                    "openPermission" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    "checkApk" -> result.success(checkApk(call.arguments as String))
                    "install" -> {
                        val path = call.arguments as String
                        if (!permitted()) {
                            result.success("permission")
                        } else {
                            // Copying the APK into the session takes a moment: off the main thread.
                            Thread {
                                val r = try {
                                    install(File(path))
                                    "committed"
                                } catch (e: Exception) {
                                    "Couldn't start the installer: ${e.message}"
                                }
                                runOnUiThread { result.success(r) }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        openAsked(intent)
    }

    /** A notice's tap: the section it names. */
    private fun openAsked(intent: Intent?) {
        intent?.getStringExtra("open")?.let { HonEngine.open(this, it) }
    }

    /** Whether Hon may post notices, asking on Android 13 and later. */
    private fun allowNotices(result: MethodChannel.Result) {
        val permission = "android.permission.POST_NOTIFICATIONS"
        if (Build.VERSION.SDK_INT < 33 || checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
            return result.success(getSystemService(android.app.NotificationManager::class.java).areNotificationsEnabled())
        }
        allowing?.success(false)
        allowing = result
        requestPermissions(arrayOf(permission), ALLOW_NOTICES)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!saveFile.onResult(requestCode, resultCode, data) && !pickFiles.onResult(requestCode, resultCode, data) &&
            !sharedStorage.onResult(requestCode, resultCode, data)) super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (sharedStorage.onPermissions(requestCode) || requestCode != ALLOW_NOTICES) return
        allowing?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        allowing = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // With a keyboard, Android would outline the whole app as the focused control.
        if (Build.VERSION.SDK_INT >= 26) findViewById<View>(FLUTTER_VIEW_ID)?.defaultFocusHighlightEnabled = false
        // Android 15+ always draws behind the system bars; 14 and older only when asked, else the
        // gesture bar sits on a band of its own. Here, not from Dart: the engine can run before
        // this window exists, and the first frame is already laid out behind them.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val filter = IntentFilter(INSTALL_STATUS)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(installStatus, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(installStatus, filter)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra("checkup", false)) checkup?.invokeMethod("run", null)
        honLink(intent)?.let { links?.invokeMethod("open", it) }
        openAsked(intent)
    }

    override fun onDestroy() {
        unregisterReceiver(installStatus)
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        inFront = true
    }

    override fun onPause() {
        inFront = false
        super.onPause()
    }

    // Keys go to the view with the focus, and Flutter's takes it only for typing and drops it when
    // the app is left: until then volume buttons and keyboards wouldn't reach Hon.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && currentFocus == null) findViewById<View>(FLUTTER_VIEW_ID)?.requestFocus()
    }

    private fun honLink(intent: Intent?): String? =
        intent?.data?.takeIf { intent.action == Intent.ACTION_VIEW && it.scheme == "hon" }?.toString()

    /** Whether the user has allowed Hon to install apps (its updates). */
    private fun permitted() = Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls()

    /** The package name and version inside a downloaded APK. */
    private fun checkApk(path: String): Map<String, Any?> {
        @Suppress("DEPRECATION")
        val info = packageManager.getPackageArchiveInfo(path, 0)
        return mapOf("ours" to (info?.packageName == packageName), "version" to info?.versionName)
    }

    /**
     * Android's installer checks it's signed with this app's key. From Android 12, an app allowed
     * to install apps can update itself without a prompt; otherwise the installer asks.
     */
    private fun install(apk: File) {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(packageName)
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("hon.apk", 0, apk.length()).use { out ->
                    apk.inputStream().use { it.copyTo(out) }
                    session.fsync(out)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                val status = PendingIntent.getBroadcast(this, id, Intent(INSTALL_STATUS).setPackage(packageName), flags)
                session.commit(status.intentSender)
            }
        } catch (e: Exception) {
            runCatching { installer.abandonSession(id) }
            throw e
        }
    }

    private val installStatus = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
            when (status) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    val confirm = if (Build.VERSION.SDK_INT >= 33) {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    } else {
                        @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_INTENT)
                    }
                    if (inFront && confirm != null) {
                        startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    } else {
                        // Not in front (an automatic install while away): no prompt out of nowhere. Drop the session;
                        // the app offers Install instead.
                        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
                        if (id >= 0) runCatching { packageManager.packageInstaller.abandonSession(id) }
                        report("needs-user", "")
                    }
                }
                PackageInstaller.STATUS_SUCCESS -> {} // Android closes the app to replace it
                PackageInstaller.STATUS_FAILURE_ABORTED -> report("cancelled", "")
                else -> report("failed", intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "")
            }
        }
    }

    private fun report(status: String, message: String) {
        updates?.invokeMethod("installResult", mapOf("status" to status, "message" to message))
    }

    companion object {
        private const val INSTALL_STATUS = "io.reader.hon.INSTALL_STATUS"
        private const val ALLOW_NOTICES = 1

        /** On screen: no notice for what the user can see. */
        var inFront = false
            private set

        /** Dart has asked for the link Hon started with; later ones go to "open". */
        private var linksAsked = false
    }
}
