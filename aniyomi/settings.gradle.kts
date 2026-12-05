pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven("https://jitpack.io") {
            content { includeModule("com.github.aniyomiorg", "extensions-lib") }
        }
    }
}

rootProject.name = "AnimeTVExtensions"
