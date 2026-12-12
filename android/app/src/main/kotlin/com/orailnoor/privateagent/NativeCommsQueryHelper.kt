package com.orailnoor.privateagent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.Telephony
import androidx.core.content.ContextCompat

/**
 * Queries recent SMS inbox messages and device call logs when the
 * corresponding Android runtime permissions (`READ_SMS`, `READ_CALL_LOG`)
 * are granted.
 */
object NativeCommsQueryHelper {
    fun readSms(
        context: Context,
        query: String? = null,
        limit: Int = 10
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (ContextCompat.checkSelfPermission(appCtx, Manifest.permission.READ_SMS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "success" to false,
                "errorCode" to "PERMISSION_DENIED",
                "error" to "SMS permission (READ_SMS) is not granted. Grant it in Settings -> App Permissions."
            )
        }

        val cleanQuery = query?.trim()?.lowercase().orEmpty()
        val cappedLimit = limit.coerceIn(1, 30)
        val hasContacts = ContextCompat.checkSelfPermission(appCtx, Manifest.permission.READ_CONTACTS) ==
            PackageManager.PERMISSION_GRANTED
        val items = mutableListOf<Map<String, Any?>>()

        return try {
            val projection = arrayOf(
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.READ
            )
            appCtx.contentResolver.query(
                Telephony.Sms.Inbox.CONTENT_URI,
                projection,
                null,
                null,
                "${Telephony.Sms.DATE} DESC"
            )?.use { cursor ->
                val addrIdx = cursor.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
                val bodyIdx = cursor.getColumnIndexOrThrow(Telephony.Sms.BODY)
                val dateIdx = cursor.getColumnIndexOrThrow(Telephony.Sms.DATE)
                val readIdx = cursor.getColumnIndexOrThrow(Telephony.Sms.READ)
                var scanned = 0
                while (cursor.moveToNext() && scanned < 150) {
                    scanned++
                    val address = cursor.getString(addrIdx).orEmpty()
                    val body = cursor.getString(bodyIdx).orEmpty()
                    val date = cursor.getLong(dateIdx)
                    val isRead = cursor.getInt(readIdx) == 1
                    val contactName = if (hasContacts && address.isNotEmpty()) {
                        lookupContactName(appCtx, address)
                    } else {
                        null
                    }
                    if (cleanQuery.isNotEmpty()) {
                        val hay = "$address ${contactName.orEmpty()} $body".lowercase()
                        if (!hay.contains(cleanQuery)) continue
                    }
                    items.add(
                        mapOf(
                            "sender" to address,
                            if (!contactName.isNullOrEmpty()) "contactName" to contactName else "contactName" to "",
                            "body" to body,
                            "timestamp" to date,
                            "isRead" to isRead
                        )
                    )
                    if (items.size >= cappedLimit) break
                }
            }
            mapOf("success" to true, "count" to items.size, "messages" to items)
        } catch (e: Exception) {
            mapOf("success" to false, "error" to "Failed reading SMS inbox: ${e.message}")
        }
    }

    fun readCallLog(
        context: Context,
        query: String? = null,
        type: String = "all",
        limit: Int = 10
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        if (ContextCompat.checkSelfPermission(appCtx, Manifest.permission.READ_CALL_LOG) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "success" to false,
                "errorCode" to "PERMISSION_DENIED",
                "error" to "Call Log permission (READ_CALL_LOG) is not granted. Grant it in Settings -> App Permissions."
            )
        }

        val cleanQuery = query?.trim()?.lowercase().orEmpty()
        val normType = type.trim().lowercase().ifEmpty { "all" }
        val cappedLimit = limit.coerceIn(1, 30)
        val items = mutableListOf<Map<String, Any?>>()

        return try {
            val projection = arrayOf(
                CallLog.Calls.NUMBER,
                CallLog.Calls.CACHED_NAME,
                CallLog.Calls.TYPE,
                CallLog.Calls.DURATION,
                CallLog.Calls.DATE
            )
            appCtx.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                projection,
                null,
                null,
                "${CallLog.Calls.DATE} DESC"
            )?.use { cursor ->
                val numIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
                val nameIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
                val typeIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.TYPE)
                val durIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.DURATION)
                val dateIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.DATE)
                var scanned = 0
                while (cursor.moveToNext() && scanned < 150) {
                    scanned++
                    val number = cursor.getString(numIdx).orEmpty()
                    val name = cursor.getString(nameIdx).orEmpty()
                    val callType = when (cursor.getInt(typeIdx)) {
                        CallLog.Calls.INCOMING_TYPE -> "incoming"
                        CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                        CallLog.Calls.MISSED_TYPE -> "missed"
                        CallLog.Calls.REJECTED_TYPE -> "rejected"
                        else -> "other"
                    }
                    if (normType != "all" && callType != normType) continue
                    if (cleanQuery.isNotEmpty()) {
                        val hay = "$number $name $callType".lowercase()
                        if (!hay.contains(cleanQuery)) continue
                    }
                    items.add(
                        mapOf(
                            "number" to number,
                            "name" to name,
                            "type" to callType,
                            "durationSeconds" to cursor.getLong(durIdx),
                            "timestamp" to cursor.getLong(dateIdx)
                        )
                    )
                    if (items.size >= cappedLimit) break
                }
            }
            mapOf("success" to true, "count" to items.size, "calls" to items)
        } catch (e: Exception) {
            mapOf("success" to false, "error" to "Failed reading call log: ${e.message}")
        }
    }

    private fun lookupContactName(context: Context, phoneNumber: String): String? {
        return try {
            val uri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(phoneNumber)
            )
            context.contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }
}
