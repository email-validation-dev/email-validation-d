/// What a transport gets and gives: for an HTTP client of your own, and for tests without a network.
module email_validation.http;

import core.time : Duration;
import std.uni : sicmp;

///
struct Header
{
    string name;
    ///
    string value;

    /// Without the value of Authorization, which is your key.
    string toString() const
    {
        return name ~ ": " ~ (sicmp(name, "Authorization") == 0 ? "(hidden)" : value);
    }
}

/// One attempt of a call.
struct Request
{
    /// GET, POST or DELETE.
    string method;
    ///
    string url;
    /// Send all of them. Authorization holds the key: never log it.
    Header[] headers;
    /// The body; empty when there is none.
    const(ubyte)[] content;
    /// The limit for the attempt; with `transfer` the longest time without a byte moving.
    Duration timeout;
    /// Extra time that a slow line may take for `content`.
    Duration drain;
    /// A file goes up or results come down.
    bool transfer;
    /**
    For a transport that hands the body over as it arrives: call it with the status and the headers, and an empty
    piece, once they are there; then with each piece of the body. When it gives false, end the attempt at once. A
    transport that leaves it alone gives the whole body in its `Response`. `curlTransport` does that where it is null.
    */
    bool delegate(const Response head, scope const(ubyte)[] piece) receive;

    /// Method and URL, never the headers or the body.
    string toString() const
    {
        return method ~ " " ~ url;
    }
}

///
struct Response
{
    int status;
    ///
    Header[] headers;
    /// The whole body, for a transport that did not use `receive`.
    const(ubyte)[] content;
}

/**
Sends one request once and gives the answer, whatever its status. It must check certificates, must never follow a
redirect, must never send the request a second time by itself, and must throw when the body ends early. Throw a
`TransportException` for a failure; of any other exception nothing is passed on, because its text could hold the key.
*/
alias Transport = Response delegate(Request request);

///
enum TransportFailure
{
    /// The request or its answer did not get through.
    unreachable,
    /// The time was up.
    timeout,
    /// The computer has no libcurl.
    noLibrary,
}

/// What a transport throws when no whole answer came.
class TransportException : Exception
{
    ///
    const TransportFailure failure;

    ///
    this(TransportFailure failure)
    {
        this.failure = failure;
        super("the request failed");
    }
}

/// The value of a header, its name in any case; null when it is not there.
package string headerOf(const Header[] headers, string name)
{
    foreach (header; headers)
    {
        if (sicmp(header.name, name) == 0)
            return header.value;
    }
    return null;
}
