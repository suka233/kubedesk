package com.usekube.kubedesk

import android.net.http.X509TrustManagerExtensions
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Date
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

object ServerCertificateTrust {
    private val trustManager by lazy {
        val roots = KeyStore.getInstance("AndroidCAStore").apply { load(null) }
        val factory = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        factory.init(roots)
        X509TrustManagerExtensions(factory.trustManagers.filterIsInstance<X509TrustManager>().first())
    }

    @JvmStatic
    fun verify(chain: Array<ByteArray>, hostname: String, timeMillis: Long): String? {
        return try {
            val factory = CertificateFactory.getInstance("X.509")
            val certificates = chain.map { factory.generateCertificate(it.inputStream()) as X509Certificate }
            val leaf = certificates.first()
            leaf.checkValidity(Date(timeMillis))
            if (leaf.extendedKeyUsage?.contains("1.3.6.1.5.5.7.3.1") == false) {
                throw CertificateException("Certificate is not valid for TLS server authentication")
            }
            // Android checks the chain with its system store. No additional online revocation check.
            trustManager.checkServerTrusted(certificates.toTypedArray(), "RSA", hostname)
            null
        } catch (error: GeneralSecurityException) {
            error.message ?: error.javaClass.simpleName
        }
    }
}
