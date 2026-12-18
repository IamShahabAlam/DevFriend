package com.devcatstudios.devfriend.network

import androidx.annotation.Keep

/**
 * JNI binding to libhev-socks5-tunnel.so (hev-socks5-tunnel 2.21.0, MIT), built from src/main/jni with
 * PKGNAME=com/devcatstudios/devfriend/network and CLSNAME=HevTunnel, so JNI_OnLoad registers the natives on this class.
 * hev runs lwIP on the fd it is given (our socketpair end) and opens SOCKS5 sessions to [Socks5Server].
 */
@Keep
object HevTunnel {
    /** null when the library loaded; otherwise the reason (reported by `support()`). */
    val loadError: String? = try {
        System.loadLibrary("hev-socks5-tunnel")
        null
    } catch (t: Throwable) {
        t.message ?: t.javaClass.simpleName
    }

    /** Starts hev on its own native thread. Does not take ownership of [fd] (hev never closes an external fd). */
    @JvmStatic external fun TProxyStartService(configPath: String, fd: Int): Boolean

    /** Stops hev and joins its thread. */
    @JvmStatic external fun TProxyStopService(): Boolean

    @JvmStatic external fun TProxyIsRunning(): Boolean

    /** [txPackets, txBytes, rxPackets, rxBytes] */
    @JvmStatic external fun TProxyGetStats(): LongArray
}
