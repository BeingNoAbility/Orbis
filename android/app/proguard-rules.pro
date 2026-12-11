# Orbis Android R8 / ProGuard rules

# Keep app entry points & foreground service invoked by Android framework / intents
-keep class com.orbis.orbis.MainActivity { *; }
-keep class com.orbis.orbis.TransferForegroundService { *; }

# NextLib Media3 FFmpeg + libass native JNI callbacks (libmedia3ext.so)
-keep class io.github.anilbeesetti.nextlib.** { *; }

# AndroidX Media3 dynamic reflection hooks (HLS/DASH factories & GL tone-mapping effects)
-keep class androidx.media3.effect.** { *; }
-keep class androidx.media3.exoplayer.hls.** { *; }
-keep class androidx.media3.exoplayer.dash.** { *; }

# pdfrx / Dart JNI interop
-keep class com.github.dart_lang.jni.** { *; }
-keep class jp.espresso3389.pdfrx.** { *; }

# flutter_secure_storage & Tink crypto providers
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
