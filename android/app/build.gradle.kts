import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

data class KeystoreConfig(
    val storeFile: File,
    val storePassword: String,
    val keyAlias: String,
    val keyPassword: String,
)

fun resolveKeystoreFile(rawPath: String): File {
    val candidate = File(rawPath)
    return if (candidate.isAbsolute) candidate else rootProject.file(rawPath)
}

fun loadKeystoreConfig(
    fileEnv: String,
    storePasswordEnv: String,
    keyAliasEnv: String,
    keyPasswordEnv: String,
    propertiesFileName: String,
): KeystoreConfig? {
    val envFile = System.getenv(fileEnv)?.trim().orEmpty()
    val envStorePw = System.getenv(storePasswordEnv)?.trim().orEmpty()
    val envAlias = System.getenv(keyAliasEnv)?.trim().orEmpty()
    val envKeyPw = System.getenv(keyPasswordEnv)?.trim().orEmpty()
    if (envFile.isNotEmpty() &&
        envStorePw.isNotEmpty() &&
        envAlias.isNotEmpty() &&
        envKeyPw.isNotEmpty()
    ) {
        val resolved = resolveKeystoreFile(envFile)
        if (resolved.exists()) {
            return KeystoreConfig(
                storeFile = resolved,
                storePassword = envStorePw,
                keyAlias = envAlias,
                keyPassword = envKeyPw,
            )
        }
    }

    val propsFile = rootProject.file(propertiesFileName)
    if (!propsFile.exists()) return null
    val props = Properties()
    propsFile.inputStream().use { props.load(it) }
    val propStoreFile = props.getProperty("storeFile")?.trim().orEmpty()
    val propStorePw = props.getProperty("storePassword")?.trim().orEmpty()
    val propAlias = props.getProperty("keyAlias")?.trim().orEmpty()
    val propKeyPw = props.getProperty("keyPassword")?.trim().orEmpty()
    if (propStoreFile.isEmpty() ||
        propStorePw.isEmpty() ||
        propAlias.isEmpty() ||
        propKeyPw.isEmpty()
    ) {
        return null
    }
    val resolved = resolveKeystoreFile(propStoreFile)
    if (!resolved.exists()) return null
    return KeystoreConfig(
        storeFile = resolved,
        storePassword = propStorePw,
        keyAlias = propAlias,
        keyPassword = propKeyPw,
    )
}

val isTaggedCiRelease =
    System.getenv("CI") == "true" &&
    (System.getenv("GITHUB_REF") ?: "").startsWith("refs/tags/v")

val githubKeystore = loadKeystoreConfig(
    fileEnv = "ANDROID_KEYSTORE_FILE",
    storePasswordEnv = "ANDROID_KEYSTORE_PASSWORD",
    keyAliasEnv = "ANDROID_KEY_ALIAS",
    keyPasswordEnv = "ANDROID_KEY_PASSWORD",
    propertiesFileName = "key.properties",
)

val playKeystore = loadKeystoreConfig(
    fileEnv = "PLAY_UPLOAD_KEYSTORE_FILE",
    storePasswordEnv = "PLAY_UPLOAD_KEYSTORE_PASSWORD",
    keyAliasEnv = "PLAY_UPLOAD_KEY_ALIAS",
    keyPasswordEnv = "PLAY_UPLOAD_KEY_PASSWORD",
    propertiesFileName = "play-key.properties",
)

android {
    namespace = "com.orbis.orbis"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }

    packaging {
        jniLibs {
            // Store native .so libraries uncompressed & 16 KB page-aligned in APKs (Android 15+).
            useLegacyPackaging = false
        }
    }

    testOptions {
        unitTests {
            isReturnDefaultValues = true
        }
    }

    lint {
        abortOnError = true
        warningsAsErrors = true
        checkReleaseBuilds = true
        checkDependencies = false
        // Zero baseline: only explicitly justified non-deterministic/policy checks disabled.
        disable += setOf(
            "GradleDependency",
            "AndroidGradlePluginVersion",
            "NewerVersionAvailable",
            "OldTargetApi",
            "ScopedStorage",
            "InsecureBaseConfiguration",
        )
    }

    defaultConfig {
        applicationId = "io.github.beingnoability.orbis"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appName"] = "Orbis"
    }

    signingConfigs {
        if (githubKeystore != null) {
            create("githubRelease") {
                storeFile = githubKeystore.storeFile
                storePassword = githubKeystore.storePassword
                keyAlias = githubKeystore.keyAlias
                keyPassword = githubKeystore.keyPassword
            }
        }
        if (playKeystore != null) {
            create("playRelease") {
                storeFile = playKeystore.storeFile
                storePassword = playKeystore.storePassword
                keyAlias = playKeystore.keyAlias
                keyPassword = playKeystore.keyPassword
            }
        }
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("play") {
            dimension = "distribution"
            buildConfigField("boolean", "ALLOW_MANUAL_UPDATE_CHECK", "false")
            // Clean primary Play applicationId: io.github.beingnoability.orbis
            // Strictly requires playRelease keystore; never falls back to GitHub or debug signing.
            signingConfig = if (playKeystore != null) {
                signingConfigs.getByName("playRelease")
            } else {
                null
            }
        }
        create("github") {
            dimension = "distribution"
            applicationIdSuffix = ".github"
            buildConfigField("boolean", "ALLOW_MANUAL_UPDATE_CHECK", "true")
            signingConfig = if (githubKeystore != null) {
                signingConfigs.getByName("githubRelease")
            } else if (!isTaggedCiRelease) {
                signingConfigs.getByName("debug")
            } else {
                null
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appName"] = "Orbis Debug"
            // Explicit debug signing takes precedence over productFlavor.signingConfig in AGP.
            signingConfig = signingConfigs.getByName("debug")
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            ndk {
                // Embed native .so symbol tables into AABs for Play Console crash symbolication.
                debugSymbolLevel = "SYMBOL_TABLE"
            }
            // Leave null so each flavor inherits its own isolated release signingConfig.
            signingConfig = null
        }
    }
}

// Strip third-party Maven AAR x86/x86_64 native libs (e.g. nextlib-media3ext, jni)
// from Release builds so AABs/APKs never advertise broken x86/x86_64 ABI splits
// lacking libflutter.so / librust_lib_orbis.so, while keeping x86_64 emulators
// working in Debug builds and avoiding ndk.abiFilters conflicts with --split-per-abi.
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        variant.packaging.jniLibs.excludes.addAll("lib/x86/**", "lib/x86_64/**")
    }
}

// Fail fast before compiling when packaging/signing a Release artifact without its
// dedicated keystore, while still allowing CI compile/unit-test checks
// (`compile*ReleaseKotlin`, `test*DebugUnitTest`, which depend on
// `package*ReleaseResources` rather than `package*Release`) to run without secrets.
val appProjectPath = project.path
val playReleasePackagingTasks = setOf(
    "validateSigningPlayRelease",
    "packagePlayRelease",
    "assemblePlayRelease",
    "bundlePlayRelease",
    "packagePlayReleaseBundle",
    "signPlayReleaseBundle",
)
val githubReleasePackagingTasks = setOf(
    "validateSigningGithubRelease",
    "packageGithubRelease",
    "assembleGithubRelease",
    "bundleGithubRelease",
    "packageGithubReleaseBundle",
    "signGithubReleaseBundle",
)
gradle.taskGraph.whenReady {
    val packagesPlayRelease = allTasks.any { task ->
        task.project.path == appProjectPath &&
            playReleasePackagingTasks.any { it.equals(task.name, ignoreCase = true) }
    }
    if (packagesPlayRelease && playKeystore == null) {
        throw GradleException(
            "Orbis Play release build aborted: Play Upload Keystore is required and automatic fallback is disabled " +
            "(configure PLAY_UPLOAD_KEYSTORE_FILE / PLAY_UPLOAD_KEYSTORE_PASSWORD / PLAY_UPLOAD_KEY_ALIAS / PLAY_UPLOAD_KEY_PASSWORD or android/play-key.properties)."
        )
    }

    val packagesGithubRelease = allTasks.any { task ->
        task.project.path == appProjectPath &&
            githubReleasePackagingTasks.any { it.equals(task.name, ignoreCase = true) }
    }
    if (isTaggedCiRelease && packagesGithubRelease && githubKeystore == null) {
        throw GradleException(
            "Orbis GitHub release build aborted: release keystore is required for tagged CI releases " +
            "(configure ANDROID_KEYSTORE_FILE / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD or android/key.properties)."
        )
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
        allWarningsAsErrors.set(true)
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
