/// The built-in transport: libcurl, through the binding in D's standard library. libcurl is loaded at run time.
module email_validation.curl_transport;

import core.memory : GC;
import core.time : Duration, MonoTime;
import email_validation.http;
import email_validation.text : isDigits;
import etc.c.curl : CurlCode = CurlError, CurlHttpVersion, CurlOption, CurlProto, curl_slist;
import std.algorithm.searching : startsWith;
import std.net.curl : Curl, CurlException, ThrowOnError;
import std.string : indexOf, strip, toStringz;

/**
The transport a client uses when you give it none. Every attempt has a connection of its own. Certificates are always
checked, for the name of the host too, and there is no way to switch that off. Redirects are never followed, and proxy
settings of the environment are not used.

Params:
    caFile = a file of certificate authorities (PEM) in place of the system's, for a test server of your own
*/
Transport curlTransport(string caFile = null)
{
    return (Request request) => perform(request, caFile);
}

private Response perform(Request request, string caFile)
{
    // An older libcurl leaves writing to OpenSSL, and then a server that hung up sends this thread a SIGPIPE, which
    // would end the program. It is held back until the connection is closed, and one of this call is taken away.
    version (linux)
    {
        import core.sys.posix.signal;

        sigset_t pipe, before, waiting;
        sigemptyset(&pipe);
        sigaddset(&pipe, SIGPIPE);
        sigpending(&waiting);
        pthread_sigmask(SIG_BLOCK, &pipe, &before);
        scope (exit)
        {
            const timespec atOnce;
            if (sigismember(&waiting, SIGPIPE) != 1)
                sigtimedwait(&pipe, null, &atOnce);
            pthread_sigmask(SIG_SETMASK, &before, null);
        }
    }

    Curl curl;
    try
        curl.initialize();
    catch (CurlException)
        throw new TransportException(TransportFailure.noLibrary);
    scope (exit)
        curl.shutdown();

    try
        return exchange(curl, request, caFile);
    catch (CurlException)
        // an option that this libcurl does not take: never go on without it
        throw new TransportException(TransportFailure.unreachable);
}

private Response exchange(ref Curl curl, Request request, string caFile)
{
    connectionOptions(curl, caFile);
    // libcurl reads the headers from here, so they live until the end of this function
    curl_slist[] headers;
    requestOptions(curl, request, headers);
    // libcurl's own memory is not searched for references to them
    GC.addRoot(headers.ptr);
    scope (exit)
        GC.removeRoot(headers.ptr);

    Response head;
    bool complete; // the headers of the final answer are there
    bool stopped; // the SDK wants no more of it
    bool timedOut;
    auto lastMove = MonoTime.currTime;

    bool hand(scope const(ubyte)[] piece)
    {
        if (request.receive is null) // a request of your own that wants the whole body in the answer
            head.content ~= piece;
        else if (!stopped && !request.receive(head, piece))
            stopped = true;
        // the time that the caller took for the piece does not count
        lastMove = MonoTime.currTime;
        return !stopped;
    }

    curl.onReceiveHeader = (in char[] line) {
        lastMove = MonoTime.currTime;
        if (complete)
            return; // trailers
        if (line.startsWith("HTTP/"))
            head = Response(statusOf(line));
        else if (line.strip.length)
        {
            const colon = line.indexOf(':');
            if (colon > 0)
                head.headers ~= Header(line[0 .. colon].idup, line[colon + 1 .. $].strip.idup);
        }
        // the end of the headers; an interim answer (1xx) is passed over
        else if (head.status >= 200)
        {
            complete = true;
            hand(null);
        }
    };
    curl.onReceive = (ubyte[] piece) => complete && hand(piece) ? piece.length : 0;

    size_t[2] moved;
    curl.onProgress = (size_t total, size_t down, size_t upTotal, size_t up) {
        const size_t[2] now = [down, up];
        if (now != moved)
        {
            moved = now;
            lastMove = MonoTime.currTime;
        }
        if (stopped)
            return 1;
        if (request.transfer)
        {
            const limit = complete ? request.timeout : request.timeout + request.drain;
            timedOut = MonoTime.currTime - lastMove > limit;
        }
        return timedOut ? 1 : 0;
    };

    const code = curl.perform(ThrowOnError.no);
    if (stopped)
        return head;
    if (timedOut || code == CurlCode.operation_timedout)
        throw new TransportException(TransportFailure.timeout);
    // without a length a file that was cut short would look whole
    const length = headerOf(head.headers, "Content-Length");
    const measured = length !is null || headerOf(head.headers, "Transfer-Encoding") !is null
        || head.status == 204;
    const file = request.transfer && request.method == "GET" && head.status < 300;
    if (code != CurlCode.ok || !complete || (length !is null && !isDigits(length)) || (file && !measured))
        throw new TransportException(TransportFailure.unreachable);
    return head;
}

private void connectionOptions(ref Curl curl, string caFile)
{
    // the certificate must come from an authority that is trusted, and must name this host
    curl.set(CurlOption.ssl_verifypeer, 1);
    curl.set(CurlOption.ssl_verifyhost, 2);
    enum tls12 = 6; // CURL_SSLVERSION_TLSv1_2: this version or a later one
    curl.set(CurlOption.sslversion, tls12);
    if (caFile.length)
        curl.set(CurlOption.cainfo, caFile);

    curl.set(CurlOption.nosignal, 1); // a signal would hit whichever thread the program runs
    curl.set(CurlOption.followlocation, 0);
    curl.set(CurlOption.protocols, CurlProto.http | CurlProto.https);
    curl.set(CurlOption.proxy, "");
    curl.set(CurlOption.http_version, CurlHttpVersion.v1_1);
    // libcurl sends a request again by itself when a connection it kept has died: keep none
    curl.set(CurlOption.fresh_connect, 1);
    curl.set(CurlOption.forbid_reuse, 1);
}

private void requestOptions(ref Curl curl, const Request request, ref curl_slist[] headers)
{
    curl.set(CurlOption.url, request.url);
    const text = request.content.length != 0;
    if (request.method != "GET")
    {
        curl.set(CurlOption.post, 1);
        // libcurl sends the bytes from where they are, without a copy
        curl.set(CurlOption.postfields, text ? cast(void*) request.content.ptr : cast(void*) "".ptr);
        curl.set(CurlOption.postfieldsize_large, cast(long) request.content.length);
        curl.set(CurlOption.customrequest, request.method);
    }

    string[] lines;
    foreach (header; request.headers)
        lines ~= header.name ~ ": " ~ header.value;
    lines ~= "Connection: close";
    lines ~= "Expect:"; // the body goes at once
    if (!text)
        lines ~= "Content-Type:"; // libcurl would name one of its own
    headers = new curl_slist[lines.length];
    foreach (i, line; lines)
    {
        headers[i].data = cast(char*) line.toStringz;
        headers[i].next = i + 1 < lines.length ? &headers[i + 1] : null;
    }
    curl.set(CurlOption.httpheader, cast(void*) headers.ptr);

    curl.set(CurlOption.connecttimeout_ms, milliseconds(request.timeout));
    // the time of a transfer is watched in onProgress
    curl.set(CurlOption.timeout_ms, request.transfer ? 0 : milliseconds(request.timeout + request.drain));
}

/// Never 0, which means no limit to libcurl.
private long milliseconds(Duration time)
{
    const whole = time.total!"msecs";
    return whole < 1 ? 1 : whole > int.max ? int.max : whole;
}

private int statusOf(const(char)[] line)
{
    const space = line.indexOf(' ');
    if (space < 0 || line.length < space + 4)
        return 0;
    int status;
    foreach (c; line[space + 1 .. space + 4])
    {
        if (c < '0' || c > '9')
            return 0;
        status = status * 10 + (c - '0');
    }
    return status;
}
