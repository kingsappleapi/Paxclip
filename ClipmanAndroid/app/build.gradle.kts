plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val sharedBuildInfo = file("../../src/BuildInfo.cs").readText()
val sharedBuildStamp = Regex("BuildStampUtcMs\\s*=\\s*(\\d+)L")
    .find(sharedBuildInfo)
    ?.groupValues
    ?.get(1)
    ?: error("Could not read the shared Clipman build stamp.")

android {
    namespace = "me.onj.clipman"
    compileSdk = 35

    defaultConfig {
        applicationId = "app.clipvault"
        minSdk = 26
        targetSdk = 35
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        versionCode = 35
        versionName = "3.1.7"
        buildConfigField("String", "CLIPMAN_BUILD_STAMP_UTC_MS", "\"$sharedBuildStamp\"")
    }

    val releaseStoreFile = (project.findProperty("CLIPMAN_RELEASE_STORE_FILE") as String?)
        ?: System.getenv("CLIPMAN_RELEASE_STORE_FILE")
    val releaseStorePassword = (project.findProperty("CLIPMAN_RELEASE_STORE_PASSWORD") as String?)
        ?: System.getenv("CLIPMAN_RELEASE_STORE_PASSWORD")
    val releaseKeyAlias = (project.findProperty("CLIPMAN_RELEASE_KEY_ALIAS") as String?)
        ?: System.getenv("CLIPMAN_RELEASE_KEY_ALIAS")
    val releaseKeyPassword = (project.findProperty("CLIPMAN_RELEASE_KEY_PASSWORD") as String?)
        ?: System.getenv("CLIPMAN_RELEASE_KEY_PASSWORD")
    val hasReleaseSigning = listOf(
        releaseStoreFile,
        releaseStorePassword,
        releaseKeyAlias,
        releaseKeyPassword
    ).all { !it.isNullOrBlank() }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        getByName("debug") {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
        }
        getByName("release") {
            // Never fall back to the debug signing key for release builds.
            // Configure CLIPMAN_RELEASE_STORE_FILE / STORE_PASSWORD / KEY_ALIAS / KEY_PASSWORD
            // via Gradle properties or environment variables to sign release artifacts.
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        jniLibs.keepDebugSymbols += "**/libandroidx.graphics.path.so"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.activity:activity-compose:1.10.0")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.documentfile:documentfile:1.0.1")
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")

    testImplementation("junit:junit:4.13.2")

    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")

    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}

// The file-transfer unit tests read the shared vectors in tools/file-transfer-vectors, which is the
// single source of truth for every client. The tests take the repository root from this variable so a
// plain `./gradlew test` works without a per-agent setup.
tasks.withType<Test>().configureEach {
    environment("CLIPMAN_REPO_ROOT", rootProject.projectDir.parentFile.absolutePath)
    // English assertions stay deterministic on machines whose default locale is Chinese.
    systemProperty("user.language", "en")
    systemProperty("user.country", "US")
}
