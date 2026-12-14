"""The file-system primitives against adversarial trees (3.18), driven through tests/fs/main.goose.

Every scenario builds a tree beside a "victim" folder that must come through untouched: links to it (and to its files,
the parent, the root, nothing) planted at every depth, the tree's root itself a link, folders swapped for links by a
second thread while the removal runs, a read-only folder, an unreadable folder, a sticky shared folder holding another
user's file (where `sudo` works), mount points (a tmpfs and bind mounts on Linux, with `sudo` or in a user namespace;
devfs on macOS with `sudo`), very deep and very wide trees, odd names (spaces, non-ASCII; reserved names, trailing dots
and spaces and long paths on Windows), limits hit midway, and the cost of a small call on a 200,000-entry folder. The
locks: two in one process, a holder in another process, a holder killed with SIGKILL (TerminateProcess on Windows), a
child spawned by the holder that must not keep the lock, stale copies of released locks (with a lock and a pipe reusing
the descriptor), another user's lock file, a device at the lock path, a lock file replaced while held, and a starter
racing two sweepers through thousands of rounds of the stale-folder recipe. Who may change a path: the
caller's own, modes and access lists that let others write (POSIX ACLs through their mask, macOS allow and deny
entries, Windows grants), the system's folder, and a folder and file of another user planted with `sudo` or in a user
namespace. A bounded folder listing of a thousand names, and links, files and nothing refused. Called by `tools/run_tests.py
integration`.
"""

import ctypes
import hashlib
import os
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

WINDOWS = os.name == "nt"
PROGRAM = "tests/fs/main.goose"


class Tool:
    """Runs tests/fs/main.goose: the native build when there is one, else `goose run`."""

    def __init__(self, root, goose, env, native, stage):
        self.root, self.goose, self.env = root, goose, env
        self.command = [goose, "run", "--debug", PROGRAM, "--"]
        if native:
            binary = os.path.join(stage, "fs" + (".exe" if WINDOWS else ""))
            built = subprocess.run([goose, "build", "--debug", PROGRAM, "-o", binary], cwd=root, env=env,
                                   capture_output=True, text=True, timeout=600)
            if built.returncode != 0:
                raise AssertionError(f"{PROGRAM} did not build\n{built.stdout}{built.stderr}")
            self.command = [binary]

    def popen(self, *args, **kwargs):
        return subprocess.Popen([*self.command, *[str(a) for a in args]], cwd=self.root, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8", **kwargs)

    def __call__(self, *args, timeout=300):
        done = subprocess.run([*self.command, *[str(a) for a in args]], cwd=self.root, env=self.env,
                              capture_output=True, text=True, encoding="utf-8", timeout=timeout)
        if done.returncode != 0:
            raise AssertionError(f"fs {' '.join(map(str, args))} exited {done.returncode}\n{done.stdout}{done.stderr}")
        return done.stdout.strip()


def long(path):
    """A path Windows takes whatever its length and name (`\\\\?\\`); unchanged elsewhere. Not through `abspath` on
    Windows: that would turn `NUL` into the device and drop trailing dots and spaces."""
    path = str(path)
    if not WINDOWS:
        return os.path.abspath(path)
    if path.startswith("\\\\?\\"):
        return path
    if not os.path.isabs(path):
        path = os.path.join(os.getcwd(), path)
    return "\\\\?\\" + path.replace("/", "\\")


def snapshot(folder):
    """Every folder and file under `folder` with a hash of each file, never following a link."""
    seen = {}
    for top, dirs, files in os.walk(long(folder), followlinks=False):
        for name in dirs + files:
            path = os.path.join(top, name)
            rel = os.path.relpath(path, long(folder))
            if os.path.islink(path):
                seen[rel] = "link"
            elif os.path.isdir(path):
                seen[rel] = "dir"
            else:
                seen[rel] = hashlib.sha256(Path(path).read_bytes()).hexdigest()
    return seen


def make_victim(base):
    victim = base / "victim"
    (victim / "sub").mkdir(parents=True)
    (victim / "precious.txt").write_text("keep me")
    (victim / "sub" / "deep.txt").write_text("keep me too")
    return victim


def link(target, at, folder):
    """A link at `at` to `target`: a symbolic link, or on Windows a junction where symbolic links are not allowed."""
    try:
        os.symlink(target, at, target_is_directory=folder)
        return True
    except OSError:
        if WINDOWS and folder:
            import _winapi
            _winapi.CreateJunction(str(target), str(at))
            return True
        return False


def unlink_any(path):
    p = long(path)
    try:
        if os.path.islink(p) or (WINDOWS and os.path.isdir(p) and _is_junction(p)):
            if WINDOWS and os.path.isdir(p):
                os.rmdir(p)
            else:
                os.unlink(p)
        elif os.path.isdir(p):
            shutil.rmtree(p)
        elif os.path.lexists(p):
            os.unlink(p)
    except OSError:
        pass


def _is_junction(p):
    return getattr(os.path, "isjunction", lambda _: False)(p)


def fresh(base, name):
    target = base / name
    if os.path.lexists(long(target)):
        for top, dirs, files in os.walk(long(target)):
            for d in dirs:
                try:
                    os.chmod(os.path.join(top, d), 0o755)
                except OSError:
                    pass
        unlink_any(target)
    return target


def removed(line):
    """`remove: <end> <removed> <failed> <err> '<path>' <stopped>` as a tuple, without `stopped`."""
    head, _, rest = line.partition(" '")
    parts = head.split(" ")
    assert parts[0] == "remove:", line
    where, _, _ = rest.rpartition("' ")
    return parts[1], int(parts[2]), int(parts[3]), " ".join(parts[4:]), where


def stopped(line):
    """The `stopped` field of a `remove:` line."""
    return line.rpartition("' ")[2] == "true"


def plant_links(folder, victim, depth):
    """At each level of a chain `folder/d1/d2/...`, links to the victim folder, a victim file, the parent, the root and
    nothing, plus a file and an empty folder."""
    here = folder
    for level in range(depth):
        here.mkdir(parents=True, exist_ok=True)
        (here / f"file {level}.txt").write_text("tree")
        (here / f"empty-{level}").mkdir()
        link(victim, here / f"to victim {level}", True)
        link(victim / "precious.txt", here / f"to file {level}", False)
        link(Path(".."), here / f"to parent {level}", True)
        link(Path(os.path.abspath(os.sep)), here / f"to root {level}", True)
        link(here / "nothing here", here / f"dangling {level}", False)
        here = here / f"d{level + 1}"
    here.mkdir(parents=True, exist_ok=True)


def run(tool, base):
    victim = make_victim(base)
    before = snapshot(victim)

    def intact(label):
        assert snapshot(victim) == before, f"{label}: the victim changed: {snapshot(victim)}"

    # Kinds, never following a final link.
    kinds = base / "kinds"
    kinds.mkdir()
    (kinds / "file").write_text("x")
    link(victim, kinds / "folder link", True)
    link(kinds / "nothing", kinds / "dangling", False)
    want = {
        kinds: "Folder", kinds / "file": "File", kinds / "folder link": "Link", kinds / "dangling": "Link",
        kinds / "missing": "Missing", kinds / "file" / "below a file": "Missing",
    }
    if not WINDOWS:
        os.mkfifo(kinds / "fifo")
        want[kinds / "fifo"] = "Other"
    for path, kind in want.items():
        if kind == "Link" and not os.path.lexists(long(path)):
            continue
        line = tool("kind", path)
        assert line == f"kind: Err.Ok PathKind.{kind}", f"kind of {path}: {line}"
    print("ok fs: path_kind")

    # A private folder: created once, 0700 whatever the umask, never through a link.
    private = base / "private"
    old = os.umask(0o777) if not WINDOWS else None
    try:
        line = tool("private", private)
    finally:
        if old is not None:
            os.umask(old)
    assert line == "private: true false Err.Ok", line
    if not WINDOWS:
        assert stat.S_IMODE(os.stat(private).st_mode) == 0o700, oct(os.stat(private).st_mode)
    else:
        acl = subprocess.run(["icacls", str(private)], capture_output=True, text=True).stdout
        entries = [l for l in acl.splitlines()[:-2] if ":" in l and "(" in l]
        assert len(entries) == 1 and "(I)" not in acl, f"the folder's access list is not owner-only:\n{acl}"
    assert tool("private", private).startswith("private: false true "), "a second create_private_dir succeeded"
    link(base / "made through a link", base / "private link", True)
    assert tool("private", base / "private link").startswith("private: false true ")
    assert not os.path.lexists(long(base / "made through a link")), "create_private_dir created through a link"
    (base / "a file").write_text("x")
    assert tool("private", base / "a file").startswith("private: false true ")
    print("ok fs: create_private_dir")
    forms(tool, base, victim)
    owners(tool, base, victim)
    system_folders(tool)
    read_links(tool, base)
    listing(tool, base, victim)
    swapped_private(tool, base)

    # Removal: links planted at every depth, a root that is itself a link, odd names.
    for depth in (1, 3, 6):
        tree = fresh(base, "tree")
        plant_links(tree, victim, depth)
        end, gone, failed, err, where = removed(tool("remove", tree, 100000, 64))
        assert (end, failed, err) == ("TreeEnd.Done", 0, "Err.Ok"), (depth, end, gone, failed, err, where)
        assert not os.path.lexists(long(tree)), f"depth {depth}: the tree is still there"
        intact(f"links at every level, depth {depth}")
    root_link = fresh(base, "root link")
    link(victim, root_link, True)
    assert removed(tool("remove", root_link, 100, 8))[:2] == ("TreeEnd.Done", 1)
    assert not os.path.lexists(long(root_link))
    intact("root is a link")
    file_link = fresh(base, "file link")
    link(victim / "precious.txt", file_link, False)
    assert removed(tool("remove", file_link, 100, 8))[:2] == ("TreeEnd.Done", 1)
    intact("root is a link to a file")
    dangling = fresh(base, "dangling root")
    link(base / "nowhere", dangling, False)
    assert removed(tool("remove", dangling, 100, 8))[:2] == ("TreeEnd.Done", 1)
    assert removed(tool("remove", base / "never there", 100, 8))[0] == "TreeEnd.Missing"
    odd = fresh(base, "odd names")
    names = ["with space", "ünïcödé ✓", "日本語", " leading", "x" * 200]
    if WINDOWS:
        names += ["NUL", "CON.txt", "aux", "trailing dot.", "trailing space "]
    for name in names:
        Path(long(odd / name)).mkdir(parents=True)
        Path(long(odd / name / "f")).write_text("x")
    if WINDOWS:
        # A path far past MAX_PATH.
        deep = odd
        for k in range(12):
            deep = deep / ("long folder name " + str(k) + "-" * 20)
        Path(long(deep)).mkdir(parents=True)
        Path(long(deep / "f.txt")).write_text("x")
    end, gone, failed, err, where = removed(tool("remove", odd, 100000, 64))
    assert (end, failed) == ("TreeEnd.Done", 0), (end, gone, failed, err, where)
    assert not os.path.lexists(long(odd)), "the tree with odd names is still there"
    print("ok fs: remove_tree with links at every level and odd names")

    # A second thread swaps folders for links to the victim while the removal runs.
    swaps = 0
    for round_ in range(25 if WINDOWS else 60):
        tree = fresh(base, "raced")
        folders = []
        for a in range(6):
            for b in range(4):
                f = tree / f"a{a}" / f"b{b}"
                f.mkdir(parents=True)
                for c in range(10):
                    (f / f"f{c}").write_text("x")
                folders.append(f)
            folders.append(tree / f"a{a}")
        stop = threading.Event()

        def racer():
            nonlocal swaps
            k = 0
            while not stop.is_set():
                f = folders[k % len(folders)]
                k += 1
                try:
                    os.rename(long(f), long(f.with_name(f.name + ".moved")))
                    if link(victim, f, True):
                        swaps += 1
                except OSError:
                    pass

        thread = threading.Thread(target=racer)
        thread.start()
        try:
            tool("remove", tree, 100000, 64)
        finally:
            stop.set()
            thread.join()
        intact(f"folders swapped for links during the removal, round {round_}")
        fresh(base, "raced")
    print(f"ok fs: remove_tree with folders swapped for links during it ({swaps} swaps)")

    # Limits: an entry limit midway, the incremental form, a depth limit, a very deep and a very wide tree.
    wide = fresh(base, "wide")
    wide.mkdir()
    for k in range(5000):
        (wide / f"f{k}").write_text("")
    end, gone, failed, err, _ = removed(tool("remove", wide, 100, 64))
    assert end == "TreeEnd.EntryLimit" and 0 < gone <= 100 and os.path.isdir(wide), (end, gone)
    line = tool("until-done", wide, 700)
    assert line == f"until-done: TreeEnd.Done {5001 - gone} true", f"incremental removal after {gone}: {line}"
    progress(tool, base)
    concurrent(tool, base)
    deep_levels = 120 if sys.platform == "darwin" else 300
    deep = fresh(base, "deep")
    here = deep
    for k in range(deep_levels):
        here = here / "d"
    Path(long(here)).mkdir(parents=True)
    Path(long(here / "bottom")).write_text("x")
    end, gone, failed, err, _ = removed(tool("remove", deep, 100000, 10))
    assert end == "TreeEnd.DepthLimit" and os.path.lexists(long(deep)), (end, gone)
    end, gone, failed, err, where = removed(tool("remove", deep, 100000, 1024))
    assert end == "TreeEnd.Done" and not os.path.lexists(long(deep)), (end, gone, failed, err, where[:80])
    wide = fresh(base, "very wide")
    wide.mkdir()
    for k in range(30000):
        (wide / f"entry number {k}").write_text("")
    started = time.perf_counter()
    end, gone, failed, err, _ = removed(tool("remove", wide, 100000, 64))
    took = time.perf_counter() - started
    assert (end, gone) == ("TreeEnd.Done", 30001), (end, gone)
    print(f"ok fs: limits, a {deep_levels}-level tree and 30000 entries in one folder ({took * 1000:.0f} ms with the "
          f"process start)")
    bounded(tool, base)

    if not WINDOWS:
        posix_permissions(tool, base, victim, intact)
    if sys.platform.startswith("linux"):
        bind_mounts(tool, base, victim, intact)
    locks(tool, base, victim, intact)
    race(tool, base)


def forms(tool, base, victim):
    """One path-form rule for every call: trailing separators are dropped, so a link at `link/` or `link//` (and
    `link\\` on Windows) is the link itself and is never followed; a last component `.` or `..` is refused."""
    before = snapshot(victim)
    tree = fresh(base, "forms")
    tree.mkdir()
    at = tree / "link"
    if not link(victim, at, True):
        print("ok fs: path forms skipped (no link could be made)")
        return
    seps = ["/", "//"] + (["\\", "\\\\", "/\\"] if WINDOWS else [])
    for sep in seps:
        p = f"{at}{sep}"
        assert tool("kind", p) == "kind: Err.Ok PathKind.Link", (p, tool("kind", p))
        assert tool("owner", p) == "owner: Err.Ok PathKind.Link Owner.Unknown false", (p, tool("owner", p))
        assert tool("list", p) == "list: Err.Invalid", (p, tool("list", p))
        assert tool("private", p).startswith("private: false true "), (p, tool("private", p))
        line = tool("trylock", p)
        assert line not in ("trylock: Err.Ok", "trylock: Err.Again"), f"a lock was taken through {p}: {line}"
    tails = ["/.", "/..", "/./", "/../", "/.//"] + (["\\.", "\\..\\", "/.\\"] if WINDOWS else [])
    for tail in tails:
        p = f"{at}{tail}"
        assert tool("kind", p) == "kind: Err.Invalid PathKind.Missing", (p, tool("kind", p))
        assert tool("owner", p) == "owner: Err.Invalid PathKind.Missing Owner.Unknown false", (p, tool("owner", p))
        assert tool("list", p) == "list: Err.Invalid", (p, tool("list", p))
        assert tool("private", p) == "private: false false Err.Invalid", (p, tool("private", p))
        assert tool("trylock", p) == "trylock: Err.Invalid", (p, tool("trylock", p))
        assert removed(tool("remove", p, 100, 8))[3] == "Err.Invalid", (p, tool("remove", p, 100, 8))
    assert snapshot(victim) == before, "a call went through a link named with a trailing separator or `.`"
    # The same forms of a real folder name the folder itself.
    assert tool("kind", f"{tree}/") == "kind: Err.Ok PathKind.Folder"
    assert tool("private", f"{tree / 'made'}//") == "private: true false Err.Ok"
    assert tool("list", f"{tree / 'made'}/").split()[1:3] == ["Err.Ok", "0"]
    assert tool("lock-forms", tree / "made" / "x.lock") == "lock-forms: Err.Ok Err.Ok"
    assert not os.path.lexists(long(tree / "made" / "x.lock"))
    fresh(base, "forms")
    print(f"ok fs: path forms: {', '.join(seps)} dropped, a link there not followed; {', '.join(tails)} refused")


def owners(tool, base, victim):
    """`path_owner`: the caller's own and private, shared through the mode or an access list, another owner's (the
    system's folder everywhere, and a folder of another user's made with `sudo` where it works), a link, nothing."""
    tree = fresh(base, "owners")
    tree.mkdir()

    def owner(path):
        line = tool("owner", path)
        assert line.startswith("owner: Err.Ok "), f"owner of {path}: {line}"
        kind, who = line.split()[2:4]
        return kind.split(".")[1], who.split(".")[1]

    made = tree / "made private"
    assert tool("private", made) == "private: true false Err.Ok"
    assert owner(made) == ("Folder", "Private"), owner(made)
    assert owner(tree / "missing") == ("Missing", "Unknown")
    link(victim, tree / "link", True)
    assert owner(tree / "link") == ("Link", "Unknown"), owner(tree / "link")
    if not WINDOWS:
        os.chmod(tree, 0o700)
        (tree / "file").write_text("x")
        os.chmod(tree / "file", 0o644)
        assert owner(tree / "file") == ("File", "Private")
        for mode in (0o770, 0o720, 0o702, 0o1777):
            os.chmod(tree / "file", mode & 0o777)
            os.chmod(made, mode)
            assert owner(made) == ("Folder", "Shared"), (oct(mode), owner(made))
        assert owner(tree / "file") == ("File", "Shared")
        os.chmod(made, 0o755)
        assert owner(made) == ("Folder", "Private")
        os.mkfifo(tree / "fifo", 0o600)
        assert owner(tree / "fifo") == ("Other", "Private")
        if os.geteuid() != 0:
            assert owner(Path("/")) == ("Folder", "System"), (owner(Path("/")), volume(Path("/")))
            print("ok fs: path_owner: the root folder is the system's")
        if sys.platform == "darwin":
            # Extended access lists: an `allow` entry that writes for everyone shares it; a `deny` entry does not.
            os.chmod(made, 0o700)
            subprocess.run(["chmod", "+a", "everyone deny delete", str(made)], check=True)
            assert owner(made) == ("Folder", "Private"), owner(made)
            subprocess.run(["chmod", "+a", "everyone allow read,list", str(made)], check=True)
            assert owner(made) == ("Folder", "Private"), owner(made)
            subprocess.run(["chmod", "+a", "everyone allow add_file", str(made)], check=True)
            assert owner(made) == ("Folder", "Shared"), owner(made)
            subprocess.run(["chmod", "-N", str(made)], check=True)
            assert owner(made) == ("Folder", "Private"), owner(made)
            # Entries with inheritance flags, as `acl_to_text` writes them (`allow,file_inherit,...`): the caller's own
            # stays private, anyone else's that writes for new children only shares the folder.
            me = subprocess.run(["id", "-un"], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(["chmod", "+a", f"user:{me} allow write,delete,file_inherit,directory_inherit", str(made)],
                           check=True)
            assert owner(made) == ("Folder", "Private"), owner(made)
            subprocess.run(["chmod", "+a", "group:staff allow add_file,file_inherit,directory_inherit,only_inherit",
                            str(made)], check=True)
            assert owner(made) == ("Folder", "Shared"), owner(made)
            subprocess.run(["chmod", "-N", str(made)], check=True)
            # The real home folder, with the `everyone deny delete` entry macOS gives it: read, not unknown.
            home = Path.home()
            listed = subprocess.run(["ls", "-led", str(home)], capture_output=True, text=True).stdout.strip()
            assert owner(home)[1] in ("Private", "Shared"), (owner(home), listed)
            print(f"ok fs: path_owner reads macOS access lists: allow entries that write share (inherited ones too), "
                  f"deny entries do not; home folder {owner(home)[1]}: {listed!r}")
        else:
            linux_owners(tool, tree, made, owner)
        # Another user's folder and file inside the caller's own folder, as an attacker would plant them: made with
        # sudo, or else as another user of a user namespace that maps more than the caller (`unshare --map-auto`).
        theirs = tree / "theirs"
        plant = (f"mkdir -m 700 '{theirs}' && echo x > '{theirs}.file' && chmod 600 '{theirs}.file' && "
                 f"chown 4242:4242 '{theirs}' '{theirs}.file'")
        undo = f"rm -rf '{theirs}' '{theirs}.file'"
        if os.geteuid() == 0:
            how = None
        elif subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
            how = ["sudo", "-n", "sh", "-c"]
        elif sys.platform.startswith("linux") and subprocess.run(
                ["unshare", "--map-root-user", "--map-auto", "true"], capture_output=True).returncode == 0:
            how = ["unshare", "--map-root-user", "--map-auto", "sh", "-c"]
        else:
            how = None
        if how is None:
            print("ok fs: path_owner: another user's planted folder skipped (no sudo, no mapped user namespace)")
        else:
            subprocess.run([*how, plant], check=True)
            try:
                assert owner(theirs) == ("Folder", "Other"), owner(theirs)
                assert owner(Path(f"{theirs}.file")) == ("File", "Other"), owner(Path(f"{theirs}.file"))
            finally:
                subprocess.run([*how, undo], check=True)
            print(f"ok fs: path_owner: another user's folder and file are another owner's (made with {how[0]})")
    else:
        assert owner(Path(os.environ.get("SystemRoot", "C:\\Windows"))) == ("Folder", "System")
        grant = lambda path, *rights: subprocess.run(["icacls", str(path), "/grant", *rights], check=True,
                                                     capture_output=True)
        grant(made, "*S-1-1-0:(R)")
        assert owner(made) == ("Folder", "Private"), owner(made)
        grant(made, "*S-1-3-0:(OI)(CI)(IO)(F)")
        assert owner(made) == ("Folder", "Private"), owner(made)
        grant(made, "*S-1-1-0:(OI)(CI)(IO)(W)")
        assert owner(made) == ("Folder", "Shared"), owner(made)
        subprocess.run(["icacls", str(made), "/remove:g", "*S-1-1-0"], check=True, capture_output=True)
        assert owner(made) == ("Folder", "Private"), owner(made)
        grant(made, "*S-1-1-0:(W)")
        assert owner(made) == ("Folder", "Shared"), owner(made)
        (tree / "file").write_text("x")
        before = owner(tree / "file")
        grant(tree / "file", "*S-1-5-32-545:(M)")
        assert owner(tree / "file") == ("File", "Shared"), (before, owner(tree / "file"))
        print("ok fs: path_owner reads Windows owners and access lists")
    fresh(base, "owners")
    print("ok fs: path_owner")


def owner_line(tool, path):
    """`path_owner` of `path` as (kind, owner, sticky), or the whole line when it failed."""
    line = tool("owner", path)
    if not line.startswith("owner: Err.Ok "):
        return line
    kind, who, sticky = line.split()[2:5]
    return kind.split(".")[1], who.split(".")[1], sticky == "true"


def system_folders(tool):
    """`path_owner` of the folders every machine has, printed whatever they report so a runner's answer can be read
    from the log, and checked against what each system sets up: the root and the folders for everyone are the
    system's, those anyone may add to are shared and sticky, the user's own are private."""
    S, SS, P, L = ("Folder", "System"), ("Folder", "SystemShared"), ("Folder", "Private"), ("Link", "Unknown")
    if WINDOWS:
        drive = os.environ.get("SystemDrive", "C:") + "\\"
        root = os.environ.get("SystemRoot", "C:\\Windows")
        # `C:\Windows\Temp` is checked below: the runner's image gives Users full control of it, and an elevated
        # administrator owns it through the Administrators group.
        want = [
            (drive, SS, True), (os.path.join(drive, "Users"), S, False), (os.environ["USERPROFILE"], None, False),
            (os.environ["TEMP"], P, False), (os.environ["LOCALAPPDATA"], P, False),
            (os.environ.get("ProgramData", drive + "ProgramData"), SS, True), (os.path.join(root, "Temp"), None, None),
            (root, S, False),
        ]
    elif sys.platform == "darwin":
        want = [
            ("/", S, False), ("/tmp", L, False), ("/private/tmp", SS, True), ("/var", L, False),
            ("/private/var", S, False), ("/var/tmp", SS, True), ("/private/var/tmp", SS, True), ("/Users", S, False),
            (str(Path.home()), P, False),
        ]
    else:
        want = [("/", S, False), ("/tmp", SS, True), ("/var/tmp", SS, True), ("/home", S, False),
                (str(Path.home()), P, False)]
    wrong = []
    for path, who, sticky in want:
        got = owner_line(tool, path)
        print(f"fs: path_owner {path}: {got}")
        if isinstance(got, str):
            wrong.append((path, got))
        elif (who is not None and got[:2] != who) or (sticky is not None and got[2] != sticky):
            wrong.append((path, got, who, sticky))
    if WINDOWS:
        # The user's profile: theirs, or the system's where the system owns it (it must not be anyone else's).
        got = owner_line(tool, os.environ["USERPROFILE"])
        if isinstance(got, str) or got[:2] not in (P, S):
            wrong.append((os.environ["USERPROFILE"], got))
        # Windows\Temp: someone else may write to it, whoever owns it; with Users' full control it is not sticky.
        temp = os.path.join(root, "Temp")
        got = owner_line(tool, temp)
        listed = subprocess.run(["icacls", temp], capture_output=True, text=True).stdout
        full = any(l.strip().endswith("BUILTIN\\Users:(F)") for l in listed.splitlines())
        if isinstance(got, str) or got[:2] not in (("Folder", "Shared"), SS) or (full and got[2]):
            wrong.append((temp, got))
        # The system drive's root by its volume GUID, and through the administrative share: the same root folder, so
        # the same verdict as `C:\` (never the volume device's, nor the share's without its root).
        c_root = owner_line(tool, drive)
        guid = subprocess.run(["mountvol", drive, "/L"], capture_output=True, text=True).stdout.strip()
        if guid.startswith("\\\\?\\Volume{"):
            for form in (guid, guid.rstrip("\\")):
                got = owner_line(tool, form)
                print(f"fs: path_owner {form}: {got}")
                if got != c_root:
                    wrong.append((form, got, c_root))
        else:
            wrong.append(("mountvol", guid))
        share = "\\\\localhost\\" + drive[0] + "$\\"
        got = owner_line(tool, share)
        print(f"fs: path_owner {share}: {got}")
        if isinstance(got, str):
            print(f"fs: path_owner: the administrative share is not reachable here ({got})")
        elif got != c_root and got[1] != "Unknown":
            wrong.append((share, got, c_root))
        # The same root by its device name in the GLOBALROOT namespace (as shadow copies are named).
        device = ctypes.create_unicode_buffer(1024)
        if ctypes.windll.kernel32.QueryDosDeviceW(drive.rstrip("\\"), device, 1024):
            form = "\\\\?\\GLOBALROOT" + device.value + "\\"
            got = owner_line(tool, form)
            print(f"fs: path_owner {form}: {got}")
            if got != c_root:
                wrong.append((form, got, c_root))
        # Device-namespace paths that are not roots are opened as they are: a disk is a device, not a folder.
        disk = "\\\\.\\PhysicalDrive0"
        print(f"fs: path_owner {disk}: {owner_line(tool, disk)}")
        # Drive-relative `C:`: the drive's current folder, its root or a folder below (here the process's own).
        if len(tool.command) == 1:
            for folder in (drive, os.environ["TEMP"]):
                line = subprocess.run([tool.command[0], "owner", drive.rstrip("\\")], cwd=folder, capture_output=True,
                                      text=True).stdout.strip()
                print(f"fs: path_owner {drive.rstrip(chr(92))} in {folder}: {line}")
                want = c_root if folder == drive else owner_line(tool, folder)
                if not line.startswith("owner: Err.Ok ") or tuple(
                        [line.split()[2].split(".")[1], line.split()[3].split(".")[1], line.split()[4] == "true"]) != want:
                    wrong.append((drive.rstrip("\\"), folder, line, want))
        for path in (drive, os.path.join(root, "Temp")):
            listed = subprocess.run(["icacls", path], capture_output=True, text=True).stdout
            print(f"fs: icacls {path}:\n{listed}")
    else:
        for path in ("/", "/tmp", "/var/tmp", str(Path.home())):
            print(f"fs: ls -ld{'e' if sys.platform == 'darwin' else ''} {path}: " + subprocess.run(
                ["ls", "-lde" if sys.platform == "darwin" else "-ld", path], capture_output=True, text=True).stdout.strip())
    assert not wrong, wrong
    print("ok fs: path_owner of the system's folders, the shared sticky ones and the user's own")


def read_links(tool, base):
    """`read_link`: one link read as stored, relative or absolute, dangling or to another link, through the path rule;
    files, folders and nothing refused; on Windows junctions too, and other reparse points unsupported."""
    tree = fresh(base, "links")
    tree.mkdir()
    (tree / "file").write_text("x")
    (tree / "folder").mkdir()

    def read(path):
        line = tool("read-link", path)
        head, n, hexed = (line.split(" ") + ["", ""])[:4][1:4]
        return head, bytes.fromhex(hexed).decode("utf-8") if hexed else ""

    assert read(tree / "file") == ("Err.Invalid", ""), read(tree / "file")
    assert read(tree / "folder") == ("Err.Invalid", ""), read(tree / "folder")
    assert read(tree / "missing") == ("Err.NotFound", ""), read(tree / "missing")
    assert read(tree / "file" / "below") == ("Err.NotFound", ""), read(tree / "file" / "below")
    assert read(f"{tree}{os.sep}.") == ("Err.Invalid", "")
    sep = "\\" if WINDOWS else "/"
    cases = {"relative": f"folder{sep}x", "dangling": "nothing here", "absolute": str(tree / "folder"),
             "to a link": "relative", "non-ASCII": "d\u00e9j\u00e0 \U0001f600"}
    made = []
    for name, target in cases.items():
        try:
            os.symlink(target, tree / name, target_is_directory=name != "dangling")
            made.append(name)
        except OSError as e:
            print(f"fs: read_link: symbolic link {name} not made ({e})")
    for name in made:
        assert read(tree / name) == ("Err.Ok", cases[name]), (name, read(tree / name))
        assert read(f"{tree / name}{sep}") == ("Err.Ok", cases[name]), name
    if not WINDOWS:
        longest = "x" * (4095 if sys.platform.startswith("linux") else 1023)
        os.symlink(longest, tree / "longest")
        assert read(tree / "longest") == ("Err.Ok", longest)
        if sys.platform == "darwin":
            assert read("/tmp") == ("Err.Ok", "private/tmp"), read("/tmp")
            assert read("/var") == ("Err.Ok", "private/var"), read("/var")
            print("fs: read_link /tmp and /var: private/tmp, private/var")
    else:
        import _winapi
        _winapi.CreateJunction(str(tree / "folder"), str(tree / "junction"))
        assert read(tree / "junction") == ("Err.Ok", str(tree / "folder")), read(tree / "junction")
        # A target longer than LINK_MAX bytes (4,200 in UTF-8, 2,100 characters) is refused, never cut.
        try:
            os.symlink("\u00e9" * 2100, tree / "too long")
            assert read(tree / "too long") == ("Err.Unsupported", ""), read(tree / "too long")
            print("fs: read_link: a target over LINK_MAX bytes is Err.Unsupported")
        except OSError as e:
            print(f"fs: read_link: the over-long link not made ({e})")
        # App execution aliases are reparse points of another kind.
        apps = Path(os.environ["LOCALAPPDATA"]) / "Microsoft" / "WindowsApps"
        try:
            alias = next((p for p in apps.glob("*.exe")), None) if apps.is_dir() else None
        except OSError:
            alias = None
        if alias is not None:
            assert read(alias)[0] == "Err.Unsupported", (alias, read(alias))
            print(f"fs: read_link: an app execution alias ({alias.name}) is Err.Unsupported")
        else:
            print("fs: read_link: no app execution alias on this machine")
    fresh(base, "links")
    print(f"ok fs: read_link ({len(made)} symbolic links{', a junction' if WINDOWS else ''})")


def volume(path):
    """What `statfs` says of the volume of `path` on macOS (file-system id, device, flags, type), for messages."""
    if sys.platform != "darwin":
        return None
    import ctypes
    buf = ctypes.create_string_buffer(2176)
    if ctypes.CDLL(None).statfs64(str(path).encode(), buf) != 0:
        return "statfs failed"
    raw = buf.raw
    fsid, = struct.unpack_from("<i", raw, 48)
    flags, = struct.unpack_from("<I", raw, 64)
    name = raw[72:88].split(b"\0")[0].decode()
    return {"fsid": fsid, "dev": os.lstat(path).st_dev, "flags": hex(flags), "type": name}


def linux_owners(tool, tree, made, owner):
    """Linux: access lists through the mask, default access lists, file systems whose owners are made up, and an
    unmapped user namespace."""
    os.chmod(made, 0o700)
    if shutil.which("setfacl") and subprocess.run(["setfacl", "-m", "u:65534:rwx", str(made)],
                                                  capture_output=True).returncode == 0:
        # A POSIX access list that lets another user write sets the group bits (the mask): shared.
        assert owner(made) == ("Folder", "Shared"), owner(made)
        subprocess.run(["setfacl", "-b", str(made)], check=True)
        assert owner(made) == ("Folder", "Private"), owner(made)
        print("ok fs: path_owner sees a POSIX access list through its mask")
    # A default access list, written as the extended attribute itself (no setfacl needed): what it gives new children
    # counts. Owner rwx, owning group rwx, others nothing: children are group-writable whatever the umask.
    entries = [(1, 7, 0xFFFFFFFF), (4, 7, 0xFFFFFFFF), (32, 0, 0xFFFFFFFF)]
    acl = struct.pack("<I", 2) + b"".join(struct.pack("<HHI", *e) for e in entries)
    try:
        os.setxattr(made, "system.posix_acl_default", acl)
    except OSError as e:
        print(f"ok fs: path_owner: default access lists skipped ({e})")
    else:
        assert stat.S_IMODE(os.stat(made).st_mode) == 0o700
        assert owner(made) == ("Folder", "Shared"), owner(made)
        entries[1] = (4, 5, 0xFFFFFFFF)
        os.setxattr(made, "system.posix_acl_default", struct.pack("<I", 2) +
                    b"".join(struct.pack("<HHI", *e) for e in entries))
        assert owner(made) == ("Folder", "Private"), owner(made)
        os.removexattr(made, "system.posix_acl_default")
        assert owner(made) == ("Folder", "Private"), owner(made)
        print("ok fs: path_owner counts a default access list that lets others write new children")
    # File systems whose owners and modes are made up: through the test hook (NFS, CIFS, 9p as WSL's drvfs, vfat,
    # FUSE), then a real one where there is one.
    for magic in (0x6969, 0xFF534D42, 0x01021997, 0x4D44, 0x65735546, 0x794C7630):
        assert tool("owner-as", made, magic) == "owner: Err.Ok PathKind.Folder Owner.Unknown false", hex(magic)
    assert tool("owner-as", made, 0xEF53) == "owner: Err.Ok PathKind.Folder Owner.Private false"
    print("ok fs: path_owner: Unknown on file systems with made-up owners, and on overlayfs (by type)")
    drive = Path("/mnt/c")
    if (drive / "Windows").is_dir():
        assert owner(drive) == ("Folder", "Unknown"), owner(drive)
        print("ok fs: path_owner: WSL's Windows drive is Unknown")
    image = tree / "fat.img"
    mount = tree / "fat"
    if shutil.which("mkfs.vfat") and subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
        with open(image, "wb") as f:
            f.truncate(4 << 20)
        subprocess.run(["mkfs.vfat", str(image)], check=True, capture_output=True)
        mount.mkdir()
        subprocess.run(["sudo", "-n", "mount", "-o", f"loop,uid={os.getuid()},gid={os.getgid()},umask=077",
                        str(image), str(mount)], check=True)
        try:
            (mount / "sub").mkdir()
            assert owner(mount / "sub") == ("Folder", "Unknown"), owner(mount / "sub")
        finally:
            subprocess.run(["sudo", "-n", "umount", str(mount)], check=True)
        print("ok fs: path_owner: a mounted FAT image is Unknown, though it reports the caller and mode 0700")
    else:
        print("ok fs: path_owner: a real FAT mount skipped (no mkfs.vfat or no sudo)")
    # A process of a user namespace without a mapping runs as the overflow user, who then seems to own everything.
    if len(tool.command) == 1 and subprocess.run(["unshare", "-U", "true"], capture_output=True).returncode == 0:
        line = subprocess.run(["unshare", "-U", tool.command[0], "owner", str(made)], capture_output=True,
                              text=True).stdout.strip()
        assert line == "owner: Err.Ok PathKind.Folder Owner.Unknown false", line
        print("ok fs: path_owner: Unknown in an unmapped user namespace")
    else:
        print("ok fs: path_owner: unmapped user namespace skipped (no native build or no unshare -U)")
    mounted_owners(tool, tree)
    namespace_root(tool)
    unmapped_owners(tool)


# Run as root: `python3 -c NS_ENTER MAP UID PROGRAM ARGUMENTS...` runs PROGRAM (an absolute path: the Python library may
# not be readable to the inner user, so nothing is looked up after the change) in a new user namespace with MAP (map
# lines, `inner outer count`, joined by commas) for users and groups, as inner UID. The parent, root outside, writes
# the maps; the child, with every capability inside, then takes the uid. No single quotes, so that it can be quoted
# for a shell.
NS_ENTER = ("import os, sys\n"
            "r, w = os.pipe()\n"
            "pid = os.fork()\n"
            "if pid == 0:\n"
            "    os.close(w)\n"
            "    os.unshare(os.CLONE_NEWUSER)\n"
            "    os.read(r, 1)\n"
            "    uid = int(sys.argv[2])\n"
            "    os.setgroups([])\n"
            "    os.setresgid(uid, uid, uid)\n"
            "    os.setresuid(uid, uid, uid)\n"
            "    os.execv(sys.argv[3], sys.argv[3:])\n"
            "os.close(r)\n"
            "import time\n"
            "while os.readlink(f\"/proc/{pid}/ns/user\") == os.readlink(\"/proc/self/ns/user\"):\n"
            "    time.sleep(0.01)\n"
            "for name in (\"uid_map\", \"gid_map\"):\n"
            "    with open(f\"/proc/{pid}/{name}\", \"w\") as f:\n"
            "        f.write(sys.argv[1].replace(\",\", \"\\n\"))\n"
            "os.write(w, b\"x\")\n"
            "sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))\n")


def namespace_root(tool):
    """Linux: uid 0 is the system only in the initial user namespace. In a namespace whose 0 is an ordinary host user
    (a rootless container), a caller at another uid sees that root's folder and file as Unknown, not System; the
    namespace root's own view of them stays Private."""
    if len(tool.command) != 1 or not shutil.which("setpriv"):
        print("ok fs: path_owner in a user namespace skipped (no native build or no setpriv)")
        return
    # Everything under a folder in /tmp that the namespace's users can reach.
    stage = Path(tempfile.mkdtemp(prefix="aukio-nsroot-", dir="/tmp"))
    # Writable by the namespace's root, which may be a host user other than the caller (a namespace made by sudo).
    os.chmod(stage, 0o777)
    try:
        binary = stage / "fs"
        shutil.copy2(tool.command[0], binary)
        os.chmod(binary, 0o755)
        folder = stage / "theirs"
        make = f"mkdir -m 755 '{folder}' && touch '{folder}/f' && chmod 644 '{folder}/f'"
        views = (f"'{binary}' owner '{folder}'", f"'{binary}' owner '{folder}/f'", f"'{binary}' owner /")
        # Groups kept: setgroups may be denied in the namespace. The probe checks that inner 1000 is mapped (it is
        # not when the caller has no subordinate uids) and can be become.
        as_inner = lambda uid: f"setpriv --reuid={uid} --regid={uid} --keep-groups"
        probe = ["unshare", "--map-root-user", "--map-auto", "sh", "-c", f"{as_inner(1000)} true"]
        if subprocess.run(probe, capture_output=True).returncode == 0:
            # Inner 0 is the caller, inner 1000 one of its subordinate uids. The shell is inner 0 with the namespace's
            # capabilities, so setpriv can become either.
            script = " && ".join([f"{as_inner(0)} sh -c \"{make}\"", f"{as_inner(0)} {views[0]}",
                                  *(f"{as_inner(1000)} {view}" for view in views)])
            how = "unshare"
            done = subprocess.run(["unshare", "--map-root-user", "--map-auto", "sh", "-c", script], capture_output=True,
                                  text=True)
        elif (tried := subprocess.run(["sudo", "-n", sys.executable, "-I", "-c", NS_ENTER, "0 100000 1001", "0",
                                       "/bin/true"],
                                      capture_output=True, text=True)).returncode == 0:
            # Made by root: inner 0 to 1000 are host 100000 to 101000, none of them root. (unshare's own --map-users
            # goes through newuidmap, which allows root no range without a subuid entry.) Host root makes the folder
            # for host 100000; each view is a namespace of its own with the same map, entered at the inner uid.
            how = "sudo"
            subprocess.run(["sudo", "-n", "sh", "-c", f"{make} && chown -R 100000:100000 '{folder}'"], check=True)
            enter = lambda uid: f"sudo -n '{sys.executable}' -I -c '{NS_ENTER}' '0 100000 1001' {uid} "
            script = " && ".join([enter(0) + views[0], *(enter(1000) + view for view in views)])
            done = subprocess.run(["sh", "-c", script], capture_output=True, text=True)
        else:
            print("ok fs: path_owner in a user namespace skipped (no mapped user namespace allowed: "
                  f"{tried.stderr.strip() or tried.returncode})")
            return
        lines = done.stdout.strip().splitlines()
        assert done.returncode == 0 and len(lines) == 4, (how, done.stdout, done.stderr)
        assert lines[0] == "owner: Err.Ok PathKind.Folder Owner.Private false", lines
        assert lines[1] == "owner: Err.Ok PathKind.Folder Owner.Unknown false", lines
        assert lines[2] == "owner: Err.Ok PathKind.File Owner.Unknown false", lines
        # The host's root folder, whose owner the namespace does not map (it shows as the overflow uid): Unknown.
        assert lines[3] == "owner: Err.Ok PathKind.Folder Owner.Unknown false", lines
        print(f"ok fs: path_owner: in a user namespace ({how}), its root's folder and file are Unknown to another "
              f"user, Private to that root; the host's / is Unknown")
    finally:
        subprocess.run(["sudo", "-n", "rm", "-rf", str(stage)], capture_output=True)
        shutil.rmtree(stage, ignore_errors=True)


def unmapped_owners(tool):
    """Linux: in a user namespace that maps the caller but not the host's root (`unshare -r`; a keep-id map as toolbox,
    distrobox and rootless podman make, inner 1000 the caller and inner 0 another host user), the host's root-owned
    folders show as the overflow uid and are Unknown, not another owner's; the caller's own stay Private. In the
    initial namespace a folder of the real overflow user stays Other."""
    if len(tool.command) != 1:
        print("ok fs: path_owner of unmapped owners skipped (no native build)")
        return
    stage = Path(tempfile.mkdtemp(prefix="aukio-unmapped-", dir="/tmp"))
    os.chmod(stage, 0o755)
    try:
        binary = stage / "fs"
        shutil.copy2(tool.command[0], binary)
        os.chmod(binary, 0o755)
        mine = stage / "mine"
        mine.mkdir(mode=0o700)
        views = [str(binary), "owner"]
        uid = os.getuid()
        ran = []
        # `unshare -r`: inner 0 is the caller, nothing else is mapped.
        cases = {"unshare -r": ["unshare", "-r"]}
        if subprocess.run(["unshare", "-r", "true"], capture_output=True).returncode != 0 and subprocess.run(
                ["sudo", "-n", "true"], capture_output=True).returncode == 0:
            # The same map, written by root from outside where the caller may not write its own (AppArmor).
            cases = {"unshare -r map, by root": ["sudo", "-n", sys.executable, "-I", "-c", NS_ENTER, f"0 {uid} 1", "0"]}
        if subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
            cases["keep-id"] = ["sudo", "-n", sys.executable, "-I", "-c", NS_ENTER, f"0 100001 1,1000 {uid} 1", "1000"]
        for name, enter in cases.items():
            got = {}
            for path in ("/", "/usr", str(mine)):
                done = subprocess.run([*enter, *views, path], capture_output=True, text=True)
                got[path] = done.stdout.strip() or done.stderr.strip()
            if name.startswith("unshare -r") and not got["/"].startswith("owner: "):
                print(f"ok fs: path_owner of unmapped owners ({name}) skipped ({got['/']})")
                continue
            assert got["/"] == "owner: Err.Ok PathKind.Folder Owner.Unknown false", (name, got)
            assert got["/usr"] == "owner: Err.Ok PathKind.Folder Owner.Unknown false", (name, got)
            assert got[str(mine)] == "owner: Err.Ok PathKind.Folder Owner.Private false", (name, got)
            ran.append(name)
        if subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
            # The real overflow user, seen from the initial namespace: another owner, as before.
            theirs = stage / "nobody"
            subprocess.run(["sudo", "-n", "install", "-d", "-m", "755", "-o", "65534", str(theirs)], check=True)
            line = subprocess.run([*views, str(theirs)], capture_output=True, text=True).stdout.strip()
            assert line == "owner: Err.Ok PathKind.Folder Owner.Other false", line
            ran.append("the real overflow user is Other")
        print(f"ok fs: path_owner: the host's root seen from a namespace that does not map it is Unknown, the caller's "
              f"own Private ({', '.join(ran) or 'nothing allowed here'})")
    finally:
        subprocess.run(["sudo", "-n", "rm", "-rf", str(stage)], capture_output=True)
        shutil.rmtree(stage, ignore_errors=True)


def mounted_owners(tool, tree):
    """Linux, in a mount namespace (a user namespace of the caller's, or else sudo): an overlay over the caller's own
    ext4 or tmpfs folders is still Unknown, since its layers could be anything; and a /proc with plain folders mounted
    over it cannot make a folder with a default access list that lets others write look Private."""
    if len(tool.command) != 1 or not shutil.which("setpriv"):
        print("ok fs: path_owner in a mount namespace skipped (no native build or no setpriv)")
        return
    drop = ["setpriv", "--bounding-set", "-all", "--inh-caps", "-all", "--"]
    probe = "mount -t tmpfs none /mnt"
    if subprocess.run(["unshare", "-Urm", "sh", "-c", probe], capture_output=True).returncode == 0:
        # Root of a user namespace that maps it to the caller; the tool runs without capabilities, as the caller.
        how, as_user = ["unshare", "-Urm", "sh", "-c"], drop
    elif subprocess.run(["sudo", "-n", "unshare", "-m", "sh", "-c", probe], capture_output=True).returncode == 0:
        how = ["sudo", "-n", "unshare", "-m", "sh", "-c"]
        as_user = ["setpriv", f"--reuid={os.getuid()}", f"--regid={os.getgid()}", "--clear-groups", *drop[1:]]
    else:
        print("ok fs: path_owner in a mount namespace skipped (no mount namespace allowed)")
        return
    base = tree / "mounted"
    for sub in ("low", "up", "work", "merged", "acl"):
        (base / sub).mkdir(parents=True)
    (base / "low" / "f").write_text("x")
    os.chmod(base / "low" / "f", 0o600)
    entries = [(1, 7, 0xFFFFFFFF), (4, 7, 0xFFFFFFFF), (32, 0, 0xFFFFFFFF)]
    try:
        os.setxattr(base / "acl", "system.posix_acl_default",
                    struct.pack("<I", 2) + b"".join(struct.pack("<HHI", *e) for e in entries))
    except OSError as e:
        print(f"ok fs: path_owner in a mount namespace skipped (no default access lists here: {e})")
        return
    # Write and search only: the default access list cannot be read through a new descriptor, only through /proc.
    os.chmod(base / "acl", 0o300)
    tool_run = " ".join(f"'{a}'" for a in [*as_user, tool.command[0]])
    script = (f"mount -t overlay overlay -o lowerdir='{base}/low',upperdir='{base}/up',workdir='{base}/work' "
              f"'{base}/merged' && echo \"overlay $({tool_run} owner '{base}/merged/f')\" && "
              f"echo \"real-proc $({tool_run} owner '{base}/acl')\" && "
              f"echo \"root-proc $({tool_run} owner /usr)\" && "
              f"mount -t tmpfs none /proc && for n in 3 4 5 6 7 8 9 10; do mkdir -p /proc/self/fd/$n; done && "
              f"echo \"fake-proc $({tool_run} owner '{base}/acl')\" && "
              f"echo \"root-real $({tool_run} owner /usr)\"")
    done = subprocess.run([*how, script], capture_output=True, text=True)
    lines = dict(l.split(" ", 1) for l in done.stdout.splitlines() if " " in l)
    try:
        assert done.returncode == 0, (done.stdout, done.stderr)
        assert lines.get("overlay") == "owner: Err.Ok PathKind.File Owner.Unknown false", lines
        assert lines.get("real-proc") == "owner: Err.Ok PathKind.Folder Owner.Shared false", lines
        assert lines.get("fake-proc") == "owner: Err.Ok PathKind.Folder Owner.Unknown false", lines
        # Root's /usr: the system's in the initial user namespace (sudo), Unknown in the caller's own (the host's root
        # is not mapped there and shows as the overflow uid); with a fake /proc the namespace cannot be shown to be the
        # initial one, so Unknown either way.
        want_root = "System" if how[0] == "sudo" else "Unknown"
        assert lines.get("root-proc") == f"owner: Err.Ok PathKind.Folder Owner.{want_root} false", lines
        assert lines.get("root-real") == "owner: Err.Ok PathKind.Folder Owner.Unknown false", lines
    finally:
        os.chmod(base / "acl", 0o700)
        if how[0] == "sudo":
            # The overlay's work folder holds a folder the kernel made as root.
            subprocess.run(["sudo", "-n", "rm", "-rf", str(base / "work")], check=False)
    print(f"ok fs: path_owner: an overlay of the caller's own folders is Unknown; a default access list read through "
          f"/proc counts, and a /proc that is not the real one gives Unknown, for root's folders too (in a mount namespace, "
          f"by {how[0]})")


def listing(tool, base, victim):
    """`open_folder` and `read_folder`: every name, a bounded read at a time; links, files and nothing refused."""
    tree = fresh(base, "listing")
    tree.mkdir()
    names = [f"f{i}" for i in range(1000)] + ["with space", "caf\u00e9", "a" * 200]
    for n in names:
        (tree / n).write_text("")
    (tree / "sub").mkdir()
    names.append("sub")
    line = tool("list", tree).split()
    assert line[1] == "Err.Ok" and line[6:] == ["Err.Ok", "Err.Invalid"], line
    count, calls, most, size = map(int, line[2:6])
    assert count == len(names), (count, len(names))
    assert size == sum(len(n.encode()) for n in names), (size, sum(len(n.encode()) for n in names))
    assert most <= 200 and calls >= count // 200, (most, calls)
    empty = tree / "sub"
    # An empty folder: no names (a read may still return only `.` and `..`, which are never listed).
    line = tool("list", empty).split()
    assert line[1:3] == ["Err.Ok", "0"] and line[4:] == ["0", "0", "Err.Ok", "Err.Invalid"], line
    link(victim, tree / "link", True)
    assert tool("list", tree / "link") == "list: Err.Invalid"
    assert tool("list", tree / "f0") == "list: Err.Invalid"
    assert tool("list", tree / "missing") == "list: Err.NotFound"
    fresh(base, "listing")
    print(f"ok fs: open_folder and read_folder ({count} names in {calls} reads, at most {most} a read)")


def swapped_private(tool, base):
    """A folder of the user's swapped in between create_private_dir's mkdir and its check must be refused. Simulated in
    one process with the check itself (`private-check`) on folders put there beforehand: a real race cannot tell which
    folder the call checked from the one found afterwards."""
    full = fresh(base, "swapped in")
    Path(long(full / "inner")).mkdir(parents=True)
    Path(long(full / "data")).write_text("the user's")
    files = fresh(base, "swapped in, files only")
    Path(long(files)).mkdir()
    Path(long(files / "data")).write_text("the user's")
    if not WINDOWS:
        os.chmod(full, 0o755)
        os.chmod(files, 0o750)
    for folder, mode in ((full, 0o755), (files, 0o750)):
        line = tool("private-check", folder)
        assert line != "private-check: Err.Ok", f"a non-empty folder passed as newly made: {line}"
        assert sorted(os.listdir(long(folder))) in (["data", "inner"], ["data"])
        if not WINDOWS:
            assert stat.S_IMODE(os.stat(folder).st_mode) == mode, "the swapped-in folder's mode changed"
    if not WINDOWS:
        # A umask that took the owner's bits: the folder is opened only after a chmod, which must be undone.
        closed = fresh(base, "swapped in, closed")
        closed.mkdir()
        (closed / "data").write_text("the user's")
        os.chmod(closed, 0o000)
        try:
            line = tool("private-check", closed)
            assert line != "private-check: Err.Ok", line
            assert stat.S_IMODE(os.stat(closed).st_mode) == 0o000, oct(os.stat(closed).st_mode)
        finally:
            os.chmod(closed, 0o755)
    empty = fresh(base, "empty already")
    Path(long(empty)).mkdir()
    assert tool("private-check", empty) == "private-check: Err.Ok"
    if not WINDOWS:
        assert stat.S_IMODE(os.stat(empty).st_mode) == 0o700
    print("ok fs: create_private_dir's check refuses a swapped-in folder with content and leaves its mode (simulated "
          "in one process)")


def progress(tool, base):
    """Every call that stops at the entry limit removes something, however deep the first entry is, so calling until
    Done always ends: the reviewer's tree (a folder of 300 files beside a three-deep chain) and a 60-deep chain, with
    limits of 1, 2 and 3, finish in exactly ceil(entries / limit) calls."""
    for limit in (1, 2, 3):
        tree = fresh(base, "progress tree")
        Path(long(tree / "d" / "s" / "t" / "u")).mkdir(parents=True)
        for k in range(300):
            open(long(tree / "d" / f"f{k}"), "w").close()
        chain = fresh(base, "progress chain")
        here = chain
        for k in range(60):
            here = here / "c"
        Path(long(here)).mkdir(parents=True)
        for root, entries in ((tree, 305), (chain, 61)):
            line = tool("progress", root, limit, 64, 2 * entries)
            calls = -(-entries // limit)
            assert line == f"progress: TreeEnd.Done {calls} {entries} 0 false 0 Err.Ok", \
                f"limit {limit}, {entries} entries: {line}"
            assert not os.path.lexists(long(root))
    print("ok fs: every call that stops at the entry limit makes progress (limits 1 to 3, 305 and 61 entries)")

    # Entries that can never be removed fill the limit: the loop "call again while EntryLimit" must still end, with the
    # terminal reason. A 10-deep chain with a file at each level, removed with max_depth 3: every limit from 1 to 12
    # ends in DepthLimit. Whether the loop removed the four reachable files depends on the listing order (a limit
    # filled by the folder left at the depth limit ends it, stopped); then, as the guide says, one call with a larger
    # limit removes them and is not stopped. The fifth level is never touched.
    for limit in range(1, 13):
        chain = fresh(base, "depth stall")
        here = chain
        for k in range(10):
            Path(long(here)).mkdir(parents=True, exist_ok=True)
            open(long(here / "f"), "w").close()
            here = here / "c"
        Path(long(here)).mkdir()
        line = tool("progress", chain, limit, 3, 20)
        end, calls, total, stalls, held = line.split()[1:6]
        assert end == "TreeEnd.DepthLimit" and stalls == "0", f"limit {limit}: {line}"
        assert total == "4" or held == "true", f"limit {limit}: {line}"
        # Each call meets the folder left at the depth limit once, so it removes at least limit - 1 files.
        assert int(calls) <= -(-4 // max(limit - 1, 1)) + 1, f"limit {limit}: {line}"
        last = tool("remove", chain, 1000, 3)
        assert removed(last)[0] == "TreeEnd.DepthLimit" and removed(last)[1] == 4 - int(total), f"limit {limit}: {last}"
        assert not stopped(last), f"limit {limit}: {last}"
        here = chain
        for k in range(4):
            assert not os.path.lexists(long(here / "f")), f"limit {limit}: level {k} kept its file"
            here = here / "c"
        assert os.path.lexists(long(here / "f")), f"limit {limit}: the level past max_depth was touched"
    fresh(base, "depth stall")
    if not WINDOWS and os.geteuid() != 0:
        # A read-only folder of ten files: nothing can go; every limit ends at once in Failed, stopped below 11.
        for limit in range(1, 13):
            tree = fresh(base, "failure stall")
            (tree / "ro").mkdir(parents=True)
            for k in range(10):
                (tree / "ro" / f"f{k}").write_text("x")
            os.chmod(tree / "ro", 0o555)
            try:
                line = tool("progress", tree, limit, 64, 20)
            finally:
                os.chmod(tree / "ro", 0o755)
            parts = line.split()
            want = ["TreeEnd.Failed", "1", "0", "0", "true" if limit < 11 else "false", str(min(limit, 10)),
                    "Err.PermissionDenied"]
            assert parts[1:] == want, f"limit {limit}: {line}"
            assert len(os.listdir(tree / "ro")) == 10
        fresh(base, "failure stall")
        # Unremovable entries ahead of removable ones: a read-only folder with 30 files and one writable folder of ten
        # removable files. A small limit may be filled by the read-only files first (Failed, stopped, nothing
        # removed) or reach the writable folder (EntryLimit, something removed); a large limit sees everything and
        # reports Failed, not stopped, with every removable file gone.
        tree = fresh(base, "blocked first")
        (tree / "ro" / "w").mkdir(parents=True)
        for k in range(30):
            (tree / "ro" / f"f{k:02d}").write_text("x")
        for k in range(10):
            (tree / "ro" / "w" / f"g{k}").write_text("x")
        os.chmod(tree / "ro", 0o555)
        try:
            small = tool("remove", tree, 1, 64)
            loop = tool("progress", tree, 1, 64, 100)
            big = tool("remove", tree, 1000, 64)
        finally:
            os.chmod(tree / "ro", 0o755)
        end, gone, failed, err, _ = removed(small)
        assert stopped(small) and ((end, gone, failed) == ("TreeEnd.Failed", 0, 1) or (end == "TreeEnd.EntryLimit"
                                                                                       and gone == 1)), small
        assert loop.split()[1] == "TreeEnd.Failed" and loop.split()[4] == "0" and loop.split()[5] == "true", loop
        end, gone, failed, err, _ = removed(big)
        assert (end, failed, stopped(big)) == ("TreeEnd.Failed", 31, False), big
        assert os.listdir(tree / "ro" / "w") == [] and len(os.listdir(tree / "ro")) == 31
        fresh(base, "blocked first")
        print(f"ok fs: unremovable entries end the loop (DepthLimit and Failed with limits 1 to 12); blocked first: "
              f"limit 1 gave {removed(small)[0]} stopped, limit 1000 Failed not stopped with the rest removed")
    else:
        print("ok fs: unremovable entries end the loop (DepthLimit with limits 1 to 12; read-only folder cases need "
              "POSIX and not root)")


def concurrent(tool, base):
    """Another process removing or replacing folders in the tree during a call: never a terminal result that claims the
    whole tree was seen while removable entries are left. First each moment through the test hook (the walk changes its
    own tree there, as another process would), then a racer of bounded duration."""
    def fill(tree):
        (tree / "d" / "x").mkdir(parents=True)
        for k in range(5):
            (tree / "d" / f"f{k}").write_text("x")

    # 1: the folder is removed after the walk opened it and before it lists it (Linux lists it as ENOENT).
    tree = fresh(base, "gone after open")
    fill(tree)
    line = tool("hook", tree, 1, "x", "")
    assert removed(line)[0] == "TreeEnd.Done" and not stopped(line), line
    assert not os.path.lexists(tree), line
    # 2: once emptied, the folder is replaced by a file of the same name before its own removal.
    tree = fresh(base, "flipped to a file")
    fill(tree)
    line = tool("hook", tree, 2, "x", tree / "d" / "x")
    assert removed(line)[0] == "TreeEnd.Done" and not stopped(line), line
    assert not os.path.lexists(tree), line
    # 3: once emptied, a file is added to the folder before its removal.
    tree = fresh(base, "filled late")
    fill(tree)
    line = tool("hook", tree, 3, "x", tree / "d" / "x" / "late")
    assert removed(line)[0] == "TreeEnd.Done" and not stopped(line), line
    assert not os.path.lexists(tree), line
    # The root itself replaced by a file: the call cannot look at its name again, so it says "call again".
    tree = fresh(base, "root flipped")
    fill(tree)
    line = tool("hook", tree, 2, tree.name, tree)
    end, gone, failed, err, _ = removed(line)
    assert end == "TreeEnd.EntryLimit" and stopped(line) and failed == 0, line
    assert os.path.isfile(tree), line
    line = tool("remove", tree, 100, 64)
    assert removed(line)[:2] == ("TreeEnd.Done", 1) and not os.path.lexists(tree), line
    print("ok fs: a folder removed after it was opened, replaced by a file or filled after it was emptied, and a "
          "replaced root (test hook)")

    if WINDOWS:
        # Another process holding 30 files open without sharing deletion (as an indexer or a scanner might): each open
        # waits at most 20 ms for it, and all of one call's waits together at most 50 ms, so the call stays short and
        # reports the files it could not remove; without those bounds it would wait at least 30 times 20 ms.
        tree = fresh(base, "held open")
        tree.mkdir()
        for k in range(30):
            (tree / f"held{k}").write_text("x")
        (tree / "free").write_text("x")
        holder = subprocess.Popen([sys.executable, "-c", "import sys\nfiles = [open(p) for p in sys.argv[1:]]\n"
                                   "print('ready', flush=True)\nsys.stdin.readline()",
                                   *[str(tree / f"held{k}") for k in range(30)]],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            assert holder.stdout.readline().strip() == "ready"
            lines = tool("remove-timed", tree, 1000).splitlines()
        finally:
            holder.stdin.write("\n")
            holder.stdin.flush()
            holder.wait(timeout=60)
        end, gone, failed, err, _ = removed(lines[0])
        took = int(lines[1].split()[1])
        assert end == "TreeEnd.Failed" and failed == 30 and gone == 1 and not os.path.lexists(tree / "free"), lines
        assert took < 300, f"30 held files took {took} ms: the waits are not bounded"
        line = tool("remove", tree, 1000, 64)
        assert removed(line)[0] == "TreeEnd.Done" and not os.path.lexists(tree), line
        print(f"ok fs: 30 files held open by another process: reported in {took} ms, then removed")

    # A racer that keeps removing and recreating entries in the tree (on POSIX flipping five names between file and
    # folder, on Windows creating and removing five folders, as a Python file handle would block deletion there) for
    # two seconds while the loop "call again while EntryLimit" runs. Every terminal result must be honest: Done, or a
    # result with `stopped` set. Once the racer stops, the loop removes everything.
    tree = fresh(base, "racer")
    stop = threading.Event()
    flips = [0]

    def racer():
        i = 0
        while not stop.is_set():
            at = tree / "d" / f"x{i % 5}"
            try:
                if os.path.isdir(at):
                    os.rmdir(at)
                elif os.path.lexists(at):
                    os.unlink(at)
                if WINDOWS or i % 2:
                    os.mkdir(at)
                else:
                    at.write_text("")
                flips[0] += 1
            except OSError:
                pass
            i += 1

    fill(tree)
    thread = threading.Thread(target=racer)
    thread.start()
    seen = {}
    dishonest = []
    calls = 0
    deadline = time.monotonic() + 2
    try:
        while time.monotonic() < deadline:
            if not os.path.lexists(tree):
                try:
                    fill(tree)
                except OSError:
                    pass
            line = tool("remove", tree, 1000, 64)
            calls += 1
            end = removed(line)[0]
            seen[end] = seen.get(end, 0) + 1
            if end not in ("TreeEnd.Done", "TreeEnd.Missing", "TreeEnd.EntryLimit") and not stopped(line):
                dishonest.append(line)
    finally:
        stop.set()
        thread.join()
    assert not dishonest, f"{len(dishonest)} of {calls} calls claimed the whole tree was seen: {dishonest[:3]}"
    for _ in range(100):
        line = tool("remove", tree, 1000, 64)
        if removed(line)[0] != "TreeEnd.EntryLimit":
            break
    assert removed(line)[0] in ("TreeEnd.Done", "TreeEnd.Missing") and not os.path.lexists(tree), line
    print(f"ok fs: {calls} calls against a racer ({flips[0]} changes in 2 s), every terminal result honest: "
          f"{dict(sorted(seen.items()))}")


def timed(tool, *args):
    """Runs the tool once: its output, wall time and peak resident memory in bytes (None where it cannot be read)."""
    started = time.perf_counter()
    if WINDOWS:
        out = tool(*args)
        return out, time.perf_counter() - started, None
    process = tool.popen(*args)
    _, status, usage = os.wait4(process.pid, 0)
    took = time.perf_counter() - started
    out = process.stdout.read().strip()
    process.stdout.close()
    process.stderr.close()
    process.returncode = os.waitstatus_to_exitcode(status)
    assert process.returncode == 0, f"fs {args} exited {process.returncode}"
    peak = usage.ru_maxrss if sys.platform == "darwin" else usage.ru_maxrss * 1024
    return out, took, peak


def bounded(tool, base):
    """A call with a small entry limit on a huge folder costs what its limit allows, not what the folder holds."""
    count = 50000 if WINDOWS else 200000
    huge = fresh(base, "huge")
    huge.mkdir()
    for k in range(count):
        open(long(huge / f"entry {k:06d}"), "w").close()
    _, idle, idle_peak = timed(tool, "kind", huge)
    one, t1, peak1 = timed(tool, "remove-repeat", huge, 5, 1)
    many, t201, peak201 = timed(tool, "remove-repeat", huge, 5, 201)
    assert one == "remove-repeat: TreeEnd.EntryLimit 5" and many == "remove-repeat: TreeEnd.EntryLimit 1005", (one, many)
    per_call = (t201 - t1) / 200
    assert per_call < 0.005, f"a call with max_entries 5 on {count} entries took {per_call * 1000:.1f} ms"
    grew = None
    if peak201 is not None:
        grew = max(peak1, peak201) - idle_peak
        assert grew < 4 * 1024 * 1024, f"a call with max_entries 5 on {count} entries grew the peak by {grew} bytes"
    line = tool("until-done", huge, 20000)
    assert line.startswith("until-done: TreeEnd.Done "), line
    memory = "not measured" if grew is None else f"peak {grew / 1024:.0f} KiB over an idle run"
    print(f"ok fs: max_entries 5 on {count} entries in one folder: {per_call * 1000:.2f} ms a call, {memory}")


def posix_permissions(tool, base, victim, intact):
    # A read-only folder: what is in it stays and is reported; the rest goes; the victim is untouched.
    if os.geteuid() == 0:
        print("ok fs: permission checks skipped (running as root)")
        return
    tree = fresh(base, "readonly")
    (tree / "ro").mkdir(parents=True)
    (tree / "ro" / "stays").write_text("x")
    link(victim, tree / "ro" / "link stays", True)
    (tree / "goes").write_text("x")
    (tree / "closed" / "inner").mkdir(parents=True)
    os.chmod(tree / "ro", 0o555)
    os.chmod(tree / "closed", 0o000)
    try:
        end, gone, failed, err, where = removed(tool("remove", tree, 1000, 64))
    finally:
        os.chmod(tree / "ro", 0o755)
        os.chmod(tree / "closed", 0o755)
    assert end == "TreeEnd.Failed" and failed >= 3 and err == "Err.PermissionDenied", (end, gone, failed, err, where)
    assert where in ("ro/stays", "ro/link stays", "closed"), where
    assert not (tree / "goes").exists() and (tree / "ro" / "stays").exists() and os.path.islink(tree / "ro" / "link stays")
    intact("read-only folder")
    fresh(base, "readonly")
    print("ok fs: a read-only folder and an unreadable folder are reported and left")

    # A sticky shared folder holding another user's file, and a mount point inside the tree, where sudo works.
    if subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode != 0:
        print("ok fs: sticky-folder and mount-point checks skipped (no sudo)")
        return
    # The shared folder belongs to root, like /tmp: a sticky folder's own owner may remove anything in it.
    outer = fresh(base, "shared")
    outer.mkdir()
    shared = outer / "shared"
    subprocess.run(["sudo", "-n", "mkdir", "-m", "1777", str(shared)], check=True)
    (shared / "mine").write_text("x")
    subprocess.run(["sudo", "-n", "sh", "-c", f"echo x > '{shared}/theirs'"], check=True)
    end, gone, failed, err, where = removed(tool("remove", outer, 1000, 64))
    assert (end, failed, err, where) == ("TreeEnd.Failed", 1, "Err.PermissionDenied", "shared/theirs"), (end, failed, err, where)
    assert not (shared / "mine").exists() and (shared / "theirs").exists()
    subprocess.run(["sudo", "-n", "rm", "-rf", str(outer)], check=True)
    print("ok fs: another user's file in a sticky shared folder is reported and left")
    if sys.platform.startswith("linux"):
        tree = fresh(base, "mounted")
        (tree / "mnt").mkdir(parents=True)
        (tree / "plain").write_text("x")
        subprocess.run(["sudo", "-n", "mount", "-t", "tmpfs", "-o", f"uid={os.getuid()}", "tmpfs", str(tree / "mnt")],
                       check=True)
        try:
            (tree / "mnt" / "on another device").write_text("keep")
            end, gone, failed, err, where = removed(tool("remove", tree, 1000, 64))
            assert (end, err, where) == ("TreeEnd.Failed", "Err.Unsupported", "mnt"), (end, failed, err, where)
            assert (tree / "mnt" / "on another device").exists() and not (tree / "plain").exists()
        finally:
            subprocess.run(["sudo", "-n", "umount", str(tree / "mnt")], check=True)
        fresh(base, "mounted")
        print("ok fs: a mount point inside the tree is not entered")
    elif sys.platform == "darwin":
        tree = fresh(base, "mounted")
        (tree / "mnt").mkdir(parents=True)
        (tree / "plain").write_text("x")
        if subprocess.run(["sudo", "-n", "mount", "-t", "devfs", "devfs", str(tree / "mnt")],
                          capture_output=True).returncode != 0:
            print("ok fs: mount-point check skipped (devfs could not be mounted)")
            return
        try:
            end, gone, failed, err, where = removed(tool("remove", tree, 1000, 64))
            assert (end, err, where) == ("TreeEnd.Failed", "Err.Unsupported", "mnt"), (end, failed, err, where)
            assert os.path.exists(tree / "mnt" / "null") and not (tree / "plain").exists()
        finally:
            subprocess.run(["sudo", "-n", "umount", str(tree / "mnt")], check=True)
        fresh(base, "mounted")
        print("ok fs: a mount point inside the tree is not entered")


def bind_mounts(tool, base, victim, intact):
    """A bind mount of the victim inside the tree, and as the tree's root: never entered, the victim kept. With sudo, or
    else in a user and mount namespace (`unshare -rm`); skipped, saying so, where neither works."""
    def mounted(source, target, *args):
        if subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
            subprocess.run(["sudo", "-n", "mount", "--bind", str(source), str(target)], check=True)
            try:
                return tool(*args)
            finally:
                subprocess.run(["sudo", "-n", "umount", str(target)], check=True)
        script = 'mount --bind "$1" "$2" && shift 2 && exec "$@"'
        done = subprocess.run(["unshare", "-rm", "sh", "-c", script, "sh", str(source), str(target), *tool.command,
                               *[str(a) for a in args]], capture_output=True, text=True, encoding="utf-8")
        if done.returncode != 0 and "remove:" not in done.stdout:
            return None
        return done.stdout.strip()

    tree = fresh(base, "bound")
    (tree / "sub").mkdir(parents=True)
    (tree / "plain").write_text("x")
    line = mounted(victim, tree / "sub", "remove", tree, 1000, 64)
    if line is None:
        print("ok fs: bind-mount checks skipped (no sudo and no user namespaces)")
        return
    end, gone, failed, err, where = removed(line)
    assert (end, failed, err, where) == ("TreeEnd.Failed", 1, "Err.Unsupported", "sub"), line
    assert not (tree / "plain").exists()
    intact("a bind mount of the victim inside the tree")
    line = mounted(victim, tree / "sub", "remove", tree / "sub", 1000, 64)
    end, gone, failed, err, where = removed(line)
    assert (end, failed, err, where) == ("TreeEnd.Failed", 1, "Err.Unsupported", "sub"), line
    intact("a bind mount of the victim as the tree's root")
    fresh(base, "bound")
    print("ok fs: a bind mount inside the tree, or as its root, is not entered")


def locks(tool, base, victim, intact):
    lock = base / "liveness.lock"
    assert tool("twice", lock) == "twice: Err.Ok Err.Again\nafter unlock: Err.Ok"
    if not WINDOWS:
        assert stat.S_IMODE(os.stat(lock).st_mode) == 0o600, oct(os.stat(lock).st_mode)
    # Held by another process: taken back once that process is killed outright.
    holder = tool.popen("hold", lock, 60000)
    assert holder.stdout.readline().strip() == "hold: Err.Ok"
    assert tool("trylock", lock) == "trylock: Err.Again"
    if WINDOWS:
        holder.kill()
    else:
        os.kill(holder.pid, signal.SIGKILL)
    holder.wait()
    deadline = time.monotonic() + 10
    while True:
        line = tool("trylock", lock)
        if line == "trylock: Err.Ok" or time.monotonic() > deadline:
            break
        time.sleep(0.1)
    assert line == "trylock: Err.Ok", f"the lock outlived its killed holder: {line}"
    # A child spawned by the holder does not keep the lock after the holder exits.
    child = [sys.executable, "-c", "import time; time.sleep(20)"]
    line = tool("hold-spawn", lock, *child)
    assert line.startswith("hold-spawn: Err.Ok Err.Ok "), line
    pid = int(line.split()[-1])
    try:
        assert tool("trylock", lock) == "trylock: Err.Ok", "a spawned child kept the lock"
    finally:
        try:
            if WINDOWS:
                subprocess.run(["taskkill", "/F", "/PID", str(pid)], capture_output=True)
            else:
                os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    # Never through a link, never a folder; the target is untouched.
    lock_link = fresh(base, "lock link")
    if link(victim / "precious.txt", lock_link, False):
        line = tool("trylock", lock_link)
        assert line not in ("trylock: Err.Ok", "trylock: Err.Again"), f"a lock was taken through a link: {line}"
    line = tool("trylock", victim)
    assert line not in ("trylock: Err.Ok", "trylock: Err.Again"), f"a folder was locked: {line}"
    intact("locks")
    print("ok fs: locks in one process, across processes, after SIGKILL, with a spawned child, never through a link")

    # Stale copies of a released lock: ignored, even when the descriptor number now belongs to another lock or a pipe.
    a, b, c = base / "a.lock", base / "b.lock", base / "c.lock"
    lines = tool("stale-unlock", a, b).splitlines()
    head = lines[0].split()
    assert head[1:3] == ["Err.Ok", "Err.Ok"] and head[4] == "Err.Again" and lines[1] == "after: Err.Ok", lines
    if not WINDOWS:
        assert head[3] == "true", f"the second lock did not reuse the descriptor number, so nothing was tested: {lines}"
    if len(tool.command) == 1:
        assert tool("stale-pipe", c, tool.command[0]) == "stale-pipe: Err.Ok Err.Ok Err.Ok 'hello'"
    # Removing a lock file through its lock; a replaced lock file stays.
    assert tool("locked-remove", base / "d.lock") == \
        "locked-remove: Err.Ok Err.Ok Err.Invalid PathKind.Missing Err.Ok"
    held = base / "e.lock"
    holder = tool.popen("hold-remove", held, 3000)
    assert holder.stdout.readline().strip() == "hold-remove: Err.Ok"
    os.replace(long(held), long(base / "e.lock.old"))
    Path(long(held)).write_text("someone else's")
    out, err = holder.communicate(timeout=60)
    assert out.strip() == "removed: Err.NotFound", (out, err)
    assert Path(long(held)).read_text() == "someone else's", "remove_locked_file removed a file it did not lock"
    print("ok fs: stale lock copies are ignored; remove_locked_file removes only the file it locked")
    if not WINDOWS:
        assert tool("trylock", "/dev/null") == "trylock: Err.Invalid"
        if os.geteuid() != 0 and subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0:
            theirs = base / "theirs.lock"
            subprocess.run(["sudo", "-n", "sh", "-c", f"echo x > '{theirs}'; chmod 666 '{theirs}'"], check=True)
            try:
                assert tool("trylock", theirs) == "trylock: Err.PermissionDenied"
            finally:
                subprocess.run(["sudo", "-n", "rm", "-f", str(theirs)], check=True)
            print("ok fs: another user's lock file and a device are refused")
        else:
            print("ok fs: a device is refused (another user's lock file skipped: no sudo)")


def race(tool, base):
    """The stale-folder recipe under fire: a starter takes locks and makes folders, four alive at a time, checking
    every round that each live folder and its lock file are there, and abandons the oldest; two sweepers lock whatever
    lock file they see and remove the folder and then the lock file through the lock. No live folder may ever be
    removed, and nothing may be left once everyone is done."""
    rounds = 800 if WINDOWS else 1500 if sys.platform == "darwin" else 3000
    folder = fresh(base, "race")
    folder.mkdir()
    sweepers = [tool.popen("race-sweeper", folder, rounds) for _ in range(2)]
    try:
        starter = tool("race-starter", folder, rounds, timeout=1200)
    finally:
        (folder / "stop").write_text("")
        results = [s.communicate(timeout=1200)[0].strip() for s in sweepers]
    assert starter.endswith(" 0 violations") and "VIOLATION" not in starter, starter
    for line in results:
        assert line.startswith("race-sweeper: ") and line.endswith(" 0 ended otherwise"), results
    left = sorted(os.listdir(long(folder)))
    assert left == ["stop"], f"the race left {left[:10]}"
    swept = sum(int(line.split(", ")[1].split()[0]) for line in results)
    assert swept > 0, f"the sweepers removed nothing, so nothing was tested: {results}"
    print(f"ok fs: lock race, {starter.split(': ')[1]}; sweepers: {'; '.join(r.split(': ')[1] for r in results)}")


def filesystem(root, goose, env, native, artifacts):
    stage = tempfile.mkdtemp(prefix="aukio-fs-", dir=artifacts)
    try:
        tool = Tool(root, goose, env, native, stage)
        run(tool, Path(stage) / "trees")
        if native:
            # The in-process backend too, on the central case: links at every level of a removed tree.
            base = Path(stage) / "in-process"
            victim = make_victim(base)
            before = snapshot(victim)
            plant_links(base / "tree", victim, 3)
            interpreted = Tool(root, goose, env, False, stage)
            assert removed(interpreted("remove", base / "tree", 1000, 64))[0] == "TreeEnd.Done"
            assert snapshot(victim) == before and not os.path.lexists(long(base / "tree"))
            print("ok fs: remove_tree on the in-process backend")
    finally:
        for top, dirs, files in os.walk(stage):
            for d in dirs:
                try:
                    os.chmod(os.path.join(top, d), 0o755)
                except OSError:
                    pass
        shutil.rmtree(long(stage), ignore_errors=True)
    print(f"ok {PROGRAM}")
