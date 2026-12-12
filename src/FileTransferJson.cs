using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Stable, bounded JSON writer and reader for control messages. It deliberately replaces the
    /// general-purpose serializer for the wire so the exact protocol key spellings are guaranteed.
    /// </summary>
    internal static class FileTransferJson
    {
        private const int MaximumDepth = 32;
        private const int MaximumTextLength = 16 * 1024 * 1024;

        public static string Write(object value)
        {
            var builder = new StringBuilder(256);
            WriteValue(builder, value, 0);
            return builder.ToString();
        }

        public static object Parse(string text)
        {
            if (text == null) throw new InvalidDataException("A control message was empty.");
            if (text.Length > MaximumTextLength)
            {
                throw new InvalidDataException("A control message exceeded the 16 MiB JSON limit.");
            }
            var reader = new Reader(text);
            reader.SkipWhitespace();
            var value = reader.ReadValue(0);
            reader.SkipWhitespace();
            if (!reader.AtEnd) throw new InvalidDataException("A control message had trailing JSON content.");
            return value;
        }

        public static IDictionary<string, object> ParseObject(string text)
        {
            var value = Parse(text) as IDictionary<string, object>;
            if (value == null) throw new InvalidDataException("A control message was not a JSON object.");
            return value;
        }

        public static IDictionary<string, object> NewObject()
        {
            return new Dictionary<string, object>(StringComparer.Ordinal);
        }

        public static string GetString(IDictionary<string, object> source, string name, string fallback)
        {
            object value;
            if (source == null || !source.TryGetValue(name, out value) || value == null) return fallback;
            var text = value as string;
            if (text != null) return text;
            throw new InvalidDataException("The \"" + name + "\" field must be a string.");
        }

        public static string RequireString(IDictionary<string, object> source, string name, int maximumLength)
        {
            var text = GetString(source, name, null);
            if (string.IsNullOrEmpty(text))
            {
                throw new InvalidDataException("The \"" + name + "\" field is required.");
            }
            if (maximumLength > 0 && text.Length > maximumLength)
            {
                throw new InvalidDataException("The \"" + name + "\" field is too long.");
            }
            return text;
        }

        public static long GetLong(IDictionary<string, object> source, string name, long fallback)
        {
            object value;
            if (source == null || !source.TryGetValue(name, out value) || value == null) return fallback;
            if (value is long) return (long)value;
            if (value is double)
            {
                var number = (double)value;
                if (number < long.MinValue || number > long.MaxValue)
                {
                    throw new InvalidDataException("The \"" + name + "\" field is out of range.");
                }
                return (long)number;
            }
            throw new InvalidDataException("The \"" + name + "\" field must be a number.");
        }

        public static int GetInt(IDictionary<string, object> source, string name, int fallback)
        {
            var value = GetLong(source, name, fallback);
            if (value < int.MinValue || value > int.MaxValue)
            {
                throw new InvalidDataException("The \"" + name + "\" field is out of range.");
            }
            return (int)value;
        }

        public static bool GetBool(IDictionary<string, object> source, string name, bool fallback)
        {
            object value;
            if (source == null || !source.TryGetValue(name, out value) || value == null) return fallback;
            if (value is bool) return (bool)value;
            throw new InvalidDataException("The \"" + name + "\" field must be true or false.");
        }

        public static List<object> GetArray(IDictionary<string, object> source, string name)
        {
            object value;
            if (source == null || !source.TryGetValue(name, out value) || value == null)
            {
                return new List<object>();
            }
            var list = value as List<object>;
            if (list == null)
            {
                throw new InvalidDataException("The \"" + name + "\" field must be an array.");
            }
            return list;
        }

        private static void WriteValue(StringBuilder builder, object value, int depth)
        {
            if (depth > MaximumDepth) throw new InvalidDataException("JSON nesting is too deep.");
            if (value == null)
            {
                builder.Append("null");
                return;
            }

            var text = value as string;
            if (text != null)
            {
                WriteString(builder, text);
                return;
            }
            if (value is bool)
            {
                builder.Append(((bool)value) ? "true" : "false");
                return;
            }
            if (value is int || value is long || value is short || value is byte)
            {
                builder.Append(Convert.ToInt64(value, CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture));
                return;
            }
            if (value is double || value is float)
            {
                var number = Convert.ToDouble(value, CultureInfo.InvariantCulture);
                if (double.IsNaN(number) || double.IsInfinity(number))
                {
                    throw new InvalidDataException("JSON numbers cannot be NaN or infinite.");
                }
                builder.Append(number.ToString("R", CultureInfo.InvariantCulture));
                return;
            }

            var map = value as IDictionary<string, object>;
            if (map != null)
            {
                builder.Append('{');
                var first = true;
                foreach (var pair in map)
                {
                    if (!first) builder.Append(',');
                    first = false;
                    WriteString(builder, pair.Key);
                    builder.Append(':');
                    WriteValue(builder, pair.Value, depth + 1);
                }
                builder.Append('}');
                return;
            }

            var longs = value as IEnumerable<long>;
            if (longs != null)
            {
                builder.Append('[');
                var first = true;
                foreach (var item in longs)
                {
                    if (!first) builder.Append(',');
                    first = false;
                    builder.Append(item.ToString(CultureInfo.InvariantCulture));
                }
                builder.Append(']');
                return;
            }

            var ints = value as IEnumerable<int>;
            if (ints != null)
            {
                builder.Append('[');
                var first = true;
                foreach (var item in ints)
                {
                    if (!first) builder.Append(',');
                    first = false;
                    builder.Append(item.ToString(CultureInfo.InvariantCulture));
                }
                builder.Append(']');
                return;
            }

            var strings = value as IEnumerable<string>;
            if (strings != null)
            {
                builder.Append('[');
                var first = true;
                foreach (var item in strings)
                {
                    if (!first) builder.Append(',');
                    first = false;
                    WriteString(builder, item);
                }
                builder.Append(']');
                return;
            }

            var list = value as IEnumerable<object>;
            if (list != null)
            {
                builder.Append('[');
                var first = true;
                foreach (var item in list)
                {
                    if (!first) builder.Append(',');
                    first = false;
                    WriteValue(builder, item, depth + 1);
                }
                builder.Append(']');
                return;
            }

            throw new InvalidDataException("Unsupported JSON value type: " + value.GetType().Name);
        }

        private static void WriteString(StringBuilder builder, string text)
        {
            if (text == null)
            {
                builder.Append("null");
                return;
            }
            builder.Append('"');
            for (var index = 0; index < text.Length; index++)
            {
                var character = text[index];
                switch (character)
                {
                    case '"': builder.Append("\\\""); break;
                    case '\\': builder.Append("\\\\"); break;
                    case '\b': builder.Append("\\b"); break;
                    case '\f': builder.Append("\\f"); break;
                    case '\n': builder.Append("\\n"); break;
                    case '\r': builder.Append("\\r"); break;
                    case '\t': builder.Append("\\t"); break;
                    default:
                        if (character < ' ' || character == '\u007f')
                        {
                            builder.Append("\\u");
                            builder.Append(((int)character).ToString("x4", CultureInfo.InvariantCulture));
                        }
                        else if (char.IsSurrogate(character))
                        {
                            if (char.IsHighSurrogate(character) && index + 1 < text.Length && char.IsLowSurrogate(text[index + 1]))
                            {
                                builder.Append(character);
                                builder.Append(text[index + 1]);
                                index++;
                            }
                            else
                            {
                                builder.Append("\\u");
                                builder.Append(((int)character).ToString("x4", CultureInfo.InvariantCulture));
                            }
                        }
                        else
                        {
                            builder.Append(character);
                        }
                        break;
                }
            }
            builder.Append('"');
        }

        private sealed class Reader
        {
            private readonly string text;
            private int position;

            public Reader(string text)
            {
                this.text = text;
            }

            public bool AtEnd
            {
                get { return position >= text.Length; }
            }

            public void SkipWhitespace()
            {
                while (position < text.Length)
                {
                    var character = text[position];
                    if (character == ' ' || character == '\t' || character == '\r' || character == '\n')
                    {
                        position++;
                        continue;
                    }
                    break;
                }
            }

            public object ReadValue(int depth)
            {
                if (depth > MaximumDepth) throw new InvalidDataException("JSON nesting is too deep.");
                SkipWhitespace();
                if (AtEnd) throw new InvalidDataException("JSON ended unexpectedly.");
                var character = text[position];
                switch (character)
                {
                    case '{': return ReadObject(depth);
                    case '[': return ReadArray(depth);
                    case '"': return ReadString();
                    case 't': Expect("true"); return true;
                    case 'f': Expect("false"); return false;
                    case 'n': Expect("null"); return null;
                    default: return ReadNumber();
                }
            }

            private IDictionary<string, object> ReadObject(int depth)
            {
                var result = new Dictionary<string, object>(StringComparer.Ordinal);
                position++;
                SkipWhitespace();
                if (!AtEnd && text[position] == '}')
                {
                    position++;
                    return result;
                }
                while (true)
                {
                    SkipWhitespace();
                    if (AtEnd || text[position] != '"')
                    {
                        throw new InvalidDataException("JSON object keys must be strings.");
                    }
                    var name = ReadString();
                    SkipWhitespace();
                    if (AtEnd || text[position] != ':')
                    {
                        throw new InvalidDataException("JSON object entries need a colon.");
                    }
                    position++;
                    var value = ReadValue(depth + 1);
                    if (result.ContainsKey(name))
                    {
                        throw new InvalidDataException("JSON object repeated the \"" + name + "\" key.");
                    }
                    result[name] = value;
                    SkipWhitespace();
                    if (AtEnd) throw new InvalidDataException("JSON object was not closed.");
                    if (text[position] == ',')
                    {
                        position++;
                        continue;
                    }
                    if (text[position] == '}')
                    {
                        position++;
                        return result;
                    }
                    throw new InvalidDataException("JSON object entries must be separated by commas.");
                }
            }

            private List<object> ReadArray(int depth)
            {
                var result = new List<object>();
                position++;
                SkipWhitespace();
                if (!AtEnd && text[position] == ']')
                {
                    position++;
                    return result;
                }
                while (true)
                {
                    result.Add(ReadValue(depth + 1));
                    SkipWhitespace();
                    if (AtEnd) throw new InvalidDataException("JSON array was not closed.");
                    if (text[position] == ',')
                    {
                        position++;
                        continue;
                    }
                    if (text[position] == ']')
                    {
                        position++;
                        return result;
                    }
                    throw new InvalidDataException("JSON array items must be separated by commas.");
                }
            }

            private string ReadString()
            {
                position++;
                var builder = new StringBuilder();
                while (true)
                {
                    if (AtEnd) throw new InvalidDataException("JSON string was not closed.");
                    var character = text[position++];
                    if (character == '"') return builder.ToString();
                    if (character != '\\')
                    {
                        if (character < ' ')
                        {
                            throw new InvalidDataException("JSON strings cannot contain raw control characters.");
                        }
                        builder.Append(character);
                        continue;
                    }
                    if (AtEnd) throw new InvalidDataException("JSON escape was incomplete.");
                    var escape = text[position++];
                    switch (escape)
                    {
                        case '"': builder.Append('"'); break;
                        case '\\': builder.Append('\\'); break;
                        case '/': builder.Append('/'); break;
                        case 'b': builder.Append('\b'); break;
                        case 'f': builder.Append('\f'); break;
                        case 'n': builder.Append('\n'); break;
                        case 'r': builder.Append('\r'); break;
                        case 't': builder.Append('\t'); break;
                        case 'u':
                            if (position + 4 > text.Length) throw new InvalidDataException("JSON Unicode escape was incomplete.");
                            int code;
                            if (!int.TryParse(text.Substring(position, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code))
                            {
                                throw new InvalidDataException("JSON Unicode escape was invalid.");
                            }
                            builder.Append((char)code);
                            position += 4;
                            break;
                        default:
                            throw new InvalidDataException("JSON escape \\" + escape + " is not supported.");
                    }
                }
            }

            private object ReadNumber()
            {
                var start = position;
                if (!AtEnd && (text[position] == '-' || text[position] == '+')) position++;
                var digits = 0;
                var fractional = false;
                var exponent = false;
                while (!AtEnd)
                {
                    var character = text[position];
                    if (character >= '0' && character <= '9')
                    {
                        digits++;
                        position++;
                        continue;
                    }
                    if (character == '.' && !fractional && !exponent)
                    {
                        fractional = true;
                        position++;
                        continue;
                    }
                    if ((character == 'e' || character == 'E') && !exponent)
                    {
                        exponent = true;
                        position++;
                        if (!AtEnd && (text[position] == '-' || text[position] == '+')) position++;
                        continue;
                    }
                    break;
                }
                if (digits == 0) throw new InvalidDataException("JSON contained an invalid number.");
                var token = text.Substring(start, position - start);
                long whole;
                if (!fractional && !exponent &&
                    long.TryParse(token, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out whole))
                {
                    return whole;
                }
                double number;
                if (!double.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out number))
                {
                    throw new InvalidDataException("JSON contained an invalid number.");
                }
                return number;
            }

            private void Expect(string literal)
            {
                if (position + literal.Length > text.Length ||
                    !string.Equals(text.Substring(position, literal.Length), literal, StringComparison.Ordinal))
                {
                    throw new InvalidDataException("JSON expected " + literal + ".");
                }
                position += literal.Length;
            }
        }
    }
}