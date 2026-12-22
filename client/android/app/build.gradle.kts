import javax.inject.Inject

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.manhpham.agentterm"
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    defaultConfig {
        applicationId = "com.manhpham.agentterm"
        minSdk = 26
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
        ndk { abiFilters += "arm64-v8a" }
    }

    buildTypes {
        // Beside the released app, with its own links.
        debug {
            applicationIdSuffix = ".dev"
            manifestPlaceholders["linkScheme"] = "agentterm-dev"
            resValue("string", "app_name", "AgentTerm Dev")
        }
        release {
            manifestPlaceholders["linkScheme"] = "agentterm"
            resValue("string", "app_name", "AgentTerm")
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        resValues = true
    }
}

/** Builds the Rust core. Cargo knows itself what is out of date, so it is always asked. */
abstract class CargoBuild @Inject constructor(private val exec: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val workspace: DirectoryProperty

    @get:Internal
    abstract val linker: RegularFileProperty

    @get:OutputDirectory
    abstract val libraries: DirectoryProperty

    @TaskAction
    fun build() {
        val target = "aarch64-linux-android"
        exec.exec {
            workingDir = workspace.get().asFile
            environment("CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER", linker.get().asFile.path)
            commandLine("cargo", "build", "--release", "-p", "agentterm-android", "--target", target)
        }
        val built = workspace.file("target/$target/release/libagentterm.so").get().asFile
        built.copyTo(libraries.file("arm64-v8a/libagentterm.so").get().asFile, overwrite = true)
    }
}

val hostTag = when {
    System.getProperty("os.name").startsWith("Windows") -> "windows-x86_64"
    System.getProperty("os.name").startsWith("Mac") -> "darwin-x86_64"
    else -> "linux-x86_64"
}
val linkerName = "aarch64-linux-android26-clang" + if (hostTag.startsWith("windows")) ".cmd" else ""

val cargoBuild = tasks.register<CargoBuild>("cargoBuild") {
    workspace.set(rootProject.layout.projectDirectory.dir("../.."))
    linker.set(androidComponents.sdkComponents.ndkDirectory.map { it.file("toolchains/llvm/prebuilt/$hostTag/bin/$linkerName") })
    outputs.upToDateWhen { false }
}

androidComponents {
    onVariants { it.sources.jniLibs?.addGeneratedSourceDirectory(cargoBuild, CargoBuild::libraries) }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.09.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("com.google.android.gms:play-services-code-scanner:16.1.0")
}
