plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}
import java.util.Properties
import java.io.FileInputStream
        import org.jetbrains.kotlin.gradle.dsl.JvmTarget

android {
            namespace = "com.vartrusdata.vartchat.vartchat"
            compileSdk = 37

            compileOptions {
                sourceCompatibility = JavaVersion.VERSION_11
                targetCompatibility = JavaVersion.VERSION_11
            }



            sourceSets {
                getByName("main") {
                    java.srcDir("src/main/kotlin")
                }
            }

            defaultConfig {
                applicationId = "com.vartrusdata.vartchat.vartchat"
                minSdk = flutter.minSdkVersion
                targetSdk = 37
                versionCode = flutter.versionCode
                versionName = flutter.versionName
            }

            // Загружаем свойства из keystore.properties (находится в корне проекта)
            val keystorePropertiesFile = rootProject.file("key.properties")
            val keystoreProperties = Properties()
            if (keystorePropertiesFile.exists()) {
                keystoreProperties.load(FileInputStream(keystorePropertiesFile))
            }

            signingConfigs {
                create("release") {
                    if (keystorePropertiesFile.exists()) {
                        // Явно указываем тип String?
                        val alias: String? = keystoreProperties.getProperty("keyAlias")
                        val keyPwd: String? = keystoreProperties.getProperty("keyPassword")
                        val storePwd: String? = keystoreProperties.getProperty("storePassword")
                        val storePath: String? = keystoreProperties.getProperty("storeFile")

                        // Проверяем, что ни одно свойство не null и не пусто
                        if (alias.isNullOrBlank() || keyPwd.isNullOrBlank() || storePwd.isNullOrBlank() || storePath.isNullOrBlank()) {
                            throw GradleException("key.properties: одно из свойств (keyAlias, keyPassword, storePassword, storeFile) отсутствует или пусто.")
                        }

                        // Присваиваем (теперь типы совпадают)
                        keyAlias = alias
                        keyPassword = keyPwd
                        storePassword = storePwd
                        storeFile = file(storePath)
                    } else {
                        // Если файла нет — используем debug-ключ (только для тестов, не для релиза)
                        logger.warn("key.properties не найден! Используется отладочная подпись для release-сборки (не для публикации).")
                        keyAlias = "vartchat"
                        keyPassword = "123456"
                        storePassword = "123456"
                        storeFile = file("C:\\Users\\builder\\AndroidStudioProjects\\vartchat\\my-keystore.jks")
                    }
                }
            }

            lint {
                checkReleaseBuilds = false
                abortOnError = false
            }

            buildTypes {
                getByName("release") {

                    signingConfig = signingConfigs.getByName("release")
                }
                getByName("debug") {
                    signingConfig = signingConfigs.getByName("release")
                }
                getByName("profile") {
                    signingConfig = signingConfigs.getByName("release")
                }
            }
        }

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
    }
}

flutter {
    source = "../.."
}

// AGP 9.3+ не разрешает пути в outputFileName, поэтому после сборки
// release-APK копируем его в build/app/outputs/flutter-apk под именем
// vartchat-<versionName>(<versionCode>).apk. Рядом Flutter кладёт
// стандартный app-release.apk, который он ожидает при сборке.
val copyReleaseApkNamed = tasks.register<Copy>("copyReleaseApkNamed") {
    dependsOn("packageRelease")
    val versionName = android.defaultConfig.versionName ?: "app"
    val versionCode = android.defaultConfig.versionCode ?: 0
    from(layout.buildDirectory.dir("outputs/apk/release")) {
        include("app-release.apk")
        rename { "vartchat-${versionName}(${versionCode}).apk" }
    }
    into(layout.buildDirectory.dir("outputs/flutter-apk"))
}

tasks.matching { it.name == "assembleRelease" }.configureEach {
    finalizedBy(copyReleaseApkNamed)
}
