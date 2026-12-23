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

    // The icons, which the Linux app has too: client/icons.
    sourceSets["main"].assets.srcDir("../../icons")

    buildFeatures {
        compose = true
        resValues = true
    }
}

/** Builds the Rust core. Cargo knows itself what is out of date, so it is always asked. */
abstract class CargoBuild @Inject constructor(private val exec: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val workspace: DirectoryProperty

    /** Of the NDK's compilers. */
    @get:Internal
    abstract val compilers: DirectoryProperty

    /** Android's name of each processor, by the name Rust has for it. */
    @get:Input
    abstract val processors: MapProperty<String, String>

    @get:OutputDirectory
    abstract val libraries: DirectoryProperty

    @TaskAction
    fun build() {
        val suffix = if (System.getProperty("os.name").startsWith("Windows")) ".cmd" else ""
        for ((processor, abi) in processors.get()) {
            val target = "$processor-linux-android"
            val linker = compilers.file("${target}26-clang$suffix").get().asFile
            exec.exec {
                workingDir = workspace.get().asFile
                environment("CARGO_TARGET_${processor.uppercase()}_LINUX_ANDROID_LINKER", linker.path)
                commandLine("cargo", "build", "--release", "-p", "agentterm-android", "--target", target)
            }
            val built = workspace.file("target/$target/release/libagentterm.so").get().asFile
            built.copyTo(libraries.file("$abi/libagentterm.so").get().asFile, overwrite = true)
        }
    }
}

val hostTag = when {
    System.getProperty("os.name").startsWith("Windows") -> "windows-x86_64"
    System.getProperty("os.name").startsWith("Mac") -> "darwin-x86_64"
    else -> "linux-x86_64"
}
val root: Directory = rootProject.layout.projectDirectory.dir("../..")

androidComponents {
    onVariants { variant ->
        val isForEmulator = variant.buildType == "debug" &&
            root.file(".native/ghostty-vt-android/x86_64/libghostty-vt.a").asFile.exists()
        val name = variant.name.replaceFirstChar { it.uppercase() }
        val cargoBuild = tasks.register<CargoBuild>("cargoBuild$name") {
            workspace.set(root)
            compilers.set(sdkComponents.ndkDirectory.map { it.dir("toolchains/llvm/prebuilt/$hostTag/bin") })
            processors.put("aarch64", "arm64-v8a")
            // For the emulator of a PC, when its library was built.
            if (isForEmulator) processors.put("x86_64", "x86_64")
            outputs.upToDateWhen { false }
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(cargoBuild, CargoBuild::libraries)
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.09.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("com.google.android.gms:play-services-code-scanner:16.1.0")
}
