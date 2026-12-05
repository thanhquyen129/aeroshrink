package com.tbapp.aeroshrink.billing

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.util.Base64
import java.nio.ByteBuffer
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey

/**
 * Pure AndroidKeyStore HMAC-SHA256 (zero androidx.security / Tink bloat).
 * [HmacSigner] is injectable so JVM unit tests stay deterministic offline.
 */
fun interface HmacSigner {
    fun sign(payload: ByteArray): ByteArray
}

class AndroidKeystoreHmacSigner(
    private val alias: String = DEFAULT_ALIAS,
) : HmacSigner {
    override fun sign(payload: ByteArray): ByteArray {
        val key = loadOrCreateKey()
        val mac = Mac.getInstance(HMAC_ALGORITHM)
        mac.init(key)
        return mac.doFinal(payload)
    }

    private fun loadOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = keyStore.getEntry(alias, null) as? KeyStore.SecretKeyEntry
        if (existing != null) {
            return existing.secretKey
        }
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_HMAC_SHA256,
            ANDROID_KEYSTORE,
        )
        keyGenerator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                .setDigests(KeyProperties.DIGEST_SHA256)
                .build(),
        )
        return keyGenerator.generateKey()
    }

    companion object {
        const val DEFAULT_ALIAS = "aeroshrink_lifetime_hmac"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val HMAC_ALGORITHM = "HmacSHA256"
    }
}

/** Deterministic test double — never touches AndroidKeyStore. */
class FakeHmacSigner(
    private val secret: ByteArray = byteArrayOf(7, 3, 9, 1, 4, 2),
) : HmacSigner {
    override fun sign(payload: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(javax.crypto.spec.SecretKeySpec(secret, "HmacSHA256"))
        return mac.doFinal(payload)
    }
}

object EntitlementPayloadCodec {
    fun encodePayload(
        productId: String,
        purchaseTokenHash: String,
        purchaseEpochMs: Long,
        schemaVersion: Int,
    ): ByteArray {
        val productBytes = productId.toByteArray(Charsets.UTF_8)
        val tokenBytes = purchaseTokenHash.toByteArray(Charsets.UTF_8)
        val buffer = ByteBuffer.allocate(
            4 + 4 + productBytes.size + 4 + tokenBytes.size + 8,
        )
        buffer.putInt(schemaVersion)
        buffer.putInt(productBytes.size)
        buffer.put(productBytes)
        buffer.putInt(tokenBytes.size)
        buffer.put(tokenBytes)
        buffer.putLong(purchaseEpochMs)
        return buffer.array()
    }

    fun toBase64(bytes: ByteArray): String =
        Base64.getEncoder().encodeToString(bytes)

    fun fromBase64(value: String): ByteArray =
        Base64.getDecoder().decode(value)
}
