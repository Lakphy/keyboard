"""Capture or restore the private training snapshot using only Git and Python 3.9+."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "Tools/Offline"
BASE = ROOT / "OfflineData"
FILES = BASE / "files"
LOCK = BASE / "manifest.json"
CHUNK = 64 << 20
REFS = "refs/keyboard/offline/"
GROUPS = {"lexicon": "lexicon.txt", "language": "language.txt",
          "evaluation": "language-eval.txt", "environment": "environment.txt",
          "experiments": "experiments.txt"}
# A view of the existing language snapshot. Exclude the historical runtime,
# experiments and evaluation data when staging inputs for a release build.
QWEN_INPUTS = {"build/v19/qwen/" + name for name in (
    "model.gguf", "library.tar.gz", "include/llama.h", "include/gguf.h",
    "include/ggml.h", "include/ggml-alloc.h", "include/ggml-backend.h",
    "include/ggml-cpu.h", "include/ggml-opt.h",
)}
# Never download missing Git objects in a partial clone.
GIT_ENV = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1")


def git(*args, data=None):
    return subprocess.check_output(["git", *args], cwd=ROOT, env=GIT_ENV, input=data).strip().decode()


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            sha.update(block)
    return sha.hexdigest()


def checked(root, name):
    # Refuse both traversal and redirects through existing symlinks.
    parts = name.split("/")
    if (parts[0] not in {"build", "inputs", "environment", "Data", "Sources"}
            or len(parts) < 2 or any(p in {"", ".", "..", ".git"} for p in parts)
            or any(c in name for c in "\0\r\n\\")):
        raise ValueError(f"Unexpected archive path: {name!r}")
    dest = root / name
    if dest.resolve() != dest:
        raise ValueError(f"Refusing symlink in path: {dest}")
    return dest


def validate(path, item):
    if not path.is_file() or path.stat().st_size != item["size"] or digest(path) != item["sha256"]:
        raise ValueError(f"Missing or modified file: {path}. Preserve any local edits before restoring.")
    if item.get("executable") and not os.access(path, os.X_OK):
        raise ValueError(f"Missing executable permission: {path}")


@contextmanager
def publish(dest, executable=False):
    """Only publish a verified, complete file. A racing writer wins, untouched."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        temp = Path(tmp) / "payload"
        yield temp
        temp.chmod(0o700 if executable else 0o600)
        os.link(temp, dest)


def independent_copy(src, temp):
    # Copy-on-write on APFS. Training must never modify the archive via a hard link.
    if sys.platform != "darwin" or subprocess.call(
            ["/bin/cp", "-c", src, temp], stderr=subprocess.DEVNULL):
        shutil.copyfile(src, temp)


def include(group, name, source, previous=None):
    dest = checked(FILES, name)
    if not source.is_file() or not source.resolve().is_relative_to(ROOT):
        raise ValueError(f"Expected a file inside the repository: {source}")
    checksum = None
    if source != dest:
        if dest.exists():
            checksum = digest(dest)
            if not dest.samefile(source) and digest(source) != checksum:
                raise ValueError(f"Different copies of {name}, review before capturing.")
        else:
            with publish(dest, os.access(source, os.X_OK)) as temp:
                independent_copy(source.resolve(), temp)
                if digest(temp) != digest(source):
                    raise ValueError(f"Copy verification failed: {name}")
    if dest.stat().st_nlink > 1:
        # Detach any hard-linked input imported during the initial preparation.
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            clone = Path(tmp) / "copy"
            independent_copy(dest, clone)
            if digest(clone) != digest(dest):
                raise ValueError(f"Copy verification failed: {name}")
            clone.chmod(0o700 if os.access(dest, os.X_OK) else 0o600)
            clone.replace(dest)
    row = {"group": group, "path": name, "size": dest.stat().st_size}
    if dest.stat().st_mode & 0o111:
        row["executable"] = True
    # An existing snapshot already owns these Git objects. Only reuse its
    # block list after checking the full file, regardless of size or mtime.
    if (previous and previous["size"] == row["size"]
            and previous["sha256"] == (checksum or digest(dest))):
        row.update(sha256=previous["sha256"], blocks=previous["blocks"])
        return row
    sha = hashlib.sha256()
    parts = []
    with dest.open("rb") as stream:
        for buf in iter(lambda: stream.read(CHUNK), b""):
            sha.update(buf)
            parts.append(git("-c", "core.compression=3", "hash-object", "-w", "--stdin", data=buf))
    row.update(sha256=sha.hexdigest(), blocks=parts)
    return row


def sources():
    found = {}
    for group, filename in GROUPS.items():
        for line in (HERE / filename).read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.split("/")[0] not in {"build", "inputs", "environment"} or ".." in line.split("/"):
                raise ValueError(f"Out-of-scope input: {line}")
            origin = ROOT if line.startswith("build/") and (ROOT / line).exists() else FILES
            path = origin / line
            for src in sorted(path.rglob("*")) if path.is_dir() else [path]:
                if src.is_dir():
                    continue
                name = src.relative_to(origin).as_posix()
                if (any(p in {".git", "__pycache__", ".build", "Diagnostics"} for p in src.parts)
                        or src.name.startswith(".env")
                        or src.suffix.lower() in {".p12", ".p8", ".key", ".pem", ".pyc", ".log"}
                        or src.name in {"preferences.json", "learned.json", "personal-model.json",
                                       "personal-scenarios.json", "phrases.json", "continuations.json"}):
                    raise ValueError(f"Refusing sensitive or temporary file: {src}")
                found.setdefault(name, (group, name, src))
    return [found[k] for k in sorted(found)]


def ref(raw):
    return REFS + hashlib.sha256(raw).hexdigest()


def capture():
    queue = sources()
    prior = {}
    if LOCK.exists():
        raw = LOCK.read_bytes()
        target = ref(raw)
        if git("for-each-ref", "--format=%(refname)", target):
            check_ref(target)
            prior = {r["path"]: r for r in json.loads(raw)["files"]}
    print(f"Capturing {len(queue)} private files", flush=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        rows = []
        for row in pool.map(lambda entry: include(*entry, previous=prior.get(entry[1])), queue):
            rows.append(row)
            if len(rows) % 200 == 0:
                print(f"{len(rows)} / {len(queue)}", flush=True)
    app = []
    for name in git("ls-files", "--", "Data", "Sources/KeyboardPinyin/Resources").splitlines():
        path = checked(ROOT, name)
        app.append({"path": name, "size": path.stat().st_size, "sha256": digest(path)})
    doc = {"version": 1, "app": app, "files": rows}
    raw = (json.dumps(doc, sort_keys=True, indent=2, ensure_ascii=False) + "\n").encode()
    blocks = sorted({oid for row in rows for oid in row["blocks"]})
    manifest = git("hash-object", "-w", "--stdin", data=raw)
    tree_data = "".join(f"100644 blob {oid}\t{oid}\n" for oid in blocks)
    tree_data += f"100644 blob {manifest}\tmanifest.json\n"
    tree = git("mktree", data=tree_data.encode())
    target = ref(raw)
    known = git("for-each-ref", "--format=%(refname)", target)
    if not known:
        commit = git("commit-tree", tree, "-m", "Private offline inputs " + target.rsplit("/", 1)[1])
        git("update-ref", target, commit, "0" * len(commit))
    if git("rev-parse", target + "^{tree}") != tree:
        raise ValueError("Existing private snapshot differs")
    with tempfile.TemporaryDirectory(dir=BASE) as tmp:
        temp = Path(tmp) / "manifest.json"
        temp.write_bytes(raw)
        temp.replace(LOCK)
    print(target)
    for group in GROUPS:
        data = [r for r in rows if r["group"] == group]
        print(f"{group}: {len(data)} files, {sum(r['size'] for r in data):,} bytes")


def load():
    raw = LOCK.read_bytes()
    doc = json.loads(raw)
    if doc["version"] != 1 or not doc["files"] or not doc["app"]:
        raise ValueError("Unsupported or empty manifest")
    seen = set()
    for item in doc["files"]:
        name = item["path"]
        if (item["group"] not in GROUPS or name in seen
                or name.split("/")[0] not in {"build", "inputs", "environment"}
                or any(not re.fullmatch("[0-9a-f]{40}|[0-9a-f]{64}", oid) for oid in item["blocks"])):
            raise ValueError(f"Bad manifest entry: {name}")
        checked(FILES, name)
        seen.add(name)
    for item in doc["app"]:
        validate(checked(ROOT, item["path"]), item)
    return doc, ref(raw)


def check_ref(target):
    if not git("for-each-ref", "--format=%(refname)", target):
        raise ValueError(f"Missing private Git ref {target}. Import the offline bundle first.")
    if git("rev-parse", target + ":manifest.json") != git("hash-object", str(LOCK)):
        raise ValueError("Snapshot and manifest do not match")


def read_blocks(proc, item, stream=None):
    sha = hashlib.sha256()
    count = 0
    for oid in item["blocks"]:
        proc.stdin.write((oid + "\n").encode())
        proc.stdin.flush()
        header = proc.stdout.readline().split()
        if len(header) != 3 or header[0].decode() != oid or header[1] != b"blob":
            raise ValueError(f"Missing Git block {oid}")
        remaining = int(header[2])
        if remaining > CHUNK:
            raise ValueError("Invalid block size")
        while remaining:
            buf = proc.stdout.read(min(1 << 20, remaining))
            if not buf:
                raise ValueError("Truncated Git block")
            sha.update(buf)
            if stream:
                stream.write(buf)
            count += len(buf)
            remaining -= len(buf)
        if proc.stdout.read(1) != b"\n":
            raise ValueError("Invalid Git response")
    if count != item["size"] or sha.hexdigest() != item["sha256"]:
        raise ValueError(f"Corrupt snapshot entry: {item['path']}")


def materialize(rows, target, action):
    if action == "verify" or any(not (FILES / r["path"]).exists() for r in rows):
        check_ref(target)
        objects = set()
        for line in git("ls-tree", target).splitlines():
            meta, name = line.split("\t", 1)
            if meta == f"100644 blob {name}":
                objects.add(name)
        if any(oid not in objects for row in rows for oid in row["blocks"]):
            raise ValueError("Incomplete private tree")
    if action == "verify":
        # Repeated baselines often point at identical data. Read each unique
        # block sequence once, but check every extracted copy individually.
        shards = [[] for _ in range(4)]
        for item in rows:
            shards[int(item["sha256"][:2], 16) % len(shards)].append(item)
        with ThreadPoolExecutor(max_workers=len(shards)) as pool:
            list(pool.map(lambda shard: process(shard, action), shards))
    else:
        process(rows, action)


def process(rows, action):
    with subprocess.Popen(["git", "cat-file", "--batch"], cwd=ROOT, env=GIT_ENV,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        copies, verified = {}, set()
        for item in rows:
            dest = checked(FILES, item["path"])
            if action == "verify":
                key = (item["sha256"], item["size"], tuple(item["blocks"]))
                if key not in verified:
                    read_blocks(proc, item)
                    verified.add(key)
            if dest.exists():
                validate(dest, item)
            elif action != "verify":
                with publish(dest, item.get("executable")) as temp:
                    other = copies.get(item["sha256"])
                    if other is not None:
                        independent_copy(other, temp)
                        if digest(temp) != item["sha256"]:
                            raise ValueError(f"Restore mismatch: {dest}")
                    else:
                        with temp.open("wb") as stream:
                            read_blocks(proc, item, stream)
            copies[item["sha256"]] = dest
            if action == "stage" and item["path"].startswith("build/"):
                work = ROOT / item["path"]
                if work.is_symlink() and work.resolve().is_relative_to(ROOT / "build"):
                    # Old local librime installs use relative dylib aliases.
                    validate(work, item)
                    continue
                work = checked(ROOT, item["path"])
                if work.exists():
                    validate(work, item)
                    if work.samefile(dest):
                        raise ValueError(f"Working file shares archive inode: {work}")
                else:
                    with publish(work, item.get("executable")) as temp:
                        independent_copy(dest, temp)
                        if digest(temp) != item["sha256"]:
                            raise ValueError(f"Staging mismatch: {work}")
        proc.stdin.close()
        if proc.wait():
            raise ValueError("git cat-file failed")


def export_bundle(target, dest):
    check_ref(target)
    if git("rev-parse", "HEAD:OfflineData/manifest.json") != git("hash-object", str(LOCK)):
        raise ValueError("Commit the matching source and manifest before export.")
    if dest.exists() or dest.is_symlink() or not dest.name.endswith(".bundle"):
        raise ValueError("Choose a new .bundle file")
    # Historical evaluations check out specific v* releases. Include only the
    # release tags reachable from this source, never arbitrary private refs.
    tags = git("for-each-ref", "--merged=HEAD", "--format=%(refname)", "refs/tags/v*").splitlines()
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        temp = Path(tmp) / "payload"
        git("-c", "pack.window=0", "-c", "pack.threads=2", "bundle", "create", str(temp),
            "HEAD", target, *tags)
        git("bundle", "verify", str(temp))
        sha = digest(temp)
        # An exclusive reservation also works on removable disks without
        # hard links. Rename the verified file on the same volume.
        with dest.open("xb"):
            pass
        try:
            temp.replace(dest)
        except OSError:
            if dest.stat().st_size == 0:
                dest.unlink()
            raise
        print(f"{sha}  {dest.name}")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("capture", "verify", "restore", "stage", "export", "info"))
    parser.add_argument("--group", action="append", choices=(*GROUPS, "qwen"),
                        help="select stored groups or just the qwen build inputs")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.group and args.action in ("capture", "export"):
        parser.error(f"{args.action} always includes the entire snapshot, remove --group")
    if args.action == "capture":
        return capture()
    doc, target = load()
    if args.action == "export":
        if args.output is None:
            parser.error("export requires --output /path/to/backup.bundle")
        return export_bundle(target, args.output.absolute())
    groups = set(args.group or ())
    inputs = QWEN_INPUTS if "qwen" in groups else set()
    if inputs and not inputs.issubset(r["path"] for r in doc["files"]):
        raise ValueError("Snapshot lacks the full set of Qwen build inputs")
    rows = [r for r in doc["files"] if not groups or r["group"] in groups or r["path"] in inputs]
    print(f"{target}\n{len(doc['app'])} app resources, {len(rows)} archive entries, "
          f"{sum(r['size'] for r in rows):,} bytes", flush=True)
    if args.action != "info":
        materialize(rows, target, args.action)
        print(f"{args.action}: OK")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
