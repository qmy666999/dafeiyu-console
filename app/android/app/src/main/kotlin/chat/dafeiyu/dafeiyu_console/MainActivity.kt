package chat.dafeiyu.dafeiyu_console

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 应用内更新最后一步：把缓存里的 APK 交给系统安装器。
 *
 * 用自己声明的 FileProvider（authority = ${applicationId}.fileprovider），
 * 不去猜第三方插件的 authority，免得安装时弹“应用未安装”。
 */
class MainActivity : FlutterActivity() {

    private val channelName = "chat.dafeiyu.console/installer"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "install" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("bad_args", "没给 APK 路径", null)
                            return@setMethodCallHandler
                        }
                        try {
                            installApk(path)
                            result.success("started")
                        } catch (e: ActivityNotFoundException) {
                            result.error("no_installer", "系统里没有能装 APK 的应用", e.message)
                        } catch (e: Exception) {
                            result.error("no_permission", e.message ?: "系统不让装", null)
                        }
                    }
                    "openInstallSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                                .setData(Uri.parse("package:$packageName"))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success("opened")
                        } catch (e: Exception) {
                            result.error("no_settings", e.message ?: "打不开设置页", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun installApk(path: String) {
        val apk = File(path)
        if (!apk.exists()) throw IllegalStateException("APK 不见了：$path")

        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apk)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        startActivity(intent)
    }
}
