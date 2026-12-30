/// Small helpers for texts, JSON and dates. Not part of what you use.
module email_validation.text;

import std.algorithm.searching : canFind, countUntil, endsWith;
import std.ascii : isDigit;
import std.json : JSONException, JSONOptions, JSONType, JSONValue, parseJSON;
import std.string : split, strip;
import std.typecons : Nullable, nullable;
import std.utf : validate;

package:

bool isDigits(const(char)[] text)
{
    foreach (char c; text)
    {
        if (!isDigit(c))
            return false;
    }
    return text.length > 0;
}

/// Whether a text holds something, and only characters that a header takes: visible ASCII without spaces.
bool isVisible(const(char)[] text)
{
    foreach (char c; text)
    {
        if (c < '!' || c > '~')
            return false;
    }
    return text.length > 0;
}

bool isUtf8(const(char)[] text)
{
    try
        validate(text);
    catch (Exception)
        return false;
    return true;
}

/// Digits as a number; one that is too large counts as the largest.
long number(const(char)[] digits)
{
    long value;
    foreach (char c; digits)
    {
        if (value > (long.max - 9) / 10)
            return long.max;
        value = value * 10 + (c - '0');
    }
    return value;
}

string percentEncode(const(char)[] text)
{
    enum hex = "0123456789ABCDEF";
    string encoded;
    foreach (char c; text)
    {
        if (isDigit(c) || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || "._~-".canFind(c))
            encoded ~= c;
        else
            encoded ~= ['%', hex[c >> 4], hex[c & 15]];
    }
    return encoded;
}

/// The JSON object in these bytes; nothing when they are not one.
Nullable!JSONValue parseObject(const(ubyte)[] bytes)
{
    const text = cast(const(char)[]) bytes;
    try
    {
        validate(text);
        // the depth is limited: a text of brackets alone would use up the stack
        auto value = parseJSON(text, 64, JSONOptions.strictParsing);
        if (value.type == JSONType.object)
            return nullable(value);
    }
    catch (Exception)
    {
        // more than JSONException: a number that is too large is a ConvException
    }
    return Nullable!JSONValue.init;
}

/// The text under a name of an object; null when there is none.
string textOf(const JSONValue object, string name)
{
    if (object.type != JSONType.object)
        return null;
    const found = name in object;
    return found && found.type == JSONType.string ? found.str : null;
}

/// The whole seconds of a Retry-After header, digits or an HTTP date; nothing for anything else.
Nullable!long retryAfterOf(string value, double now)
{
    import std.math.rounding : ceil;

    const text = value.strip;
    if (isDigits(text))
        return nullable(number(text));
    const at = httpDate(text);
    if (at.isNull)
        return Nullable!long.init;
    const wait = at.get - now;
    return nullable(wait > 0 ? cast(long) ceil(wait) : 0L);
}

private immutable string[] monthNames = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
];
private immutable string[] dayNames = [
    "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"
];

/// An HTTP date in any of its three forms (RFC 9110, section 5.6.7) as seconds since 1970; nothing for anything else.
private Nullable!long httpDate(string text)
{
    const nothing = Nullable!long.init;
    const words = text.split(" ");
    if (words.length == 6 && words[5] == "GMT" && isDay(words[0], ",", false) && words[1].length == 2
            && words[3].length == 4)
        return moment(words[1], words[2], words[3], words[4]);
    if (words.length == 4 && words[3] == "GMT" && isDay(words[0], ",", true))
    {
        const parts = words[1].split("-");
        if (parts.length != 3 || parts[0].length != 2 || parts[2].length != 2 || !isDigits(parts[2]))
            return nothing;
        return moment(parts[0], parts[1], (number(parts[2]) < 69 ? "20" : "19") ~ parts[2], words[2]);
    }
    // the day of the last form has a width of two: "Nov  6"
    if (text.length == 24 && words.length >= 5 && isDay(words[0], "", false) && text[7] == ' ' && text[10] == ' ')
        return moment(text[8] == ' ' ? text[9 .. 10] : text[8 .. 10], text[4 .. 7], text[20 .. 24], text[11 .. 20]
                .strip);
    return nothing;
}

private bool isDay(const(char)[] word, string end, bool whole)
{
    foreach (name; dayNames)
    {
        if (word == (whole ? name : name[0 .. 3]) ~ end)
            return true;
    }
    return false;
}

private Nullable!long moment(string day, string month, string year, string time)
{
    import std.datetime.date : DateTime;

    const place = monthNames.countUntil(month);
    const clock = time.split(":");
    if (place < 0 || clock.length != 3 || !isDigits(day) || !isDigits(year))
        return Nullable!long.init;
    foreach (part; clock)
    {
        if (part.length != 2 || !isDigits(part))
            return Nullable!long.init;
    }
    try
    {
        const at = DateTime(cast(int) number(year), cast(int) place + 1, cast(int) number(day),
                cast(int) number(clock[0]), cast(int) number(clock[1]), cast(int) number(clock[2]));
        return nullable((at - DateTime(1970, 1, 1)).total!"seconds");
    }
    catch (Exception) // a day or a time that does not exist
        return Nullable!long.init;
}
