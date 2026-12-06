plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing is driven by environment variables only. Nothing about the key
// is stored in this repository: no path, no alias, no password.
//   LAMMA_KEYSTORE_PATH   absolute path to the .jks/.keystore file
//   LAMMA_STORE_PASSWORD  keystore password
//   LAMMA_KEY_ALIAS       key alias inside the keystore
//   LAMMA_KEY_PASSWORD    key password
// A release build with any of them missing fails here, by name, instead of
// producing an unsigned or debug-signed APK. Values are never printed.
val releaseKeystorePath: String? = System.getenv("LAMMA_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }
val releaseStorePassword: String? = System.getenv("LAMMA_STORE_PASSWORD")?.takeIf { it.isNotBlank() }
val releaseKeyAlias: String? = System.getenv("LAMMA_KEY_ALIAS")?.takeIf { it.isNotBlank() }
val releaseKeyPassword: String? = System.getenv("LAMMA_KEY_PASSWORD")?.takeIf { it.isNotBlank() }

val missingSigningVariables: List<String> = listOfNotNull(
    "LAMMA_KEYSTORE_PATH" to releaseKeystorePath,
    "LAMMA_STORE_PASSWORD" to releaseStorePassword,
    "LAMMA_KEY_ALIAS" to releaseKeyAlias,
    "LAMMA_KEY_PASSWORD" to releaseKeyPassword,
).filter { it.second == null }.map { it.first }

val releaseSigningReady: Boolean = missingSigningVariables.isEmpty()

if (!releaseSigningReady) {
    val wantsRelease = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
    if (wantsRelease) {
        throw GradleException(
            "Release signing is not configured. Missing environment variable(s): " +
                missingSigningVariables.joinToString(", ") +
                ". Refusing to build a release APK that would be unsigned or signed with the debug key.",
        )
    }
    logger.lifecycle(
        "Release signing is not configured (" + missingSigningVariables.joinToString(", ") +
            " unset). Release builds will fail; debug builds are unaffected.",
    )
}

android {
    namespace = "com.ahmed.lamma"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.ahmed.lamma"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningReady) {
            create("release") {
                storeFile = file(releaseKeystorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Only a release signing config may sign a release build. There is no
            // debug fallback here on purpose.
            if (releaseSigningReady) {
                signingConfig = signingConfigs.getByName("release")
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
