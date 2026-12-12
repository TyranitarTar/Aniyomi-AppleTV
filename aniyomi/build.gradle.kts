plugins {
    id("com.android.application") version "8.2.1"
    id("org.jetbrains.kotlin.android") version "1.8.22"
}

base { archivesName.set("aniyomi") }

android {
    namespace = "animetv.extensions"
    compileSdk = 34
    buildToolsVersion = "34.0.0"

    defaultConfig {
        minSdk = 23
        targetSdk = 34
    }

    flavorDimensions += "source"
    productFlavors {
        create("animeKai") {
            dimension = "source"
            applicationId = "eu.kanade.tachiyomi.animeextension.en.animetvkai"
            versionCode = 4
            versionName = "14.4"
            manifestPlaceholders["extensionName"] = "Aniyomi: AnimeKai (Mizuyomi)"
            manifestPlaceholders["sourceClass"] = "animetv.extensions.AnimeKai"
        }
        create("animeSama") {
            dimension = "source"
            applicationId = "eu.kanade.tachiyomi.animeextension.fr.animetvsama"
            versionCode = 4
            versionName = "14.4"
            manifestPlaceholders["extensionName"] = "Aniyomi: Anime-Sama (Mizuyomi)"
            manifestPlaceholders["sourceClass"] = "animetv.extensions.AnimeSama"
        }
        create("animePahe") {
            dimension = "source"
            applicationId = "eu.kanade.tachiyomi.animeextension.en.animetvpahe"
            versionCode = 4
            versionName = "14.4"
            manifestPlaceholders["extensionName"] = "Aniyomi: AnimePahe (Mizuyomi)"
            manifestPlaceholders["sourceClass"] = "animetv.extensions.AnimePahe"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_1_8
        targetCompatibility = JavaVersion.VERSION_1_8
    }
    kotlinOptions { jvmTarget = "1.8" }
    dependenciesInfo { includeInApk = false }
    sourceSets["main"].resources.srcDir(layout.buildDirectory.dir("generated/extensionNotices"))
}

val copyExtensionNotices by tasks.registering(Sync::class) {
    from("../AppleTV/ThirdPartyLicenses.txt")
    into(layout.buildDirectory.dir("generated/extensionNotices/META-INF"))
    rename { "ANIME_TV_THIRD_PARTY_LICENSES.txt" }
}
tasks.named("preBuild") { dependsOn(copyExtensionNotices) }

dependencies {
    compileOnly("com.github.aniyomiorg:extensions-lib:14")
    compileOnly("org.jsoup:jsoup:1.16.1")
    compileOnly("com.squareup.okhttp3:okhttp:5.0.0-alpha.11")
    compileOnly("io.reactivex:rxjava:1.3.8")
    compileOnly("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.7.1")
    compileOnly(kotlin("stdlib"))
}
