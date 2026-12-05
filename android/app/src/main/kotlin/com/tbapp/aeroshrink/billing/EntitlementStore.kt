package com.tbapp.aeroshrink.billing

import android.content.Context
import java.io.File
import java.security.MessageDigest

data class StoredEntitlement(
    val productId: String,
    val tokenHash: String,
    val purchaseEpochMs: Long,
    val schemaVersion: Int,
)

interface EntitlementPersistence {
    fun readText(): String?
    fun writeText(value: String)
    fun clear()
}

class FileEntitlementPersistence(
    private val file: File,
) : EntitlementPersistence {
    override fun readText(): String? {
        if (!file.exists() || !file.isFile) return null
        return runCatching { file.readText(Charsets.UTF_8) }.getOrNull()
    }

    override fun writeText(value: String) {
        val parent = file.parentFile
        if (parent != null && !parent.exists()) {
            parent.mkdirs()
        }
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(value, Charsets.UTF_8)
        if (file.exists() && !file.delete()) {
            tmp.copyTo(file, overwrite = true)
            tmp.delete()
            return
        }
        if (!tmp.renameTo(file)) {
            tmp.copyTo(file, overwrite = true)
            tmp.delete()
        }
    }

    override fun clear() {
        if (file.exists()) {
            file.delete()
        }
        File(file.parentFile, "${file.name}.tmp").delete()
    }
}

/**
 * Offline Lifetime cache: HMAC-SHA256 (AndroidKeyStore or injected signer)
 * over a file in [Context.getNoBackupFilesDir]. Never stores the raw purchase token.
 */
class EntitlementStore(
    private val persistence: EntitlementPersistence,
    private val signer: HmacSigner,
) {
    fun isLifetimeUnlocked(): Boolean = loadVerified() != null

    fun loadVerified(): StoredEntitlement? {
        val raw = persistence.readText() ?: return null
        val lines = raw.split('\n')
        if (lines.size != 5) return null
        val version = lines[0].toIntOrNull() ?: return null
        if (version != SCHEMA_VERSION) return null
        val productId = lines[1]
        val tokenHash = lines[2]
        val epoch = lines[3].toLongOrNull() ?: return null
        if (productId != LifetimeEntitlementPolicy.PRODUCT_ID) return null
        if (tokenHash.isEmpty()) return null
        val payload = canonicalPayload(version, productId, tokenHash, epoch)
        val expected = runCatching { signer.sign(payload.toByteArray(Charsets.UTF_8)) }.getOrNull()
            ?: return null
        val actual = runCatching { EntitlementPayloadCodec.fromBase64(lines[4]) }.getOrNull()
            ?: return null
        if (!MessageDigest.isEqual(expected, actual)) return null
        return StoredEntitlement(
            productId = productId,
            tokenHash = tokenHash,
            purchaseEpochMs = epoch,
            schemaVersion = version,
        )
    }

    fun saveUnlocked(tokenHash: String, purchaseEpochMs: Long) {
        require(tokenHash.isNotBlank())
        val payload = canonicalPayload(
            SCHEMA_VERSION,
            LifetimeEntitlementPolicy.PRODUCT_ID,
            tokenHash,
            purchaseEpochMs,
        )
        val mac = signer.sign(payload.toByteArray(Charsets.UTF_8))
        val body = buildString {
            append(SCHEMA_VERSION)
            append('\n')
            append(LifetimeEntitlementPolicy.PRODUCT_ID)
            append('\n')
            append(tokenHash)
            append('\n')
            append(purchaseEpochMs)
            append('\n')
            append(EntitlementPayloadCodec.toBase64(mac))
        }
        persistence.writeText(body)
    }

    fun clear() {
        persistence.clear()
    }

    companion object {
        const val SCHEMA_VERSION: Int = 1
        const val FILE_NAME: String = "lifetime_entitlement_v1.txt"

        fun open(context: Context): EntitlementStore {
            val file = File(context.applicationContext.noBackupFilesDir, FILE_NAME)
            return EntitlementStore(
                persistence = FileEntitlementPersistence(file),
                signer = AndroidKeystoreHmacSigner(),
            )
        }

        fun isUnlockedFailClosed(context: Context): Boolean {
            return runCatching { open(context).isLifetimeUnlocked() }.getOrDefault(false)
        }

        fun tokenHash(rawToken: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(rawToken.toByteArray(Charsets.UTF_8))
            return digest.joinToString(separator = "") { byte -> "%02x".format(byte) }
        }

        private fun canonicalPayload(
            version: Int,
            productId: String,
            tokenHash: String,
            epoch: Long,
        ): String = "$version\n$productId\n$tokenHash\n$epoch"
    }
}
