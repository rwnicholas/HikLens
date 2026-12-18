plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val resolvedVersionName = (
    System.getenv("VERSION_NAME")
        ?: project.findProperty("flutter.versionName")?.toString()
        ?: flutter.versionName
    )
    .trim()
    .removePrefix("v")
    .removePrefix("V")
    .ifBlank { "1.0.0" }

val resolvedVersionCode = (
    System.getenv("VERSION_CODE")?.toIntOrNull()
        ?: project.findProperty("flutter.versionCode")?.toString()?.toIntOrNull()
    ) ?: run {
    val parts = resolvedVersionName
        .substringBefore('-')
        .substringBefore('+')
        .split('.')
        .mapNotNull { it.toIntOrNull() }
    val major = parts.getOrElse(0) { 1 }
    val minor = parts.getOrElse(1) { 0 }
    val patch = parts.getOrElse(2) { 0 }
    ((major * 10_000) + (minor * 100) + patch).coerceAtLeast(1)
}

val keystorePath = System.getenv("KEYSTORE_FILE")?.trim()?.takeIf { it.isNotEmpty() }
val hasReleaseSigning = keystorePath != null && file(keystorePath).isFile

android {
    namespace = "io.github.rwnicholas.hiklens"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.rwnicholas.hiklens"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = resolvedVersionCode
        versionName = resolvedVersionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(keystorePath!!)
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                keyAlias = System.getenv("KEY_ALIAS")
                keyPassword = System.getenv("KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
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

flutter {
    source = "../.."
}
