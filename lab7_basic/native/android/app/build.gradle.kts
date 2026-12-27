plugins {
    id("com.android.application") version "9.3.1"
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.20"
}
android {
    namespace="cn.lab7.nativevoice"
    compileSdk=36
    defaultConfig { minSdk=26; targetSdk=36; versionCode=1; versionName="1.0" }
    buildFeatures { compose=true }
}
dependencies {
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3:1.3.2")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}
