package com.shoooot.app

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The pairing details that docs/app/personalize.js tucked into this copy of the app while it was being
 * downloaded, so that installing it is all it takes.
 */
object Seed {
    private const val OURS = 0x73686f74
    private const val END_OF_ZIP = 0x06054b50
    private const val MAGIC = "APK Sig Block 42"

    /** Null if this copy came without any. */
    fun read(apk: File): String? = runCatching {
        RandomAccessFile(apk, "r").use { file ->
            fun at(position: Long, size: Int): ByteBuffer {
                val bytes = ByteArray(size)
                file.seek(position)
                file.readFully(bytes)
                return ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            }

            var end = file.length() - 22
            while (at(end, 4).getInt() != END_OF_ZIP) end--
            val directory = at(end + 16, 4).getInt().toLong() and 0xffffffffL

            val foot = at(directory - 24, 24)
            val size = foot.getLong()
            val magic = ByteArray(16).also(foot::get)
            require(String(magic) == MAGIC && size in 24..1_000_000)

            val entries = at(directory - size, (size - 24).toInt())
            while (entries.remaining() >= 12) {
                val length = entries.getLong()
                require(length in 4..entries.remaining())
                val value = ByteArray(length.toInt() - 4)
                val id = entries.getInt()
                entries.get(value)
                if (id == OURS) return String(value)
            }
            null
        }
    }.getOrNull()
}
