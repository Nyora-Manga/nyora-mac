import java.io.File as JFile
import java.util.zip.ZipFile

plugins {
    kotlin("multiplatform")
    kotlin("plugin.serialization")
    id("app.cash.sqldelight") version "2.1.0"
}

// The macOS helper compiles the data-driven shared engine directly, keeping the
// catalogue and generic source runtime pinned together in this checkout.
val dataDrivenRoot = rootProject.projectDir.resolve("../nyora-shared-datadriven")
val sharedSrc = dataDrivenRoot.resolve("src").path

// Ship the pinned catalogue with the helper so the app works without fetching a
// source list on first launch.
val dataDrivenResDir = layout.buildDirectory.dir("generated/datadriven-res")

val bundleDataDrivenCatalogue = tasks.register<Copy>("bundleDataDrivenCatalogue") {
    from(
        dataDrivenRoot.resolve("data/catalogue.json"),
        dataDrivenRoot.resolve("data/blocked-sources.json"),
    )
    into(dataDrivenResDir.map { it.dir("nyora") })
}

tasks.matching { it.name == "jvmProcessResources" }.configureEach {
    dependsOn(bundleDataDrivenCatalogue)
}

sqldelight {
    databases {
        create("NyoraDatabase") {
            packageName.set("com.nyora.hasan72341.shared.db")
            srcDirs.from(file("$sharedSrc/commonMain/sqldelight"))
        }
    }
}

kotlin {
    jvmToolchain(17)

    jvm()

    // macOS native XCFramework targets are only valid on a macOS host.
    // On Linux/Windows we skip them so the JVM-only build path works unchanged.
    val isMacOS = System.getProperty("os.name").lowercase().contains("mac")
    if (isMacOS) {
        val xcframeworkName = "NyoraShared"
        listOf(
            macosX64(),
            macosArm64(),
        ).forEach { target ->
            target.binaries.framework {
                baseName = xcframeworkName
                isStatic = true
            }
        }
    }

    sourceSets {
        val commonMain by getting {
            kotlin.srcDirs("$sharedSrc/commonMain/kotlin")
            resources.srcDirs("$sharedSrc/commonMain/resources")
            dependencies {
                implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
                implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
                // Mihon-compatible .tachibk backups are protobuf-encoded.
                implementation("org.jetbrains.kotlinx:kotlinx-serialization-protobuf:1.9.0")
                implementation("org.jetbrains.kotlinx:kotlinx-datetime:0.6.1")
                implementation("app.cash.sqldelight:runtime:2.1.0")
                implementation("app.cash.sqldelight:coroutines-extensions:2.1.0")
            }
        }
        val jvmMain by getting {
            kotlin.srcDirs(
                "$sharedSrc/jvmMain/kotlin",
                dataDrivenRoot.resolve("data/engine"),
                dataDrivenRoot.resolve("data/src/main/kotlin"),
            )
            resources.srcDirs("$sharedSrc/jvmMain/resources", dataDrivenResDir)
            dependencies {
                implementation("org.jetbrains.kotlinx:kotlinx-coroutines-swing:1.10.2")
                // GraalVM dropped — JS evaluation stubbed in KotatsuLoaderContext to keep
                // the hosted helper small (<500 MB) and fast to start.
                implementation("app.cash.sqldelight:sqlite-driver:2.1.0")
                // OkHttp 5 — version aligned with kotatsu-parsers-redo (which targets OkHttp 5).
                implementation("com.squareup.okhttp3:okhttp:5.1.0")
                implementation("com.squareup.okhttp3:okhttp-dnsoverhttps:5.1.0")
                implementation("org.jsoup:jsoup:1.21.2")
                // Native Kotatsu parsers (kotatsu-parsers-redo) — the in-process parser engine.
                // NOTE: unlike Android (which has org.json built into the platform), the desktop
                // JVM does not, so org.json must be pulled in (do NOT exclude it here).
                implementation("com.github.clquwu:kotatsu-parsers-redo:59c033ecfd")
                // org.json reaches the runtime classpath transitively via kotatsu-parsers-redo,
                // but as one of that library's `implementation` deps it never lands on OUR compile
                // classpath — and our own code imports org.json directly. Version pinned to what
                // the parsers already resolve, so runtime stays single-version.
                implementation("org.json:json:20240303")
            }
        }
        if (isMacOS) {
            // The default hierarchy template (Kotlin 2.x) auto-creates macosMain as
            // an intermediate set between commonMain and macosArm64Main / macosX64Main.
            getByName("macosArm64Main").kotlin.srcDir("$sharedSrc/macosMain/kotlin")
            getByName("macosX64Main").kotlin.srcDir("$sharedSrc/macosMain/kotlin")
            // SQLDelight's native-driver gets attached to each leaf target so we
            // don't need to look up the intermediate set name.
            val nativeDriver = "app.cash.sqldelight:native-driver:2.1.0"
            getByName("macosArm64Main").dependencies { implementation(nativeDriver) }
            getByName("macosX64Main").dependencies { implementation(nativeDriver) }
        }
    }
}

// `gradle :shared:run` launches the JVM helper sidecar that the SwiftUI app talks to.
tasks.register<JavaExec>("run") {
    group = "application"
    description = "Run the Nyora JVM helper sidecar (HelperMain)."
    val jvmMain = kotlin.targets.getByName("jvm").compilations.getByName("main")
    dependsOn(jvmMain.compileTaskProvider)
    classpath = files(jvmMain.output.allOutputs, jvmMain.runtimeDependencyFiles)
    mainClass.set("com.nyora.hasan72341.shared.HelperMain")
    standardInput = System.`in`
    project.findProperty("nyoraHelperPortFile")?.toString()?.let { portFile ->
        systemProperty("nyora.helper.port-file", portFile)
    }
}

// One-shot parser audit: probes every Nyora parser source and reports which
// ones return data, fail with network errors, need WebView, etc.
//
//   gradle :shared:auditParsers
//   gradle :shared:auditParsers -PauditLimit=30
//
tasks.register<JavaExec>("auditParsers") {
    group = "verification"
    description = "Probe every Nyora parser source for whether it currently works."
    val jvmMain = kotlin.targets.getByName("jvm").compilations.getByName("main")
    dependsOn(jvmMain.compileTaskProvider)
    classpath = files(jvmMain.output.allOutputs, jvmMain.runtimeDependencyFiles)
    mainClass.set("com.nyora.hasan72341.shared.parser.ParserAuditMain")
    project.findProperty("auditLimit")?.toString()?.let { args("--limit=$it") }
    args("--out=${layout.buildDirectory.file("parser-audit.tsv").get().asFile.absolutePath}")
}

// `gradle :shared:helperJar` produces build/libs/nyora-helper.jar — a single-file
// runnable JAR containing HelperMain plus GraalVM JS and all runtime deps.
// The SwiftUI app launches it via `java -jar`.
//
// META-INF/services/ files need merging (not exclusion) so service-loader
// discovery still works after shading. Truffle's polyglot relies on this for
// GraalJS language registration. We pre-merge them into build/merged-services
// and exclude them from the dep zip-trees.

val mergedServicesDir = layout.buildDirectory.dir("merged-services").map { it.asFile }

tasks.register("mergeServiceFiles") {
    group = "build"
    description = "Concatenate META-INF/services entries from all helper runtime deps."
    val jvmMain = kotlin.targets.getByName("jvm").compilations.getByName("main")
    val runtimeFiles = jvmMain.runtimeDependencyFiles
    inputs.files(runtimeFiles)
    outputs.dir(mergedServicesDir)
    doLast {
        val outDir = mergedServicesDir.get()
        outDir.deleteRecursively()
        val servicesOut = JFile(outDir, "META-INF/services").apply { mkdirs() }
        val accum = mutableMapOf<String, StringBuilder>()
        runtimeFiles!!.filter { it.isFile && it.name.endsWith(".jar") }.forEach { jar ->
            ZipFile(jar).use { zf ->
                val entries = zf.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    if (!entry.isDirectory &&
                        entry.name.startsWith("META-INF/services/") &&
                        entry.name.length > "META-INF/services/".length
                    ) {
                        val key = entry.name.removePrefix("META-INF/services/")
                        val text = zf.getInputStream(entry).bufferedReader().readText()
                        accum.getOrPut(key) { StringBuilder() }.append(text).append('\n')
                    }
                }
            }
        }
        accum.forEach { (name, content) ->
            JFile(servicesOut, name).writeText(content.toString())
        }
        println("Merged ${accum.size} META-INF/services files into $outDir")
    }
}

tasks.register<Jar>("helperJar") {
    group = "build"
    description = "Build a fat JAR for the Nyora JVM helper sidecar."
    archiveBaseName.set("nyora-helper")
    archiveVersion.set("")
    archiveClassifier.set("")
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE

    manifest {
        attributes(
            "Main-Class" to "com.nyora.hasan72341.shared.HelperMain",
            "Multi-Release" to "true",
        )
    }

    val jvmMain = kotlin.targets.getByName("jvm").compilations.getByName("main")
    dependsOn(jvmMain.compileTaskProvider)
    dependsOn("jvmProcessResources")
    dependsOn("mergeServiceFiles")

    from(jvmMain.output.allOutputs)
    from(mergedServicesDir)
    from(provider {
        jvmMain.runtimeDependencyFiles!!.filter { it.isDirectory || it.name.endsWith(".jar") }
            .map { file -> if (file.isDirectory) file else zipTree(file) }
    }) {
        exclude(
            "META-INF/*.SF",
            "META-INF/*.DSA",
            "META-INF/*.RSA",
            "META-INF/*.EC",
            "META-INF/MANIFEST.MF",
            "META-INF/LICENSE",
            "META-INF/LICENSE.txt",
            "META-INF/NOTICE",
            "META-INF/NOTICE.txt",
            "META-INF/services/**",   // ← merged separately, see mergeServiceFiles
            "module-info.class",
        )
    }
}
