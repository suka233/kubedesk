import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val channelPath = providers.environmentVariable("KD_BRAND_FILE").orNull
val (brandApplicationId, brandProductName) = if (channelPath == null) {
    val defaults = Properties().apply { file("../brand.properties").inputStream().use { load(it) } }
    defaults.getProperty("applicationId") to defaults.getProperty("productName")
} else {
    val channelFile = rootProject.layout.projectDirectory.dir("../../..").file(channelPath)
    val entry = Regex("""\s*(application_id|product_name)\s*=\s*(["'])(.+?)\2\s*(?:#.*)?""")
    val channel = providers.fileContents(channelFile).asText.get().lineSequence()
        .mapNotNull { entry.matchEntire(it) }
        .associate { it.groupValues[1] to it.groupValues[3] }
    val applicationId = requireNotNull(channel["application_id"]) { "Missing application_id in KD_BRAND_FILE" }
    val productName = requireNotNull(channel["product_name"]) { "Missing product_name in KD_BRAND_FILE" }
    applicationId to productName
}

// Flutter reads the base64-encoded Dart defines from this Gradle property.
val brandDefines = mapOf("KD_APPLICATION_ID" to brandApplicationId, "KD_PRODUCT_NAME" to brandProductName)
val dartDefines = (findProperty("dart-defines") as String?).orEmpty().split(',').filter { encoded ->
    encoded.isNotEmpty() && Base64.getDecoder().decode(encoded).toString(Charsets.UTF_8)
        .substringBefore('=') !in brandDefines
}
extra["dart-defines"] = (dartDefines + brandDefines.map { (key, value) ->
    Base64.getEncoder().encodeToString("$key=$value".toByteArray(Charsets.UTF_8))
}).joinToString(",")

android {
    namespace = "com.usekube.kubedesk"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = brandApplicationId
        resValue("string", "app_name", "\"$brandProductName\"")
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
    }

    val releaseSigningInputs = listOf(
        "KD_ANDROID_KEYSTORE",
        "KD_ANDROID_KEY_ALIAS",
        "KD_ANDROID_KEYSTORE_PASSWORD",
    ).associateWith { providers.environmentVariable(it) }
    val releaseSigningConfig = if (releaseSigningInputs.values.any { it.isPresent }) {
        val missing = releaseSigningInputs.filterValues { it.orNull.isNullOrEmpty() }.keys
        require(missing.isEmpty()) {
            "Missing Android release signing environment variables: ${missing.joinToString()}"
        }
        signingConfigs.create("release") {
            storeType = "PKCS12"
            storeFile = file(releaseSigningInputs.getValue("KD_ANDROID_KEYSTORE").get())
            keyAlias = releaseSigningInputs.getValue("KD_ANDROID_KEY_ALIAS").get()
            storePassword = releaseSigningInputs.getValue("KD_ANDROID_KEYSTORE_PASSWORD").get()
            keyPassword = storePassword
        }
    } else {
        // Keep `flutter run --release` usable when all signing variables are unset.
        signingConfigs.getByName("debug")
    }

    buildTypes {
        release {
            signingConfig = releaseSigningConfig
            proguardFiles("proguard-rules.pro")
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
