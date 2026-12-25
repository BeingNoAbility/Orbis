package com.orbis.orbis.platform

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

internal enum class StageResultStatus { OK, INSUFFICIENT_SPACE, CANCELLED, FAILED }

internal data class StagedFileResult(
    val status: StageResultStatus,
    val path: String? = null,
    val stagedInCache: Boolean = false,
)

/**
 * Pure JVM + Android SAF upload staging utilities:
 * - Strict display-name sanitization rejecting `.`, `..`, NUL, control characters, and
 *   truncating UTF-8 names to `<= 255` bytes while preserving file extensions.
 * - Cancellable streaming copy with free-space headroom checks and guaranteed cleanup of
 *   partial files AND empty `${batchId}_$index` staging directories on failure/cancel.
 * - Canonical path-boundary validation on `deleteStagedUploads` and 12h stale cache pruning.
 */
internal object SafUploadStager {
    private const val TAG = "SafUploadStager"
    const val STAGE_SUBDIR_NAME = "orbis_uploads"
    const val STALE_UPLOAD_MAX_AGE_MS = 12L * 60L * 60L * 1000L
    const val MIN_FREE_SPACE_BYTES = 16L * 1024L * 1024L
    const val SPACE_RECHECK_INTERVAL_BYTES = 4L * 1024L * 1024L
    const val MAX_FILENAME_UTF8_BYTES = 255
    private const val MAX_PRESERVED_EXT_BYTES = 16

    private val INVALID_FILENAME_CHARS = Regex("[\\\\/:*?\"<>|\\p{Cntrl}]")

    /**
     * Sanitizes a SAF `DISPLAY_NAME` so it can never traverse directories (`.`, `..`),
     * inject control/NUL bytes, or exceed EXT4/F2FS 255-byte `NAME_MAX`.
     */
    fun sanitizeDisplayName(candidate: String?, fallbackName: String): String {
        val raw = candidate?.replace(INVALID_FILENAME_CHARS, "_")?.trim().orEmpty()
        if (raw.isEmpty() || raw == "." || raw == "..") {
            return fallbackName
        }
        val bytes = raw.toByteArray(Charsets.UTF_8)
        if (bytes.size <= MAX_FILENAME_UTF8_BYTES) {
            return raw
        }
        val dotIdx = raw.lastIndexOf('.')
        val ext = if (dotIdx in 1 until raw.length - 1) {
            val sub = raw.substring(dotIdx)
            if (sub.toByteArray(Charsets.UTF_8).size <= MAX_PRESERVED_EXT_BYTES) sub else ""
        } else {
            ""
        }
        val stem = if (ext.isNotEmpty()) raw.substring(0, dotIdx) else raw
        val maxStemBytes = MAX_FILENAME_UTF8_BYTES - ext.toByteArray(Charsets.UTF_8).size
        val truncatedStem = truncateUtf8Prefix(stem, maxStemBytes).trimEnd()
        val combined = "$truncatedStem$ext"
        return if (combined.isEmpty() || combined == "." || combined == "..") fallbackName else combined
    }

    private fun truncateUtf8Prefix(text: String, maxBytes: Int): String {
        if (maxBytes <= 0) return ""
        val sb = StringBuilder(text.length)
        var used = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val charCount = Character.charCount(cp)
            val utf8Len = when {
                cp <= 0x7F -> 1
                cp <= 0x7FF -> 2
                cp <= 0xFFFF -> 3
                else -> 4
            }
            if (used + utf8Len > maxBytes) break
            sb.appendCodePoint(cp)
            used += utf8Len
            i += charCount
        }
        return sb.toString()
    }

    @SuppressLint("UsableSpace")
    private fun defaultUsableSpaceBytes(dir: File): Long = dir.usableSpace

    private fun resolveUsableSpaceBytes(appContext: Context, dir: File): Long {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val sm = appContext.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            if (sm != null) {
                try {
                    return sm.getAllocatableBytes(sm.getUuidForPath(dir))
                } catch (e: IOException) {
                    Log.w(TAG, "Falling back to File.usableSpace after StorageManager failure", e)
                } catch (e: RuntimeException) {
                    Log.w(TAG, "Falling back to File.usableSpace after StorageManager error", e)
                }
            }
        }
        return defaultUsableSpaceBytes(dir)
    }

    /**
     * Pure JVM streaming copy into `baseCacheDir/orbis_uploads/${batchId}_$index/<safeName>`.
     * Guarantees no partial file or empty batch subdirectory leaks on cancel/space/IO error.
     */
    fun stageStreamToCache(
        baseCacheDir: File,
        batchId: Long,
        index: Int,
        rawDisplayName: String?,
        declaredSize: Long,
        openStream: () -> InputStream?,
        usableSpaceProvider: (File) -> Long = ::defaultUsableSpaceBytes,
        cancelled: AtomicBoolean = AtomicBoolean(false),
    ): StagedFileResult {
        if (cancelled.get()) {
            return StagedFileResult(StageResultStatus.CANCELLED)
        }
        val fallbackName = "upload_${batchId}_$index"
        val displayName = sanitizeDisplayName(rawDisplayName, fallbackName)
        val stageDir = File(File(baseCacheDir, STAGE_SUBDIR_NAME), "${batchId}_$index")
        if (!stageDir.exists() && !stageDir.mkdirs()) {
            return StagedFileResult(StageResultStatus.FAILED)
        }
        val available = usableSpaceProvider(stageDir)
        val required = if (declaredSize > 0L) {
            declaredSize + MIN_FREE_SPACE_BYTES
        } else {
            MIN_FREE_SPACE_BYTES * 2L
        }
        if (available < required) {
            stageDir.deleteRecursively()
            return StagedFileResult(StageResultStatus.INSUFFICIENT_SPACE)
        }

        val dst = File(stageDir, displayName)
        return try {
            val stream = openStream()
            if (stream == null) {
                stageDir.deleteRecursively()
                return StagedFileResult(StageResultStatus.FAILED)
            }
            var bytesSinceCheck = 0L
            var insufficientSpace = false
            var wasCancelled = false
            stream.use { input ->
                FileOutputStream(dst).use { output ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        if (cancelled.get()) {
                            wasCancelled = true
                            break
                        }
                        val read = input.read(buffer)
                        if (read <= 0) break
                        bytesSinceCheck += read.toLong()
                        if (declaredSize <= 0L && bytesSinceCheck >= SPACE_RECHECK_INTERVAL_BYTES) {
                            bytesSinceCheck = 0L
                            if (usableSpaceProvider(stageDir) < MIN_FREE_SPACE_BYTES) {
                                insufficientSpace = true
                                break
                            }
                        }
                        output.write(buffer, 0, read)
                    }
                    if (!insufficientSpace && !wasCancelled) {
                        output.flush()
                    }
                }
            }
            when {
                wasCancelled -> {
                    stageDir.deleteRecursively()
                    StagedFileResult(StageResultStatus.CANCELLED)
                }
                insufficientSpace -> {
                    stageDir.deleteRecursively()
                    StagedFileResult(StageResultStatus.INSUFFICIENT_SPACE)
                }
                else -> StagedFileResult(StageResultStatus.OK, dst.absolutePath, stagedInCache = true)
            }
        } catch (e: IOException) {
            Log.w(TAG, "Failed staging SAF stream into cache", e)
            stageDir.deleteRecursively()
            StagedFileResult(StageResultStatus.FAILED)
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException staging SAF stream into cache", e)
            stageDir.deleteRecursively()
            StagedFileResult(StageResultStatus.FAILED)
        }
    }

    fun resolveDirectFilePathIfReadable(appContext: Context, uri: Uri): String? {
        return try {
            if ("file".equals(uri.scheme, ignoreCase = true)) {
                val f = uri.path?.let(::File)
                if (f != null && f.exists() && f.isFile && f.canRead()) {
                    return f.absolutePath
                }
            }
            if (DocumentsContract.isDocumentUri(appContext, uri) &&
                uri.authority == "com.android.externalstorage.documents"
            ) {
                val docId = DocumentsContract.getDocumentId(uri)
                val parts = docId.split(":", limit = 2)
                if (parts.size == 2 && "primary".equals(parts[0], ignoreCase = true)) {
                    val candidate = File(primaryExternalStorageDir(), parts[1])
                    if (candidate.exists() && candidate.isFile && candidate.canRead()) {
                        return candidate.absolutePath
                    }
                }
            }
            null
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed direct path resolution for SAF URI", e)
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun primaryExternalStorageDir(): File = Environment.getExternalStorageDirectory()

    /**
     * Pure JVM anti-self-exfiltration guard for inbound share & upload URIs.
     * Rejects non-`file`/`content` schemes, any `content://` authority belonging to this
     * app's package namespace (including multi-user `0@<pkg>.fileprovider` prefixes), and
     * any `file://` or canonicalized path falling inside app-private storage directories.
     */
    fun isSafeInboundShareUri(
        uriString: String,
        scheme: String?,
        authority: String?,
        resolvedPath: String?,
        packageName: String,
        appPrivateDirs: Collection<File>,
    ): Boolean {
        val trimmedUri = uriString.trim()
        if (trimmedUri.isEmpty() || trimmedUri.indexOf('\u0000') >= 0) {
            return false
        }
        if (resolvedPath != null && resolvedPath.indexOf('\u0000') >= 0) {
            return false
        }
        val normalizedScheme = scheme?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (normalizedScheme != "content" && normalizedScheme != "file") {
            return false
        }
        val normalizedPkg = packageName.trim().lowercase(Locale.ROOT)
        if (normalizedScheme == "content") {
            val rawAuthority = authority?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (rawAuthority.isEmpty()) {
                return false
            }
            val hostAuthority = rawAuthority.substringAfterLast('@')
            if (normalizedPkg.isNotEmpty() && isOwnPackageAuthority(rawAuthority, hostAuthority, normalizedPkg)) {
                return false
            }
            if (!resolvedPath.isNullOrBlank() && isPathInsideAnyDir(resolvedPath, appPrivateDirs)) {
                return false
            }
            return true
        }
        val filePath = resolvedPath?.trim().orEmpty()
        if (filePath.isEmpty()) {
            return false
        }
        return !isPathInsideAnyDir(filePath, appPrivateDirs)
    }

    fun isSafeInboundShareUri(
        appContext: Context,
        uri: Uri,
        resolvedPath: String? = null,
    ): Boolean {
        val candidatePath = resolvedPath ?: if ("file".equals(uri.scheme, ignoreCase = true)) {
            uri.path
        } else {
            null
        }
        return isSafeInboundShareUri(
            uriString = uri.toString(),
            scheme = uri.scheme,
            authority = uri.authority,
            resolvedPath = candidatePath,
            packageName = appContext.packageName,
            appPrivateDirs = collectAppPrivateDirs(appContext),
        )
    }

    fun collectAppPrivateDirs(appContext: Context): List<File> {
        val dirs = LinkedHashSet<File>()
        val roots = ArrayList<File>(7)
        roots.add(appContext.filesDir)
        roots.add(appContext.cacheDir)
        roots.add(appContext.noBackupFilesDir)
        roots.add(appContext.codeCacheDir)
        val dataRoot = appContext.dataDir
        roots.add(dataRoot)
        appContext.applicationInfo?.dataDir?.takeIf { it.isNotBlank() }?.let { appDataPath ->
            val infoRoot = File(appDataPath)
            roots.add(infoRoot)
            dirs.add(File(infoRoot, "databases"))
            dirs.add(File(infoRoot, "shared_prefs"))
            dirs.add(File(infoRoot, "app_flutter"))
        }
        appContext.filesDir.parentFile?.let { parent ->
            roots.add(parent)
            dirs.add(File(parent, "databases"))
            dirs.add(File(parent, "shared_prefs"))
            dirs.add(File(parent, "app_flutter"))
        }
        dirs.add(File(dataRoot, "databases"))
        dirs.add(File(dataRoot, "shared_prefs"))
        dirs.add(File(dataRoot, "app_flutter"))
        dirs.addAll(roots)
        return dirs.toList()
    }

    private fun isOwnPackageAuthority(
        rawAuthority: String,
        hostAuthority: String,
        normalizedPkg: String,
    ): Boolean {
        val pkgPrefix = "$normalizedPkg."
        return hostAuthority == normalizedPkg ||
            hostAuthority.startsWith(pkgPrefix) ||
            rawAuthority == normalizedPkg ||
            rawAuthority.startsWith(pkgPrefix)
    }

    private fun isPathInsideAnyDir(
        candidatePath: String,
        privateDirs: Collection<File>,
    ): Boolean {
        val candidateFile = File(candidatePath)
        val normalizedTarget = candidateFile.absoluteFile.normalize()
        val canonicalTarget = try {
            candidateFile.canonicalFile
        } catch (e: IOException) {
            Log.w(TAG, "Failed canonicalizing candidate path; failing closed", e)
            return true
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException canonicalizing candidate path; failing closed", e)
            return true
        }
        for (dir in privateDirs) {
            val normalizedDir = dir.absoluteFile.normalize()
            if (isSameOrDescendant(normalizedTarget, normalizedDir)) {
                return true
            }
            val canonicalDir = try {
                dir.canonicalFile
            } catch (e: IOException) {
                normalizedDir
            } catch (e: SecurityException) {
                normalizedDir
            }
            if (isSameOrDescendant(canonicalTarget, canonicalDir)) {
                return true
            }
        }
        return false
    }

    private fun isSameOrDescendant(target: File, root: File): Boolean {
        val targetPath = target.path
        val rootPath = root.path
        if (targetPath == rootPath) return true
        val prefix = if (rootPath.endsWith(File.separator)) rootPath else rootPath + File.separator
        return targetPath.startsWith(prefix)
    }

    fun materializeContentUri(
        appContext: Context,
        uri: Uri,
        batchId: Long,
        index: Int,
        cancelled: AtomicBoolean,
    ): StagedFileResult {
        if (!isSafeInboundShareUri(appContext, uri)) {
            Log.w(TAG, "Blocked unsafe share/upload URI before staging")
            return StagedFileResult(StageResultStatus.FAILED)
        }
        resolveDirectFilePathIfReadable(appContext, uri)?.let { directPath ->
            if (!isSafeInboundShareUri(appContext, uri, resolvedPath = directPath)) {
                Log.w(TAG, "Blocked resolved direct path inside app-private storage")
                return StagedFileResult(StageResultStatus.FAILED)
            }
            return StagedFileResult(StageResultStatus.OK, directPath, stagedInCache = false)
        }
        var displayName: String? = null
        var declaredSize = -1L
        try {
            appContext.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        displayName = cursor.getString(nameIdx)
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        declaredSize = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed querying SAF OpenableColumns metadata", e)
        }
        return stageStreamToCache(
            baseCacheDir = appContext.cacheDir,
            batchId = batchId,
            index = index,
            rawDisplayName = displayName,
            declaredSize = declaredSize,
            openStream = { appContext.contentResolver.openInputStream(uri) },
            usableSpaceProvider = { dir -> resolveUsableSpaceBytes(appContext, dir) },
            cancelled = cancelled,
        )
    }

    fun pruneStaleStagedUploads(
        baseCacheDir: File,
        nowMs: Long = System.currentTimeMillis(),
        maxAgeMs: Long = STALE_UPLOAD_MAX_AGE_MS,
    ): Int {
        val stageDir = File(baseCacheDir, STAGE_SUBDIR_NAME)
        if (!stageDir.exists() || !stageDir.isDirectory) return 0
        val cutoff = nowMs - maxAgeMs
        var removed = 0
        stageDir.listFiles()?.forEach { child ->
            try {
                if (child.lastModified() < cutoff && child.deleteRecursively()) {
                    removed += 1
                }
            } catch (e: SecurityException) {
                Log.w(TAG, "Failed pruning stale upload cache entry: ${child.name}", e)
            }
        }
        return removed
    }

    fun deleteStagedUploads(baseCacheDir: File, paths: List<String>): Int {
        val stageRoot = try {
            File(baseCacheDir, STAGE_SUBDIR_NAME).canonicalFile
        } catch (e: IOException) {
            Log.w(TAG, "Failed resolving canonical upload stage root", e)
            return 0
        }
        val requiredPrefix = stageRoot.path + File.separator
        var deletedCount = 0
        for (raw in paths) {
            try {
                val target = File(raw).canonicalFile
                if (!target.path.startsWith(requiredPrefix)) continue
                val deleted = if (target.isDirectory) target.deleteRecursively() else target.delete()
                if (deleted) {
                    deletedCount += 1
                }
                val parent = target.parentFile
                if (parent != null &&
                    parent != stageRoot &&
                    parent.path.startsWith(requiredPrefix) &&
                    parent.list()?.isEmpty() == true
                ) {
                    parent.delete()
                }
            } catch (e: IOException) {
                Log.w(TAG, "Failed deleting staged upload entry", e)
            } catch (e: SecurityException) {
                Log.w(TAG, "SecurityException deleting staged upload entry", e)
            }
        }
        return deletedCount
    }
}
