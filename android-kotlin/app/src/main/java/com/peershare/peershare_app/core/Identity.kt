package com.peershare.peershare_app.core

import android.os.Build
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import kotlin.math.ceil

class Identity(
    val deviceId: String,
    @Volatile var alias: String,
    val certPem: String,
    val publicKeyPem: String,
    val privateKeyPem: String,
    val createdAt: Long,
) {
    val privateKey: PrivateKey = X509.loadEcPrivateKeyFromPem(privateKeyPem)
    val publicKey: PublicKey = X509.loadEcPublicKeyFromPem(publicKeyPem)
    val certificate: X509Certificate = X509.loadX509CertificateFromPem(certPem)

    fun signBase64(payload: String): String {
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(payload.toByteArray(StandardCharsets.UTF_8))
        return Base64.encodeToString(signer.sign(), Base64.NO_WRAP)
    }

    fun createServerSslContext(): SSLContext {
        val password = "peershare".toCharArray()
        val keyStore = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null, null)
            setKeyEntry("identity", privateKey, password, arrayOf(certificate))
        }
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, password)
        }
        return SSLContext.getInstance("TLS").apply {
            init(kmf.keyManagers, null, null)
        }
    }

    fun setAlias(directory: String, value: String) {
        alias = value.trim().ifEmpty { defaultAlias() }
        persist(directory)
    }

    private fun persist(directory: String) {
        val path = File(directory, FILE_NAME).absolutePath
        val json = JSONObject().apply {
            put("version", 1)
            put("deviceId", deviceId)
            put("alias", alias)
            put("certPem", certPem)
            put("publicKeyPem", publicKeyPem)
            put("privateKeyPem", privateKeyPem)
            put("createdAt", createdAt)
        }
        atomicWriteString(path, json.toString(2))
    }

    companion object {
        private const val FILE_NAME = "identity.json"

        fun loadOrCreate(directory: String, alias: String? = null): Identity {
            val file = File(directory, FILE_NAME)
            if (file.exists()) {
                val json = JSONObject(file.readText(StandardCharsets.UTF_8))
                val identity = Identity(
                    deviceId = json.getString("deviceId"),
                    alias = json.optString("alias", defaultAlias()).ifEmpty { defaultAlias() },
                    certPem = json.getString("certPem"),
                    publicKeyPem = json.getString("publicKeyPem"),
                    privateKeyPem = json.getString("privateKeyPem"),
                    createdAt = json.optLong("createdAt", 0L),
                )
                val derived = X509.deviceIdFromPublicKey(identity.publicKey)
                check(derived == identity.deviceId) {
                    "Identity file is corrupt: device id mismatch"
                }
                if (!alias.isNullOrBlank()) {
                    identity.alias = alias.trim()
                    identity.persist(directory)
                }
                return identity
            }

            val kpg = KeyPairGenerator.getInstance("EC").apply {
                initialize(ECGenParameterSpec("secp256r1"))
            }
            val pair = kpg.generateKeyPair()
            val publicPem = X509.encodePem("PUBLIC KEY", pair.public.encoded)
            val privatePem = X509.encodePem("PRIVATE KEY", pair.private.encoded)
            val deviceId = X509.deviceIdFromPublicKey(pair.public)
            val identityAlias = alias?.trim()?.takeIf { it.isNotEmpty() } ?: defaultAlias()
            val certPem = X509.generateSelfSignedCertificate(
                privateKey = pair.private,
                publicKey = pair.public,
                commonName = "PeerShare ${shortId(deviceId)}",
            )

            val identity = Identity(
                deviceId = deviceId,
                alias = identityAlias,
                certPem = certPem,
                publicKeyPem = publicPem,
                privateKeyPem = privatePem,
                createdAt = System.currentTimeMillis(),
            )
            identity.persist(directory)
            return identity
        }

        fun verifyBase64(publicKeyPem: String, payload: String, signatureBase64: String): Boolean {
            return try {
                val pub = X509.loadEcPublicKeyFromPem(publicKeyPem)
                val sigBytes = Base64.decode(signatureBase64, Base64.DEFAULT)
                val verifier = Signature.getInstance("SHA256withECDSA")
                verifier.initVerify(pub)
                verifier.update(payload.toByteArray(StandardCharsets.UTF_8))
                verifier.verify(sigBytes)
            } catch (_: Exception) {
                false
            }
        }

        fun defaultAlias(): String {
            val model = Build.MODEL?.trim().orEmpty()
            val name = model.ifEmpty { "Android device" }
            return if (name.length > 48) name.substring(0, 48) else name
        }
    }
}

class OtpCode private constructor(
    val code: String,
    val expiresAt: Long,
) {
    val isExpired: Boolean get() = System.currentTimeMillis() > expiresAt

    val secondsRemaining: Int
        get() {
            val remaining = expiresAt - System.currentTimeMillis()
            return if (remaining <= 0L) 0 else ceil(remaining / 1000.0).toInt()
        }

    fun matches(candidate: String): Boolean =
        constantTimeEqualsString(code, candidate.trim())

    companion object {
        fun generate(lifetimeMs: Long = 60_000L): OtpCode {
            val b = randomBytes(4)
            val unsigned = ((b[0].toLong() and 0xff) shl 24) or
                ((b[1].toLong() and 0xff) shl 16) or
                ((b[2].toLong() and 0xff) shl 8) or
                (b[3].toLong() and 0xff)
            val value = (unsigned % 1_000_000L).toInt()
            return OtpCode(
                code = value.toString().padStart(6, '0'),
                expiresAt = System.currentTimeMillis() + lifetimeMs,
            )
        }
    }
}
