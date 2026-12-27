import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Never inherit the historical Android key.properties or a CI test key.
fun externalFile(path: String): File {
    val file = File(path)
    require(file.isAbsolute && file.isFile &&
        !file.canonicalFile.toPath().startsWith(rootDir.parentFile.canonicalFile.toPath())) {
        "Hiraukan production signing requires private files outside the checkout."
    }
    return file.canonicalFile
}

val production = providers.environmentVariable("HIRAUKAN_PROD_SIGNING_FILE").orNull?.let { path ->
    val props = Properties()
    externalFile(path).inputStream().use { props.load(it) }
    fun field(name: String) = requireNotNull(props.getProperty(name)?.takeIf { it.isNotBlank() }) {
        "Missing Hiraukan production signing field: $name"
    }
    val store = KeyStore.getInstance(externalFile(field("storeFile")), field("storePassword").toCharArray())
    val alias = field("keyAlias")
    field("keyPassword")
    require(store.isKeyEntry(alias))
    val cert = store.getCertificate(alias) as X509Certificate
    val fingerprint = MessageDigest.getInstance("SHA-256").digest(cert.encoded)
        .joinToString("") { "%02x".format(it) }
    require(fingerprint == field("certificateSha256").lowercase() &&
        fingerprint != "c078bbb5af0d981625e1f05b52e0618c1111002c4ff2b2f11dc08a7bab702505" &&
        fingerprint != "b49fcc1a879b7dab15f223f7431dfbee447dbe268d1578fc549340c430ddc87f" &&
        !cert.subjectX500Principal.name.contains("CN=Android Debug", ignoreCase = true)) {
        "Invalid Hiraukan production signing certificate."
    }
    props
}

androidComponents {
    beforeVariants(selector().withFlavor("distribution" to "prod").withBuildType("release")) {
        it.enable = production != null
    }
}

android {
    // Only the userspace backend is used. Do not ship the root CLI tools.
    packaging.jniLibs.excludes += setOf("**/libwg.so", "**/libwg-quick.so")
    // Keep the Kotlin/Java namespace stable for now so native channel classes do not need to move.
    // Android install identity is controlled by applicationId below.
    namespace = "com.meteor.kikoeruflutter"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // Hiraukan owns a distinct Android identity instead of reusing KikoFlu's package.
        applicationId = "com.noirero.hiraukan"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        manifestPlaceholders["appLabel"] = "Hiraukan"
    }

    signingConfigs {
        create("hiraukanBeta") {
            storeFile = rootProject.file("hiraukan-beta-key.jks")
            storePassword = "hiraukan-test-only-2026"
            keyAlias = "hiraukan-test"
            keyPassword = "hiraukan-test-only-2026"
        }
        production?.let { props ->
            create("hiraukanProduction") {
                storeFile = externalFile(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            }
        }
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("beta") {
            dimension = "distribution"
            applicationIdSuffix = ".beta"
            versionNameSuffix = "-beta"
            manifestPlaceholders["appLabel"] = "Hiraukan Beta"
            signingConfig = signingConfigs.getByName("hiraukanBeta")
        }
        create("prod") {
            dimension = "distribution"
            manifestPlaceholders["appLabel"] = "Hiraukan"
            signingConfig = signingConfigs.findByName("hiraukanProduction")
        }
    }

    buildTypes {
        release {
            // Signing is selected by flavor. Beta uses a stable beta-only key;
            // prod is signed only when the permanent release key is provided.
        }
        debug {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

// just_audio 0.9.44 is compiled against Media3 1.4.1. Keep all Media3
// artifacts aligned on 1.6.1, which contains the 32-bit FLAC extractor fix,
// while retaining Android's native AudioTrack playback backend.
dependencies {
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("me.zhanghai.android.libarchive:library:1.1.6")
    androidTestImplementation("androidx.test:runner:1.6.2")
    implementation("com.wireguard.android:tunnel:1.0.20260102")
    // flutter_local_notifications 10+ requires core library desugaring on
    // Android even when scheduled notifications are not used.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")

    // local_auth's biometric prompt requires an AppCompat-compatible Activity
    // theme. Declare it explicitly instead of relying on a transitive AndroidX
    // dependency so the theme resources stay deterministic across plugin updates.
    implementation("androidx.appcompat:appcompat:1.8.0")


    val media3Version = "1.6.1"
    implementation("androidx.media3:media3-exoplayer:$media3Version")
    implementation("androidx.media3:media3-exoplayer-dash:$media3Version")
    implementation("androidx.media3:media3-exoplayer-hls:$media3Version")
    implementation("androidx.media3:media3-exoplayer-smoothstreaming:$media3Version")
}
