/// A download: the bytes go into a file of the SDK's own beside the path, whose name holds the job and the options, and
/// only a whole file is moved onto the path. Not part of what you use.
module email_validation.download;

import email_validation.client : unexpected;
import email_validation.errors : EmailValidationException;
import email_validation.http : headerOf, Response;
import email_validation.part_file;
import email_validation.text : isDigits, number;
import std.algorithm.searching : startsWith;
import std.conv : to;
import std.string : split;

/// Fetches the file, or with a range the rest of it.
package alias Fetch = void delegate(string range, void delegate(const Response) accept,
        void delegate(scope const(ubyte)[]) take);

package ulong downloadTo(string path, string name, bool inParts, bool resume, Fetch fetch)
{
    const target = settle(path);
    auto part = PartFile(target ~ "." ~ name ~ ".part");
    part.check();
    const before = resume && inParts ? part.keptSize() : 0;

    ulong total; // of the whole file, where the answer says it
    bool opened;
    bool done;
    scope (exit)
    {
        part.close();
        // what has arrived stays for the next call, where that call can go on with it
        if (opened && !done && !(inParts && PartFile.continues))
            part.remove();
    }

    try
        fetch(before ? "bytes=" ~ before.to!string ~ "-" : null, (const Response head) {
            if (before && head.status == 206)
            {
                total = totalOf(head, before);
                part.openKept();
            }
            else
                part.openNew();
            opened = true;
        }, (scope const(ubyte)[] piece) { part.write(piece); });
    catch (EmailValidationException e)
    {
        if (!before || e.status != 416)
            throw e;
        if (e.contentRange != "bytes */" ~ before.to!string)
        {
            // longer than the file it should be the beginning of
            part.remove();
            throw e;
        }
        // nothing is missing: an earlier call ended just before its move
        return part.moveTo(target);
    }
    part.finish();
    if (total && part.finishedSize() != total)
        throw mismatch(Response(206));
    const size = part.moveTo(target);
    done = true;
    return size;
}

/// The size of the whole file, from the Content-Range header of an answer that goes on where the part file ends.
private ulong totalOf(const Response head, ulong before)
{
    const range = headerOf(head.headers, "Content-Range");
    if (range.startsWith("bytes "))
    {
        const sides = range["bytes ".length .. $].split("/");
        const ends = sides.length == 2 ? sides[0].split("-") : null;
        if (ends.length == 2 && isDigits(ends[0]) && isDigits(ends[1]) && isDigits(sides[1]))
        {
            const first = number(ends[0]), last = number(ends[1]), size = number(sides[1]);
            if (first == before && first <= last && last < size)
                return size;
        }
    }
    throw mismatch(head);
}

private EmailValidationException mismatch(const Response head)
{
    return unexpected(head, "The partial download does not match the result file.");
}
