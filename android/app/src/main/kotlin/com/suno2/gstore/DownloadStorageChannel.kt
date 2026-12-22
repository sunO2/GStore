package com.suno2.gstore

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.storage.StorageManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.nio.file.Files
import java.nio.file.InvalidPathException
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.Paths
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

private data class VolumeInfo(
    val label: String,
    val path: String,
    val removable: Boolean,
)

private class StorageException(val code: String, message: String) : Exception(message)

private data class StorageEnvironment(
    val primaryRoot: String,
    val volumeRoots: List<String>,
    val appRoots: List<String>,
    val ownExternalRoots: List<String>,
    val privateRoots: List<String>,
)

private data class ResolvedStoragePath(
    val canonicalPath: String,
    val lexicalPath: String,
    val resolved: Boolean,
)

/**
 * 本地存储通道 `gstore/local_storage`：FluxDown 式真实文件系统目录浏览/选择能力。
 *
 * 负责存储布局与权限查询、路径真实解析（最近存在祖先 toRealPath 后拼回剩余段）、
 * 保护目录判定、目录列举/创建、真实写探针与 GStoreFileProvider 动态根同步。
 * 耗时文件操作放在独立单线程 executor 并带超时，结果统一回主线程。
 */
object DownloadStorageChannel {
    private const val TAG = "DownloadStorageChannel"
    private const val CHANNEL = "gstore/local_storage"
    private const val REQUEST_WRITE_STORAGE = 0x5AF3
    private const val READ_TIMEOUT_MS = 8_000L
    private const val WRITE_TIMEOUT_MS = 10_000L
    private const val MAX_EXTERNAL_ROOTS = 8

    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "gstore-local-storage").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activityRef: WeakReference<Activity>? = null
    private var appContext: Context? = null

    fun register(messenger: BinaryMessenger, activity: Activity) {
        activityRef = WeakReference(activity)
        appContext = activity.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: activityRef?.get()?.applicationContext
        if (context == null) {
            result.error("io_error", "存储通道尚未初始化", null)
            return
        }
        when (call.method) {
            "getLayout" -> runOnIo(result, READ_TIMEOUT_MS) { getLayout(context) }
            "requestSharedStorageAccess" -> handleRequestSharedStorageAccess(context, result)
            "inspectPath" -> {
                val path = call.argument<String>("path") ?: ""
                runOnIo(result, READ_TIMEOUT_MS) { inspectPath(context, path) }
            }
            "listDirectories" -> {
                val path = call.argument<String>("path") ?: ""
                runOnIo(result, READ_TIMEOUT_MS) { listDirectories(context, path) }
            }
            "createDirectory" -> {
                val parent = call.argument<String>("parent") ?: ""
                val name = call.argument<String>("name") ?: ""
                runOnIo(result, WRITE_TIMEOUT_MS) { createDirectory(context, parent, name) }
            }
            "prepareDirectory" -> {
                val path = call.argument<String>("path") ?: ""
                runOnIo(result, WRITE_TIMEOUT_MS) { prepareDirectory(context, path) }
            }
            "setAllowedExternalRoots" -> {
                val rawPaths = (call.argument<Any>("paths") as? List<*>) ?: emptyList<Any?>()
                val cleaned = rawPaths.asSequence()
                    .mapNotNull { (it as? String)?.trim() }
                    .filter { it.isNotEmpty() }
                    .distinct()
                    .take(MAX_EXTERNAL_ROOTS)
                    .toList()
                runOnIo(result, WRITE_TIMEOUT_MS) {
                    GStoreFileProvider.setExternalRoots(context, cleaned)
                    null
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun runOnIo(result: MethodChannel.Result, timeoutMs: Long, block: () -> Any?) {
        val completed = AtomicBoolean(false)
        val timeoutRunnable = Runnable {
            if (completed.compareAndSet(false, true)) {
                result.error("timeout", "存储操作超时", null)
            }
        }
        mainHandler.postDelayed(timeoutRunnable, timeoutMs)
        try {
            executor.execute {
                if (completed.get()) return@execute
                try {
                    val value = block()
                    if (completed.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        mainHandler.post { result.success(value) }
                    }
                } catch (t: Throwable) {
                    if (completed.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        val (code, message) = mapError(t)
                        Log.w(TAG, "存储操作失败 ($code): $message")
                        mainHandler.post { result.error(code, message, null) }
                    }
                }
            }
        } catch (t: RejectedExecutionException) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.removeCallbacks(timeoutRunnable)
                result.error("io_error", t.message ?: "无法调度存储操作", null)
            }
        }
    }

    private fun mapError(t: Throwable): Pair<String, String> = when (t) {
        is StorageException -> t.code to (t.message?.takeIf { it.isNotBlank() } ?: t.code)
        is SecurityException -> "permission_required" to
            (t.message?.takeIf { it.isNotBlank() } ?: "缺少存储访问权限")
        is InvalidPathException -> "invalid_path" to
            (t.message?.takeIf { it.isNotBlank() } ?: "路径无效")
        is IOException -> "io_error" to
            (t.message?.takeIf { it.isNotBlank() } ?: "存储读写失败")
        else -> "io_error" to
            (t.message?.takeIf { it.isNotBlank() } ?: t.javaClass.simpleName)
    }

    private fun handleRequestSharedStorageAccess(context: Context, result: MethodChannel.Result) {
        try {
            if (hasSharedStorageAccess(context)) {
                result.success(true)
                return
            }
            val activity = activityRef?.get()
            if (activity == null || activity.isFinishing || activity.isDestroyed) {
                result.error("no_activity", "无法打开存储权限设置页", null)
                return
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val appSettings = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:${activity.packageName}"),
                )
                try {
                    activity.startActivity(appSettings)
                } catch (_: ActivityNotFoundException) {
                    try {
                        activity.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                    } catch (e: ActivityNotFoundException) {
                        result.error("no_activity", "无法打开所有文件访问权限设置页", null)
                        return
                    }
                }
            } else {
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    REQUEST_WRITE_STORAGE,
                )
            }
            result.success(false)
        } catch (e: Exception) {
            Log.w(TAG, "requestSharedStorageAccess 失败: ${e.message}")
            result.error("no_activity", e.message ?: "无法发起存储权限请求", null)
        }
    }

    private fun getLayout(context: Context): Map<String, Any> {
        val primary = Environment.getExternalStorageDirectory()
        @Suppress("DEPRECATION")
        val publicDownloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val externalDirs = context.getExternalFilesDirs(null).filterNotNull()
        val volumes = collectVolumes(context, primary, externalDirs)
        val appExternalDownloads = try {
            context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)?.path
        } catch (_: Exception) {
            null
        } ?: File(context.filesDir, "downloads").path
        val appRoots = (externalDirs.map { it.path } + context.filesDir.path + context.cacheDir.path).distinct()
        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "primaryRoot" to primary.path,
            "publicDownloadsDir" to publicDownloads.path,
            "appExternalDownloadsDir" to appExternalDownloads,
            "volumes" to volumes.map {
                mapOf(
                    "label" to it.label,
                    "path" to it.path,
                    "removable" to it.removable,
                )
            },
            "appRoots" to appRoots,
            "hasSharedStorageAccess" to hasSharedStorageAccess(context),
            "requiresAllFilesAccess" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
        )
    }

    private fun collectVolumes(
        context: Context,
        primary: File,
        externalDirs: List<File>,
    ): List<VolumeInfo> {
        val volumes: List<VolumeInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val storageManager = context.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            storageManager?.storageVolumes.orEmpty()
                .filter { it.state == Environment.MEDIA_MOUNTED || it.state == Environment.MEDIA_MOUNTED_READ_ONLY }
                .mapNotNull { volume ->
                    val dir = volume.directory ?: return@mapNotNull null
                    val label = if (volume.isPrimary) {
                        "内部存储"
                    } else {
                        runCatching { volume.getDescription(context) }
                            .getOrDefault("")
                            .trim()
                            .ifEmpty { "SD 卡" }
                    }
                    VolumeInfo(label, dir.path, !volume.isPrimary)
                }
        } else {
            externalDirs
                .filter { Environment.getExternalStorageState(it) == Environment.MEDIA_MOUNTED }
                .mapNotNull { it.parentFile?.parentFile?.parentFile?.parentFile }
                .map { root ->
                    val isPrimary = root.path == primary.path
                    VolumeInfo(if (isPrimary) "内部存储" else "SD 卡", root.path, !isPrimary)
                }
        }
        val distinct = volumes.distinctBy { it.path }
        return if (distinct.any { it.path == primary.path }) {
            distinct
        } else {
            listOf(VolumeInfo("内部存储", primary.path, false)) + distinct
        }
    }

    private fun pathVariants(file: File): List<String> {
        val variants = mutableListOf<String>()
        val absolute = file.absolutePath.trimEnd('/').ifEmpty { "/" }
        variants += absolute
        try {
            val canonical = file.canonicalPath.trimEnd('/').ifEmpty { "/" }
            if (canonical != absolute) variants += canonical
        } catch (_: IOException) {
        } catch (_: SecurityException) {
        }
        return variants
    }

    private fun buildEnvironment(context: Context): StorageEnvironment {
        val primary = Environment.getExternalStorageDirectory()
        val externalDirs = context.getExternalFilesDirs(null).filterNotNull()
        val volumeInfos = collectVolumes(context, primary, externalDirs)
        val volumeFiles = listOf(primary) + volumeInfos.map { File(it.path) }
        val volumeRoots = volumeFiles.flatMap { pathVariants(it) }.distinct()
        val appRoots = (externalDirs + listOf(context.filesDir, context.cacheDir))
            .flatMap { pathVariants(it) }
            .distinct()
        val ownExternalFiles = externalDirs.toMutableList()
        volumeFiles.forEach { root ->
            ownExternalFiles += File(root, "Android/data/${context.packageName}")
        }
        val ownExternalRoots = ownExternalFiles.flatMap { pathVariants(it) }.distinct()

        val deviceContext = runCatching { context.createDeviceProtectedStorageContext() }.getOrNull()
        val privateFiles = mutableListOf(
            context.dataDir,
            context.filesDir,
            context.cacheDir,
            context.noBackupFilesDir,
        )
        if (deviceContext != null) {
            privateFiles += deviceContext.dataDir
            privateFiles += deviceContext.filesDir
        }
        val privateRoots = privateFiles.flatMap { pathVariants(it) }.distinct()
        return StorageEnvironment(
            primaryRoot = primary.path,
            volumeRoots = volumeRoots,
            appRoots = appRoots,
            ownExternalRoots = ownExternalRoots,
            privateRoots = privateRoots,
        )
    }

    private fun lexicalPath(input: Path, primaryRoot: String): Path {
        val primaryPath = Paths.get(primaryRoot).normalize()
        val sdcard = Paths.get("/sdcard")
        val selfPrimary = Paths.get("/storage/self/primary")
        val mapped = when {
            input.startsWith(sdcard) -> primaryPath.resolve(sdcard.relativize(input))
            input.startsWith(selfPrimary) -> primaryPath.resolve(selfPrimary.relativize(input))
            else -> input
        }
        return mapped.normalize()
    }

    /** 先解析最近已存在祖先，再拼回不存在段；不先折叠 `..`，悬空 symlink 不作为不存在处理。 */
    private fun realResolve(input: Path): Path? {
        var prefix = input
        while (true) {
            try {
                val real = prefix.toRealPath()
                return if (prefix == input) {
                    real
                } else {
                    real.resolve(input.subpath(prefix.nameCount, input.nameCount)).normalize()
                }
            } catch (_: NoSuchFileException) {
                val name = prefix.fileName?.toString() ?: return null
                if (name == "." || name == ".." || !Files.notExists(prefix, LinkOption.NOFOLLOW_LINKS)) {
                    return null
                }
                prefix = prefix.parent ?: return null
            } catch (_: IOException) {
                return null
            } catch (_: SecurityException) {
                return null
            }
        }
    }

    private fun resolvePath(raw: String, env: StorageEnvironment): ResolvedStoragePath {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.contains('\u0000')) {
            throw StorageException("invalid_path", "路径不能为空或包含非法字符")
        }
        val input = try {
            Paths.get(trimmed)
        } catch (e: InvalidPathException) {
            throw StorageException("invalid_path", "路径格式无效: ${e.message}")
        }
        if (!input.isAbsolute) {
            throw StorageException("not_absolute", "路径必须是绝对路径: $raw")
        }
        val lexical = try {
            lexicalPath(input, env.primaryRoot)
        } catch (e: InvalidPathException) {
            throw StorageException("invalid_path", "路径格式无效: ${e.message}")
        } catch (e: Exception) {
            throw StorageException("invalid_path", "路径格式无效: ${e.message}")
        }
        val lexicalString = lexical.toString()
        val real = try {
            realResolve(input)
        } catch (_: Exception) {
            null
        }
        if (real == null) {
            return ResolvedStoragePath(lexicalString, lexicalString, false)
        }
        return ResolvedStoragePath(real.toString(), lexicalString, true)
    }

    private fun normalizeForCompare(path: String): String = try {
        Paths.get(path).normalize().toString().trimEnd('/').ifEmpty { "/" }
    } catch (_: Exception) {
        path.trimEnd('/').ifEmpty { "/" }
    }

    private fun isWithinRoot(path: String, root: String): Boolean {
        val normalizedPath = path.trimEnd('/').ifEmpty { "/" }
        val normalizedRoot = root.trimEnd('/').ifEmpty { "/" }
        if (normalizedRoot == "/") return normalizedPath.startsWith("/")
        return normalizedPath == normalizedRoot || normalizedPath.startsWith("$normalizedRoot/")
    }

    private fun requiresSharedPermission(path: String, env: StorageEnvironment): Boolean {
        val normalized = normalizeForCompare(path)
        if (env.appRoots.any { isWithinRoot(normalized, it) }) return false
        if (normalized == "/storage") return true
        return isWithinRoot(normalized, env.primaryRoot) ||
            env.volumeRoots.any { isWithinRoot(normalized, it) }
    }

    private fun isProtectedPath(path: String, env: StorageEnvironment): Boolean {
        val normalized = normalizeForCompare(path)
        if (env.privateRoots.any { isWithinRoot(normalized, it) }) return true
        val protectedNames = listOf("Android/data", "Android/obb", "Android/sandbox")
        val storageRoots = (env.volumeRoots + env.primaryRoot).distinct()
        for (storageRoot in storageRoots) {
            for (name in protectedNames) {
                val protectedRoot = "$storageRoot/$name"
                if (isWithinRoot(normalized, protectedRoot)) {
                    val allowedOwn = name == "Android/data" &&
                        env.ownExternalRoots.any { isWithinRoot(normalized, it) }
                    if (!allowedOwn) return true
                }
            }
        }
        return false
    }

    private fun resolveForOperation(
        raw: String,
        context: Context,
        env: StorageEnvironment,
    ): ResolvedStoragePath {
        val resolved = resolvePath(raw, env)
        val paths = listOf(resolved.canonicalPath, resolved.lexicalPath).distinct()
        if (paths.any { isProtectedPath(it, env) }) {
            throw StorageException("protected_path", "该目录为受保护目录，不能用于外部存储: ${resolved.canonicalPath}")
        }
        val requiresPermission = paths.any { requiresSharedPermission(it, env) }
        if (requiresPermission && !hasSharedStorageAccess(context)) {
            throw StorageException("permission_required", "需要授予存储访问权限后才能访问该目录")
        }
        if (!resolved.resolved) {
            throw StorageException("invalid_path", "无法解析路径: $raw")
        }
        return resolved
    }

    private fun inspectPath(context: Context, raw: String): Map<String, Any> {
        val env = buildEnvironment(context)
        val resolved = resolvePath(raw, env)
        val paths = listOf(resolved.canonicalPath, resolved.lexicalPath).distinct()
        val protectedPath = paths.any { isProtectedPath(it, env) }
        val requiresPermission = paths.any { requiresSharedPermission(it, env) }
        val hasPermission = hasSharedStorageAccess(context)
        val target = File(resolved.canonicalPath)
        val exists = try {
            target.exists()
        } catch (_: SecurityException) {
            false
        }
        val isDirectory = try {
            exists && target.isDirectory
        } catch (_: SecurityException) {
            false
        }
        return mapOf(
            "normalizedPath" to resolved.canonicalPath,
            "exists" to exists,
            "isDirectory" to isDirectory,
            "protectedPath" to protectedPath,
            "requiresPermission" to requiresPermission,
            "hasPermission" to hasPermission,
        )
    }

    private fun listDirectories(context: Context, raw: String): List<Map<String, String>> {
        val env = buildEnvironment(context)
        val resolved = resolveForOperation(raw, context, env)
        val directory = File(resolved.canonicalPath)
        val exists = try {
            directory.exists()
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权访问目录: ${resolved.canonicalPath}")
        }
        if (!exists) throw StorageException("not_found", "目录不存在: ${resolved.canonicalPath}")
        val isDirectory = try {
            directory.isDirectory
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权访问目录: ${resolved.canonicalPath}")
        }
        if (!isDirectory) throw StorageException("not_directory", "不是目录: ${resolved.canonicalPath}")
        val children = try {
            directory.listFiles { child -> !child.name.startsWith('.') && child.isDirectory }
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权读取目录: ${resolved.canonicalPath}")
        } ?: throw StorageException("io_error", "无法读取目录: ${resolved.canonicalPath}")
        val sorted = children.sortedWith(
            Comparator { left, right ->
                val order = left.name.compareTo(right.name, ignoreCase = true)
                if (order != 0) order else left.name.compareTo(right.name)
            },
        )
        return sorted.map { child ->
            mapOf("name" to child.name, "path" to child.absolutePath)
        }
    }

    private fun validateFolderName(name: String) {
        if (name.isEmpty() ||
            name == "." ||
            name == ".." ||
            name.contains('/') ||
            name.contains('\u0000')
        ) {
            throw StorageException("invalid_name", "目录名称无效")
        }
        if (name.toByteArray(Charsets.UTF_8).size > 255) {
            throw StorageException("invalid_name", "目录名称过长")
        }
    }

    private fun createDirectory(context: Context, parentRaw: String, rawName: String): String {
        val name = rawName.trim()
        validateFolderName(name)
        val env = buildEnvironment(context)
        val resolvedParent = resolveForOperation(parentRaw, context, env)
        val parentDir = File(resolvedParent.canonicalPath)
        val parentExists = try {
            parentDir.exists()
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权访问目录: ${resolvedParent.canonicalPath}")
        }
        if (!parentExists) throw StorageException("not_found", "父目录不存在: ${resolvedParent.canonicalPath}")
        val parentIsDirectory = try {
            parentDir.isDirectory
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权访问目录: ${resolvedParent.canonicalPath}")
        }
        if (!parentIsDirectory) {
            throw StorageException("not_directory", "父路径不是目录: ${resolvedParent.canonicalPath}")
        }
        val child = File(parentDir, name)
        val childLexical = child.absolutePath
        if (isProtectedPath(childLexical, env)) {
            throw StorageException("protected_path", "该目录为受保护目录，不能用于外部存储: $childLexical")
        }
        if (requiresSharedPermission(childLexical, env) && !hasSharedStorageAccess(context)) {
            throw StorageException("permission_required", "需要授予存储访问权限后才能创建目录")
        }
        try {
            if (child.exists()) {
                if (!child.isDirectory) {
                    throw StorageException("already_exists", "已存在同名文件: ${child.path}")
                }
                val canonical = try {
                    Paths.get(child.absolutePath).toRealPath().toString()
                } catch (e: IOException) {
                    throw StorageException("io_error", "无法解析目录: ${e.message}")
                }
                val paths = listOf(canonical, childLexical).distinct()
                if (paths.any { isProtectedPath(it, env) }) {
                    throw StorageException("protected_path", "该目录为受保护目录，不能用于外部存储: $canonical")
                }
                if (paths.any { requiresSharedPermission(it, env) } && !hasSharedStorageAccess(context)) {
                    throw StorageException("permission_required", "需要授予存储访问权限后才能访问该目录")
                }
                return canonical
            }
            if (!child.mkdir() && !child.isDirectory) {
                if (child.exists() && !child.isDirectory) {
                    throw StorageException("already_exists", "已存在同名文件: ${child.path}")
                }
                throw StorageException("not_writable", "无法创建目录: ${child.path}")
            }
            return try {
                Paths.get(child.absolutePath).toRealPath().toString()
            } catch (e: IOException) {
                throw StorageException("io_error", "无法解析新建目录: ${e.message}")
            }
        } catch (e: StorageException) {
            throw e
        } catch (_: SecurityException) {
            throw StorageException("permission_required", "无权创建目录: ${child.path}")
        } catch (e: IOException) {
            throw StorageException("io_error", "创建目录失败: ${e.message}")
        }
    }

    private fun prepareDirectory(context: Context, raw: String): String {
        val env = buildEnvironment(context)
        val resolved = resolveForOperation(raw, context, env)
        val directory = File(resolved.canonicalPath)
        try {
            if (directory.exists() && !directory.isDirectory) {
                throw StorageException("not_directory", "不是目录: ${directory.path}")
            }
            if (!directory.isDirectory && !directory.mkdirs() && !directory.isDirectory) {
                throw StorageException("not_writable", "无法创建目录: ${directory.path}")
            }
            val probe = try {
                File.createTempFile(".gstore-write-", ".tmp", directory)
            } catch (_: IOException) {
                throw StorageException("not_writable", "目录不可写: ${directory.path}")
            } catch (_: SecurityException) {
                throw StorageException("not_writable", "目录不可写: ${directory.path}")
            }
            try {
                FileOutputStream(probe).use { output ->
                    output.write(0)
                    output.flush()
                }
            } catch (e: Exception) {
                runCatching { probe.delete() }
                if (e is IOException || e is SecurityException) {
                    throw StorageException("not_writable", "目录写入探针失败: ${directory.path}")
                }
                throw e
            }
            if (!probe.delete() && probe.exists()) {
                throw StorageException("io_error", "无法清理写入探针: ${probe.path}")
            }
            return try {
                Paths.get(directory.absolutePath).toRealPath().toString()
            } catch (e: IOException) {
                throw StorageException("io_error", "无法解析目录真实路径: ${e.message}")
            }
        } catch (e: StorageException) {
            throw e
        } catch (_: SecurityException) {
            throw StorageException("not_writable", "无权写入目录: ${directory.path}")
        } catch (e: IOException) {
            throw StorageException("not_writable", "目录不可写: ${directory.path}")
        }
    }

    private fun hasSharedStorageAccess(context: Context): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }
}
