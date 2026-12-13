"""The file-system primitives against adversarial trees (3.18), driven through tests/fs/main.goose.

Every scenario builds a tree beside a "victim" folder that must come through untouched: links to it (and to its files,
the parent, the root, nothing) planted at every depth, the tree's root itself a link, folders swapped for links by a
second thread while the removal runs, a read-only folder, an unreadable folder, a sticky shared folder holding another
user's file (where `sudo` works), a mount point (Linux with `sudo`), very deep and very wide trees, odd names (spaces,
non-ASCII; reserved names, trailing dots and spaces and long paths on Windows), and limits hit midway. The locks: two
in one process, a holder in another process, a holder killed with SIGKILL (TerminateProcess on Windows), and a child
spawned by the holder that must not keep the lock. Called by `tools/run_tests.py integration`.
"""

import hashlib
import os
import shutil
import signal
import stat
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
    """`remove: <end> <removed> <failed> <err> '<path>'` as a tuple."""
    head, _, rest = line.partition(" '")
    parts = head.split(" ")
    assert parts[0] == "remove:", line
    return parts[1], int(parts[2]), int(parts[3]), " ".join(parts[4:]), rest[:-1] if rest.endswith("'") else rest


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
    assert line == "private: true false", line
    if not WINDOWS:
        assert stat.S_IMODE(os.stat(private).st_mode) == 0o700, oct(os.stat(private).st_mode)
    else:
        acl = subprocess.run(["icacls", str(private)], capture_output=True, text=True).stdout
        entries = [l for l in acl.splitlines()[:-2] if ":" in l and "(" in l]
        assert len(entries) == 1 and "(I)" not in acl, f"the folder's access list is not owner-only:\n{acl}"
    assert tool("private", private) == "private: false true"
    link(base / "made through a link", base / "private link", True)
    assert tool("private", base / "private link") == "private: false true"
    assert not os.path.lexists(long(base / "made through a link")), "create_private_dir created through a link"
    (base / "a file").write_text("x")
    assert tool("private", base / "a file") == "private: false true"
    print("ok fs: create_private_dir")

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

    if not WINDOWS:
        posix_permissions(tool, base, victim, intact)
    locks(tool, base, victim, intact)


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
