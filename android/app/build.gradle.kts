import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing key, kept outside the repo. Point HON_KEY_PROPERTIES at a
// key.properties (storeFile, storePassword, keyAlias, keyPassword), or put one in
// ~/.config/hon/. Without it, release builds fall back to the debug key.
val releaseKeyFile = file(
    System.getenv("HON_KEY_PROPERTIES")
        ?: "${System.getProperty("user.home")}/.config/hon/key.properties"
)
val releaseKey = Properties().apply {
    if (releaseKeyFile.isFile) releaseKeyFile.inputStream().use { load(it) }
}

android {
    namespace = "io.reader.hon"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Never change this after a release: Android treats a new id as another app.
        // HON_TEST_APP=true (tool/test_apk.sh) builds "Hon Test", which installs beside the
        // owner's Hon with its own data, so trying a build never touches theirs. HON_E2E=true
        // (tool/e2e.sh) builds "Hon E2E" for emulators, beside both.
        val testApp = System.getenv("HON_TEST_APP") == "true"
        val e2e = System.getenv("HON_E2E") == "true"
        applicationId = if (e2e) "io.reader.hon.e2e" else if (testApp) "io.reader.hon.test" else "io.reader.hon"
        manifestPlaceholders["appLabel"] = if (e2e) "Hon E2E" else if (testApp) "Hon Test" else "Hon"
        manifestPlaceholders["profileable"] = if (testApp) "true" else "false"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Split APKs get 1000 * ABI added to this by Flutter.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (!releaseKey.isEmpty) {
            create("release") {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Cronet built in, so it works without Google Play services: cronet_http takes Play's
// unless every build passes --dart-define=cronetHttpNoPlay=true.
configurations.all {
    exclude(group = "com.google.android.gms", module = "play-services-cronet")
}

dependencies {
    // Chromium 155. cronet-embedded is now an empty pointer to cronet-bundled.
    implementation("org.chromium.net:cronet-bundled:500.1.0")
    // WebView started off the UI thread (WebStartup.kt).
    implementation("androidx.webkit:webkit:1.18.0")
}
