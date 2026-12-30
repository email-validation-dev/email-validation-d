/// What a base URL must look like. Not part of what you use.
module email_validation.base_url;

import email_validation.errors : demand;
import email_validation.text : isDigits;
import email_validation.vocabulary : defaultBaseUrl, euBaseUrl;
import std.algorithm.searching : any, canFind, startsWith;
import std.ascii : isHexDigit;
import std.conv : parse;
import std.string : indexOf, lastIndexOf, strip, stripRight, toLower;
import std.utf : byCodeUnit;

package:

/// Anything but us and eu is refused, a blank text too: a wrong word must not send the addresses of a customer in the
/// EU to the US.
string regionBaseUrl(string region)
{
    switch (region.strip.toLower)
    {
    case "us":
        return defaultBaseUrl;
    case "eu":
        return euBaseUrl;
    default:
        demand(false, `The region must be "us" or "eu" (leave it out for the US).`);
        assert(0);
    }
}

string checkedBaseUrl(string url)
{
    demand(isBaseUrl(url), "The base URL must be an https URL that names a host (plain http only to localhost).");
    return url.stripRight("/");
}

private bool isBaseUrl(string url)
{
    // a query or a fragment would swallow the path of every call
    if (url.byCodeUnit.any!(c => c <= ' ' || c >= '\x7f' || c == '?' || c == '#' || c == '\\'))
        return false;
    if (url.startsWith("https://"))
    {
        const place = placeOf(url["https://".length .. $]);
        const host = place[0 .. hostLength(place)];
        return namesHost(host.startsWith("[") ? host[1 .. $ - 1] : host) && isPort(place[host.length .. $]);
    }
    if (!url.startsWith("http://"))
        return false;
    // plain http only to this machine
    const rest = url["http://".length .. $];
    const slash = rest.indexOf('/');
    const place = slash < 0 ? rest : rest[0 .. slash];
    foreach (host; ["localhost", "127.0.0.1", "[::1]"])
    {
        if (place.startsWith(host) && isPort(place[host.length .. $]))
            return true;
    }
    return false;
}

/// Host and port, without a user name in front.
private string placeOf(string rest)
{
    const slash = rest.indexOf('/');
    const authority = slash < 0 ? rest : rest[0 .. slash];
    return authority[authority.lastIndexOf('@') + 1 .. $];
}

private size_t hostLength(string place)
{
    if (place.startsWith("["))
    {
        const end = place.indexOf(']');
        return end < 0 ? 0 : end + 1;
    }
    const colon = place.indexOf(':');
    return colon < 0 ? place.length : colon;
}

private bool isPort(string rest)
{
    return rest.length == 0 || rest == ":" || (rest[0] == ':' && isDigits(rest[1 .. $]));
}

/// Whether a host, percent-decoded, holds something other than dots and colons, and no space or control character.
private bool namesHost(string host)
{
    bool named;
    while (host.length)
    {
        char c = host[0];
        host = host[1 .. $];
        if (c == '%')
        {
            if (host.length < 2 || !isHexDigit(host[0]) || !isHexDigit(host[1]))
                return false;
            auto digits = host[0 .. 2];
            c = cast(char) parse!uint(digits, 16);
            host = host[2 .. $];
        }
        if (c <= ' ' || c == '\x7f')
            return false;
        named = named || (c != '.' && c != ':');
    }
    return named;
}
