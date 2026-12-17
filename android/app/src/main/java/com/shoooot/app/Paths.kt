package com.shoooot.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.io.IOException
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.nio.channels.SelectionKey
import java.nio.channels.Selector
import java.nio.channels.SocketChannel

/** One way to the Mac that doesn't involve the internet. */
class Path(private val address: InetAddress, private val network: Network?) {
    fun connect(port: Int, patience: Int) = Socket().apply {
        try {
            tcpNoDelay = true
            // Android may prefer mobile data for everything when the Wi-Fi has no internet.
            network?.bindSocket(this)
            connect(InetSocketAddress(address, port), patience)
        } catch (e: IOException) {
            close()
            throw e
        }
    }
}

/** Knows which local networks this phone is on, or is providing. */
class Paths(context: Context) {
    private val manager = context.getSystemService(ConnectivityManager::class.java)

    @Suppress("DEPRECATION")
    private val networks = manager.allNetworks.toList()

    /** Wi-Fi and Ethernet, whether or not they lead to the internet. */
    val local: List<Network> = networks.filter {
        val abilities = manager.getNetworkCapabilities(it) ?: return@filter false
        abilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || abilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    /** This phone's own addresses on hotspots it is running. Android lists those only as interfaces. */
    val hotspots: List<Inet4Address> = if (ignoreHotspots) emptyList() else runCatching {
        val joined = networks.mapNotNull { manager.getLinkProperties(it)?.interfaceName }
        NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback && !it.isPointToPoint && it.name !in joined }
            .flatMap { it.interfaceAddresses }
            .filter { it.broadcast != null && it.address.isSiteLocalAddress }
            .mapNotNull { it.address as? Inet4Address }
    }.getOrDefault(emptyList())

    fun resolve(host: String, network: Network): Path {
        // Names ending in .local only mean something on the network they came from.
        val isNumeric = host.all { it.isDigit() || it == '.' }
        val address = if (isNumeric) InetAddress.getByName(host) else network.getAllByName(host).first()
        return Path(address, network)
    }

    companion object {
        /** On a computer running the tests, its own network would look like a hotspot. */
        var ignoreHotspots = false

        /**
         * Finds who is listening among the guests of a hotspot. The Mac gets a new address each
         * time it joins one, and there are only 253 it could be, so this asks them all at once.
         */
        fun findGuest(own: Inet4Address, port: Int, patience: Int): Path? {
            val bytes = own.address
            val guests = (1..254).filter { it != (bytes[3].toInt() and 0xff) }
                .map { InetAddress.getByAddress(byteArrayOf(bytes[0], bytes[1], bytes[2], it.toByte())) }
            val deadline = System.nanoTime() + patience * 1_000_000L
            val channels = mutableListOf<SocketChannel>()
            try {
                Selector.open().use { selector ->
                    for (guest in guests) {
                        val channel = SocketChannel.open().also(channels::add)
                        channel.configureBlocking(false)
                        try {
                            if (channel.connect(InetSocketAddress(guest, port))) return Path(guest, null)
                            channel.register(selector, SelectionKey.OP_CONNECT, guest)
                        } catch (e: IOException) {
                            // Nobody at that address.
                        }
                    }
                    while (true) {
                        val left = (deadline - System.nanoTime()) / 1_000_000
                        if (left <= 0) return null
                        selector.select(left)
                        for (key in selector.selectedKeys()) {
                            try {
                                if ((key.channel() as SocketChannel).finishConnect()) return Path(key.attachment() as InetAddress, null)
                            } catch (e: IOException) {
                                key.cancel()
                            }
                        }
                        selector.selectedKeys().clear()
                    }
                }
            } finally {
                channels.forEach { runCatching { it.close() } }
            }
        }
    }
}
