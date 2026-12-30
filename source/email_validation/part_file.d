/// The part file of a download, and the file a path stands for. Not part of what you use.
module email_validation.part_file;

import std.file : FileException;

version (Posix)
{
    import core.stdc.errno : EINTR, errno;
    import core.sys.posix.fcntl;
    import core.sys.posix.sys.stat;
    import core.sys.posix.unistd;
    import std.string : toStringz;
}

package:

/**
The file a path stands for, a link followed to its end, so that the move replaces the link's target and never the link.
Throws a `FileException` for a link that leads nowhere and for anything but a regular file.
*/
version (Posix) string settle(string path)
{
    import std.file : readLink;
    import std.path : absolutePath, buildPath, dirName;

    string target = absolutePath(path);
    stat_t found;
    for (int left = 40; look(target, found, true) && S_ISLNK(found.st_mode); left--)
    {
        if (left == 0)
            throw new FileException(path, "The download path is a link that never ends");
        target = buildPath(dirName(target), readLink(target));
        if (!look(target, found, true))
            throw new FileException(path, "The download path is a link that leads nowhere");
    }
    if (look(target, found, true) && !S_ISREG(found.st_mode))
        throw new FileException(path, "The download path is not a regular file");
    return target;
}

version (Posix) struct PartFile
{
    /// Whether a part file can be continued on this system.
    enum continues = true;

    private string path;
    private int file = -1;
    private stat_t known; // the very file that was looked at or made

    @disable this(this);

    this(string path)
    {
        this.path = path;
    }

    /// Throws for a link, a folder or anything else but a regular file under the part file's name.
    void check()
    {
        stat_t found;
        if (look(path, found, true) && !S_ISREG(found.st_mode))
            throw new FileException(path, "The partial download is not a regular file");
    }

    /// The size of a part file that may be continued: one of this user, with one name and some bytes; else 0.
    ulong keptSize()
    {
        if (!look(path, known, true) || !S_ISREG(known.st_mode) || known.st_uid != geteuid() || known.st_nlink != 1)
            return 0;
        return known.st_size;
    }

    void openNew()
    {
        close();
        remove();
        // made by this call alone, never opened through a link
        file = open(path.toStringz, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR);
        if (file < 0 || fcntl(file, F_SETFD, FD_CLOEXEC) != 0 || fstat(file, &known) != 0)
            throw new FileException(path, errno);
    }

    void openKept()
    {
        const before = known;
        // O_NONBLOCK: a pipe put in its place since does not hold the program up
        file = open(path.toStringz, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK);
        if (file < 0 || fcntl(file, F_SETFD, FD_CLOEXEC) != 0 || fstat(file, &known) != 0
                || !S_ISREG(known.st_mode) || !isSame(known, before) || known.st_nlink != 1
                || known.st_size != before.st_size)
            throw changed();
        if (fchmod(file, S_IRUSR | S_IWUSR) != 0)
            throw new FileException(path, errno);
    }

    void write(scope const(ubyte)[] bytes)
    {
        while (bytes.length)
        {
            const written = .write(file, bytes.ptr, bytes.length);
            if (written < 0 && errno == EINTR)
                continue;
            if (written <= 0)
                throw new FileException(path, errno);
            bytes = bytes[written .. $];
        }
    }

    /// Some file systems say only here that bytes did not reach the disk; nobody may go on from such a file.
    void finish()
    {
        const reason = .close(file) == 0 ? 0 : errno;
        file = -1;
        if (reason == 0)
            return;
        remove();
        throw new FileException(path, reason);
    }

    void close()
    {
        if (file >= 0)
            .close(file);
        file = -1;
    }

    /// The size on the disk of the file that was written.
    ulong finishedSize()
    {
        stat_t found;
        if (!look(path, found, true) || !S_ISREG(found.st_mode) || !isSame(found, known) || found.st_nlink != 1)
            throw changed();
        return found.st_size;
    }

    void remove()
    {
        unlink(path.toStringz);
    }

    /// Moves it onto the path in one step, with the permissions of a file already there, else for this user alone.
    ulong moveTo(string target)
    {
        import std.file : rename;

        const size = finishedSize();
        stat_t there;
        const mode = look(target, there, true) && S_ISREG(there.st_mode) ? there.st_mode & octal777 : S_IRUSR | S_IWUSR;
        if (chmod(path.toStringz, cast(mode_t) mode) != 0)
            throw new FileException(path, errno);
        rename(path, target);
        return size;
    }

    private FileException changed()
    {
        return new FileException(path, "The partial download was changed by another program");
    }
}

version (Posix) private enum octal777 = S_IRWXU | S_IRWXG | S_IRWXO;

/// What the system says of a file, of a link itself with `link`; false when there is none.
version (Posix) private bool look(string path, out stat_t found, bool link)
{
    return (link ? lstat(path.toStringz, &found) : stat(path.toStringz, &found)) == 0;
}

version (Posix) private bool isSame(ref const stat_t a, ref const stat_t b)
{
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

version (Windows) string settle(string path)
{
    import std.file : exists, isFile, isSymlink;
    import std.path : absolutePath;

    if (exists(path) && isSymlink(path))
        throw new FileException(path, "The download path is a link; give the path of the file itself");
    if (exists(path) && !isFile(path))
        throw new FileException(path, "The download path is not a regular file");
    return absolutePath(path);
}

/// Here no part file is continued: every download starts over.
version (Windows) struct PartFile
{
    import std.stdio : File;

    enum continues = false;

    private string path;
    private File file;

    @disable this(this);

    this(string path)
    {
        this.path = path;
    }

    void check()
    {
        import std.file : exists, isFile, isSymlink;

        if (exists(path) && (isSymlink(path) || !isFile(path)))
            throw new FileException(path, "The partial download is not a regular file");
    }

    ulong keptSize()
    {
        return 0;
    }

    void openNew()
    {
        close();
        remove();
        file = File(path, "wbx"); // made by this call alone
    }

    void openKept()
    {
        assert(0);
    }

    void write(scope const(ubyte)[] bytes)
    {
        file.rawWrite(bytes);
    }

    void finish()
    {
        file.close();
    }

    void close()
    {
        file.close();
    }

    ulong finishedSize()
    {
        import std.file : getSize;

        return getSize(path);
    }

    void remove()
    {
        import std.file : exists, remove;

        if (exists(path))
            remove(path);
    }

    ulong moveTo(string target)
    {
        import std.file : rename;

        const size = finishedSize();
        rename(path, target);
        return size;
    }
}
