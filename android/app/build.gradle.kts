import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
  alias(libs.plugins.android.application)
  alias(libs.plugins.kotlin.android)
  alias(libs.plugins.compose.compiler)
}

val resolvedVersionName = providers.environmentVariable("VERSION_NAME")
  .orNull
  ?.trim()
  ?.removePrefix("v")
  ?.removePrefix("V")
  ?.takeIf { it.isNotEmpty() }
  ?: "1.0.0"

val semverParts = resolvedVersionName
  .substringBefore('-')
  .substringBefore('+')
  .split('.')
val resolvedVersionCode = (
  (semverParts.getOrNull(0)?.toIntOrNull() ?: 1) * 10_000 +
    (semverParts.getOrNull(1)?.toIntOrNull() ?: 0) * 100 +
    (semverParts.getOrNull(2)?.toIntOrNull() ?: 0)
  ).coerceAtLeast(1)

val keystorePath = providers.environmentVariable("KEYSTORE_FILE")
  .orNull
  ?.trim()
  ?.takeIf { it.isNotEmpty() }
val hasReleaseSigning = keystorePath != null && file(keystorePath).isFile

android {
  namespace = "io.github.rwnicholas.hiklens"
  compileSdk = 35

  defaultConfig {
    applicationId = "io.github.rwnicholas.hiklens"
    minSdk = 26
    targetSdk = 35
    versionCode = resolvedVersionCode
    versionName = resolvedVersionName
  }

  signingConfigs {
    if (hasReleaseSigning) {
      create("release") {
        storeFile = file(keystorePath!!)
        storePassword = providers.environmentVariable("KEYSTORE_PASSWORD").orNull
        keyAlias = providers.environmentVariable("KEY_ALIAS").orNull
        keyPassword = providers.environmentVariable("KEY_PASSWORD").orNull
      }
    }
  }

  buildTypes {
    release {
      isMinifyEnabled = false
      signingConfig = if (hasReleaseSigning) {
        signingConfigs.getByName("release")
      } else {
        signingConfigs.getByName("debug")
      }
      proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
    }
  }

  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
  }

  buildFeatures {
    compose = true
    aidl = false
    buildConfig = false
    shaders = false
  }

  packaging {
    resources {
      excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
  }
}

kotlin {
  compilerOptions {
    jvmTarget.set(JvmTarget.JVM_17)
  }
}

dependencies {
  val composeBom = platform(libs.androidx.compose.bom)
  implementation(composeBom)

  implementation(libs.androidx.core.ktx)
  implementation(libs.androidx.lifecycle.runtime.ktx)
  implementation(libs.androidx.activity.compose)
  implementation(libs.androidx.lifecycle.runtime.compose)
  implementation(libs.androidx.lifecycle.viewmodel.compose)

  implementation(libs.androidx.compose.ui)
  implementation(libs.androidx.compose.ui.tooling.preview)
  implementation(libs.androidx.compose.material3)
  implementation(libs.androidx.compose.material.icons)
  debugImplementation(libs.androidx.compose.ui.tooling)

  // Networking (HTTP Fast Digest snapshots + AlertStream)
  implementation(libs.okhttp)

  // Native Hardware-Accelerated RTSP (Media3 ExoPlayer)
  implementation(libs.media3.exoplayer)
  implementation(libs.media3.exoplayer.rtsp)
  implementation(libs.media3.ui)

  testImplementation(libs.junit)
  testImplementation(libs.kotlinx.coroutines.test)
}
