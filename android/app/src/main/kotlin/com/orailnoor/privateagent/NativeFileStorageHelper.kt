package com.orailnoor.privateagent

import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.net.URLConnection

/**
 * Play-Store-safe Scoped Storage + SAF file system bridge.
 * Operates exclusively across App Workspace (`filesDir/agent_workspace`),
 * `MediaStore` collections (`Images`, `Video`, `Audio`, `Downloads`), and
 * user-approved persistent SAF trees (`ACTION_OPEN_DOCUMENT_TREE`).
 */
object NativeFileStorageHelper {
    private const val PREFS_NAME = "PrivateAgentPrefs"
    private const val KEY_SAF_TREES = "saf_approved_trees_json"
    private const val WORKSPACE_DIR = "agent_workspace"
    private const val MAX_TELEGRAM_BYTES = 50L * 1024L * 1024L

    data class SafTreeEntry(
        val id: String,
        val alias: String,
        val uri: String,
        val addedAt: Long
    )

    fun getWorkspaceRoot(context: Context): File {
        return File(context.applicationContext.filesDir, WORKSPACE_DIR).apply {
            if (!exists()) mkdirs()
        }
    }

    // ─── Persistent SAF Tree Management ──────────────────────────────────

    fun addSafTreeUri(context: Context, treeUri: Uri): Map<String, Any?> {
        val appCtx = context.applicationContext
        val resolver = appCtx.contentResolver
        try {
            resolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (_: SecurityException) {
            try {
                resolver.takePersistableUriPermission(
                    treeUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: Exception) {}
        }

        val doc = DocumentFile.fromTreeUri(appCtx, treeUri)
        val rawName = doc?.name?.trim()?.takeIf { it.isNotEmpty() } ?: "folder"
        val existing = loadSafEntries(appCtx).toMutableList()
        val uriStr = treeUri.toString()

        val already = existing.firstOrNull { it.uri == uriStr }
        if (already != null) {
            return entryToMap(appCtx, already, doc)
        }

        val usedAliases = existing.map { it.alias.lowercase() }.toSet()
        val cleanBase = rawName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        var alias = cleanBase
        var suffix = 2
        while (usedAliases.contains(alias.lowercase())) {
            alias = "${cleanBase}_$suffix"
            suffix++
        }

        val entry = SafTreeEntry(
            id = "saf_${System.currentTimeMillis()}",
            alias = alias,
            uri = uriStr,
            addedAt = System.currentTimeMillis()
        )
        existing.add(entry)
        saveSafEntries(appCtx, existing)
        return entryToMap(appCtx, entry, doc)
    }

    fun getSafFolders(context: Context): List<Map<String, Any?>> {
        val appCtx = context.applicationContext
        val persisted = appCtx.contentResolver.persistedUriPermissions
            .associateBy { it.uri.toString() }
        val entries = loadSafEntries(appCtx)
        return entries.map { entry ->
            val perm = persisted[entry.uri]
            val doc = try {
                DocumentFile.fromTreeUri(appCtx, Uri.parse(entry.uri))
            } catch (_: Exception) {
                null
            }
            mapOf(
                "id" to entry.id,
                "alias" to entry.alias,
                "uri" to entry.uri,
                "name" to (doc?.name ?: entry.alias),
                "canRead" to (perm?.isReadPermission == true && doc != null && doc.exists()),
                "canWrite" to (perm?.isWritePermission == true && doc?.canWrite() == true),
                "addedAt" to entry.addedAt
            )
        }
    }

    fun removeSafTreeFolder(context: Context, aliasOrUriOrId: String): Boolean {
        val appCtx = context.applicationContext
        val entries = loadSafEntries(appCtx).toMutableList()
        val target = entries.firstOrNull {
            it.id == aliasOrUriOrId ||
                it.uri == aliasOrUriOrId ||
                it.alias.equals(aliasOrUriOrId, ignoreCase = true)
        } ?: return false

        try {
            appCtx.contentResolver.releasePersistableUriPermission(
                Uri.parse(target.uri),
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (_: Exception) {}

        entries.removeAll { it.id == target.id }
        saveSafEntries(appCtx, entries)
        return true
    }

    private fun entryToMap(
        context: Context,
        entry: SafTreeEntry,
        doc: DocumentFile?
    ): Map<String, Any?> {
        val perm = context.contentResolver.persistedUriPermissions
            .firstOrNull { it.uri.toString() == entry.uri }
        return mapOf(
            "id" to entry.id,
            "alias" to entry.alias,
            "uri" to entry.uri,
            "name" to (doc?.name ?: entry.alias),
            "canRead" to (perm?.isReadPermission == true || doc?.canRead() == true),
            "canWrite" to (perm?.isWritePermission == true || doc?.canWrite() == true),
            "addedAt" to entry.addedAt
        )
    }

    private fun loadSafEntries(context: Context): List<SafTreeEntry> {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_SAF_TREES, null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            val list = mutableListOf<SafTreeEntry>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val uri = obj.optString("uri", "")
                if (uri.isEmpty()) continue
                list.add(
                    SafTreeEntry(
                        id = obj.optString("id", "saf_$i"),
                        alias = obj.optString("alias", "folder_$i"),
                        uri = uri,
                        addedAt = obj.optLong("addedAt", 0L)
                    )
                )
            }
            list
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun saveSafEntries(context: Context, entries: List<SafTreeEntry>) {
        val arr = JSONArray()
        for (e in entries) {
            arr.put(
                JSONObject().apply {
                    put("id", e.id)
                    put("alias", e.alias)
                    put("uri", e.uri)
                    put("addedAt", e.addedAt)
                }
            )
        }
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_SAF_TREES, arr.toString())
            .apply()
    }

    // ─── Listing & Querying ──────────────────────────────────────────────

    fun listFiles(
        context: Context,
        root: String = "all",
        subpath: String = "",
        query: String = "",
        limit: Int = 25
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        val normRoot = root.trim().lowercase().ifEmpty { "all" }
        val cleanQuery = query.trim().lowercase()
        val cappedLimit = limit.coerceIn(1, 60)
        val results = mutableListOf<Map<String, Any?>>()

        fun matchesQuery(name: String): Boolean {
            return cleanQuery.isEmpty() || name.lowercase().contains(cleanQuery)
        }

        if (normRoot == "workspace" || normRoot == "all") {
            val wsRoot = getWorkspaceRoot(appCtx)
            val targetDir = resolveWorkspaceSubpath(wsRoot, if (normRoot == "workspace") subpath else "")
            if (targetDir != null && targetDir.exists() && targetDir.isDirectory) {
                val relPrefix = if (targetDir.canonicalPath == wsRoot.canonicalPath) {
                    ""
                } else {
                    targetDir.canonicalPath.removePrefix(wsRoot.canonicalPath).trimStart(File.separatorChar)
                }
                val children = targetDir.listFiles()?.sortedByDescending { it.lastModified() } ?: emptyList()
                for (child in children) {
                    if (!matchesQuery(child.name)) continue
                    val rel = if (relPrefix.isEmpty()) child.name else "$relPrefix/${child.name}"
                    results.add(
                        mapOf(
                            "name" to child.name,
                            "path" to "workspace/$rel",
                            "absolutePath" to child.absolutePath,
                            "sizeBytes" to if (child.isFile) child.length() else 0L,
                            "modifiedAt" to child.lastModified(),
                            "isDirectory" to child.isDirectory,
                            "mimeType" to if (child.isDirectory) "inode/directory" else guessMimeType(child.name),
                            "root" to "workspace"
                        )
                    )
                    if (results.size >= cappedLimit && normRoot == "workspace") break
                }
            }
        }

        if (normRoot == "saf" || normRoot == "all") {
            val safEntries = loadSafEntries(appCtx)
            val cleanSub = subpath.trim().removePrefix("saf://").trim('/')
            val parts = if (cleanSub.isEmpty()) emptyList() else cleanSub.split('/').filter { it.isNotEmpty() }

            for (entry in safEntries) {
                if (normRoot == "saf" && parts.isNotEmpty() &&
                    !entry.alias.equals(parts.first(), ignoreCase = true)
                ) {
                    continue
                }
                val treeDoc = try {
                    DocumentFile.fromTreeUri(appCtx, Uri.parse(entry.uri))
                } catch (_: Exception) {
                    null
                } ?: continue
                val subSegments = if (normRoot == "saf" && parts.size > 1) parts.drop(1) else emptyList()
                val dirDoc = walkSafSegments(treeDoc, subSegments) ?: continue
                if (!dirDoc.isDirectory) continue
                val prefix = if (subSegments.isEmpty()) "" else subSegments.joinToString("/") + "/"
                for (child in dirDoc.listFiles()) {
                    val name = child.name ?: continue
                    if (!matchesQuery(name)) continue
                    results.add(
                        mapOf(
                            "name" to name,
                            "path" to "saf://${entry.alias}/$prefix$name",
                            "uri" to child.uri.toString(),
                            "sizeBytes" to if (child.isFile) child.length() else 0L,
                            "modifiedAt" to child.lastModified(),
                            "isDirectory" to child.isDirectory,
                            "mimeType" to (child.type ?: if (child.isDirectory) "inode/directory" else guessMimeType(name)),
                            "root" to "saf"
                        )
                    )
                    if (results.size >= cappedLimit * 2) break
                }
            }
        }

        if (normRoot in setOf("downloads", "pictures", "dcim", "audio", "music", "movies", "video", "all")) {
            val mediaType = when (normRoot) {
                "downloads" -> "document"
                "pictures", "dcim" -> "photo"
                "audio", "music" -> "audio"
                "movies", "video" -> "video"
                else -> "any"
            }
            val mediaItems = queryDeviceMedia(appCtx, mediaType = mediaType, query = query, limit = cappedLimit)
            for (item in mediaItems) {
                val itemName = item["name"]?.toString() ?: "item"
                results.add(
                    mapOf(
                        "name" to itemName,
                        "path" to (item["uri"]?.toString() ?: ""),
                        "uri" to (item["uri"]?.toString() ?: ""),
                        "sizeBytes" to ((item["sizeBytes"] as? Number)?.toLong() ?: 0L),
                        "modifiedAt" to (((item["dateAdded"] as? Number)?.toLong() ?: 0L) * 1000L),
                        "isDirectory" to false,
                        "mimeType" to (item["mimeType"]?.toString() ?: "application/octet-stream"),
                        "root" to (item["mediaType"]?.toString() ?: "mediastore")
                    )
                )
            }
        }

        val sorted = results
            .sortedWith(
                compareByDescending<Map<String, Any?>> { it["isDirectory"] == true }
                    .thenByDescending { (it["modifiedAt"] as? Long) ?: 0L }
            )
            .take(cappedLimit)

        return mapOf(
            "root" to normRoot,
            "safFolders" to getSafFolders(appCtx),
            "workspaceRoot" to getWorkspaceRoot(appCtx).absolutePath,
            "files" to sorted
        )
    }

    fun queryDeviceMedia(
        context: Context,
        mediaType: String = "any",
        query: String? = null,
        limit: Int = 8
    ): List<Map<String, Any>> {
        val appCtx = context.applicationContext
        val normType = mediaType.trim().lowercase()
        val cleanQuery = query?.trim()?.lowercase().orEmpty()
        val cappedLimit = limit.coerceIn(1, 30)
        val results = mutableListOf<Map<String, Any>>()

        fun scanStore(contentUri: Uri, resolvedType: String) {
            val projection = arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DATE_ADDED
            )
            val sortOrder = "${MediaStore.MediaColumns.DATE_ADDED} DESC"
            try {
                appCtx.contentResolver.query(contentUri, projection, null, null, sortOrder)?.use { cursor ->
                    val idCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                    val nameCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                    val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
                    val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                    val dateCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED)
                    var scanned = 0
                    while (cursor.moveToNext() && scanned < 150) {
                        scanned++
                        val id = cursor.getLong(idCol)
                        val name = cursor.getString(nameCol) ?: ""
                        if (cleanQuery.isNotEmpty() && !name.lowercase().contains(cleanQuery)) continue
                        val mime = cursor.getString(mimeCol) ?: guessMimeType(name)
                        val size = cursor.getLong(sizeCol)
                        val dateAdded = cursor.getLong(dateCol)
                        val itemUri = ContentUris.withAppendedId(contentUri, id)
                        results.add(
                            mapOf(
                                "uri" to itemUri.toString(),
                                "name" to name,
                                "mimeType" to mime,
                                "sizeBytes" to size,
                                "dateAdded" to dateAdded,
                                "mediaType" to resolvedType
                            )
                        )
                        if (results.size >= cappedLimit * 2) break
                    }
                }
            } catch (_: SecurityException) {
                // Permission not granted for this collection; skip gracefully
            } catch (_: Exception) {}
        }

        if (normType == "photo" || normType == "image" || normType == "any") {
            scanStore(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "photo")
        }
        if (normType == "video" || normType == "any") {
            scanStore(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, "video")
        }
        if (normType == "audio" || normType == "music" || normType == "any") {
            scanStore(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, "audio")
        }
        if (normType == "document" || normType == "file" || normType == "any") {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                scanStore(MediaStore.Downloads.EXTERNAL_CONTENT_URI, "document")
            } else {
                @Suppress("DEPRECATION")
                val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                dir?.listFiles()?.sortedByDescending { it.lastModified() }?.take(50)?.forEach { f ->
                    if (f.isFile && (cleanQuery.isEmpty() || f.name.lowercase().contains(cleanQuery))) {
                        results.add(
                            mapOf(
                                "uri" to f.absolutePath,
                                "name" to f.name,
                                "mimeType" to guessMimeType(f.name),
                                "sizeBytes" to f.length(),
                                "dateAdded" to (f.lastModified() / 1000L),
                                "mediaType" to "document"
                            )
                        )
                    }
                }
            }
        }

        results.sortByDescending { (it["dateAdded"] as? Long) ?: 0L }
        return results.take(cappedLimit)
    }

    // ─── File Existence, Read, Write, Delete ─────────────────────────────

    fun fileExists(context: Context, rawPath: String): Map<String, Any?> {
        val appCtx = context.applicationContext
        val path = rawPath.trim()
        if (path.startsWith("workspace", ignoreCase = true)) {
            val wsFile = resolveWorkspacePath(appCtx, path)
            return mapOf(
                "exists" to (wsFile?.exists() == true),
                "isWorkspace" to true,
                "isDirectory" to (wsFile?.isDirectory == true),
                "root" to "workspace"
            )
        }
        if (path.startsWith("saf://", ignoreCase = true)) {
            val doc = resolveSafFile(appCtx, path)
            return mapOf(
                "exists" to (doc != null && doc.exists()),
                "isWorkspace" to false,
                "isDirectory" to (doc?.isDirectory == true),
                "root" to "saf"
            )
        }
        if (path.startsWith("downloads/", ignoreCase = true)) {
            val relName = path.substringAfter('/').substringAfterLast('/')
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val existingUri = findMediaStoreDownloadByName(appCtx.contentResolver, relName)
                return mapOf(
                    "exists" to (existingUri != null),
                    "isWorkspace" to false,
                    "isDirectory" to false,
                    "root" to "downloads"
                )
            } else {
                @Suppress("DEPRECATION")
                val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val f = File(dir, relName)
                return mapOf(
                    "exists" to f.exists(),
                    "isWorkspace" to false,
                    "isDirectory" to f.isDirectory,
                    "root" to "downloads"
                )
            }
        }
        if (path.startsWith("content://")) {
            val doc = try {
                DocumentFile.fromSingleUri(appCtx, Uri.parse(path))
            } catch (_: Exception) {
                null
            }
            return mapOf(
                "exists" to (doc?.exists() == true),
                "isWorkspace" to false,
                "isDirectory" to (doc?.isDirectory == true),
                "root" to "content"
            )
        }
        val local = resolveAllowedLocalFile(appCtx, path)
        return mapOf(
            "exists" to (local?.exists() == true),
            "isWorkspace" to (local != null && isInsideDir(local, getWorkspaceRoot(appCtx))),
            "isDirectory" to (local?.isDirectory == true),
            "root" to "local"
        )
    }

    fun readFileText(
        context: Context,
        rawPath: String,
        maxChars: Int = 12000,
        offset: Int = 0
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        val path = rawPath.trim()
        val cappedMax = maxChars.coerceIn(100, 32000)
        val safeOffset = offset.coerceAtLeast(0)

        var fileName = path.substringAfterLast('/')
        var totalBytes = -1L
        var mime = guessMimeType(fileName)
        var inputStream: InputStream? = null

        when {
            path.startsWith("workspace", ignoreCase = true) -> {
                val f = resolveWorkspacePath(appCtx, path)
                    ?: return mapOf("success" to false, "error" to "Invalid workspace path: $path")
                if (!f.exists() || !f.isFile) {
                    return mapOf("success" to false, "error" to "File not found: $path")
                }
                fileName = f.name
                totalBytes = f.length()
                mime = guessMimeType(fileName)
                inputStream = FileInputStream(f)
            }
            path.startsWith("saf://", ignoreCase = true) -> {
                val doc = resolveSafFile(appCtx, path)
                    ?: return mapOf("success" to false, "error" to "SAF file not found: $path")
                if (!doc.isFile) {
                    return mapOf("success" to false, "error" to "Target is not a readable file: $path")
                }
                fileName = doc.name ?: fileName
                totalBytes = doc.length()
                mime = doc.type ?: guessMimeType(fileName)
                inputStream = appCtx.contentResolver.openInputStream(doc.uri)
            }
            path.startsWith("downloads/", ignoreCase = true) -> {
                val relName = path.substringAfter('/').substringAfterLast('/')
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val uri = findMediaStoreDownloadByName(appCtx.contentResolver, relName)
                        ?: return mapOf("success" to false, "error" to "Download not found: $relName")
                    inputStream = appCtx.contentResolver.openInputStream(uri)
                    mime = appCtx.contentResolver.getType(uri) ?: guessMimeType(relName)
                } else {
                    @Suppress("DEPRECATION")
                    val f = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), relName)
                    if (!f.exists() || !f.isFile) {
                        return mapOf("success" to false, "error" to "Download not found: $relName")
                    }
                    totalBytes = f.length()
                    inputStream = FileInputStream(f)
                }
            }
            path.startsWith("content://") -> {
                val uri = Uri.parse(path)
                mime = appCtx.contentResolver.getType(uri) ?: guessMimeType(fileName)
                inputStream = appCtx.contentResolver.openInputStream(uri)
            }
            else -> {
                val local = resolveAllowedLocalFile(appCtx, path)
                    ?: return mapOf("success" to false, "error" to "Path outside allowed Scoped Storage boundaries. Grant a SAF folder in Settings or use workspace/downloads/content://.")
                if (!local.exists() || !local.isFile) {
                    return mapOf("success" to false, "error" to "File not found: $path")
                }
                fileName = local.name
                totalBytes = local.length()
                mime = guessMimeType(fileName)
                inputStream = FileInputStream(local)
            }
        }

        if (isBinaryMediaMime(mime, fileName)) {
            try { inputStream?.close() } catch (_: Exception) {}
            return mapOf(
                "success" to false,
                "isBinary" to true,
                "mimeType" to mime,
                "sizeBytes" to totalBytes,
                "error" to "\"$fileName\" is a binary/media file ($mime). Use deliver_media to share or inspect it instead of reading raw text."
            )
        }

        val stream = inputStream ?: return mapOf("success" to false, "error" to "Could not open stream for $path")
        return stream.use { inp ->
            val reader = BufferedReader(InputStreamReader(inp, Charsets.UTF_8))
            if (safeOffset > 0) {
                var skipped = 0L
                while (skipped < safeOffset) {
                    val step = reader.skip(safeOffset.toLong() - skipped)
                    if (step <= 0) break
                    skipped += step
                }
            }
            val buf = CharArray(4096)
            val sb = StringBuilder()
            var remaining = cappedMax
            var hasMore = false
            while (remaining > 0) {
                val toRead = minOf(buf.size, remaining)
                val n = reader.read(buf, 0, toRead)
                if (n <= 0) break
                sb.append(buf, 0, n)
                remaining -= n
            }
            if (remaining == 0 && reader.read() != -1) {
                hasMore = true
            }
            mapOf(
                "success" to true,
                "path" to path,
                "fileName" to fileName,
                "mimeType" to mime,
                "offset" to safeOffset,
                "charsRead" to sb.length,
                "totalBytes" to totalBytes,
                "truncated" to hasMore,
                "content" to sb.toString()
            )
        }
    }

    fun writeFileText(
        context: Context,
        rawPath: String,
        content: String,
        mode: String = "overwrite",
        mimeType: String? = null
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        val path = rawPath.trim()
        val normMode = mode.trim().lowercase().ifEmpty { "overwrite" }
        val resolvedMime = mimeType?.trim()?.takeIf { it.isNotEmpty() } ?: guessMimeType(path)

        if (path.startsWith("workspace", ignoreCase = true) || !path.contains("://") && !path.startsWith("/") && !path.startsWith("downloads/", ignoreCase = true)) {
            val normalizedWs = if (path.startsWith("workspace", ignoreCase = true)) path else "workspace/$path"
            val target = resolveWorkspacePath(appCtx, normalizedWs)
                ?: return mapOf("success" to false, "error" to "Invalid workspace path: $path")
            target.parentFile?.mkdirs()
            if (normMode == "create_only" && target.exists()) {
                return mapOf("success" to false, "error" to "File already exists at $normalizedWs (mode=create_only).")
            }
            if (normMode == "append" && target.exists()) {
                target.appendText(content, Charsets.UTF_8)
            } else {
                val tmp = File(target.parentFile, ".${target.name}.${System.currentTimeMillis()}.tmp")
                tmp.writeText(content, Charsets.UTF_8)
                if (target.exists()) target.delete()
                if (!tmp.renameTo(target)) {
                    target.writeText(content, Charsets.UTF_8)
                    tmp.delete()
                }
            }
            return mapOf(
                "success" to true,
                "path" to normalizedWs,
                "absolutePath" to target.absolutePath,
                "sizeBytes" to target.length()
            )
        }

        if (path.startsWith("saf://", ignoreCase = true)) {
            val clean = path.removePrefix("saf://").trim('/')
            val segments = clean.split('/').filter { it.isNotEmpty() }
            if (segments.size < 2) {
                return mapOf("success" to false, "error" to "SAF write path must include saf://<folder_alias>/<filename>")
            }
            val alias = segments.first()
            val entry = loadSafEntries(appCtx).firstOrNull { it.alias.equals(alias, ignoreCase = true) }
                ?: return mapOf("success" to false, "error" to "Unknown SAF folder alias \"$alias\".")
            val tree = DocumentFile.fromTreeUri(appCtx, Uri.parse(entry.uri))
                ?: return mapOf("success" to false, "error" to "Cannot access SAF folder \"$alias\".")

            var parent = tree
            for (dirName in segments.drop(1).dropLast(1)) {
                parent = parent.findFile(dirName) ?: parent.createDirectory(dirName)
                    ?: return mapOf("success" to false, "error" to "Failed to create SAF subdirectory \"$dirName\".")
            }
            val fileName = segments.last()
            var targetDoc = parent.findFile(fileName)
            if (targetDoc != null) {
                if (normMode == "create_only") {
                    return mapOf("success" to false, "error" to "SAF file already exists: $path")
                }
                val streamMode = if (normMode == "append") "wa" else "wt"
                appCtx.contentResolver.openOutputStream(targetDoc.uri, streamMode)?.use { out ->
                    out.write(content.toByteArray(Charsets.UTF_8))
                } ?: return mapOf("success" to false, "error" to "Failed to open SAF output stream for $path")
            } else {
                targetDoc = parent.createFile(resolvedMime, fileName)
                    ?: return mapOf("success" to false, "error" to "Failed to create SAF file \"$fileName\".")
                appCtx.contentResolver.openOutputStream(targetDoc.uri, "wt")?.use { out ->
                    out.write(content.toByteArray(Charsets.UTF_8))
                } ?: return mapOf("success" to false, "error" to "Failed to write SAF file \"$fileName\".")
            }
            return mapOf(
                "success" to true,
                "path" to path,
                "uri" to targetDoc.uri.toString(),
                "sizeBytes" to targetDoc.length()
            )
        }

        if (path.startsWith("downloads/", ignoreCase = true)) {
            val fileName = path.substringAfter('/').substringAfterLast('/')
            if (fileName.isEmpty()) {
                return mapOf("success" to false, "error" to "Filename required under downloads/")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val existingUri = findMediaStoreDownloadByName(appCtx.contentResolver, fileName)
                if (existingUri != null) {
                    if (normMode == "create_only") {
                        return mapOf("success" to false, "error" to "File already exists in Downloads: $fileName")
                    }
                    try {
                        val streamMode = if (normMode == "append") "wa" else "wt"
                        appCtx.contentResolver.openOutputStream(existingUri, streamMode)?.use { out ->
                            out.write(content.toByteArray(Charsets.UTF_8))
                        }
                        return mapOf("success" to true, "path" to "downloads/$fileName", "uri" to existingUri.toString())
                    } catch (se: SecurityException) {
                        return mapOf(
                            "success" to false,
                            "error" to "Cannot overwrite \"$fileName\" because Android Scoped Storage restricts modifying files created by other apps. Use a new filename or grant the Downloads folder via SAF in Settings."
                        )
                    }
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                    put(MediaStore.MediaColumns.MIME_TYPE, resolvedMime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                }
                val uri = appCtx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return mapOf("success" to false, "error" to "Failed creating Downloads item $fileName")
                appCtx.contentResolver.openOutputStream(uri)?.use { out ->
                    out.write(content.toByteArray(Charsets.UTF_8))
                }
                return mapOf("success" to true, "path" to "downloads/$fileName", "uri" to uri.toString())
            } else {
                @Suppress("DEPRECATION")
                val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                if (!dir.exists()) dir.mkdirs()
                val f = File(dir, fileName)
                if (normMode == "create_only" && f.exists()) {
                    return mapOf("success" to false, "error" to "File already exists: ${f.absolutePath}")
                }
                if (normMode == "append" && f.exists()) {
                    f.appendText(content, Charsets.UTF_8)
                } else {
                    f.writeText(content, Charsets.UTF_8)
                }
                return mapOf("success" to true, "path" to "downloads/$fileName", "absolutePath" to f.absolutePath)
            }
        }

        val local = resolveAllowedLocalFile(appCtx, path)
            ?: return mapOf("success" to false, "error" to "Cannot write outside workspace, downloads, or granted SAF folders.")
        local.parentFile?.mkdirs()
        if (normMode == "create_only" && local.exists()) {
            return mapOf("success" to false, "error" to "File already exists at $path")
        }
        if (normMode == "append" && local.exists()) {
            local.appendText(content, Charsets.UTF_8)
        } else {
            local.writeText(content, Charsets.UTF_8)
        }
        return mapOf("success" to true, "path" to local.absolutePath, "sizeBytes" to local.length())
    }

    fun deleteFile(context: Context, rawPath: String): Map<String, Any?> {
        val appCtx = context.applicationContext
        val path = rawPath.trim()
        if (path.startsWith("workspace", ignoreCase = true)) {
            val f = resolveWorkspacePath(appCtx, path)
                ?: return mapOf("success" to false, "error" to "Invalid workspace path")
            if (!f.exists()) return mapOf("success" to false, "error" to "File does not exist: $path")
            val deleted = if (f.isDirectory) f.deleteRecursively() else f.delete()
            return mapOf("success" to deleted, "path" to path)
        }
        if (path.startsWith("saf://", ignoreCase = true)) {
            val doc = resolveSafFile(appCtx, path)
                ?: return mapOf("success" to false, "error" to "SAF target not found: $path")
            val deleted = doc.delete()
            return mapOf("success" to deleted, "path" to path)
        }
        if (path.startsWith("content://")) {
            return try {
                val rows = appCtx.contentResolver.delete(Uri.parse(path), null, null)
                mapOf("success" to (rows > 0), "path" to path)
            } catch (se: SecurityException) {
                mapOf("success" to false, "error" to "Android Scoped Storage denied deletion for file not owned by PrivateAgent: ${se.message}")
            }
        }
        val local = resolveAllowedLocalFile(appCtx, path)
            ?: return mapOf("success" to false, "error" to "Cannot delete path outside workspace or granted SAF folders.")
        if (!local.exists()) return mapOf("success" to false, "error" to "File not found: $path")
        val deleted = if (local.isDirectory) local.deleteRecursively() else local.delete()
        return mapOf("success" to deleted, "path" to path)
    }

    fun copyMediaToCache(context: Context, uriOrPath: String, fileName: String? = null): String? {
        val appCtx = context.applicationContext
        val trimmed = uriOrPath.trim()
        if (trimmed.isEmpty()) return null

        val resolvedInput: Pair<InputStream?, String> = when {
            trimmed.startsWith("workspace", ignoreCase = true) -> {
                val f = resolveWorkspacePath(appCtx, trimmed)
                if (f != null && f.exists() && f.isFile) Pair(FileInputStream(f), f.name) else Pair(null, "file")
            }
            trimmed.startsWith("saf://", ignoreCase = true) -> {
                val doc = resolveSafFile(appCtx, trimmed)
                if (doc != null && doc.isFile) {
                    Pair(appCtx.contentResolver.openInputStream(doc.uri), doc.name ?: "saf_file")
                } else {
                    Pair(null, "saf_file")
                }
            }
            trimmed.startsWith("downloads/", ignoreCase = true) -> {
                val name = trimmed.substringAfter('/').substringAfterLast('/')
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val uri = findMediaStoreDownloadByName(appCtx.contentResolver, name)
                    Pair(if (uri != null) appCtx.contentResolver.openInputStream(uri) else null, name)
                } else {
                    @Suppress("DEPRECATION")
                    val f = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), name)
                    Pair(if (f.exists() && f.isFile) FileInputStream(f) else null, name)
                }
            }
            trimmed.startsWith("content://") -> {
                val uri = Uri.parse(trimmed)
                val queriedName = queryDisplayName(appCtx.contentResolver, uri) ?: "media_${System.currentTimeMillis()}"
                Pair(appCtx.contentResolver.openInputStream(uri), queriedName)
            }
            else -> {
                val f = File(trimmed)
                Pair(if (f.exists() && f.isFile) FileInputStream(f) else null, f.name)
            }
        }

        val inputStream = resolvedInput.first ?: return null
        val chosenName = fileName?.trim()?.takeIf { it.isNotEmpty() } ?: resolvedInput.second
        val safeName = chosenName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        val outFile = File(appCtx.cacheDir, "tg_media_${System.currentTimeMillis()}_$safeName")
        var total = 0L
        var exceededLimit = false

        inputStream.use { inp ->
            FileOutputStream(outFile).use { out ->
                val buf = ByteArray(8192)
                while (true) {
                    val n = inp.read(buf)
                    if (n <= 0) break
                    total += n
                    if (total > MAX_TELEGRAM_BYTES) {
                        exceededLimit = true
                        break
                    }
                    out.write(buf, 0, n)
                }
            }
        }

        if (exceededLimit) {
            outFile.delete()
            throw IllegalStateException("Media exceeds Telegram 50MB Bot API upload limit")
        }
        return outFile.absolutePath
    }

    fun openFileWithSystem(context: Context, rawPath: String): Boolean {
        val appCtx = context.applicationContext
        val path = rawPath.trim()
        val (uri, mime) = when {
            path.startsWith("content://") -> {
                val u = Uri.parse(path)
                Pair(u, appCtx.contentResolver.getType(u) ?: "*/*")
            }
            path.startsWith("saf://", ignoreCase = true) -> {
                val doc = resolveSafFile(appCtx, path) ?: return false
                Pair(doc.uri, doc.type ?: guessMimeType(doc.name ?: path))
            }
            else -> {
                val f = if (path.startsWith("workspace", ignoreCase = true)) {
                    resolveWorkspacePath(appCtx, path)
                } else {
                    File(path)
                }
                if (f == null || !f.exists()) return false
                val contentUri = FileProvider.getUriForFile(
                    appCtx,
                    "${appCtx.packageName}.fileprovider",
                    f
                )
                Pair(contentUri, guessMimeType(f.name))
            }
        }

        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return AgentEngineManager.launchActivitySafely(appCtx, viewIntent)
    }

    fun saveCaptureToPicturesGallery(
        context: Context,
        jpegBytes: ByteArray,
        fileName: String
    ): Pair<String, String?> {
        val appCtx = context.applicationContext
        val workspaceDir = File(getWorkspaceRoot(appCtx), "captures").apply { if (!exists()) mkdirs() }
        val localCopy = File(workspaceDir, fileName)
        localCopy.writeBytes(jpegBytes)

        var galleryUri: String? = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                    put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
                        "${Environment.DIRECTORY_PICTURES}/PrivateAgent"
                    )
                }
                val uri = appCtx.contentResolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    values
                )
                if (uri != null) {
                    appCtx.contentResolver.openOutputStream(uri)?.use { out ->
                        out.write(jpegBytes)
                    }
                    galleryUri = uri.toString()
                }
            } else {
                @Suppress("DEPRECATION")
                val picDir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    "PrivateAgent"
                ).apply { if (!exists()) mkdirs() }
                val picFile = File(picDir, fileName)
                picFile.writeBytes(jpegBytes)
                MediaScannerConnection.scanFile(appCtx, arrayOf(picFile.absolutePath), arrayOf("image/jpeg"), null)
                galleryUri = picFile.absolutePath
            }
        } catch (_: Exception) {
            // Gallery copy is best-effort; local workspace copy always succeeds
        }
        return Pair(localCopy.absolutePath, galleryUri)
    }

    // ─── Internal Resolution Utilities ───────────────────────────────────

    private fun resolveWorkspacePath(context: Context, raw: String): File? {
        val wsRoot = getWorkspaceRoot(context)
        val rel = raw.trim()
            .removePrefix("workspace://")
            .removePrefix("workspace/")
            .removePrefix("workspace")
            .trimStart('/')
        return resolveWorkspaceSubpath(wsRoot, rel)
    }

    private fun resolveWorkspaceSubpath(wsRoot: File, rel: String): File? {
        val target = if (rel.isEmpty()) wsRoot else File(wsRoot, rel)
        return try {
            val rootCanon = wsRoot.canonicalPath
            val targetCanon = target.canonicalPath
            if (targetCanon == rootCanon || targetCanon.startsWith("$rootCanon${File.separator}")) {
                target
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveAllowedLocalFile(context: Context, rawPath: String): File? {
        val f = File(rawPath)
        val allowedRoots = listOfNotNull(
            context.filesDir,
            context.cacheDir,
            context.getExternalFilesDir(null),
            context.externalCacheDir
        )
        return if (allowedRoots.any { isInsideDir(f, it) }) f else null
    }

    private fun isInsideDir(file: File, dir: File): Boolean {
        return try {
            val dirCanon = dir.canonicalPath
            val fileCanon = file.canonicalPath
            fileCanon == dirCanon || fileCanon.startsWith("$dirCanon${File.separator}")
        } catch (_: Exception) {
            false
        }
    }

    private fun resolveSafFile(context: Context, safPath: String): DocumentFile? {
        val clean = safPath.removePrefix("saf://").trim('/')
        val segments = clean.split('/').filter { it.isNotEmpty() }
        if (segments.isEmpty()) return null
        val alias = segments.first()
        val entry = loadSafEntries(context).firstOrNull { it.alias.equals(alias, ignoreCase = true) }
            ?: return null
        val tree = try {
            DocumentFile.fromTreeUri(context, Uri.parse(entry.uri))
        } catch (_: Exception) {
            null
        } ?: return null
        return walkSafSegments(tree, segments.drop(1))
    }

    private fun walkSafSegments(root: DocumentFile, segments: List<String>): DocumentFile? {
        var current: DocumentFile = root
        for (seg in segments) {
            current = current.findFile(seg) ?: return null
        }
        return current
    }

    private fun findMediaStoreDownloadByName(resolver: ContentResolver, fileName: String): Uri? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val projection = arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME)
        val selection = "${MediaStore.MediaColumns.DISPLAY_NAME} = ?"
        return try {
            resolver.query(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                arrayOf(fileName),
                "${MediaStore.MediaColumns.DATE_ADDED} DESC"
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID))
                    ContentUris.withAppendedId(MediaStore.Downloads.EXTERNAL_CONTENT_URI, id)
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(resolver: ContentResolver, uri: Uri): String? {
        return try {
            resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    fun guessMimeType(nameOrPath: String): String {
        val ext = nameOrPath.substringAfterLast('.', "").lowercase()
        if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
            when (ext) {
                "md" -> return "text/markdown"
                "json" -> return "application/json"
                "jsonl" -> return "application/x-ndjson"
                "yaml", "yml" -> return "text/yaml"
                "log", "txt", "csv" -> return "text/plain"
                "m4a" -> return "audio/mp4"
            }
        }
        return URLConnection.guessContentTypeFromName(nameOrPath) ?: "application/octet-stream"
    }

    private fun isBinaryMediaMime(mime: String, fileName: String): Boolean {
        val lowerMime = mime.lowercase()
        if (lowerMime.startsWith("image/") ||
            lowerMime.startsWith("video/") ||
            lowerMime.startsWith("audio/") ||
            lowerMime == "application/pdf" ||
            lowerMime == "application/zip" ||
            lowerMime == "application/vnd.android.package-archive"
        ) {
            return true
        }
        val ext = fileName.substringAfterLast('.', "").lowercase()
        return ext in setOf("jpg", "jpeg", "png", "webp", "gif", "mp4", "mov", "mkv", "m4a", "mp3", "wav", "pdf", "apk", "zip")
    }
}
