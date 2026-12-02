import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (see android/RELEASE_SIGNING.md). android/key.properties and
// the keystore it points at stay on the build machine — both are git-ignored
// (android/.gitignore). Without them the release build falls back to the debug
// key, as before, so a fresh checkout still builds.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) load(FileInputStream(keystorePropertiesFile))
}
val hasReleaseKey = keystorePropertiesFile.exists()
logger.lifecycle(
    if (hasReleaseKey) ">> Release build signed with the release key (android/key.properties)"
    else ">> No android/key.properties: release build signed with the DEBUG key (test builds only)"
)

android {
    namespace = "com.vistar.note_approval"
    // Pinned to 36 (not flutter.compileSdkVersion, which resolves to 34 here):
    // file_picker's transitive dep flutter_plugin_android_lifecycle now requires
    // apps compiling against it to use compileSdk 36+. compileSdk only widens the
    // APIs available at build time; runtime behaviour is governed by targetSdk.
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Permanent Play Store id. NEVER change it again: Android and Play treat
        // a new id as a different app. Phones with an old com.vistar.note_approval
        // APK get this as a second app and should uninstall the old one.
        // `namespace` above is only the Kotlin package of MainActivity and can
        // stay as it is.
        applicationId = "com.vistarlogitek.note_approval"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // From pubspec.yaml `version: <name>+<code>`. The code MUST go up for
        // every upload; Play refuses a number it has already seen.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                // No key on this machine: debug-signed. Fine for a test build;
                // Play rejects a debug-signed bundle.
                signingConfigs.getByName("debug")
            }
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
