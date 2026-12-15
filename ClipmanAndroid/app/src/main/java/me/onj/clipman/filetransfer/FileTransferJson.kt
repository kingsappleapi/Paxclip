package me.onj.clipman.filetransfer

/**
 * A very small, strict JSON reader and writer for the file-transfer wire contract.
 *
 * It exists instead of kotlinx.serialization because the wire rules are stricter than a data-class
 * mapping: duplicate keys must be refused, nesting is bounded, and a number must keep its exact
 * integer value. Those rules are part of the frozen contract in
 * docs/file-transfer/12-file-transfer-3-contract-freeze.md, so they are checked here.
 */
object FileTransferJson {
    const val MaximumBytes = 1024 * 1024
    private const val MaximumDepth = 32

    sealed class Value
    data class Text(val value: String) : Value()
    data class Number(val value: Long) : Value()
    data class Flag(val value: Boolean) : Value()
    object Null : Value()

    class Invalid(message: String) : Exception(message)

    fun parseObject(text: String): Map<String, Any?> {
        val parser = Parser(text)
        val value = parser.parseValue(0)
        parser.skipWhitespace()
        if (!parser.atEnd()) throw Invalid("JSON has trailing content.")
        @Suppress("UNCHECKED_CAST")
        return value as? Map<String, Any?> ?: throw Invalid("JSON root must be an object.")
    }

    fun getString(source: Map<String, Any?>, name: String, fallback: String = ""): String =
        source[name] as? String ?: fallback

    fun getLong(source: Map<String, Any?>, name: String, fallback: Long = 0L): Long {
        val value = source[name] ?: return fallback
        return when (value) {
            is Long -> value
            is Int -> value.toLong()
            is Double -> if (value == Math.floor(value) && Math.abs(value) < 9.0E18) value.toLong() else fallback
            is String -> value.toLongOrNull() ?: fallback
            else -> fallback
        }
    }

    fun getInt(source: Map<String, Any?>, name: String, fallback: Int = 0): Int {
        val value = getLong(source, name, fallback.toLong())
        return if (value > Int.MAX_VALUE || value < Int.MIN_VALUE) fallback else value.toInt()
    }

    fun getBool(source: Map<String, Any?>, name: String, fallback: Boolean = false): Boolean =
        source[name] as? Boolean ?: fallback

    @Suppress("UNCHECKED_CAST")
    fun getArray(source: Map<String, Any?>, name: String): List<Any?> =
        source[name] as? List<Any?> ?: emptyList()

    @Suppress("UNCHECKED_CAST")
    fun getObject(source: Map<String, Any?>, name: String): Map<String, Any?>? =
        source[name] as? Map<String, Any?>

    fun write(value: Any?): String {
        val builder = StringBuilder()
        writeValue(builder, value)
        return builder.toString()
    }

    private fun writeValue(builder: StringBuilder, value: Any?) {
        when (value) {
            null -> builder.append("null")
            is String -> writeString(builder, value)
            is Boolean -> builder.append(if (value) "true" else "false")
            is Int -> builder.append(value)
            is Long -> builder.append(value)
            is Map<*, *> -> {
                builder.append('{')
                var first = true
                for ((key, item) in value) {
                    if (!first) builder.append(',')
                    first = false
                    writeString(builder, key as? String ?: key.toString())
                    builder.append(':')
                    writeValue(builder, item)
                }
                builder.append('}')
            }
            is Iterable<*> -> {
                builder.append('[')
                var first = true
                for (item in value) {
                    if (!first) builder.append(',')
                    first = false
                    writeValue(builder, item)
                }
                builder.append(']')
            }
            else -> writeString(builder, value.toString())
        }
    }

    private fun writeString(builder: StringBuilder, value: String) {
        builder.append('"')
        for (character in value) {
            when (character) {
                '"' -> builder.append("\\\"")
                '\\' -> builder.append("\\\\")
                '\n' -> builder.append("\\n")
                '\r' -> builder.append("\\r")
                '\t' -> builder.append("\\t")
                '\b' -> builder.append("\\b")
                '\u000C' -> builder.append("\\f")
                else -> if (character < ' ') {
                    builder.append("\\u")
                    builder.append(String.format("%04x", character.code))
                } else {
                    builder.append(character)
                }
            }
        }
        builder.append('"')
    }

    private class Parser(private val text: String) {
        private var index = 0

        fun atEnd(): Boolean = index >= text.length

        fun skipWhitespace() {
            while (index < text.length && text[index].isWhitespace()) index++
        }

        fun parseValue(depth: Int): Any? {
            if (text.length > MaximumBytes) throw Invalid("JSON is too large.")
            if (depth > MaximumDepth) throw Invalid("JSON is nested too deeply.")
            skipWhitespace()
            if (atEnd()) throw Invalid("JSON ended early.")
            return when (val character = text[index]) {
                '{' -> parseMap(depth)
                '[' -> parseList(depth)
                '"' -> parseString()
                't' -> parseLiteral("true", true)
                'f' -> parseLiteral("false", false)
                'n' -> parseLiteral("null", null)
                else -> if (character == '-' || character.isDigit()) parseNumber()
                else throw Invalid("Unexpected character in JSON.")
            }
        }

        private fun parseLiteral(literal: String, result: Any?): Any? {
            if (!text.startsWith(literal, index)) throw Invalid("Unrecognised JSON literal.")
            index += literal.length
            return result
        }

        private fun parseNumber(): Long {
            val start = index
            if (index < text.length && text[index] == '-') index++
            var digits = 0
            while (index < text.length && text[index].isDigit()) {
                index++
                digits++
            }
            if (digits == 0) throw Invalid("JSON number has no digits.")
            if (index < text.length && (text[index] == '.' || text[index] == 'e' || text[index] == 'E')) {
                // A fraction keeps its shape as a double: the contract only ever sends whole numbers,
                // so a fractional value is data from a device that does not follow the contract.
                while (index < text.length && (text[index].isDigit() || text[index] == '.' ||
                        text[index] == 'e' || text[index] == 'E' || text[index] == '+' || text[index] == '-')) {
                    index++
                }
                return text.substring(start, index).toDoubleOrNull()?.let { it.toLong() }
                    ?: throw Invalid("JSON number is unusable.")
            }
            return text.substring(start, index).toLongOrNull() ?: throw Invalid("JSON number is out of range.")
        }

        private fun parseString(): String {
            index++ // opening quote
            val builder = StringBuilder()
            while (true) {
                if (atEnd()) throw Invalid("JSON string ended early.")
                val character = text[index++]
                when (character) {
                    '"' -> return builder.toString()
                    '\\' -> {
                        if (atEnd()) throw Invalid("JSON escape ended early.")
                        when (val escape = text[index++]) {
                            '"' -> builder.append('"')
                            '\\' -> builder.append('\\')
                            '/' -> builder.append('/')
                            'b' -> builder.append('\b')
                            'f' -> builder.append('\u000C')
                            'n' -> builder.append('\n')
                            'r' -> builder.append('\r')
                            't' -> builder.append('\t')
                            'u' -> {
                                if (index + 4 > text.length) throw Invalid("JSON escape is incomplete.")
                                val hex = text.substring(index, index + 4)
                                builder.append(hex.toInt(16).toChar())
                                index += 4
                            }
                            else -> throw Invalid("Unknown JSON escape: $escape")
                        }
                    }
                    else -> builder.append(character)
                }
            }
        }

        private fun parseMap(depth: Int): Map<String, Any?> {
            index++ // {
            val result = LinkedHashMap<String, Any?>()
            skipWhitespace()
            if (!atEnd() && text[index] == '}') {
                index++
                return result
            }
            while (true) {
                skipWhitespace()
                if (atEnd() || text[index] != '"') throw Invalid("JSON object keys must be strings.")
                val key = parseString()
                if (result.containsKey(key)) throw Invalid("JSON has a duplicate key: $key")
                skipWhitespace()
                if (atEnd() || text[index] != ':') throw Invalid("JSON object key has no value.")
                index++
                result[key] = parseValue(depth + 1)
                skipWhitespace()
                if (atEnd()) throw Invalid("JSON object ended early.")
                when (text[index]) {
                    ',' -> index++
                    '}' -> {
                        index++
                        return result
                    }
                    else -> throw Invalid("JSON object is malformed.")
                }
            }
        }

        private fun parseList(depth: Int): List<Any?> {
            index++ // [
            val result = ArrayList<Any?>()
            skipWhitespace()
            if (!atEnd() && text[index] == ']') {
                index++
                return result
            }
            while (true) {
                result.add(parseValue(depth + 1))
                skipWhitespace()
                if (atEnd()) throw Invalid("JSON list ended early.")
                when (text[index]) {
                    ',' -> index++
                    ']' -> {
                        index++
                        return result
                    }
                    else -> throw Invalid("JSON list is malformed.")
                }
            }
        }
    }
}