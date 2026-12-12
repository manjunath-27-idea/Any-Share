package com.peershare.peershare_app.core

import android.util.Base64
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.InetAddress
import java.nio.charset.StandardCharsets
import java.security.KeyFactory
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.X509EncodedKeySpec
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Minimal, RFC 5280-compliant X.509 v3 self-signed certificate encoder for EC P-256 keys.
 * Wire-compatible with peershare_core/lib/src/x509.dart: DeviceID = SHA-256(SPKI DER).
 */
object X509 {
    private const val ECDSA_WITH_SHA256_OID = "1.2.840.10045.4.3.2"

    private fun cat(parts: List<ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        for (p in parts) out.write(p)
        return out.toByteArray()
    }

    private fun tlv(tag: Int, content: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(tag)
        val n = content.size
        if (n < 0x80) {
            out.write(n)
        } else {
            val lenBytes = mutableListOf<Int>()
            var v = n
            while (v > 0) {
                lenBytes.add(0, v and 0xff)
                v = v ushr 8
            }
            out.write(0x80 or lenBytes.size)
            for (b in lenBytes) out.write(b)
        }
        out.write(content)
        return out.toByteArray()
    }

    private fun seq(vararg items: ByteArray): ByteArray = tlv(0x30, cat(items.toList()))
    private fun seqList(items: List<ByteArray>): ByteArray = tlv(0x30, cat(items))
    private fun set(vararg items: ByteArray): ByteArray = tlv(0x31, cat(items.toList()))
    private fun utf8(s: String): ByteArray = tlv(0x0c, s.toByteArray(StandardCharsets.UTF_8))
    private fun octet(b: ByteArray): ByteArray = tlv(0x04, b)
    private fun bitString(b: ByteArray): ByteArray {
        val out = ByteArray(b.size + 1)
        out[0] = 0
        System.arraycopy(b, 0, out, 1, b.size)
        return tlv(0x03, out)
    }

    private fun bool(v: Boolean): ByteArray = tlv(0x01, byteArrayOf(if (v) 0xff.toByte() else 0x00))

    private fun integer(v: BigInteger): ByteArray = tlv(0x02, v.toByteArray())

    private fun oid(oidStr: String): ByteArray {
        val parts = oidStr.split('.').map { it.toInt() }
        val out = ByteArrayOutputStream()
        out.write(parts[0] * 40 + parts[1])
        for (p in parts.drop(2)) {
            if (p == 0) {
                out.write(0)
                continue
            }
            val tmp = mutableListOf<Int>()
            var v = p
            while (v > 0) {
                tmp.add(0, v and 0x7f)
                v = v ushr 7
            }
            for (i in 0 until tmp.size - 1) {
                tmp[i] = tmp[i] or 0x80
            }
            for (b in tmp) out.write(b)
        }
        return tlv(0x06, out.toByteArray())
    }

    private fun utcTime(millis: Long): ByteArray {
        val fmt = SimpleDateFormat("yyMMddHHmmss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        return tlv(0x17, fmt.format(Date(millis)).toByteArray(StandardCharsets.US_ASCII))
    }

    private fun name(commonName: String): ByteArray =
        seq(set(seq(oid("2.5.4.3"), utf8(commonName))))

    fun deviceIdFromPublicKey(publicKey: PublicKey): String =
        sha256Hex(publicKey.encoded)

    fun deviceIdFromPublicKeyPem(pem: String): String =
        deviceIdFromPublicKey(loadEcPublicKeyFromPem(pem))

    fun deviceIdFromCertificate(cert: X509Certificate): String =
        sha256Hex(cert.publicKey.encoded)

    fun generateSelfSignedCertificate(
        privateKey: PrivateKey,
        publicKey: PublicKey,
        commonName: String,
        dnsNames: List<String> = listOf("peershare.local", "localhost"),
        ips: List<InetAddress> = listOf(
            InetAddress.getByName("127.0.0.1"),
            InetAddress.getByName("::1"),
        ),
        days: Long = 3650L,
    ): String {
        val now = System.currentTimeMillis()
        val serial = BigInteger(1, randomBytes(16)).abs().let {
            if (it == BigInteger.ZERO) BigInteger.ONE else it
        }
        val spki = publicKey.encoded

        val sanItems = buildList {
            for (d in dnsNames) add(tlv(0x82, d.toByteArray(StandardCharsets.US_ASCII)))
            for (ip in ips) add(tlv(0x87, ip.address))
        }
        val sanExt = seq(oid("2.5.29.17"), octet(seqList(sanItems)))
        val basicConstraints = seq(
            oid("2.5.29.19"),
            bool(true),
            octet(seq(bool(true), integer(BigInteger.ZERO))),
        )
        val keyUsage = seq(
            oid("2.5.29.15"),
            bool(true),
            octet(bitString(byteArrayOf(0x80.toByte()))),
        )
        val eku = seq(
            oid("2.5.29.37"),
            octet(seq(oid("1.3.6.1.5.5.7.3.1"), oid("1.3.6.1.5.5.7.3.2"))),
        )
        val exts = seq(basicConstraints, keyUsage, eku, sanExt)

        val oneDayMs = 86_400_000L
        val tbs = seq(
            tlv(0xa0, integer(BigInteger.valueOf(2))),
            integer(serial),
            seq(oid(ECDSA_WITH_SHA256_OID)),
            name(commonName),
            seq(
                utcTime(now - oneDayMs),
                utcTime(now + days * oneDayMs),
            ),
            name(commonName),
            spki,
            tlv(0xa3, exts),
        )

        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(tbs)
        val sigDer = signer.sign()

        val certDer = seq(
            tbs,
            seq(oid(ECDSA_WITH_SHA256_OID)),
            bitString(sigDer),
        )
        return encodePem("CERTIFICATE", certDer)
    }

    fun encodePem(label: String, der: ByteArray): String {
        val b64 = Base64.encodeToString(der, Base64.NO_WRAP)
        val lines = b64.chunked(64).joinToString("\n")
        return "-----BEGIN $label-----\n$lines\n-----END $label-----\n"
    }

    fun decodePem(pem: String): ByteArray {
        val body = pem.lines()
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("-----") }
            .joinToString("")
        return Base64.decode(body, Base64.DEFAULT)
    }

    fun loadEcPublicKeyFromPem(pem: String): PublicKey {
        val der = decodePem(pem)
        return KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(der))
    }

    fun loadEcPrivateKeyFromPem(pem: String): PrivateKey {
        val der = decodePem(pem)
        return KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(der))
    }

    fun loadX509CertificateFromPem(pem: String): X509Certificate {
        val der = decodePem(pem)
        val factory = CertificateFactory.getInstance("X.509")
        return factory.generateCertificate(ByteArrayInputStream(der)) as X509Certificate
    }
}

/**
 * 6-digit Short Authentication String derived symmetrically from both DeviceIDs.
 */
fun pairingSas(deviceA: String, deviceB: String): String {
    val ids = listOf(deviceA, deviceB).sorted()
    val digest = sha256Bytes("peershare-sas-v1|${ids[0]}|${ids[1]}".toByteArray(StandardCharsets.UTF_8))
    val unsigned = ((digest[0].toLong() and 0xff) shl 24) or
        ((digest[1].toLong() and 0xff) shl 16) or
        ((digest[2].toLong() and 0xff) shl 8) or
        (digest[3].toLong() and 0xff)
    val value = (unsigned % 1_000_000L).toInt()
    return value.toString().padStart(6, '0')
}
