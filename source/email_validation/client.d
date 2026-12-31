/// The client: one address, credits, usage and the state of the service. Lists: `Client.bulk`.
module email_validation.client;

import core.time : Duration, seconds;
import email_validation.base_url : checkedBaseUrl, regionBaseUrl;
import email_validation.bulk : Bulk;
import email_validation.curl_transport : curlTransport;
import email_validation.errors;
import email_validation.http;
import email_validation.text;
import email_validation.vocabulary : errorCodes, sdkVersion;
import std.algorithm.comparison : max, min;
import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.json : JSONOptions, JSONValue;
import std.typecons : Nullable;

/// How a client works. Each has a default.
struct ClientOptions
{
    /**
    "us" or "eu"; the EU's checks and stores in the EU. Left out, it is the US. A blank or any other text is refused, a
    missing setting too, so give the default yourself: `environment.get("EV_REGION", "us")`.
    */
    Nullable!string region;
    /// In place of a region, such as a test server of your own. A blank one is refused.
    Nullable!string baseUrl;
    /// For each attempt; for a file upload and results the longest time without a byte moving.
    Duration timeout = 30.seconds;
    /// Attempts after the first one. Which calls are repeated: README.md.
    int maxRetries = 2;
    /// The longest wait before a retry; an answer that asks for more is thrown.
    Duration maxRetryWait = 10.seconds;
    /// Your own HTTP client; null is `curlTransport()`.
    Transport transport;
}

/// Options of a check.
struct ValidateOptions
{
    /// The one the person gave you the address from.
    string ipAddress;
    /// Whole seconds the API may spend, 5 to 15; its own default is 10.
    Nullable!int timeout;
    /// true checks again instead of reusing a recent result.
    Nullable!bool fresh;
    /// In place of the client's timeout for this call; zero is the client's.
    Duration requestTimeout;
}

/// Which usage to give.
struct UsageOptions
{
    /// The first and the last day, such as "2026-10-01".
    string from;
    /// ditto
    string to;
    /// "day" or "key".
    string groupBy;
    /// In place of the client's timeout for this call; zero is the client's.
    Duration requestTimeout;
}

/**
A client of the API: make one and share it. It keeps no connection open and never changes, so the threads of
`std.parallelism` can use the same one.

Answers are objects of `std.json`, such as `client.validate(email)["status"].str`. A failed call throws an
`EmailValidationException`; an argument that cannot be right throws an `ArgumentException` before anything is sent.
*/
final class Client
{
    private const string key;
    private const string baseUrl;
    private const Duration timeout;
    private const int maxRetries;
    private const Duration maxRetryWait;
    private Transport transport;
    private Bulk jobs;
    /// Time, for the tests of this SDK.
    package Hooks hooks;

    ///
    this(string apiKey, ClientOptions options = ClientOptions.init)
    {
        demand(isVisible(apiKey), "An API key is required (no whitespace).");
        demand(options.region.isNull || options.baseUrl.isNull, "Pass a region or a base URL, not both.");
        demand(options.timeout > Duration.zero, "The timeout must be a positive number of seconds.");
        key = apiKey;
        baseUrl = !options.baseUrl.isNull ? checkedBaseUrl(options.baseUrl.get)
            : regionBaseUrl(options.region.isNull ? "us" : options.region.get);
        timeout = min(options.timeout, longest);
        maxRetries = max(0, options.maxRetries);
        maxRetryWait = max(Duration.zero, options.maxRetryWait);
        transport = options.transport is null ? curlTransport() : options.transport;
        jobs = new Bulk(this);
        hooks = systemTime();
    }

    /// Checks one address. It goes in the body of a POST, never in a URL.
    JSONValue validate(string email, ValidateOptions options = ValidateOptions.init)
    {
        demand(isUtf8(email), "The email must be a UTF-8 text.");
        demand(isUtf8(options.ipAddress), "The IP address must be a UTF-8 text.");
        auto fields = ["email": JSONValue(email)];
        if (options.ipAddress !is null)
            fields["ip_address"] = options.ipAddress;
        if (!options.timeout.isNull)
            fields["timeout"] = options.timeout.get;
        if (!options.fresh.isNull)
            fields["fresh"] = options.fresh.get;
        Call call = {method: "POST", path: "/v1/validate", timeout: options.requestTimeout};
        call.json(JSONValue(fields));
        return object(call);
    }

    /// The account's credits: balance, debt, pending and lots.
    JSONValue credits(Duration requestTimeout = Duration.zero)
    {
        Call call = {method: "GET", path: "/v1/credits", timeout: requestTimeout};
        return object(call);
    }

    /// Credits used.
    JSONValue usage(UsageOptions options = UsageOptions.init)
    {
        const query = queryOf([Parameter("from", options.from), Parameter("to", options.to),
                Parameter("group_by", options.groupBy)]);
        Call call = {method: "GET", path: "/v1/usage" ~ query, timeout: options.requestTimeout};
        return object(call);
    }

    /// Whether the service is working; costs nothing.
    JSONValue status(Duration requestTimeout = Duration.zero)
    {
        Call call = {method: "GET", path: "/v1/status", timeout: requestTimeout};
        return object(call);
    }

    /// Lists: create a job, follow it, fetch its results.
    @property Bulk bulk()
    {
        return jobs;
    }

    /// A call whose answer is a JSON object.
    package JSONValue object(Call call)
    {
        enum longestAnswer = 10_000_000;
        Response head;
        ubyte[] text;
        send(call, (const Response given) {
            head = Response(given.status, given.headers.dup);
            text = null; // of an attempt before this one
        }, (scope const(ubyte)[] piece) {
            if (text.length + piece.length > longestAnswer)
                throw unexpected(head, "The API's answer is longer than 10,000,000 bytes.");
            text ~= piece;
        });
        const value = parseObject(text);
        if (value.isNull)
            throw unexpected(head, "The API answered with something other than JSON.");
        return value.get;
    }

    /**
    Sends a request by the retry rules. `accept` gets the status and the headers of a 2xx answer before anything of its
    body, and throws for one that is not wanted; `take` gets the body piece by piece.
    */
    package void send(Call call, void delegate(const Response head) accept,
            void delegate(scope const(ubyte)[] piece) take)
    {
        demand(call.timeout >= Duration.zero, "The request timeout must be a positive number of seconds.");
        for (int attempt = 0;; attempt++)
        {
            bool begun;
            try
                return once(call, accept, take, begun);
            catch (EmailValidationException e)
            {
                const wait = begun && call.streams ? noRetry : retryDelay(call, e, attempt);
                if (wait == noRetry)
                    throw e;
                hooks.pause(wait);
            }
        }
    }

    private void once(ref Call call, void delegate(const Response) accept,
            void delegate(scope const(ubyte)[]) take, ref bool begun)
    {
        enum longestError = 1_000_000;
        Throwable thrown; // by the caller's own code: it must not pass through the C code of libcurl
        Response head;
        bool answered;
        bool endless;
        ubyte[] errorText;

        bool receive(const Response given, scope const(ubyte)[] piece)
        {
            if (thrown !is null || endless)
                return false;
            try
            {
                if (!answered)
                {
                    head = Response(given.status, withoutKey(given.headers));
                    answered = true;
                    if (isSuccess(head.status))
                    {
                        accept(head);
                        begun = true;
                    }
                }
                if (piece.length == 0)
                    return true;
                if (isSuccess(head.status))
                    take(piece);
                else if (errorText.length + piece.length > longestError)
                    endless = true;
                else
                    errorText ~= piece;
                return !endless;
            }
            catch (Throwable t)
            {
                thrown = t;
                return false;
            }
        }

        try
        {
            const whole = transport(requestOf(call, &receive));
            if (!answered)
                receive(whole, whole.content);
        }
        catch (TransportException e)
        {
            if (thrown is null && !endless)
                throw e.failure == TransportFailure.noLibrary ? new MissingLibrary : connectionFailure(
                        e.failure == TransportFailure.timeout);
        }
        catch (Exception)
        {
            // whatever a transport throws can quote the request, the key included: nothing of it is passed on
            if (thrown is null && !endless)
                throw connectionFailure(false);
        }
        if (thrown !is null)
            throw thrown;
        if (!isSuccess(head.status))
            throw answerException(head, endless ? null : errorText);
    }

    private Request requestOf(ref Call call, bool delegate(const Response, scope const(ubyte)[]) receive)
    {
        auto headers = [
            Header("Authorization", "Bearer " ~ key), Header("Accept", call.accept),
            Header("User-Agent", "email-validation-d/" ~ sdkVersion)
        ];
        if (call.contentType !is null)
            headers ~= Header("Content-Type", call.contentType);
        if (call.range !is null)
            headers ~= Header("Range", call.range);
        if (call.key !is null)
            headers ~= Header("Idempotency-Key", call.key);
        Request request = {
            method: call.method, url: baseUrl ~ call.path, headers: headers, content: call.content,
            timeout: call.timeout == Duration.zero ? timeout : min(call.timeout, longest),
            drain: slowLine(call.content.length), transfer: call.transfer, receive: receive
        };
        return request;
    }

    /// The seconds before the next attempt; `noRetry` when there is none.
    private Duration retryDelay(ref Call call, EmailValidationException e, int attempt)
    {
        if (attempt >= maxRetries || cast(MissingLibrary) e)
            return noRetry;
        const free = call.method == "GET" || call.key !is null; // a second time costs nothing
        if (cast(ConnectionException) e)
            return free ? backoff(attempt) : noRetry;
        // 409 with Retry-After: the first upload with this key is still being stored
        const storing = e.status == 409 && call.key !is null && !e.retryAfter.isNull;
        const busy = (e.status == 429 || e.status == 503) && e.code != "key_daily_cap" && (free || isOurs(e));
        if (!storing && !busy)
            return noRetry;
        if (e.retryAfter.isNull)
        {
            const wait = backoff(attempt);
            return wait <= maxRetryWait ? wait : noRetry;
        }
        return e.retryAfter.get <= maxRetryWait.total!"seconds" ? e.retryAfter.get.seconds : noRetry;
    }

    /// The exception of an answer outside 2xx.
    private EmailValidationException answerException(const Response head, const(ubyte)[] content)
    {
        const body = parseObject(content);
        const envelope = body.isNull ? JSONValue(null) : field(body.get, "error");
        const code = textOf(envelope, "code");
        const known = errorCodes.canFind(code);
        const message = textOf(envelope, "message");
        const id = textOf(envelope, "request_id");
        Failure failure = {
            status: head.status,
            code: known ? code : "unexpected_response",
            message: !known ? "Unexpected HTTP " ~ head.status.to!string ~ " from the API."
                : message is null || quotesRequest(message) ? code : message,
            requestId: id is null || quotesRequest(id) ? headerOf(head.headers, "X-Request-Id") : id,
            retryAfter: retryAfterOf(headerOf(head.headers, "Retry-After"), hooks.clock()),
            contentRange: headerOf(head.headers, "Content-Range")
        };
        return exceptionOf(failure);
    }

    /// Whether a text holds 12 characters of the key in a row, a shorter key as a whole, or an address (an @, or the
    /// %40 a URL has for it): a proxy in front of the API can repeat the request, and an error's text ends in logs.
    private bool quotesRequest(const(char)[] text)
    {
        if (text.canFind('@') || text.canFind("%40"))
            return true;
        const run = min(12, key.length);
        foreach (start; 0 .. key.length - run + 1)
        {
            if (text.canFind(key[start .. start + run]))
                return true;
        }
        return false;
    }

    /// Without the headers that quote the key or an address: a request id and more of them go into exceptions.
    private Header[] withoutKey(const Header[] headers)
    {
        Header[] kept;
        foreach (header; headers)
        {
            if (isUtf8(header.value) && !quotesRequest(header.value))
                kept ~= header;
        }
        return kept;
    }
}

/// What one call sends.
package struct Call
{
    string method;
    string path;
    const(ubyte)[] content;
    string contentType;
    string accept = "application/json";
    string range;
    string key;
    /// A file goes up or results come down.
    bool transfer;
    /// The body goes to the caller as it arrives, so a second attempt would repeat it.
    bool streams;
    Duration timeout;

    void json(const JSONValue value)
    {
        content = cast(const(ubyte)[]) value.toString(JSONOptions.doNotEscapeSlashes);
        contentType = "application/json";
    }
}

package struct Parameter
{
    string name;
    /// null: not sent.
    string value;

    this(string name, string value)
    {
        this.name = name;
        this.value = value;
    }

    this(string name, Nullable!bool value)
    {
        this(name, value.isNull ? null : value.get ? "true" : "false");
    }
}

package string queryOf(const Parameter[] parameters)
{
    string query;
    foreach (parameter; parameters)
    {
        if (parameter.value !is null)
            query ~= (query.length ? "&" : "?") ~ parameter.name ~ "=" ~ percentEncode(parameter.value);
    }
    return query;
}

/// The exception of a 2xx answer that is not what the API sends.
package UnexpectedResponseException unexpected(const Response head, string message)
{
    return new UnexpectedResponseException(Failure(head.status, "unexpected_response", message,
            headerOf(head.headers, "X-Request-Id")));
}

/// Time as the client sees it.
package struct Hooks
{
    /// Seconds since 1970.
    double delegate() clock = null;
    /// Seconds that never jump.
    double delegate() ticks = null;
    void delegate(Duration) pause = null;
}

package Hooks systemTime()
{
    import core.thread : Thread;
    import core.time : MonoTime;
    import std.datetime.systime : Clock, unixTimeToStdTime;

    return Hooks(() => (Clock.currStdTime - unixTimeToStdTime(0)) / 1e7,
            () => (MonoTime.currTime - MonoTime.zero).total!"usecs" / 1e6,
            (Duration wait) => Thread.sleep(wait));
}

private final class MissingLibrary : ConnectionException
{
    this()
    {
        super(Failure(0, "connection_error",
                "libcurl could not be loaded or started. The SDK needs it at run time; README.md names the package."));
    }
}

private enum Duration noRetry = Duration.min;
private enum Duration longest = 1_000_000_000.seconds;

private bool isSuccess(int status)
{
    return status >= 200 && status <= 299;
}

private JSONValue field(const JSONValue object, string name)
{
    const found = name in object;
    return found ? *found : JSONValue(null);
}

/// The time that 128 KiB per second takes for this many bytes, 4 MiB at most: what a system buffers of an upload.
private Duration slowLine(size_t size)
{
    import core.time : msecs;

    return msecs(cast(long) min(size, 4 * 1024 * 1024) * 1000 / (128 * 1024));
}

/// min(8, 0.5 x 2^attempt) seconds, the upper half of it at random.
private Duration backoff(int attempt)
{
    import core.time : msecs;
    import std.random : uniform;

    const base = min(8000, 500 << min(attempt, 10));
    return msecs(base / 2 + uniform!"[]"(0, base / 2));
}

/// Whether a 429 or 503 comes from our API, which then has charged nothing: our error code and a request id of ours.
/// One from a proxy in between does not say whether the API got the request.
private bool isOurs(EmailValidationException e)
{
    return e.code != "unexpected_response" && e.requestId.startsWith("req_");
}
