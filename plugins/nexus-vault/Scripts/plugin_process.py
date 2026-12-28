"""Transport for this project's own macOS release build only."""
import asyncio
import hashlib
import json
from pathlib import Path
import stat
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
GUIDE = ROOT / "README.md"
if not GUIDE.is_file():
    GUIDE = ROOT.parents[1] / "README.md"
BINARY = ROOT / ".build/release/nexus-vault"
ENTRY = "bin/nexus-vault"
RELEASE_SHA256 = "13df6e5e1d027540fc49491032c5397fee2eba30f67272eab64c71b9a90b32c7"
RELEASE_README_SHA256 = "ef4bd92c0ab442847f32b0e43db69592d5592a8cc0ed29dd30a0945a2956bb58"
PLUGIN = "dev.ameno.nexus-vault"
PROTOCOL = {"major": 2, "minor": 0}
REQUIRED = ["extension.page", "storage.private", "network.request", "secrets.private"]
OPTIONAL = ["search.provide", "url.open", "record.read", "note.propose", "bookmark.propose"]
LIMIT = 1 << 20
PROFILE = """
(version 1)
(deny default (with no-log))
(import "system.sb")
(deny network*)
(allow process-exec (literal (param "ENTRY")))
(allow file-read* file-map-executable (literal (param "ENTRY")))
"""


class PluginError(Exception):
    """Only fixed codes cross the demo's error boundary."""


def require(condition, code="invalid_frame"):
    if not condition:
        raise PluginError(code)


def local_image():
    require(BINARY.is_file() and not BINARY.is_symlink()
            and BINARY.stat().st_size <= 8 * LIMIT, "invalid_binary")
    return BINARY.read_bytes()


def package_image(archive, manifest):
    expected = {"recall.plugin.json": manifest, "README.md": GUIDE.read_bytes()}
    require(archive.stat().st_size <= 10 * LIMIT, "invalid_package")
    with zipfile.ZipFile(archive) as package:
        require(sorted(package.namelist()) == sorted([*expected, ENTRY]), "invalid_package")
        for item in package.infolist():
            mode = item.external_attr >> 16
            require(stat.S_ISREG(mode) and item.orig_filename == item.filename
                    and item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                    and not item.flag_bits & 1, "invalid_package")
            if item.filename == ENTRY:
                require(mode & 0o111 and item.file_size <= 8 * LIMIT, "invalid_binary")
                continue
            reference = expected[item.filename]
            require(item.file_size <= LIMIT, "invalid_package")
            actual = package.read(item)
            # The signed release includes the installation guide from its publication date.
            if item.filename == "README.md" and hashlib.sha256(actual).hexdigest() == RELEASE_README_SHA256:
                continue
            require(actual == reference, "package_mismatch")
        image = package.read(ENTRY)
    if hashlib.sha256(image).hexdigest() != RELEASE_SHA256:
        require(image == local_image(), "package_mismatch")
    return image


def verified_image(archive=None):
    manifest = (ROOT / "recall.plugin.json").read_bytes()
    info = json.loads(manifest)
    runtime = {"kind": "executable", "entry": ENTRY, "platform": "macos", "arch": "arm64"}
    require(isinstance(info, dict) and info.get("id") == PLUGIN and info.get("version") == "0.12.0"
            and info.get("protocol") == PROTOCOL and info.get("runtime") == runtime
            and info.get("permissions") == REQUIRED and info.get("optionalPermissions") == OPTIONAL,
            "invalid_manifest")
    contributions = info.get("contributes")
    require(isinstance(contributions, dict), "invalid_manifest")
    search = contributions.get("search")
    require(isinstance(search, dict) and search.get("action") == "search"
            and search.get("localOnly") is True and search.get("defaultEnabled") is False,
            "invalid_manifest")

    image = local_image() if archive is None else package_image(archive, manifest)
    # Pin the verified bytes for this host's lifetime. Never extract archive paths.
    with tempfile.TemporaryDirectory() as scratch:
        executable = Path(scratch) / "nexus-vault"
        executable.write_bytes(image)
        executable.chmod(0o500)
        check = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(executable)],
                               capture_output=True, timeout=5)
        require(check.returncode == 0, "invalid_signature")
    return image


async def send(proc, message):
    data = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode()
    require(len(data) <= LIMIT)
    proc.stdin.write(data + b"\n")
    await proc.stdin.drain()


async def receive(proc):
    try:
        line = await proc.stdout.readline()
        require(line.endswith(b"\n") and len(line) <= LIMIT + 1)
        frame = json.loads(line.decode("utf-8"))
    except (ValueError, RecursionError):
        raise PluginError("invalid_frame") from None
    require(isinstance(frame, dict))
    return frame


def response(frame, request_id):
    require(frame.get("id") == request_id)
    if set(frame) == {"id", "error"}:
        error = frame["error"]
        require(isinstance(error, dict))
        code = error.get("code")
        if code in ("unauthorized", "conflict", "permission_denied", "cancelled", "invalid_params",
                    "cache_limit", "provider_unavailable", "not_found"):
            raise PluginError(code)
        raise PluginError("plugin_error")
    require(set(frame) == {"id", "result"} and isinstance(frame["result"], dict))
    return frame["result"]


async def exchange(proc, method, params, grants, signed_in, callback, timeout):
    async with asyncio.timeout(3):
        hello = {"protocol": PROTOCOL, "granted": grants, "signedIn": signed_in}
        await send(proc, {"id": "h-1", "method": "initialize", "params": hello})
        capabilities = response(await receive(proc), "h-1")
        require(capabilities.get("plugin") == PLUGIN and capabilities.get("protocol") == PROTOCOL)
        require(capabilities.get("search") is (method == "search"))
        actions = capabilities.get("actions")
        require(isinstance(actions, list))
        if method == "invoke":
            require(params["action"] in actions, "permission_denied")
        else:
            require(method == "search" and not actions)

    async with asyncio.timeout(timeout):
        await send(proc, {"id": "h-2", "method": method, "params": params})
        sequence = 1
        while True:
            frame = await receive(proc)
            if frame.get("id") == "h-2":
                result = response(frame, "h-2")
                proc.stdin.close()
                require(not await proc.stdout.read(1))
                require(await proc.wait() == 0, "process_failed")
                return result
            require(set(frame) == {"id", "method", "params"} and frame["id"] == f"p-{sequence}")
            arguments = frame["params"]
            require(isinstance(arguments, dict) and arguments.pop("invocation", None) == "h-2")
            reply = {"id": frame["id"]}
            try:
                reply["result"] = await callback(frame["method"], arguments)
            except PluginError as error:
                reply["error"] = {"code": str(error), "retryable": False}
            await send(proc, reply)
            sequence += 1


async def stop(proc):
    if proc.returncode is not None:
        return
    try:
        async with asyncio.timeout(1):
            if not proc.stdin.is_closing():
                await send(proc, {"method": "cancel", "params": {"id": "h-2"}})
                proc.stdin.close()
            while await proc.stdout.read(65536):
                pass
            await proc.wait()
    except (TimeoutError, ConnectionError):
        if proc.returncode is None:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
        await proc.wait()


async def run_plugin(image, method, params, grants, signed_in, callback, timeout):
    with tempfile.TemporaryDirectory() as scratch:
        entry = Path(scratch).resolve() / "nexus-vault"
        entry.write_bytes(image)
        entry.chmod(0o500)
        proc = await asyncio.create_subprocess_exec(
            "/usr/bin/sandbox-exec", "-D", f"ENTRY={entry}", "-p", PROFILE, str(entry),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, limit=LIMIT, cwd=scratch,
            env={"LANG": "en_US.UTF-8"},
        )
        try:
            return await exchange(proc, method, params, grants, signed_in, callback, timeout)
        finally:
            await stop(proc)
