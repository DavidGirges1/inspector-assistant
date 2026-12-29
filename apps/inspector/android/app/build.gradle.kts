import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keyProperties = Properties()
val keyPropertiesFile = rootProject.file("key.properties")
if (keyPropertiesFile.isFile) {
    FileInputStream(keyPropertiesFile).use { keyProperties.load(it) }
}

fun signingValue(propKey: String, envKey: String): String? =
    (keyProperties.getProperty(propKey) ?: System.getenv(envKey))?.trim()?.takeIf { it.isNotEmpty() }

val releaseStoreFile = signingValue("storeFile", "INSPECTOR_KEYSTORE_PATH")
val releaseStorePassword = signingValue("storePassword", "INSPECTOR_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "INSPECTOR_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "INSPECTOR_KEY_PASSWORD")
val hasReleaseSigning =
    releaseStoreFile != null &&
    file(releaseStoreFile).isFile &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null

val isReleaseBuildRequested = gradle.startParameter.taskNames.any { name ->
    val lower = name.lowercase()
    lower.contains("release") || lower.contains("bundlerelease") || lower.contains("assemblerelease")
}
if (isReleaseBuildRequested && !hasReleaseSigning) {
    throw GradleException(
        "Release signing configuration is required. Provide android/key.properties or set " +
            "INSPECTOR_KEYSTORE_PATH, INSPECTOR_KEYSTORE_PASSWORD, INSPECTOR_KEY_ALIAS, and " +
            "INSPECTOR_KEY_PASSWORD. Debug signing is forbidden for release builds."
    )
}

android {
    namespace = "com.inspectorassistant.inspector_assistant"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.inspectorassistant.inspector_assistant"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("play") {
            dimension = "distribution"
            buildConfigField("String", "DISTRIBUTION_CHANNEL", "\"play\"")
        }
        create("private") {
            dimension = "distribution"
            buildConfigField("String", "DISTRIBUTION_CHANNEL", "\"private\"")
        }
    }

    signingConfigs {
        create("release") {
            if (hasReleaseSigning) {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Never fall back to debug keys for release artifacts.
            signingConfig = if (hasReleaseSigning) signingConfigs.getByName("release") else null
            isMinifyEnabled = false
            isShrinkResources = false
        }
        debug {
            // Debug builds keep default debug signing for local development.
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Google Play In-App Updates are compiled ONLY into the Play flavor.
    "playImplementation"("com.google.android.play:app-update:2.1.0")
    "playImplementation"("com.google.android.play:app-update-ktx:2.1.0")
}

flutter {
    source = "../.."
}
