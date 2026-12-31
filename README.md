# email-validation.org D SDK

Official D client for the [email-validation.org](https://email-validation.org) API: validate single addresses, read
credits, usage and service status, run bulk jobs (upload, wait, results, download) and verify webhook signatures. It
needs nothing but Phobos, D's standard library, and libcurl on the machine that runs your program.

Tested on macOS (Apple silicon) and Linux with the compiler LDC 1.43.0 only so far. The compiler has read the code for
Windows, but it has never run there, nor with DMD, GDC or an older compiler. The tests use servers on the same machine:
no check of an address has gone to the live API yet, so make your first call with a test address, which is free.

Documentation: https://email-validation.org/docs/sdks/d/

## Install

Name the repository in your `dub.json`:

```json
"dependencies": { "email-validation": { "repository": "git+https://github.com/email-validation-dev/email-validation-d.git", "version": "~v1.0.3" } }
```

In a `dub.sdl` the line is
`dependency "email-validation" repository="git+https://github.com/email-validation-dev/email-validation-d.git" version="~v1.0.3"`.

Without dub, the compiler takes what your program imports:

```sh
git clone --depth 1 --branch v1.0.3 https://github.com/email-validation-dev/email-validation-d.git
ldc2 -i "-Iemail-validation-d/source" check.d
```

Phobos loads **libcurl** when your program makes its first call. macOS has it. On Linux install the package that brings
`libcurl.so.4` (`libcurl4` on Debian and Ubuntu); on Windows put `libcurl.dll` beside your program. Without it a call ends
with a `ConnectionException` that says so. Webhook checks and the lists of words do not need it.

HTTPS uses the certificate authorities of that libcurl. A minimal Linux image can lack them: install its
`ca-certificates` package, or every call ends with a `ConnectionException`. The SDK always checks the server's
certificate and its host name.

## Quick start

Save this as `source/app.d`, set `EV_API_KEY` and run `dub`:

```d
import email_validation;
import std.process : environment;
import std.stdio : writeln;

void main()
{
    auto client = new Client(environment["EV_API_KEY"]);
    const result = client.validate("accepted@sandbox.email-validation.org");
    writeln(result["status"].str, " ", result["reason"].str, " ", result["action"].str); // valid accepted send
}
```

Every result has one of five statuses: `valid`, `invalid`, `catch_all`, `unknown` or `disposable`. Addresses at
`sandbox.email-validation.org` are free and answer with the reason in their local part (`sandboxAddress`).

Keep the API key on your server: read it from the environment, never from source code others can read. The examples
below use this `client`, and `import email_validation; import std.stdio;`.

## Client options

```d
import std.process : environment;

ClientOptions options = {
    region: environment.get("EV_REGION", "us"), // "us" or "eu"
    timeout: 30.seconds,                        // per attempt
    maxRetries: 2,                              // retries after the first attempt
    maxRetryWait: 10.seconds,                   // the longest wait before a retry it accepts
};
auto myClient = new Client(environment["EV_API_KEY"], options);
```

- `region`: `"eu"` for EU data residency: the same API, with addresses validated and stored in the EU. `"us"`, or no
  region, is the US. Any other text, a blank one too, is refused before anything is sent.
- `baseUrl`, in place of a region: `defaultBaseUrl` (`https://api.email-validation.org`), `euBaseUrl`
  (`https://api-eu.email-validation.org`), or a test server of your own. Only `https://` (plain `http://` to
  `localhost`, `127.0.0.1` or `[::1]` for local testing); a blank one is refused.
- `timeout` (default 30 s) bounds each attempt. A JSON call (validate, credits, a job's status, ...) must finish within
  it: connecting, sending and reading the whole answer. A file upload or a results download is a transfer: it fails only
  when no byte has moved for that long, so a slow but steady transfer is never cut.
- `maxRetries` (default 2) and `maxRetryWait` (default 10 s): see "Retries, timeouts and cancellation".
- `transport`: your own HTTP layer, or `curlTransport("/path/to/ca.pem")`, the built-in one with a file of certificate
  authorities of your own (see "Bring your own HTTP client").

Make the client once and share it, between threads too. A missing or malformed key, a region or base URL that is not
allowed, or a timeout that is not positive throws an `ArgumentException`, whose text never holds the key.

## Validate an address

```d
ValidateOptions options = {
    ipAddress: "203.0.113.7", // the sign-up's IP
    timeout: 10,              // seconds the API may spend (5 to 15)
    fresh: false,             // true: check again instead of reusing a recent result
};

try
{
    const result = client.validate("accepted@sandbox.email-validation.org", options);
    switch (result["action"].str)
    {
    case "send", "send_with_caution":
        writeln("accept");
        break;
    case "remove":
        writeln("refuse: ", result["reason"].str);
        break;
    default: // retry_later, or a word newer than this SDK
        writeln("no answer for now: accept, and check again later");
    }
}
catch (EmailValidationException e)
{
    writeln("no answer: accept, and check again later: ", e.code);
}
```

The address is always sent in a POST body, never in a URL. `timeout` here is the time the API may spend; keep the
client's own a few seconds above it.

A result is a `JSONValue` of `std.json` with the API's own fields: `job["counts"]["valid"].integer` reads a field of a
field. A fact that the check did not find out is null (`isNull`).

## Credits, usage and status

```d
const credits = client.credits();
writeln(credits["balance"].integer, " credits");

UsageOptions days = {from: "2026-10-01", to: "2026-10-31"};
foreach (day; client.usage(days)["items"].array)
    writeln(day["date"].str, " ", day["credits_used"].integer);

UsageOptions keys = {groupBy: "key"};
foreach (key; client.usage(keys)["items"].array)
    writeln(key["key_id"].str, " ", key["credits_used"].integer);

writeln(client.status()["status"].str); // operational, degraded or outage
```

## Bulk jobs

```d
const job = client.bulk.create([
    "accepted@sandbox.email-validation.org", "catch_all@sandbox.email-validation.org",
]);
const id = job["id"].str;
writeln(id);

WaitOptions limits = {timeout: 1.hours, onProgress: (now) { writeln(now["status"].str); }};
const done = client.bulk.wait(id, limits);
if (done["status"].str == "completed")
    // all rows, to a file, streamed: mail only the rows whose ev_action is "send"
    client.bulk.download(id, "results.csv");
else // failed, cancelled or expired; or still ready: it could not start, e.g. insufficient_credits
    // (buy credits, then client.bulk.start(id))
    throw new Exception("job " ~ id ~ ": " ~ done["status"].str ~ " (" ~ done["error_code"].toString ~ ")");
```

Each block creates one job: copy one of them, not several (every create is a new job, and a job that starts uses
credits). Or from a file (`createFromFile`, or `createFromContent` with its bytes), reviewed before it starts:

```d
import core.thread : Thread;
import std.datetime.stopwatch : AutoStart, StopWatch;

CreateOptions options = {column: "email", start: false};
auto job = client.bulk.createFromFile("customers.csv", options);
const id = job["id"].str;

// start = false: the job is analyzed first, and a start before it is ready answers 409. Ask until it is ready.
const watch = StopWatch(AutoStart.yes);
while (job["status"].str == "analyzing" && watch.peek < 10.minutes)
{
    Thread.sleep(5.seconds);
    job = client.bulk.get(id);
}

if (job["status"].str == "ready")
    writeln(id, " ", job["unique_emails"], " addresses to check");
else
    writeln("not ready: ", job["status"].str); // still analyzing, or failed
```

Stop here and look at the number: nothing has started, and nothing is charged yet. Starting a list of your own spends
credits, at most one for each address counted. To start it, use the id printed above:

```d
const id = "job_3Fv8QpL2xM7nC1rT9kW4yB"; // the id printed above
client.bulk.start(id);

WaitOptions limits = {timeout: 1.hours, onProgress: (job) { writeln(job["processed"]); }};
const done = client.bulk.wait(id, limits);
if (done["status"].str == "completed")
    // to a file, streamed: the best way for a large list
    client.bulk.download(id, "results.csv");
```

`results` gives the whole file as bytes (UTF-8) and `eachPiece` hands it over piece by piece, both with a filter, the
columns or a range:

```d
ResultsOptions some = {filter: ["valid", "catch_all"], columns: "email_only"};
const picked = client.bulk.results(jobId, some);
writeln(picked.length, " bytes");

size_t size;
client.bulk.eachPiece(jobId, (piece) { size += piece.length; });

ResultsOptions first = {range: "bytes=0-1048575"};
writeln(client.bulk.results(jobId, first).length, " bytes");
```

A piece can end in the middle of a line, and its bytes are yours only until your function returns: copy what you keep. A
failure on the way throws; it is never taken for the end of the file.

A job created with `start: false` is analyzed first and then waits in `ready`: call `start` once it is `ready` (a start
while it is still `analyzing` answers `409`), then `wait`, and check the job's status before downloading. `wait` also
returns a job that waits in `ready` with an `error_code` (its start was refused). `cancel` stops a job.

`download` writes into `<path>.<job id>.<options>.part` beside your file and moves it onto the path once it is complete,
replacing what was there. A download that fails leaves the path as it was and keeps that part file: the next call goes on
from there where the API serves a part of this file (every row, or a single status of `valid`, `invalid` or `unknown`
with `escapeFormulas: false`, in the original columns), and starts over otherwise. `resume: false` always starts over. On
macOS and Linux only you can read a new file, and a symbolic link at the path stays, its target is replaced. On Windows
no part file is kept, every call starts over, and the file has the folder's permissions.

Run one download for each path at a time. After "The partial download does not match the result file." call `download`
again with `resume: false`. Part files that are left over hold result rows: delete them when you no longer need them.

Only an answer that says it is CSV is taken as a file, so the sign-in page of a hotel network never replaces your
results. A `range` that the API answers with the whole file (`200`) is refused.

## Handle errors

A failed call throws an `EmailValidationException` with `status` (0 when no answer arrived), `code`, `apiMessage`,
`requestId` and `retryAfter` (whole seconds, or null). Branch on the class or the code, never on the message.

```d
try
{
    writeln(client.validate("accepted@sandbox.email-validation.org")["status"].str);
}
catch (InsufficientCreditsException e)
{
    writeln("Buy credits; nothing was charged.");
}
catch (RateLimitException e)
{
    writeln("Retry in ", e.retryAfter.get(10), " seconds");
}
catch (ConnectionException e)
{
    writeln("No answer: ", e.code); // connection_error or timeout
}
catch (EmailValidationException e)
{
    writeln(e.msg); // the kind, the status, the code and the request id
}
```

Classes: `InvalidRequestException` (400, 411, 413 and other 4xx, a malformed job id before any request),
`AuthenticationException` (401), `InsufficientCreditsException` (402), `PermissionDeniedException` (403),
`NotFoundException` (404), `ConflictException` (409), `RateLimitException` (429), `ServiceUnavailableException` (503),
`ServerException` (500, other 5xx, a redirect), `ConnectionException` (no answer, or a certificate that was refused) and
`UnexpectedResponseException` (an answer that is not what the API sends). A wrong argument, such as an empty results
filter, throws an `ArgumentException` before any request, and a file of yours that cannot be read or written throws
Phobos's `FileException` or `ErrnoException`.

## Retries, timeouts and cancellation

- A `429` or `503` of our API is never charged, so it is retried for every call (except `key_daily_cap`, which resets the
  next day), after its `Retry-After` (seconds or an HTTP date) or else a backoff with jitter (0.25 to 0.5 s, then 0.5
  to 1 s, doubling up to 4 to 8 s), at most `maxRetries` times and only when the wait is at most `maxRetryWait`.
- A `429` or `503` without our error code and request id can come from a proxy after our API got the request. After one,
  as after no answer at all (network failure or timeout), only a GET or a bulk create is retried. A validate, a bulk
  start or cancel may already have been charged or applied, so it is never sent twice.
- Nothing else is retried (other 4xx, 500, 502, 504).
- A bulk create sends an `Idempotency-Key`, the same on every attempt of one call, so a list whose answer was lost is
  sent again and still makes one job, charged once. That key is random and ends with the call. **If your program may run
  twice** (a cron job, a queue, a restart), pass your own `idempotencyKey`, the same for the same list, such as the
  SHA-256 of the file: within 24 hours the API answers with the first job, also when that one failed or was canceled. The
  API does not compare the content: another list of the same size under the same key gets the first job. The same key
  with another size, type or option is a `ConflictException`. A conflict with a `Retry-After` means the first upload is
  still being stored: look for its job before you send the list without that key.
- A bulk upload that still ends in a timeout or connection error may have created the job (and, unless `start` was
  `false`, charged it). Call it again with the same key of your own; without one, look first under **Bulk lists** in the
  dashboard (`/app/bulk/`, where an API job is an "Untitled list" with its upload time). A webhook cannot tell you: an
  API job sends `bulk.completed` or `bulk.failed` only to the endpoint passed as `webhookEndpointId`, and only when it
  ends.
- Every call takes a `requestTimeout` in place of the client's `timeout`: an argument, or a field of its options.
- D has no way to cancel a call from outside: every call blocks until it ends, and the timeouts bound it.

```d
writeln(client.credits(5.seconds)["balance"].integer); // another timeout for one call
```

For a large upload the timeout allows up to 32 seconds more, for bytes that still sit in the system's buffers. For many
addresses use a bulk job, not many calls.

## Verify webhooks

```d
import std.process : environment;

// payload: the request body exactly as received, before any JSON library read it
// headers: the request's headers, with names in any case
int handle(const(ubyte)[] payload, string[string] headers)
{
    try
    {
        const event = verifyWebhook(payload, headers, environment["EV_WEBHOOK_SECRET"]);
        switch (event["type"].str)
        {
        case "bulk.completed", "bulk.failed":
            writeln(event["data"]["job_id"].str, " has ended");
            break;
        case "credits.low":
            writeln(event["data"]["balance"], " credits left");
            break;
        default: // "Send test" in the dashboard, or a newer event
        }
        return 204;
    }
    catch (WebhookVerificationException e)
    {
        writeln(e.msg);
        return 400;
    }
}
```

The headers can also be `string[][string]` or an array of `Header`. A failed check throws a
`WebhookVerificationException` whose text is a fixed one. The timestamp may be at most 300 seconds
(`defaultWebhookTolerance`) from now; another `tolerance` is the argument after the secret. Retries reuse the
`webhook-id` header: deduplicate on it, and answer 2xx quickly.
`signWebhook(messageId, timestamp, payload, secret)` signs a body to test your endpoint locally.

## Constants

```d
writeln(statuses);                    // ["valid", "invalid", "catch_all", "unknown", "disposable"]
writeln(reasonsByStatus[0].name);     // valid; its words are in reasonsByStatus[0].reasons
writeln(reasonStatus("no_mailbox"));  // invalid
writeln(reasonAction("no_mailbox"));  // remove
writeln(sandboxAddress("catch_all")); // catch_all@sandbox.email-validation.org
```

Also `reasons`, `actions`, `smtpProviders`, `bulkJobStatuses`, `terminalBulkJobStatuses`, `bulkJobErrorCodes`,
`errorCodes`, `clientErrorCodes`, `webhookEvents`, `defaultBaseUrl`, `euBaseUrl`, `sandboxDomain`,
`defaultWebhookTolerance` and `sdkVersion`.

## Bring your own HTTP client

A transport is a delegate from a `Request` to a `Response`, for example on another HTTP library or for tests:

```d
// a transport for your tests, which sends nothing
ClientOptions options = {
    transport: (Request request) => Response(200, [Header("Content-Type", "application/json")],
        cast(const(ubyte)[]) `{"balance": 5, "debt": 0, "pending": 0, "lots": []}`),
};
auto testClient = new Client("test", options);
assert(testClient.credits()["balance"].integer == 5);
```

The request has `method`, `url`, `headers`, `content`, `timeout`, `transfer` (true for a file upload and results),
`drain` (more time while an upload may still sit in buffers) and `receive`, for a transport that hands the body over as
it arrives; one that ignores `receive` gives the whole body in its `Response`. Pass the answer's `Content-Type` on:
results without `text/csv` are refused. When no answer arrived, throw a `TransportException` with
`TransportFailure.unreachable` or `TransportFailure.timeout`.

The SDK does the retries. It cannot stop a transport of your own that hangs, so honor `request.timeout`. Such a
transport must check the server's certificate and host name, never follow redirects (the key must not travel to another
host; `std.net.curl` follows them unless `maxRedirects` is `uint.max`), never retry by itself, and use a fresh connection
for each request.

The built-in one is `curlTransport()`: HTTP/1.1 through libcurl, with TLS 1.2 or later, a new connection for each attempt
and no redirects. It uses no proxy, whatever the environment says.

## Privacy

The API key travels only in the `Authorization` header: never in a URL, a log line, or an error message. A server's
message or request id that quotes the key is left out of the error; the error's code stands in for such a message.
Checked addresses and file contents are never in an error. The SDK writes nothing to standard output and has no
telemetry.

## Licence

MIT, see LICENSE.
