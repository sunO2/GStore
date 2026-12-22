package com.suno2.gstore

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import org.json.JSONArray
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.MessageDigest

/**
 * 动态白名单的只读文件 ContentProvider（替代 AndroidX FileProvider 的静态 file_paths.xml）。
 *
 * 根目录每次调用动态构建：
 * - 应用私有 files/、cache/、no_backup/；
 * - 所有应用专属外部目录（getExternalFilesDirs(null)）；
 * - 系统公共 Download 目录；
 * - SharedPreferences `gstore_download_storage` / `external_roots` 中由 Dart 同步的
 *   已配置外部根（JSON 字符串数组）。
 *
 * URI 形态：`content://com.suno2.gstore.fileProvider/<rootId>/<encoded relative segments...>`。
 * rootId 为根 canonical path 的 SHA-256 前 16 位十六进制；路径段逐段校验并在 canonical
 * path 上做根边界检查，拒绝 `..`、分隔符、NUL 与 symlink 逃逸。
 */
class GStoreFileProvider : ContentProvider() {

    companion object {
        private const val TAG = "GStoreFileProvider"

        /** 与 AndroidManifest.xml 中 provider authority 保持一致。 */
        const val AUTHORITY = "com.suno2.gstore.fileProvider"

        private const val PREFS_NAME = "gstore_download_storage"
        private const val KEY_EXTERNAL_ROOTS = "external_roots"
        private const val MAX_EXTERNAL_ROOTS = 8
        private const val DEFAULT_MIME = "application/octet-stream"
        private val DEFAULT_PROJECTION = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)

        private data class Root(val path: String, val id: String)

        /**
         * 把应用内/外部允许根中的文件映射为 content:// URI。
         *
         * @throws IllegalArgumentException 文件不在任何允许根内（含 canonical 边界逃逸）。
         */
        @JvmStatic
        fun getUriForFile(context: Context, file: File): Uri {
            val roots = buildRoots(context)
            val canonicalPath = canonicalPathOf(file)
            val root = roots
                .filter { isWithinRoot(canonicalPath, it.path) }
                .maxByOrNull { it.path.length }
                ?: throw IllegalArgumentException("file outside allowed roots: $canonicalPath")
            val relative = canonicalPath.removePrefix(root.path).trimStart('/')
            val builder = Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(root.id)
            if (relative.isNotEmpty()) {
                relative.split('/').forEach { segment ->
                    if (segment.isNotEmpty()) {
                        builder.appendEncodedPath(Uri.encode(segment))
                    }
                }
            }
            return builder.build()
        }

        /**
         * 写入允许的动态外部根（过滤空白、去重、最多保留 8 条）。
         * 供 DownloadStorageChannel 在用户保存/解析外部下载目录后调用。
         */
        @JvmStatic
        fun setExternalRoots(context: Context, paths: List<String>) {
            val cleaned = paths.asSequence()
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .distinct()
                .take(MAX_EXTERNAL_ROOTS)
                .toList()
            val array = JSONArray()
            cleaned.forEach { array.put(it) }
            val prefs = appContext(context).getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit().putString(KEY_EXTERNAL_ROOTS, array.toString()).commit()
        }

        private fun appContext(context: Context): Context = context.applicationContext ?: context

        @Suppress("DEPRECATION")
        private fun buildRoots(context: Context): List<Root> {
            val app = appContext(context)
            val candidates = mutableListOf<File>()
            candidates += app.filesDir
            candidates += app.cacheDir
            candidates += app.noBackupFilesDir
            runCatching { app.getExternalFilesDirs(null).filterNotNull() }
                .getOrDefault(emptyList())
                .forEach { candidates += it }
            candidates += Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

            val prefs = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_EXTERNAL_ROOTS, null)
            if (!raw.isNullOrBlank()) {
                try {
                    val array = JSONArray(raw)
                    for (i in 0 until array.length()) {
                        val value = array.optString(i, "").trim()
                        if (value.isEmpty()) continue
                        val file = File(value)
                        if (file.isAbsolute) candidates += file
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "external_roots JSON 解析失败: ${e.message}")
                }
            }

            return candidates.map { file ->
                val canonical = canonicalPathOf(file)
                Root(canonical, rootId(canonical))
            }.distinctBy { it.path }
        }

        private fun canonicalPathOf(file: File): String {
            val path = try {
                file.canonicalPath
            } catch (_: IOException) {
                file.absolutePath
            } catch (_: SecurityException) {
                file.absolutePath
            }
            return path.trimEnd('/').ifEmpty { "/" }
        }

        private fun rootId(canonicalPath: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(canonicalPath.toByteArray(Charsets.UTF_8))
            val hex = "0123456789abcdef"
            val builder = StringBuilder(16)
            for (i in 0 until 8) {
                val value = digest[i].toInt() and 0xff
                builder.append(hex[value ushr 4]).append(hex[value and 0x0f])
            }
            return builder.toString()
        }

        private fun isWithinRoot(path: String, root: String): Boolean {
            val normalizedRoot = root.trimEnd('/').ifEmpty { "/" }
            if (normalizedRoot == "/") return path.startsWith("/")
            return path == normalizedRoot || path.startsWith("$normalizedRoot/")
        }
    }

    override fun onCreate(): Boolean = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val file = resolveFile(uri)
        if (!file.exists() || !file.isFile) {
            throw FileNotFoundException("Not a file: ${file.path}")
        }
        val modeBits = when (mode) {
            "r" -> ParcelFileDescriptor.MODE_READ_ONLY
            "w", "wt" ->
                ParcelFileDescriptor.MODE_WRITE_ONLY or
                    ParcelFileDescriptor.MODE_CREATE or
                    ParcelFileDescriptor.MODE_TRUNCATE
            "wa" ->
                ParcelFileDescriptor.MODE_WRITE_ONLY or
                    ParcelFileDescriptor.MODE_CREATE or
                    ParcelFileDescriptor.MODE_APPEND
            "rw" ->
                ParcelFileDescriptor.MODE_READ_WRITE or
                    ParcelFileDescriptor.MODE_CREATE
            "rwt" ->
                ParcelFileDescriptor.MODE_READ_WRITE or
                    ParcelFileDescriptor.MODE_CREATE or
                    ParcelFileDescriptor.MODE_TRUNCATE
            else -> throw IllegalArgumentException("Invalid mode: $mode")
        }
        return try {
            ParcelFileDescriptor.open(file, modeBits)
        } catch (e: SecurityException) {
            val failure = FileNotFoundException("Permission denied: ${file.path}")
            failure.initCause(e)
            throw failure
        }
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val file = resolveFile(uri)
        val columns = projection ?: DEFAULT_PROJECTION
        val resultColumns = Array(columns.size) { columns[it] }
        val values = arrayOfNulls<Any>(columns.size)
        for (i in columns.indices) {
            when (val column = columns[i]) {
                OpenableColumns.DISPLAY_NAME -> values[i] = file.name
                OpenableColumns.SIZE -> values[i] = file.length()
                else -> values[i] = null
            }
        }
        return MatrixCursor(resultColumns, 1).apply { addRow(values) }
    }

    override fun getType(uri: Uri): String? {
        val name = try {
            resolveFile(uri).name
        } catch (_: FileNotFoundException) {
            return null
        }
        val extension = name.substringAfterLast('.', "").lowercase()
        if (extension.isEmpty()) return DEFAULT_MIME
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: DEFAULT_MIME
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? {
        throw UnsupportedOperationException("GStoreFileProvider is read-only")
    }

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    @Throws(FileNotFoundException::class)
    private fun resolveFile(uri: Uri): File {
        val providerContext = context ?: throw FileNotFoundException("Provider context unavailable")
        if (uri.authority != AUTHORITY) {
            throw FileNotFoundException("Unknown authority: ${uri.authority}")
        }
        val rawPath = uri.encodedPath ?: throw FileNotFoundException("Missing path")
        if (!rawPath.startsWith("/")) {
            throw FileNotFoundException("Invalid path: $rawPath")
        }
        val rawSegments = rawPath.substring(1).split('/')
        if (rawSegments.isEmpty() || rawSegments.any { it.isEmpty() }) {
            throw FileNotFoundException("Empty path segment")
        }
        val segments = try {
            rawSegments.map { Uri.decode(it) }
        } catch (e: Exception) {
            throw FileNotFoundException("Invalid URI encoding: ${e.message}")
        }
        for (segment in segments) {
            if (segment.isEmpty() ||
                segment == "." ||
                segment == ".." ||
                segment.contains('/') ||
                segment.contains('\u0000')
            ) {
                throw FileNotFoundException("Invalid path segment")
            }
        }
        val rootId = segments[0]
        val root = buildRoots(providerContext).firstOrNull { it.id == rootId }
            ?: throw FileNotFoundException("Unknown root: $rootId")
        val relative = if (segments.size == 1) "" else segments.drop(1).joinToString(File.separator)
        val candidate = if (relative.isEmpty()) File(root.path) else File(root.path, relative)
        val canonical = try {
            candidate.canonicalPath
        } catch (e: IOException) {
            val failure = FileNotFoundException("Cannot resolve file: ${e.message}")
            failure.initCause(e)
            throw failure
        }
        if (!isWithinRoot(canonical, root.path)) {
            throw FileNotFoundException("Path escapes root: $canonical")
        }
        return File(canonical)
    }
}
