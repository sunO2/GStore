package com.suno2.gstore

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** 系统 APK / XAPK 安装器入口（替代 app_installer 插件）。 */
object AppInstallerChannel {
    private const val TAG = "AppInstallerChannel"
    private const val CHANNEL = "gstore/app_installer"

    fun register(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("ARG", "path required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "APK not found: $path", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !context.packageManager.canRequestPackageInstalls()
                        ) {
                            // Android 8+ 需要用户授予“安装未知应用”权限。
                            val settings = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:${context.packageName}"),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            context.startActivity(settings)
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            context,
                            "${context.packageName}.fileProvider",
                            file,
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        context.startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        Log.e(TAG, "installApk failed", e)
                        result.error("INSTALL_FAILED", e.message, null)
                    }
                }

                "installPackage" -> {
                    installWithBridge(
                        context = context,
                        path = call.argument<String>("path"),
                        requestedSessionId = call.argument<String>("sessionId"),
                        result = result,
                        requireXapk = false,
                    )
                }

                "installXapk" -> {
                    installWithBridge(
                        context = context,
                        path = call.argument<String>("path"),
                        requestedSessionId = call.argument<String>("sessionId"),
                        result = result,
                        requireXapk = true,
                    )
                }

                else -> result.notImplemented()
            }
        }
    }

    /**
     * 统一经 [InstallerBridge] 安装 APK / XAPK：
     * Shizuku → PackageInstaller 会话 → 系统 Intent；`pending` 的终态由
     * install_events 回传，用户取消/签名冲突等失败会立即产生终态事件。
     */
    private fun installWithBridge(
        context: Context,
        path: String?,
        requestedSessionId: String?,
        result: MethodChannel.Result,
        requireXapk: Boolean,
    ) {
        if (path.isNullOrBlank()) {
            result.error("ARG", "path required", null)
            return
        }
        val file = File(path)
        if (!file.isFile) {
            result.error("FILE_NOT_FOUND", "package not found: $path", null)
            return
        }
        val lower = file.name.lowercase()
        if (requireXapk && !lower.endsWith(".xapk")) {
            result.error("ARG", "XAPK file required", null)
            return
        }
        if (!requireXapk && !lower.endsWith(".apk") && !lower.endsWith(".xapk")) {
            result.error("ARG", "APK/XAPK file required", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !context.packageManager.canRequestPackageInstalls()
        ) {
            result.success(
                mapOf(
                    "status" to "denied",
                    "method" to "package_installer",
                    "error" to "CORE_E_INSTALL_UNKNOWN_SOURCES",
                )
            )
            return
        }

        val sessionId = requestedSessionId
            ?.takeIf { it.isNotBlank() }
            ?: "direct-${UUID.randomUUID()}"
        val mainHandler = Handler(Looper.getMainLooper())
        Thread(
            {
                val payload = try {
                    JSONObject(InstallerBridge.install(file.absolutePath, sessionId))
                } catch (t: Throwable) {
                    Log.e(TAG, "installWithBridge failed", t)
                    JSONObject().put("status", "failed")
                        .put("method", "package_installer")
                        .put("error", "CORE_E_INSTALL_XAPK: ${t.message ?: t.javaClass.simpleName}")
                }
                mainHandler.post {
                    result.success(
                        mapOf(
                            "status" to payload.optString("status", "failed"),
                            "method" to jsonString(payload, "method"),
                            "packageName" to jsonString(payload, "packageName"),
                            "versionName" to jsonString(payload, "versionName"),
                            "error" to jsonString(payload, "error"),
                        )
                    )
                }
            },
            if (requireXapk) "gstore-xapk-install" else "gstore-package-install",
        ).apply { isDaemon = true }.start()
    }

    private fun jsonString(payload: JSONObject, key: String): String? {
        if (payload.isNull(key)) return null
        return payload.optString(key).ifEmpty { null }
    }
}
