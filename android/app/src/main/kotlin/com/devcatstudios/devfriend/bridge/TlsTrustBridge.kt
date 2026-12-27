package com.devcatstudios.devfriend.bridge

import android.net.http.X509TrustManagerExtensions
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/**
 * Channel `devfriend/tls_trust` (contract: lib/data/providers/platform/tls_trust.dart).
 *
 * Dart verifies certificates against the files in `/system/etc/security/cacerts` only. This bridge answers the
 * question "does Android itself trust this server's chain?" with the platform trust manager, which also knows
 * the updatable root store.
 *
 * - `presented({host, port, timeoutMs})` → the certificates the server sends (DER, leaf first). The handshake
 *   is always aborted: nothing is sent to the server and nothing is accepted.
 * - `validate({host, chain, extra})` → `{trusted, issuers, dnsNames, issuerUrl, reason}`. The host name is not checked here;
 *   `dnsNames` lists the names the certificate is valid for. `extra` holds downloaded issuer certificates; they are candidates only and count for nothing unless the platform validates the whole chain.
 */
class TlsTrustBridge : FlutterPlugin {
    private var channel: MethodChannel? = null
    private var executor: ExecutorService? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        executor = Executors.newCachedThreadPool()
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result -> handle(call, result) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        executor?.shutdownNow()
        executor = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val work: () -> Any = when (call.method) {
            "presented" -> {
                val host = call.argument<String>("host")
                val port = call.argument<Int>("port")
                val timeout = call.argument<Int>("timeoutMs") ?: 10_000
                if (host.isNullOrEmpty() || port == null || port !in 1..65535) {
                    return result.error("bad_args", "Invalid host or port", null)
                }
                { presented(host, port, timeout).map { it.encoded } }
            }
            "validate" -> {
                val host = call.argument<String>("host")
                val chain = call.argument<List<ByteArray>>("chain")
                val extra = call.argument<List<ByteArray>>("extra") ?: emptyList()
                if (host.isNullOrEmpty() || chain.isNullOrEmpty()) {
                    return result.error("bad_args", "Invalid host or chain", null)
                }
                { validate(host, chain.flatMap(::parse), extra.flatMap(::parse)) }
            }
            else -> return result.notImplemented()
        }
        val pool = executor ?: return result.error("detached", "The engine is not attached", null)
        pool.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("tls", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    /** Reads the presented chain. The recorder rejects every certificate, so the handshake never completes. */
    private fun presented(host: String, port: Int, timeoutMs: Int): List<X509Certificate> {
        val recorder = RejectingRecorder()
        val context = SSLContext.getInstance("TLS")
        context.init(null, arrayOf(recorder), null)
        Socket().use { raw ->
            raw.connect(InetSocketAddress(host, port), timeoutMs)
            raw.soTimeout = timeoutMs
            // The host name is passed for SNI, so virtual hosts present the right certificate.
            (context.socketFactory.createSocket(raw, host, port, true) as SSLSocket).use { tls ->
                try {
                    tls.startHandshake()
                } catch (e: Exception) {
                    if (recorder.chain.isEmpty()) throw e
                }
            }
        }
        return recorder.chain
    }

    private fun validate(host: String, chain: List<X509Certificate>, extra: List<X509Certificate>): Map<String, Any?> {
        val leaf = chain.firstOrNull() ?: throw CertificateException("No certificate was received")
        return try {
            val authType = if (leaf.publicKey.algorithm == "EC") "ECDHE_ECDSA" else "ECDHE_RSA"
            val candidates = (chain + extra).distinct().toTypedArray()
            val validated = X509TrustManagerExtensions(platformTrustManager()).checkServerTrusted(candidates, authType, host)
            mapOf("trusted" to true, "issuers" to validated.filter { it != leaf }.map { it.encoded }, "dnsNames" to dnsNames(leaf))
        } catch (e: CertificateException) {
            mapOf("trusted" to false, "reason" to e.message, "issuerUrl" to issuerUrl(top(chain + extra)))
        }
    }

    /** The DNS entries of the Subject Alternative Name extension. */
    private fun dnsNames(cert: X509Certificate): List<String> =
        cert.subjectAlternativeNames.orEmpty().filter { it[0] == SAN_DNS }.mapNotNull { it[1] as? String }

    /** Follows issuer names up from the leaf to the last certificate that is available. */
    private fun top(certs: List<X509Certificate>): X509Certificate {
        var current = certs.first()
        repeat(certs.size) {
            if (current.issuerX500Principal == current.subjectX500Principal) return current
            current = certs.firstOrNull { it !== current && it.subjectX500Principal == current.issuerX500Principal } ?: return current
        }
        return current
    }

    /** The "CA Issuers" http address in the Authority Information Access extension (RFC 5280 §4.2.2.1). */
    private fun issuerUrl(cert: X509Certificate): String? {
        if (cert.issuerX500Principal == cert.subjectX500Principal) return null
        val ext = cert.getExtensionValue("1.3.6.1.5.5.7.1.1") ?: return null
        var i = 0
        while (i + CA_ISSUERS.size + 2 <= ext.size) {
            if (CA_ISSUERS.indices.all { ext[i + it] == CA_ISSUERS[it] }) {
                var at = i + CA_ISSUERS.size
                // GeneralName uniformResourceIdentifier [6]
                if (ext[at].toInt() and 0xff == 0x86) {
                    var length = ext[at + 1].toInt() and 0xff
                    at += 2
                    if (length == 0x81 && at < ext.size) {
                        length = ext[at].toInt() and 0xff
                        at++
                    } else if (length > 0x7f) {
                        return null
                    }
                    if (at + length > ext.size) return null
                    val url = String(ext, at, length, Charsets.US_ASCII)
                    if (url.startsWith("http://", ignoreCase = true)) return url
                }
            }
            i++
        }
        return null
    }

    /** DER, PEM or a PKCS#7 bundle: the formats CAs publish issuer certificates in. */
    private fun parse(bytes: ByteArray): List<X509Certificate> =
        CertificateFactory.getInstance("X.509").generateCertificates(ByteArrayInputStream(bytes)).filterIsInstance<X509Certificate>()

    private fun platformTrustManager(): X509TrustManager {
        val factory = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        factory.init(null as KeyStore?)
        return factory.trustManagers.filterIsInstance<X509TrustManager>().first()
    }

    /** Records what the server presents and rejects it, always. */
    private class RejectingRecorder : X509TrustManager {
        @Volatile
        var chain: List<X509Certificate> = emptyList()

        override fun checkServerTrusted(chain: Array<out X509Certificate>, authType: String) {
            this.chain = chain.toList()
            throw CertificateException("Recorded for validation; never accepted here")
        }

        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String): Unit =
            throw CertificateException("Client certificates are not used")

        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    companion object {
        const val CHANNEL = "devfriend/tls_trust"

        /** GeneralName type dNSName (RFC 5280 §4.2.1.6). */
        private const val SAN_DNS = 2

        /** OID 1.3.6.1.5.5.7.48.2 (id-ad-caIssuers), DER encoded. */
        private val CA_ISSUERS = byteArrayOf(0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x30, 0x02)
    }
}
