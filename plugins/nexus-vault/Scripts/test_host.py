"""Run with python3 -B Scripts/test_host.py after swift build -c release."""
import asyncio
from contextlib import contextmanager
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from dev_host import DevHost
from plugin_process import BINARY, ENTRY, GUIDE, ROOT, PluginError, receive


@contextmanager
def pause_callback(method):
    """Suspend the first real child reaching a given callback, without timing races."""
    arrived = asyncio.Event()
    resume = asyncio.Event()
    children = []

    async def paused(proc):
        frame = await receive(proc)
        if not children and frame.get("method") == method:
            children.append(proc)
            arrived.set()
            await resume.wait()
        return frame

    with patch("plugin_process.receive", paused):
        try:
            yield asyncio.wait_for(arrived.wait(), 5), resume, children
        finally:
            resume.set()


class HostTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.host = DevHost()
        self.addAsyncCleanup(self.host.uninstall)
        self.host.install()
        self.host.enable()

    async def seed(self):
        await self.host.login()
        await self.host.invoke("online-search", query="Swift")
        await self.host.allow_search(True)

    async def test_search_is_opt_in_and_local(self):
        self.assertEqual((await self.host.invoke("home"))["view"]["kind"], "form")
        await self.host.login()
        self.assertEqual((await self.host.invoke("session"))["view"]["kind"], "list")
        await self.host.invoke("online-search", query=" 中文 ")
        self.assertEqual(len(await self.host.search("中文")), 1)
        await self.host.allow_search(True)
        with patch.object(self.host, "_network", side_effect=AssertionError("unexpected network")):
            local, resource = await self.host.search("swift 中文")
            self.assertEqual(local.source, "工作区样例")
            self.assertEqual(resource.source, "Nexus Vault")
            self.assertEqual((await self.host.open_hit(resource))["title"], resource.title)
            self.assertEqual((await self.host.search("开发资料"))[0].title, "Swift 中文指南")

    async def test_revoke_with_pending_search(self):
        await self.seed()
        old = (await self.host.search("中文"))[1]
        with pause_callback("host.storage.get") as (arrived, _, children):
            pending = asyncio.create_task(self.host.search("中文"))
            await arrived
            await self.host.allow_search(False)
            self.assertEqual(len(await pending), 1)
            self.assertIsNotNone(children[0].returncode)
        self.assertEqual(len((await self.host.invoke("search", query="中文"))["view"]["items"]), 1)
        await self.host.allow_search(True)
        with self.assertRaisesRegex(PluginError, "expired_result"):
            await self.host.open_hit(old)

    async def test_new_query_discards_earlier_response(self):
        await self.seed()
        with pause_callback("host.storage.get") as (arrived, resume, _):
            pending = asyncio.create_task(self.host.search("Swift"))
            await arrived
            hit = (await self.host.search("开发资料"))[0]
            resume.set()
            self.assertEqual(await pending, [])
            self.assertEqual((await self.host.open_hit(hit))["title"], hit.title)

    async def test_switch_accounts_and_logout(self):
        await self.seed()
        hit = (await self.host.search("开发资料"))[0]
        await self.host.login("guest")
        self.assertEqual(await self.host.search("开发资料"), [])
        await self.host.login("reader")
        with self.assertRaisesRegex(PluginError, "expired_result"):
            await self.host.open_hit(hit)
        self.assertEqual(len(await self.host.search("开发资料")), 1)
        await self.host.logout()
        self.assertIsNone(self.host.account)
        await self.host.login()
        self.assertEqual(await self.host.search("开发资料"), [])

    async def test_switch_cancels_pending_write(self):
        await self.host.login()
        with pause_callback("host.storage.set") as (arrived, _, children):
            pending = asyncio.create_task(self.host.invoke("online-search", query="中文"))
            await arrived
            await self.host.login("guest")
            with self.assertRaisesRegex(PluginError, "cancelled"):
                await pending
            self.assertIsNotNone(children[0].returncode)
        self.assertEqual((await self.host.invoke("cached"))["view"]["items"], [])
        await self.host.login("reader")
        self.assertEqual((await self.host.invoke("cached"))["view"]["items"], [])

    async def test_disable_cancels_before_write(self):
        await self.host.login()
        with pause_callback("host.storage.set") as (arrived, _, children):
            pending = asyncio.create_task(self.host.invoke("online-search", query="Swift"))
            await arrived
            await self.host.disable()
            with self.assertRaisesRegex(PluginError, "cancelled"):
                await pending
            self.assertIsNotNone(children[0].returncode)
        with patch("dev_host.run_plugin", side_effect=AssertionError("unexpected launch")):
            self.assertEqual(len(await self.host.search("中文")), 1)
        self.host.enable()
        await self.host.login()
        self.assertEqual((await self.host.invoke("cached"))["view"]["items"], [])

    async def test_uninstall_removes_authorization_and_cache(self):
        await self.seed()
        with self.assertRaisesRegex(PluginError, "already_installed"):
            self.host.install()
        await self.host.uninstall()
        with self.assertRaisesRegex(PluginError, "uninstalled"):
            self.host.enable()
        self.host.install()
        self.host.enable()
        self.assertFalse(self.host.search_enabled)
        await self.host.login()
        self.assertEqual((await self.host.invoke("cached"))["view"]["items"], [])

    async def test_concurrent_cache_update(self):
        await self.host.login()
        with pause_callback("host.storage.set") as (arrived, resume, _):
            pending = asyncio.create_task(self.host.invoke("online-search", query="中文"))
            await arrived
            await self.host.invoke("online-search", query="Swift")
            resume.set()
            with self.assertRaisesRegex(PluginError, "conflict"):
                await pending
        actions = (await self.host.invoke("cached"))["view"]["actions"]
        self.assertEqual(actions[0]["values"]["revision"], 1)

    async def test_timeout_preserves_local_results_and_reaps_child(self):
        await self.seed()
        self.host.timeout = 0.3
        with pause_callback("host.storage.get") as (arrived, _, children):
            pending = asyncio.create_task(self.host.search("中文"))
            await arrived
            self.assertEqual(len(await pending), 1)
            self.assertEqual(self.host.search_error, "timeout")
            self.assertIsNotNone(children[0].returncode)

    async def test_reject_cross_invocation(self):
        await self.seed()

        async def mismatched(proc):
            frame = await receive(proc)
            if frame.get("method") == "host.storage.get":
                frame["params"]["invocation"] = "h-1"
            return frame

        with patch("plugin_process.receive", mismatched):
            self.assertEqual(len(await self.host.search("中文")), 1)
            self.assertEqual(self.host.search_error, "unavailable")

    async def test_child_exit_preserves_local_results(self):
        await self.seed()
        with pause_callback("host.storage.get") as (arrived, resume, children):
            pending = asyncio.create_task(self.host.search("中文"))
            await arrived
            children[0].kill()
            await children[0].wait()
            resume.set()
            self.assertEqual(len(await pending), 1)
            self.assertEqual(self.host.search_error, "unavailable")
        self.assertEqual(len(await self.host.search("中文")), 2)


class PackageTests(unittest.TestCase):
    def test_validate_before_install(self):
        host = DevHost()
        with tempfile.TemporaryDirectory() as scratch:
            archive = Path(scratch) / "demo.recallplugin"
            for case in ("extra", "link", "permissions", "changed", "manifest", "original"):
                with self.subTest(case=case):
                    with zipfile.ZipFile(archive, "w") as bundle:
                        bundle.write(GUIDE, "README.md")
                        manifest = (ROOT / "recall.plugin.json").read_bytes()
                        if case == "manifest":
                            manifest = manifest.replace(b"network.request", b"network.unknown")
                        info = zipfile.ZipInfo.from_file(ROOT / "recall.plugin.json", "recall.plugin.json")
                        bundle.writestr(info, manifest)
                        if case == "extra":
                            bundle.writestr("../other", b"")
                        entry = zipfile.ZipInfo(ENTRY)
                        mode = stat.S_IFLNK if case == "link" else stat.S_IFREG
                        entry.external_attr = (mode | (0o600 if case == "permissions" else 0o700)) << 16
                        image = BINARY.read_bytes()
                        if case == "changed":
                            image = bytes([image[0] ^ 1]) + image[1:]
                        bundle.writestr(entry, image)
                    if case == "original":
                        host.install(archive)
                        host.enable()
                    else:
                        with self.assertRaises(PluginError):
                            host.install(archive)
                        with self.assertRaisesRegex(PluginError, "uninstalled"):
                            host.enable()


if __name__ == "__main__":
    unittest.main()
