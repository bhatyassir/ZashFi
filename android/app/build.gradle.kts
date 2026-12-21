import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing comes from the environment (GitHub Actions) or an untracked
// android/key.properties (local builds). See docs/releasing.md.
val keyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
fun signingValue(env: String, prop: String): String? =
    System.getenv(env)?.takeIf { it.isNotBlank() } ?: keyProps.getProperty(prop)?.takeIf { it.isNotBlank() }
val releaseStoreFile = signingValue("ZASHFI_KEYSTORE_FILE", "storeFile")
val hasReleaseKey = releaseStoreFile != null && file(releaseStoreFile).exists()

// Preview builds (ZASHFI_PREVIEW=1, made by CI for testing on a phone) install next to the real
// app as "ZashFi Preview" and are signed with the throwaway preview.keystore in this folder, so
// each new preview installs over the last one. That key signs nothing else.
val isPreview = System.getenv("ZASHFI_PREVIEW") == "1"

android {
    namespace = "com.shaazifi.app"
    // Plugins (flutter_local_notifications, androidx.core 1.19) need API 37 to compile.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications needs Java 8+ APIs on older Android.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.shaazifi.app.v2"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = if (isPreview) "ZashFi Preview" else "@string/app_name"
        if (isPreview) applicationIdSuffix = ".preview"
    }

    signingConfigs {
        create("preview") {
            storeFile = file("preview.keystore")
            storePassword = "zashfi-preview"
            keyAlias = "preview"
            keyPassword = "zashfi-preview"
        }
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = signingValue("ZASHFI_KEYSTORE_PASSWORD", "storePassword")
                keyAlias = signingValue("ZASHFI_KEY_ALIAS", "keyAlias")
                keyPassword = signingValue("ZASHFI_KEY_PASSWORD", "keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // With no release key (a contributor's machine, a pull request in CI) the release
            // build falls back to the debug key so `flutter run --release` still works. The
            // release workflow refuses to publish such a build.
            signingConfig = when {
                isPreview -> signingConfigs.getByName("preview")
                hasReleaseKey -> signingConfigs.getByName("release")
                else -> signingConfigs.getByName("debug")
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}
