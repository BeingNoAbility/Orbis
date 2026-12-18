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
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

// Fail fast before compiling when a tagged CI build packages or signs a Release
// APK/AAB without a release keystore, while still allowing tag-dispatched CI
// checks (`compileReleaseKotlin` + `testDebugUnitTest`) to run without secrets.
val appProjectPath = project.path
gradle.taskGraph.whenReady {
    val isTaggedCiRelease =
        System.getenv("CI") == "true" &&
        (System.getenv("GITHUB_REF") ?: "").startsWith("refs/tags/v")
    val packagesReleaseArtifact = allTasks.any { task ->
        task.project.path == appProjectPath && (
            task.name.equals("validateSigningRelease", ignoreCase = true) ||
            task.name.equals("packageRelease", ignoreCase = true) ||
            task.name.equals("assembleRelease", ignoreCase = true) ||
            task.name.equals("bundleRelease", ignoreCase = true) ||
            task.name.equals("signReleaseBundle", ignoreCase = true)
        )
    }
    if (isTaggedCiRelease && packagesReleaseArtifact && !hasReleaseKeystore) {
        throw GradleException(
            "Orbis release build aborted: release keystore is required for tagged CI releases " +
            "(configure ANDROID_KEYSTORE_FILE / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD or android/key.properties)."
        )
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Keep `media3Version` and `nextlib-media3ext` strictly locked together when upgrading.
    val media3Version = "1.11.1"
    implementation("androidx.media3:media3-exoplayer:$media3Version")
    implementation("androidx.media3:media3-exoplayer-hls:$media3Version")
    implementation("androidx.media3:media3-exoplayer-dash:$media3Version")
    implementation("androidx.media3:media3-datasource:$media3Version")
    implementation("androidx.media3:media3-common:$media3Version")
    // Pure Java/GLSL OpenGL effect pipeline (~300 KB, zero native .so) used only
    // when users on Android 10-11 SDR displays explicitly enable HDR->SDR tone mapping.
    implementation("androidx.media3:media3-effect:$media3Version")
    // Native FFmpeg + libass 0.17.5 extension for Media3 (GPL-3.0) providing:
    // - TrueHD / MLP / DTS / DTS-HD / AC3 / EAC3 / FLAC / ALAC audio decoding
    // - Full libass SSA/ASS subtitle rendering (incl. MKV embedded fonts) & offset delay
    // - FFmpeg software video fallback (Hi10P) & rare-container demuxing
    implementation("io.github.anilbeesetti:nextlib-media3ext:$media3Version-0.19.0")

    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}
