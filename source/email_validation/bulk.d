/// Lists: create a job, follow it, start or cancel it, and fetch its results. All of it is `Client.bulk`.
module email_validation.bulk;

import core.time : Duration, seconds;
import email_validation.client;
import email_validation.download : downloadTo;
import email_validation.errors;
import email_validation.http : headerOf, Response;
import email_validation.random : randomKey;
import email_validation.text;
import email_validation.vocabulary : bulkJobStatuses, statuses, terminalBulkJobStatuses;
import std.algorithm.comparison : max;
import std.algorithm.iteration : map;
import std.algorithm.searching : all, canFind, startsWith;
import std.array : array, join;
import std.ascii : isAlphaNum;
import std.conv : text, to;
import std.json : JSONValue;
import std.string : indexOf, representation, strip, toLower;
import std.typecons : Nullable;

/// Options of a new job.
struct CreateOptions
{
    /// Of a file: "text/csv", or "text/plain" with one address per line.
    string contentType = "text/csv";
    /// The header or the number, from "1", of the column with the addresses.
    string column;
    /// Whether the first row is a header; left out, the API finds out.
    Nullable!bool hasHeader;
    /// false: the job waits in ready until you start it.
    Nullable!bool start;
    ///
    string webhookEndpointId;
    /**
    Your own key for this list, the same each time you send the same list. Without it each call makes a random one,
    which protects only that call's own retries. A blank one is refused.
    */
    Nullable!string idempotencyKey;
    /// In place of the client's timeout for this call; zero is the client's.
    Duration requestTimeout;
}

/// Options of `Bulk.wait`.
struct WaitOptions
{
    /// Between two looks; one second at least.
    Duration interval = 5.seconds;
    /// After it a `ConnectionException` is thrown; left out, there is no limit.
    Nullable!Duration timeout;
    /// Called with the job at every look.
    void delegate(JSONValue job) onProgress;
    /// In place of the client's timeout for each look; zero is the client's.
    Duration requestTimeout;
}

/// Which results, and how.
struct ResultsOptions
{
    /// `["all"]`, or one or more statuses.
    Nullable!(string[]) filter;
    /// "original" or "email_only".
    string columns;
    /// false: cells that a spreadsheet would run as a formula stay as they are.
    Nullable!bool escapeFormulas;
    /// A part of the file, such as "bytes=0-1048575"; not for `download`.
    string range;
    /// For `download`: false starts over, whatever an earlier call left.
    bool resume = true;
    /// In place of the client's timeout for this call; zero is the client's.
    Duration requestTimeout;
}

/// Calls about lists.
final class Bulk
{
    private Client client;

    package this(Client client)
    {
        this.client = client;
    }

    /**
    Creates a job from up to 100,000 addresses and gives the job, which is analyzed first.

    A call that still ends in a `ConnectionException` may have created the job: call it again with your own
    `idempotencyKey`, or look under Bulk lists in the dashboard first.
    */
    JSONValue create(const(string)[] emails, CreateOptions options = CreateOptions.init)
    {
        demand(emails.all!isUtf8, "The emails must be UTF-8 texts.");
        Call call;
        call.json(JSONValue(["emails": JSONValue(emails.map!(email => JSONValue(email)).array)]));
        return create(call, options);
    }

    /// The same for the content of a file, up to 100 MB.
    JSONValue createFromContent(const(void)[] content, CreateOptions options = CreateOptions.init)
    {
        Call call = {content: cast(const(ubyte)[]) content, contentType: options.contentType, transfer: true};
        return create(call, options);
    }

    /// The same for a file, up to 100 MB. A file that cannot be read throws the `FileException` of `std.file`.
    JSONValue createFromFile(string path, CreateOptions options = CreateOptions.init)
    {
        import std.file : read;

        check(options);
        return createFromContent(read(path), options);
    }

    private JSONValue create(Call call, CreateOptions options)
    {
        check(options);
        call.method = "POST";
        call.path = "/v1/bulk" ~ queryOf([Parameter("column", options.column),
                Parameter("has_header", options.hasHeader), Parameter("start", options.start),
                Parameter("webhook_endpoint_id", options.webhookEndpointId)]);
        call.key = options.idempotencyKey.isNull ? randomKey() : options.idempotencyKey.get;
        call.timeout = options.requestTimeout;
        return client.object(call);
    }

    private static void check(ref const CreateOptions options)
    {
        demand(["text/csv", "text/plain"].canFind(options.contentType),
                "The content type must be text/csv or text/plain.");
        const key = options.idempotencyKey;
        demand(key.isNull || (isVisible(key.get) && key.get.length <= 255),
                "The idempotency key must be 1 to 255 visible ASCII characters without spaces.");
    }

    /// The job as it is now.
    JSONValue get(string jobId, Duration requestTimeout = Duration.zero)
    {
        return job("GET", jobId, "", requestTimeout);
    }

    /// Starts a job that is ready; its credits are held now.
    JSONValue start(string jobId, Duration requestTimeout = Duration.zero)
    {
        return job("POST", jobId, "/start", requestTimeout);
    }

    /// Cancels a job; the credits it held and did not use are free again.
    JSONValue cancel(string jobId, Duration requestTimeout = Duration.zero)
    {
        return job("DELETE", jobId, "", requestTimeout);
    }

    private JSONValue job(string method, string jobId, string suffix, Duration requestTimeout)
    {
        checkJobId(jobId);
        Call call = {method: method, path: "/v1/bulk/" ~ jobId ~ suffix, timeout: requestTimeout};
        return client.object(call);
    }

    /**
    Looks at a job until it has ended, and gives it. It also returns when the job is ready with an `error_code`: it
    could not start and will not go on by itself. A job created with `start: false` stays ready: start it first.
    */
    JSONValue wait(string jobId, WaitOptions options = WaitOptions.init)
    {
        checkJobId(jobId);
        demand(options.timeout.isNull || options.timeout.get > Duration.zero,
                "The timeout must be a positive number of seconds.");
        const pause = max(1.seconds, options.interval);
        const begin = client.hooks.ticks();
        while (true)
        {
            auto found = get(jobId, options.requestTimeout);
            const status = textOf(found, "status");
            if (options.onProgress !is null)
                options.onProgress(found);
            if (terminalBulkJobStatuses.canFind(status) || (status == "ready" && textOf(found, "error_code").length))
                return found;
            if (!options.timeout.isNull
                    && client.hooks.ticks() - begin + inSeconds(pause) > inSeconds(options.timeout.get))
            {
                // only a status of ours: the answer could quote the key
                const state = bulkJobStatuses.canFind(status) ? status : "in an unknown state";
                throw new ConnectionException(Failure(0, "timeout", "Bulk job " ~ jobId ~ " is still " ~ state ~ "."));
            }
            client.hooks.pause(pause);
        }
    }

    /**
    The results, a CSV file (UTF-8), all in memory. For a large list use `eachPiece` or `download`.
    */
    ubyte[] results(string jobId, ResultsOptions options = ResultsOptions.init)
    {
        ubyte[] all;
        eachPiece(jobId, (scope const(ubyte)[] piece) { all ~= piece; }, options);
        return all;
    }

    /**
    Calls `use` with the results piece by piece as they arrive. A piece ends anywhere, in the middle of a line too, and
    is valid only during the call: copy what you keep. A failure in between is thrown, never taken for the end.
    */
    void eachPiece(string jobId, void delegate(scope const(ubyte)[] piece) use,
            ResultsOptions options = ResultsOptions.init)
    {
        demand(use !is null, "A function that takes the pieces is required.");
        openResults(jobId, options, false, (const Response) {}, use);
    }

    /**
    Writes the results into a file without holding them in memory, and gives its size in bytes.

    The bytes go into `<path>.<job id>.<options>.part` and are moved onto the path when they are complete: a file
    already there is replaced only then, and a call that fails leaves it as it was. The next call goes on with what the
    part file holds, where the API serves a part of this file. On Windows no part file is kept.
    */
    ulong download(string jobId, string path, ResultsOptions options = ResultsOptions.init)
    {
        checkJobId(jobId);
        demand(path.length > 0 && !path.canFind('\0'), "The path must name a file.");
        demand(options.range is null, "A download has no range: it goes on by itself.");
        const words = options.filter.isNull ? "all" : filterText(options.filter.get);
        const original = checkedColumns(options.columns) != "email_only";
        const raw = !options.escapeFormulas.isNull && !options.escapeFormulas.get;
        const shape = words.map!(c => c == ',' ? '+' : c).to!string ~ (original ? "-original" : "-email_only")
            ~ (raw ? "-raw" : "-escaped");
        // the files that the API serves in parts
        const inParts = original && (words == "all" || (raw && ["valid", "invalid", "unknown"].canFind(words)));
        return downloadTo(path, jobId ~ "." ~ shape, inParts, options.resume, (range, accept, take) {
            options.range = range;
            openResults(jobId, options, true, accept, take);
        });
    }

    /**
    Nothing of the body is read before the answer is known to be the file: a company's proxy or a hotel's sign-in page
    answers 200 too.
    */
    private void openResults(string jobId, ref const ResultsOptions options, bool wholeToo,
            void delegate(const Response) accept, void delegate(scope const(ubyte)[]) take)
    {
        checkJobId(jobId);
        demand(options.range is null || isVisible(options.range), "The range must be a text such as bytes=0-1048575.");
        const query = queryOf([
            Parameter("filter", options.filter.isNull ? null : filterText(options.filter.get)),
            Parameter("columns", checkedColumns(options.columns)),
            Parameter("escape_formulas", options.escapeFormulas)
        ]);
        Call call = {
            method: "GET", path: "/v1/bulk/" ~ jobId ~ "/results" ~ query, accept: "text/csv",
            range: options.range, transfer: true, streams: true, timeout: options.requestTimeout
        };
        const inPart = options.range !is null && !wholeToo;
        client.send(call, (const Response head) {
            const type = mediaType(head);
            if (type != "text/csv")
                throw unexpected(head, "The API answered with something other than CSV (HTTP " ~ head.status.to!string
                    ~ ", " ~ typeName(type) ~ ").");
            if (inPart && head.status != 206)
                throw new InvalidRequestException(Failure(head.status, "invalid_request",
                    text("This download cannot be fetched in parts: use filter all (or valid, invalid or unknown ",
                    "alone with escapeFormulas false) and columns original with a range."),
                    headerOf(head.headers, "X-Request-Id")));
            if (options.range is null && head.status == 206)
                throw unexpected(head, "The API answered with a part of the file, and the whole was asked for.");
            accept(head);
        }, take);
    }
}

private void checkJobId(string jobId)
{
    if (jobId.length != 26 || !jobId.startsWith("job_") || !jobId.representation[4 .. $].all!(c => isAlphaNum(c)))
        throw new InvalidRequestException(Failure(0, "invalid_request",
                "Not a bulk job id (expected job_ followed by 22 letters and digits)."));
}

private string filterText(const string[] words)
{
    demand(words == ["all"] || (words.length > 0 && words.all!(word => statuses.canFind(word))),
            `The filter must be ["all"], or one or more statuses.`);
    return words.join(",");
}

private string checkedColumns(string columns)
{
    demand(columns is null || columns == "original" || columns == "email_only",
            `The columns must be "original" or "email_only".`);
    return columns;
}

private string mediaType(const Response head)
{
    const value = headerOf(head.headers, "Content-Type");
    const end = value.indexOf(';');
    return (end < 0 ? value : value[0 .. end]).strip.toLower;
}

/// What came in place of a CSV file. The header is a stranger's text, so only three types are named.
private string typeName(string type)
{
    if (type.length == 0)
        return "no content type";
    return ["text/html", "text/plain", "application/json"].canFind(type) ? type : "another type";
}

private double inSeconds(Duration time)
{
    return time.total!"usecs" / 1e6;
}
