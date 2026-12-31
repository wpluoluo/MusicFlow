import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing lives outside the repository: app/android/key.properties
// points at the keystore and carries its passwords, and both files are
// gitignored. Every published APK must be signed with this one key, otherwise
// installed users can only move to a new build by uninstalling and losing
// their data.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
} else {
    throw GradleException(
        "缺少发布签名配置 app/android/key.properties（storeFile / storePassword / keyAlias / keyPassword）。" +
            "没有固定签名就无法覆盖安装更新，请先按 docs/RELEASE.md 配置。"
    )
}

android {
    namespace = "com.musicflow.musicflow_app"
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
        applicationId = "com.musicflow.musicflow_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs {
            // Required so the Go engine is written out to nativeLibraryDir:
            // Android will not execute a library that only exists inside the APK.
            useLegacyPackaging = true
        }
    }

    signingConfigs {
        create("release") {
            storeFile = file(keystoreProperties.getProperty("storeFile"))
            storePassword = keystoreProperties.getProperty("storePassword")
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

dependencies {
    // On-device streaming ASR runtime (single self-contained JNI library, ARM ABIs only).
    implementation(files("libs/sherpa-onnx-static-link-onnxruntime-2.0.1.aar"))
    // Pure-Java tar.bz2 reader for extracting the offline model archive once.
    implementation("org.apache.commons:commons-compress:1.27.1")
}

flutter {
    source = "../.."
}
