plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.capable.vibe_hub"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.capable.vibe_hub"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("releaseFromEnv") {
            val envPath = System.getenv("VIBE_KEYSTORE_PATH")
            if (!envPath.isNullOrBlank()) {
                storeFile = file(envPath)
                storePassword = System.getenv("VIBE_KEYSTORE_PASS") ?: "android"
                keyAlias = System.getenv("VIBE_KEY_ALIAS") ?: "androiddebugkey"
                keyPassword = System.getenv("VIBE_KEY_PASS") ?: "android"
            }
        }
    }

    buildTypes {
        release {
            val envPath = System.getenv("VIBE_KEYSTORE_PATH")
            signingConfig = if (!envPath.isNullOrBlank()) {
                signingConfigs.getByName("releaseFromEnv")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}
