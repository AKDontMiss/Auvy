import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Load release-signing credentials from android/key.properties (kept out of git).
// If the file is absent the release build safely falls back to debug-signing, so
// the project still builds for anyone who hasn't set up a keystore yet.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Kotlin compiles for the same JVM as Java (compileOptions below).
kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

android {
    namespace = "com.auvy.app"
    // The car's and the media notification's icons keep fixed resource ids
    // (car_resource_ids.txt, aapt2's format: no comments allowed). Android
    // Auto caches an app's icons by id across updates: when new drawables
    // shifted the ids (2026-12-13) the car drew Repeat where Like belongs.
    // Add new car icons there with an unused id; never change or reuse one.
    androidResources {
        additionalParameters += listOf("--stable-ids", file("car_resource_ids.txt").absolutePath)
    }
    // The APIs the build can see (androidx.core 1.19 and permission_handler 13
    // need 37). Behaviour on phones follows targetSdk below, a separate choice:
    // raising that opts into the new Android version's behaviour changes.
    compileSdk = 37

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.auvy.app"
        minSdk = 26
        // 37 drops the manifest's opt-out that keeps tablets in portrait
        // (PROPERTY_COMPAT_ALLOW_RESTRICTED_RESIZABILITY): raise it only with
        // a layout that works in landscape.
        targetSdk = 36
        // versionCode must only ever increase: Android refuses to install a lower
        // versionCode over a higher one (the only way round is an uninstall, which
        // wipes local data).
        //
        // When releasing, bump BOTH this and `version:` in pubspec.yaml (Gradle does
        // not read the pubspec value), and tag the release `v<name>+<code>`, e.g.
        // v1.2.9+2090. A bare `v1.2.9` parses as build 0 and the in-app updater will
        // never offer it.
        versionCode = 2218
        versionName = "1.5.5"

        // Only the ARM ABIs are shipped: arm64-v8a for modern phones and
        // armeabi-v7a for 32-bit ones. x86_64 (emulators, some Chromebooks) is
        // dropped to save ~25MB; use a debug build for emulators.
        //
        // abiFilters only covers NDK output; Flutter's own libflutter.so/libapp.so
        // are added as jniLibs, so the packaging block below is what actually drops
        // x86_64.
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a")
        }

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String

                // Signature schemes.
                //
                // v3 is enabled because it supports key rotation; without it this keystore
                // would be the only key that could ever update Auvy. The scheme is recorded
                // in each APK's signature, so it has to be on from the start.
                //
                // v1 (old JAR signing) stays off: it's superseded since Android 7 and minSdk
                // is 26.
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
                // v4 is an incremental-install optimisation (ADB streaming). It
                // emits a separate .idsig alongside the APK and costs nothing when
                // unused, but it is left off so a release is exactly ONE file to
                // publish and verify.
                enableV4Signing = false
            }
        }
    }

    // Strip the x86 slices at packaging time, the only stage that sees every
    // native library regardless of where it came from.
    packaging {
        jniLibs {
            excludes += listOf("lib/x86/**", "lib/x86_64/**")
        }
    }

    buildTypes {
        release {
            // If android/key.properties exists we sign with the real release key
            // (proper, updatable release). Otherwise we fall back to the debug key
            // so the project still builds — that APK is sideload-only, NOT a real
            // release. Provide key.properties + auvy-release.jks to sign for real.
            signingConfig = if (keystorePropertiesFile.exists())
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
            // R8 minification: shrinks the release build and obfuscates the Kotlin
            // layer. Keep rules (media3, audio_service, NewPipe, OkHttp, the app's own
            // classes) are in proguard-rules.pro.
            //
            // Test the actual release build after changing this: R8 problems show up at
            // runtime in reflection-based code, never in debug builds.
            isMinifyEnabled = true
            isShrinkResources = true
            // proguard-rules.pro turns R8's optimizer off (-dontoptimize);
            // see the note at its top.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        // Flutter's plugin makes `profile` a copy of `debug`, so a profile APK
        // was signed with the debug key and could not install over the phone's
        // release copy without an uninstall (which wipes the library). Signed
        // like release, it installs in place: `./tool/build_android.sh profile`.
        findByName("profile")?.apply {
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    // 16 KB page-size compatibility (Android 15+). useLegacyPackaging=false makes
    // AGP store .so files uncompressed and page-aligned inside the APK (zipalign
    // -P 16 under AGP 8.3+), which is required so the loader can mmap native libs
    // directly on 16 KB-page devices.
    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
    }

}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.19.1")
    // Sign-in: lets LoginActivity stop WebView announcing the app on every request.
    implementation("androidx.webkit:webkit:1.15.0")
    implementation("androidx.appcompat:appcompat:1.8.0")
    // MediaSessionCompat, for LiteralMediaKeys (a subclass of audio_service's
    // session callback). The same version audio_service uses, which it keeps to
    // itself (implementation, not api).
    implementation("androidx.media:media:1.8.0")
    implementation("com.google.android.material:material:1.14.0")

    // The audio engine. Every media3 module on ONE version: they are released
    // together and mixing them fails at run time, not at build time.
    val media3 = "1.11.1"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-exoplayer-hls:$media3") // HLS (.m3u8) live radio
    // Radio over OkHttp: its DNS hook checks every redirect hop's address
    // before connecting, which DefaultHttpDataSource can't (see publicOnly).
    implementation("androidx.media3:media3-datasource-okhttp:$media3")
    implementation("androidx.media3:media3-common:$media3")
    implementation("androidx.media3:media3-datasource:$media3")
    // media3 SimpleCache/CacheDataSource live in media3-datasource; the SimpleCache
    // index needs a DatabaseProvider from media3-database (the streaming play-cache
    // for the lazy ResolvingDataSource — see NativePlayerManager).
    implementation("androidx.media3:media3-database:$media3")

    constraints {
        // Firestore's gRPC brings Guava 33.6.0, whose collections can be made to
        // allocate gigabytes by a tiny Java-serialized stream (GHSA-xxph-c9ww-hj94,
        // fixed in 33.7.2). A floor, so a newer one from a dependency still wins.
        implementation("com.google.guava:guava:33.7.2-android") {
            because("GHSA-xxph-c9ww-hj94")
        }
    }

    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.1.5")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.5.1")
}