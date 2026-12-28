"""Plugin-owned state for a single server and named local profile."""
import fcntl
import hashlib
import json
import os
import stat
import tempfile
from contextlib import contextmanager
from pathlib import Path

from plugin_process import LIMIT, PLUGIN, ROOT, PluginError, require


def check_file(fd):
    info = os.fstat(fd)
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o600, "private_storage")


class LocalProfile:
    def __init__(self, origin, name, directory=ROOT / ".local"):
        require(name.strip() and name.isprintable() and len(name.encode()) <= 128, "invalid_profile")
        self.origin = origin
        self.directory = directory
        scope = "\0".join((PLUGIN, origin, name.strip()))
        self.key = hashlib.sha256(scope.encode()).hexdigest()
        self.path = directory / (self.key + ".json")
        self._locked = False

    @contextmanager
    def exclusive(self):
        self.directory.mkdir(mode=0o700, exist_ok=True)
        info = self.directory.lstat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
                and stat.S_IMODE(info.st_mode) == 0o700, "private_storage")
        lock = self.path.with_suffix(".lock")
        fd = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            check_file(fd)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise PluginError("profile_busy") from None
            self._locked = True
            yield self
        finally:
            self._locked = False
            os.close(fd)

    def load(self):
        require(self._locked, "private_storage")
        try:
            fd = os.open(self.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            return None
        with os.fdopen(fd, "rb") as source:
            check_file(fd)
            raw = source.read(LIMIT + 1)
        require(len(raw) <= LIMIT, "invalid_profile")
        try:
            state = json.loads(raw.decode())
        except (ValueError, RecursionError):
            raise PluginError("invalid_profile") from None
        require(isinstance(state, dict) and state.get("version") == 1 and state.get("key") == self.key
                and isinstance(state.get("account"), str) and state["account"]
                and type(state.get("revision")) is int and state["revision"] >= 0
                and isinstance(state.get("rows"), list) and len(state["rows"]) <= 500
                and all(isinstance(row, dict) for row in state["rows"])
                and isinstance(state.get("cookies"), list), "invalid_profile")
        return state

    def save(self, account, cookies, revision, rows):
        require(self._locked, "private_storage")
        state = {"version": 1, "key": self.key, "account": account, "cookies": cookies,
                 "revision": revision, "rows": rows}
        data = json.dumps(state, separators=(",", ":"), ensure_ascii=False).encode()
        require(len(data) <= LIMIT, "cache_limit")
        fd, temporary = tempfile.mkstemp(dir=self.directory, prefix=self.key + ".")
        try:
            with os.fdopen(fd, "wb") as output:
                check_file(fd)
                output.write(data)
                output.flush()
                os.fsync(fd)
            os.replace(temporary, self.path)
        finally:
            Path(temporary).unlink(missing_ok=True)

    def forget(self):
        require(self._locked, "private_storage")
        self.path.unlink(missing_ok=True)
