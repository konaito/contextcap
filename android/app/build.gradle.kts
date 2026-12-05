plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "app.imichat.contextcap"
    compileSdk = 37

    defaultConfig {
        applicationId = "app.imichat.contextcap"
        minSdk = 33

        // ML Kit の bundled モデルはネイティブライブラリを ABI ごとに持つ。
        // 4 ABI 全部入れると release APK が 44.4MB（うち 39MB が lib/）になるので、
        // 実機とこのプロジェクトで使うエミュレータ（sdk_gphone64_arm64）に合わせて arm64 に絞る。
        // x86_64 のエミュレータで動かす必要が出たら "x86_64" を足す（+11MB）。
        ndk { abiFilters += "arm64-v8a" }
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
    }

    // 署名は ~/.android/debug.keystore に頼らず、リポジトリ外の固定の鍵で行う。
    // debug.keystore は無いと AGP が黙って作り直すので、作り直されると端末の版に上書きできず
    // （INSTALL_FAILED_UPDATE_INCOMPATIBLE）、アンインストールすると端末内の撮影データが消える。
    // 2026-11-07 に実際に起き、データを退避してから入れ直した。
    // 鍵の中身は debug 鍵と同じ形式（パスワード android、別名 androiddebugkey）。
    // 置き場所は -Pcontextcap.keystore=<path> で変えられる。
    // 鍵が無い Mac では debug 鍵に戻し、警告を出す。
    val stableKeystore = file(
        providers.gradleProperty("contextcap.keystore").orNull
            ?: "${System.getProperty("user.home")}/.android-keystores/contextcap-debug.keystore",
    )
    signingConfigs {
        create("stable") {
            storeFile = stableKeystore
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }
    val signing = if (stableKeystore.isFile) {
        signingConfigs.getByName("stable")
    } else {
        logger.warn(
            "ContextCap: $stableKeystore が無いので ~/.android/debug.keystore で署名する。" +
                "端末の版と鍵が違うと上書きインストールできない",
        )
        signingConfigs.getByName("debug")
    }

    // 個人用の道具なので release も同じ鍵で署名する。
    // これで R8 を通した APK をそのまま実機で確認・運用できる。
    buildTypes {
        debug {
            signingConfig = signing
        }
        release {
            signingConfig = signing
            // Compose は未使用コードが大量に入るため R8 を必ず通す。
            // 切ったままだと APK が 23MB になる（実測）。
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    buildFeatures {
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        jvmToolchain(17)
    }
}

dependencies {
    // UI は Compose + Material 3 Expressive。
    // 撮影パス（CaptureService / Compactor / CaptureFile / StatsStore / CaptureBrowser /
    // CaptureThumbnail）はこれらに一切依存しない。
    val composeBom = platform("androidx.compose:compose-bom:2026.08.00")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3:1.5.0-alpha26")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.activity:activity-compose:1.13.0")
    // 推移的に入っているが、KTX 拡張に直接依存するので明示する
    implementation("androidx.core:core-ktx:1.19.0")
    debugImplementation("androidx.compose.ui:ui-tooling")

    // OCR は ML Kit の日本語モデルを **bundled** で入れる。
    // play-services-mlkit-* (unbundled) は初回にモデルをネットワーク取得し Play Services を
    // 必須にするので、「外部への送信なし・すべてローカル」という前提と噛み合わない。
    // 代償として APK が数 MB 増える（release で R8 を通した実測値は README に書く）。
    implementation("com.google.mlkit:text-recognition-japanese:16.0.1")

    // AGP 9 の built-in Kotlin では kotlin("test") にバージョンが付かず解決に失敗するので、
    // AGP が内蔵する KGP と同じバージョン (2.2.10) を明示する。
    // kotlin-test だけでは kotlin.test.Test が解決できない（JUnit バックエンドが要る）ため
    // kotlin-test-junit も入れる。
    testImplementation("org.jetbrains.kotlin:kotlin-test-junit:2.2.10")
    // 過去の不具合を property test（入力を生成して性質を確かめる試験）にする。
    // ランナーは入れず、JUnit4 の @Test の中で runBlocking { checkAll(...) } として使う
    testImplementation("io.kotest:kotest-property:6.2.7")
}
