/// Webhook signatures (the Standard Webhooks scheme): HMAC-SHA256 over "<id>.<timestamp>.<raw body>".
module email_validation.webhooks;

import core.time : Duration, seconds;
import email_validation.client : systemTime;
import email_validation.errors : WebhookVerificationException;
import email_validation.http : Header;
import email_validation.text : isDigits, number, parseObject;
import email_validation.vocabulary : defaultWebhookTolerance;
import std.algorithm.iteration : splitter;
import std.algorithm.searching : endsWith, startsWith;
import std.array : join;
import std.base64 : Base64;
import std.json : JSONValue;
import std.string : representation;
import std.uni : sicmp;

/**
Checks that a delivery is genuine and recent, and gives its event: an object with type, timestamp and data.

A delivery that is sent again keeps its webhook-id: use it to handle each event once.

Params:
    payload = the request's body exactly as it came, bytes or a string, before any JSON library read it
    headers = the request's headers, names in any case: a list of `Header`, a `string[string]` or a `string[][string]`
    secret = the endpoint's (whsec_...)
    tolerance = how far the timestamp may be from now
    now = seconds since 1970, for your own tests; -1 is the time of this computer

Throws: `WebhookVerificationException` for a delivery that is not to be trusted
*/
JSONValue verifyWebhook(const(void)[] payload, const Header[] headers, string secret,
        Duration tolerance = defaultWebhookTolerance.seconds, long now = -1)
{
    const content = cast(const(ubyte)[]) payload;
    const id = headerText(headers, "webhook-id");
    const timestamp = headerText(headers, "webhook-timestamp");
    const signatures = headerText(headers, "webhook-signature");
    require(id.length && timestamp.length && signatures.length, "Missing webhook headers.");
    require(isDigits(timestamp) && timestamp.length <= 12, "Invalid webhook timestamp.");
    const time = now < 0 ? systemTime().clock() : now;
    const distance = time - number(timestamp);
    require((distance < 0 ? -distance : distance) <= tolerance.total!"msecs" / 1e3,
            "Webhook timestamp is outside the allowed tolerance.");

    const expected = signatureOf(secret, id, timestamp, content);
    bool matched;
    // by bytes: a stranger's header need not be UTF-8
    foreach (bytes; signatures.representation.splitter!(c => c == ' ' || c == '\t'))
    {
        const word = cast(string) bytes;
        // a server that joins repeated headers with ", " leaves a comma behind
        const entry = word.endsWith(",") ? word[0 .. $ - 1] : word;
        if (entry.startsWith("v1,") && isSame(decoded(entry[3 .. $]), expected[]))
            matched = true;
    }
    require(matched, "No webhook signature matched.");
    const event = parseObject(content);
    require(!event.isNull, "The webhook body is not JSON.");
    return event.get;
}

/// ditto
JSONValue verifyWebhook(const(void)[] payload, const string[string] headers, string secret,
        Duration tolerance = defaultWebhookTolerance.seconds, long now = -1)
{
    Header[] list;
    foreach (name, value; headers)
        list ~= Header(name, value);
    return verifyWebhook(payload, list, secret, tolerance, now);
}

/// ditto
JSONValue verifyWebhook(const(void)[] payload, const string[][string] headers, string secret,
        Duration tolerance = defaultWebhookTolerance.seconds, long now = -1)
{
    Header[] list;
    foreach (name, values; headers)
    {
        foreach (value; values)
            list ~= Header(name, value);
    }
    return verifyWebhook(payload, list, secret, tolerance, now);
}

/// The webhook-signature value of a payload, for your own tests.
string signWebhook(string messageId, long timestamp, const(void)[] payload, string secret)
{
    import std.conv : to;

    const signature = signatureOf(secret, messageId, timestamp.to!string, cast(const(ubyte)[]) payload);
    return "v1," ~ Base64.encode(signature[]).idup;
}

private void require(bool right, string message)
{
    if (!right)
        throw new WebhookVerificationException(message);
}

/// The values of a header joined with a space; empty when it is missing.
private string headerText(const Header[] headers, string name)
{
    string[] found;
    foreach (header; headers)
    {
        if (sicmp(header.name, name) == 0)
            found ~= header.value;
    }
    return found.join(" ");
}

private ubyte[32] signatureOf(string secret, string id, string timestamp, const(ubyte)[] content)
{
    import std.digest.hmac : HMAC;
    import std.digest.sha : SHA256;

    require(secret.length > 0, "Missing webhook secret.");
    const key = decoded(secret.startsWith("whsec_") ? secret["whsec_".length .. $] : secret);
    require(key.length > 0, "The webhook secret is not valid (expected whsec_ followed by base64).");
    auto mac = HMAC!SHA256(key);
    mac.put(id.representation);
    mac.put(".".representation);
    mac.put(timestamp.representation);
    mac.put(".".representation);
    mac.put(content);
    return mac.finish();
}

/// Strict base64 with its padding; empty for anything else.
private const(ubyte)[] decoded(string text)
{
    try
        return Base64.decode(text);
    catch (Exception)
        return null;
}

/// Every byte is looked at, so the time says nothing about where two values differ.
private bool isSame(const(ubyte)[] a, const(ubyte)[] b)
{
    if (a.length != b.length)
        return false;
    uint difference;
    foreach (i, value; a)
        difference |= value ^ b[i];
    return difference == 0;
}
