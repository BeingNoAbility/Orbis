import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val envKeystoreFile = System.getenv("ANDROID_KEYSTORE_FILE")?.trim().orEmpty()
val envStorePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")?.trim().orEmpty()
val envKeyAlias = System.getenv("ANDROID_KEY_ALIAS")?.trim().orEmpty()
val envKeyPassword = System.getenv("ANDROID_KEY_PASSWORD")?.trim().orEmpty()
val hasEnvReleaseKeystore =
    envKeystoreFile.isNotEmpty() &&
    rootProject.file(envKeystoreFile).exists() &&
    envStorePassword.isNotEmpty() &&
    envKeyAlias.isNotEmpty() &&
    envKeyPassword.isNotEmpty()
val hasPropsReleaseKeystore = keystorePropertiesFile.exists()
if (hasPropsReleaseKeystore) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}
val hasReleaseKeystore = hasEnvReleaseKeystore || hasPropsReleaseKeystore

android {
    namespace = "com.orbis.orbis"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.orbis.orbis"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = if (hasEnvReleaseKeystore) envKeyAlias else keystoreProperties.getProperty("keyAlias")
                keyPassword = if (hasEnvReleaseKeystore) envKeyPassword else keystoreProperties.getProperty("keyPassword")
                storeFile = rootProject.file(
                    if (hasEnvReleaseKeystore) envKeystoreFile else keystoreProperties.getProperty("storeFile")
                )
                storePassword = if (hasEnvReleaseKeystore) envStorePassword else keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            val isTaggedCiRelease =
                System.getenv("CI") == "true" &&
                (System.getenv("GITHUB_REF") ?: "").startsWith("refs/tags/v")
            if (isTaggedCiRelease && !hasReleaseKeystore) {
                throw GradleException(
                    "Orbis release build aborted: release keystore is required for tagged CI releases " +
                    "(configure ANDROID_KEYSTORE_FILE / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD or android/key.properties)."
                )
            }
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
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

dependencies {
    val media3Version = "1.11.1"
    implementation("androidx.media3:media3-exoplayer:$media3Version")
    implementation("androidx.media3:media3-exoplayer-hls:$media3Version")
    implementation("androidx.media3:media3-exoplayer-dash:$media3Version")
    implementation("androidx.media3:media3-datasource:$media3Version")
    implementation("androidx.media3:media3-common:$media3Version")
    // Native FFmpeg audio/video extension for Media3 (GPL-3.0) enabling direct
    // software decoding of Dolby TrueHD, MLP, DTS/DTS-HD, AC3, EAC3, FLAC, ALAC
    // on Android / Android TV devices without codec fallback.
    implementation("io.github.anilbeesetti:nextlib-media3ext:$media3Version-0.19.0")
}

flutter {
    source = "../.."
}
