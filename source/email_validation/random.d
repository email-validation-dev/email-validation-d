/// Random keys from the operating system. Not part of what you use.
module email_validation.random;

import std.digest : LetterCase, toHexString;

/// 32 hexadecimal digits that nobody can guess: std.random is not made for that.
package string randomKey()
{
    ubyte[16] bytes;
    fill(bytes);
    return bytes.toHexString!(LetterCase.lower).idup;
}

version (Windows)
{
    import core.sys.windows.windef : PUCHAR, ULONG;

    pragma(lib, "bcrypt");
    private extern (Windows) int BCryptGenRandom(void* algorithm, PUCHAR buffer, ULONG size, ULONG flags) nothrow @nogc;

    private void fill(ref ubyte[16] bytes)
    {
        enum useSystemPreferredGenerator = 2;
        if (BCryptGenRandom(null, bytes.ptr, bytes.length, useSystemPreferredGenerator) != 0)
            throw new Exception("The system gave no random bytes.");
    }
}
else
{
    private void fill(ref ubyte[16] bytes)
    {
        import core.stdc.stdio : _IONBF;
        import std.stdio : File;

        // without a buffer, so that no more than these bytes are taken
        auto source = File("/dev/urandom", "rb");
        source.setvbuf(0, _IONBF);
        if (source.rawRead(bytes[]).length != bytes.length)
            throw new Exception("The system gave no random bytes.");
    }
}
