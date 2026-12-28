"""Run the release plugin through the host and a synthetic HTTPS transport."""
from email.message import Message
from io import BytesIO
import json
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request
from urllib.response import addinfourl

from connect import browse
from dev_host import DevHost, SAMPLE
from local_profile import LocalProfile
from nexus_service import HEALTH, SESSION, SIGN_IN, SIGN_OUT, NexusService, https_origin, plugin_body
from plugin_process import PluginError

SERVER = "https://vault.example.invalid:8443"
VAULT = "00000000-0000-4000-a000-000000000002"
SPACE = "00000000-0000-4000-a000-000000000003"
OTHER = "00000000-0000-4000-a000-000000000004"


class ServiceTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.calls = []
        self.replies = []
        self.transport = patch("urllib.request.HTTPSHandler.https_open", self.respond)
        self.transport.start()
        self.addCleanup(self.transport.stop)
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory())) / ".local"
        self.profile = LocalProfile(SERVER, "个人", self.directory)
        self.enterContext(self.profile.exclusive())
        self.start_host()

    def start_host(self):
        self.service = NexusService(SERVER)
        self.host = DevHost(self.service, self.profile)
        self.host.install()
        self.host.enable()
        self.addAsyncCleanup(self.host.disable)

    def respond(self, req):
        url = urlsplit(req.full_url)
        self.assertEqual(f"{url.scheme}://{url.netloc}", SERVER)
        self.calls.append((req.get_method(), url.path, parse_qs(url.query)))
        path, status, body = self.replies.pop(0)
        self.assertEqual(path, url.path)
        headers = Message()
        headers["Content-Type"] = "application/json"
        if path == SIGN_IN:
            self.assertEqual(req.get_header("Origin"), SERVER)
            self.assertEqual(json.loads(req.data), {"email": "a@example.invalid", "password": "synthetic"})
            headers["Set-Cookie"] = "__Secure-better-auth.session_token=sample; Path=/; Secure; HttpOnly; Max-Age=3600"
        if path not in (HEALTH, SIGN_IN):
            self.assertEqual(req.get_header("Cookie"), "__Secure-better-auth.session_token=sample")
        if status == 302:
            headers["Location"] = "https://other.example.invalid/"
        reply = addinfourl(BytesIO(json.dumps(body).encode()), headers, req.full_url, status)
        reply.msg = "synthetic"
        return reply

    async def login(self):
        self.replies.extend([(SIGN_IN, 200, {"ignored": True}), (SESSION, 200, {"user": {"id": "fixture"}})])
        await self.host.login("a@example.invalid", password="synthetic")
        self.assertEqual(self.host.account, "fixture")

    def resource_response(self, path, **data):
        self.replies.append(("/api/v1/" + path, 200, {"success": True, "data": data}))

    async def seed_and_restart(self):
        await self.login()
        self.resource_response("resource-stash", items=[SAMPLE["resource"]])
        await self.host.invoke("stash")
        await self.host.disable()
        self.start_host()

    async def test_resume_verifies_identity_before_restoring_cache(self):
        await self.seed_and_restart()
        self.assertEqual(stat.S_IMODE(self.directory.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.profile.path.stat().st_mode), 0o600)
        self.assertNotIn(b"synthetic", self.profile.path.read_bytes())
        self.assertNotIn(b"a@example.invalid", self.profile.path.read_bytes())
        self.replies.append((SESSION, 200, {"user": {"id": "fixture"}}))
        self.assertTrue(await self.host.restore())
        self.assertEqual(self.calls[-1][1], SESSION)
        self.assertFalse(self.host.search_enabled)
        await self.host.allow_search(True)
        hit, = await self.host.search("中文")
        self.assertEqual((await self.host.open_hit(hit))["title"], SAMPLE["resource"]["title"])
        self.replies.append((SIGN_OUT, 200, {}))
        await self.host.logout()
        self.assertIsNone(self.profile.load())

    async def test_offline_search_clear_and_reconnect(self):
        await self.seed_and_restart()
        count = len(self.calls)
        self.assertTrue(await self.host.restore(offline=True))
        with self.assertRaisesRegex(PluginError, "offline"):
            await self.host.invoke("stash")
        await self.host.allow_search(True)
        hit, = await self.host.search("中文")
        self.assertEqual((await self.host.open_hit(hit))["title"], hit.title)
        with self.assertRaisesRegex(PluginError, "conflict"):
            await self.host.clear_cache(0)
        await self.host.clear_cache(1)
        self.assertEqual(self.profile.load()["rows"], [])
        self.assertEqual(self.profile.load()["revision"], 2)
        self.assertTrue(self.profile.load()["cookies"])
        with self.assertRaisesRegex(PluginError, "expired_result"):
            await self.host.open_hit(hit)
        self.assertEqual(len(self.calls), count)
        self.replies.append((SESSION, 503, {}))
        with self.assertRaisesRegex(PluginError, "provider_unavailable"):
            await self.host.reconnect()
        self.assertTrue(self.host.offline)
        self.replies.append((SESSION, 200, {"user": {"id": "fixture"}}))
        await self.host.reconnect()
        self.assertFalse(self.host.offline)
        self.resource_response("resource-stash", items=[SAMPLE["resource"]])
        await self.host.invoke("stash")
        self.assertEqual(self.profile.load()["revision"], 3)

    async def test_resume_failure_and_identity_change(self):
        await self.seed_and_restart()
        before = self.profile.path.read_bytes()
        self.replies.append((SESSION, 503, {}))
        with self.assertRaisesRegex(PluginError, "provider_unavailable"):
            await self.host.restore()
        self.assertIsNone(self.host.account)
        self.assertEqual(self.profile.path.read_bytes(), before)
        self.replies.append((SESSION, 200, {"user": {"id": "other"}}))
        self.assertFalse(await self.host.restore())
        self.assertIsNone(self.host.account)
        self.assertIsNone(self.profile.load())

    async def test_local_expiry_and_offline_logout(self):
        await self.seed_and_restart()
        count = len(self.calls)
        with patch("http.cookiejar.time.time", return_value=4_000_000_000):
            self.assertFalse(await self.host.restore(offline=True))
        self.assertEqual(len(self.calls), count)
        self.assertIsNone(self.profile.load())
        await self.seed_and_restart()
        self.assertTrue(await self.host.restore(offline=True))
        await self.host.logout()
        self.assertIsNone(self.profile.load())

    async def test_private_profiles_lock_isolation_and_write_failure(self):
        await self.seed_and_restart()
        with self.assertRaisesRegex(PluginError, "profile_busy"):
            with LocalProfile(SERVER, "个人", self.directory).exclusive():
                self.fail("simultaneous access")
        for origin, name in [(SERVER, "工作"), ("https://other.example.invalid", "个人")]:
            with LocalProfile(origin, name, self.directory).exclusive() as other:
                self.assertIsNone(other.load())
        self.assertTrue(await self.host.restore(offline=True))
        previous = self.profile.path.read_bytes()
        with patch("local_profile.os.replace", side_effect=OSError):
            with self.assertRaises(OSError):
                await self.host.clear_cache(1)
        self.assertEqual(self.profile.path.read_bytes(), previous)
        self.assertEqual(len((await self.host.invoke("cached"))["view"]["items"]), 1)

    async def test_corrupt_or_readable_by_others_fails_closed(self):
        await self.seed_and_restart()
        self.profile.path.chmod(0o644)
        with self.assertRaisesRegex(PluginError, "private_storage"):
            await self.host.restore(offline=True)
        self.profile.path.chmod(0o600)
        self.profile.path.write_bytes(b"{")
        with self.assertRaisesRegex(PluginError, "invalid_profile"):
            await self.host.restore()
        self.assertEqual(self.profile.path.read_bytes(), b"{")
        self.assertIsNone(self.host.account)

    async def test_health_and_redirect(self):
        self.replies.append((HEALTH, 200, {"success": True, "data": {"service": "nexus-vault-api", "status": "ok"}}))
        await self.service.health()
        self.replies.append((SIGN_IN, 302, {}))
        with self.assertRaises(PluginError):
            await self.host.login("a@example.invalid", password="synthetic")
        self.assertEqual(len(self.calls), 2)
        self.assertIsNone(self.host.account)

    async def test_vault_space_sync_search_and_sign_out(self):
        await self.login()
        self.resource_response("vaults", items=[{"title": "资料", "id": VAULT}])
        self.resource_response("vaults/" + VAULT, vault={"title": "资料"}, spaces=[{"id": SPACE, "name": "开发"}])
        vault = (await self.host.invoke("vaults"))["view"]["items"][0]
        space = (await self.host.invoke(vault["action"], **vault["values"]))["view"]["items"][1]
        row = SAMPLE["resource"]
        self.resource_response("resources", items=[row], nextCursor="b+/=")
        view = (await self.host.invoke(space["action"], **space["values"]))["view"]
        sync = next(item for item in view["actions"] if item["action"] == "sync")
        self.resource_response("resources", items=[row], nextCursor="b+/=")
        self.resource_response("resources", items=[dict(row, id=OTHER, title="第二页")], nextCursor=None)
        summary = await self.host.invoke("sync", **sync["values"])
        self.assertIn("2 条", summary["view"]["title"])
        self.assertEqual(self.calls[-1][2], {"spaceId": [SPACE], "limit": ["24"], "cursor": ["b+/="]})
        count = len(self.calls)
        await self.host.allow_search(True)
        hit, = await self.host.search("第二页 开发")
        self.assertEqual((await self.host.open_hit(hit))["title"], "第二页")
        self.assertEqual(len(self.calls), count)
        self.replies.append((SIGN_OUT, 200, {}))
        await self.host.logout()
        self.assertFalse(self.host._cache)
        self.assertIsNone(self.host.account)

    async def test_failed_sync_keeps_previous_snapshot(self):
        await self.login()
        self.resource_response("resource-stash", items=[SAMPLE["resource"]])
        await self.host.invoke("stash")
        self.resource_response("resources", items=[dict(SAMPLE["resource"], title="新标题")], nextCursor="next")
        self.replies.append(("/api/v1/resources", 503, {}))
        with self.assertRaisesRegex(PluginError, "provider_unavailable"):
            await self.host.invoke("sync", collection="resources", vaultId=VAULT)
        cached = (await self.host.invoke("cached"))["view"]
        self.assertEqual(cached["items"][0]["title"], SAMPLE["resource"]["title"])
        self.assertEqual(cached["actions"][0]["values"]["revision"], 1)

    async def test_expiration_clears_cache_and_old_hits(self):
        await self.login()
        self.resource_response("search", resources=[SAMPLE])
        await self.host.invoke("online-search", query="研发 & 中文")
        self.assertEqual(self.calls[-1][2], {"q": ["研发 & 中文"]})
        await self.host.allow_search(True)
        hit, = await self.host.search("Swift")
        self.replies.append(("/api/v1/resource-stars", 401, {}))
        with self.assertRaisesRegex(PluginError, "unauthorized"):
            await self.host.invoke("stars")
        self.assertIsNone(self.host.account)
        self.assertFalse(self.host._cache)
        with self.assertRaisesRegex(PluginError, "expired_result"):
            await self.host.open_hit(hit)

    async def test_changed_session_and_no_resource_mutation(self):
        await self.login()
        with self.assertRaisesRegex(PluginError, "permission_denied"):
            await self.host.invoke("save", url="https://example.invalid/")
        self.replies.append((SESSION, 200, {"user": {"id": "second"}}))
        with self.assertRaisesRegex(PluginError, "unauthorized"):
            await self.host.invoke("session")
        self.assertIsNone(self.host.account)
        self.assertEqual([path for _, path, _ in self.calls], [SIGN_IN, SESSION, SESSION])

    async def test_terminal_browse_stash_and_detail(self):
        await self.login()
        self.resource_response("resource-stash", items=[SAMPLE["resource"]])
        with patch("builtins.input", side_effect=["1", "1", "q"]), patch("builtins.print") as output:
            with self.assertRaises(EOFError):
                await browse(self.host)
            output.assert_any_call(SAMPLE["resource"]["title"])


class OriginTests(unittest.TestCase):
    def test_only_persistent_login_cookie_is_saved(self):
        service = NexusService(SERVER)
        headers = Message()
        headers["Set-Cookie"] = "other=ignored; Path=/; Secure; HttpOnly; Max-Age=3600"
        headers["Set-Cookie"] = "__Secure-better-auth.session_token=temporary; Path=/; Secure; HttpOnly"
        with addinfourl(BytesIO(), headers, SERVER, 200) as response:
            service._cookies.extract_cookies(response, Request(SERVER))
        self.assertEqual(service.persistent_cookies(), [])

    def test_reject_non_origins(self):
        self.assertEqual(https_origin("https://VAULT.example.invalid:443/"), "https://vault.example.invalid")
        for value in ("http://a", "https://a@b", "https://a/path", "https://a#b", "https://a?q",
                      "https://a:0", "https://a:65536", "https://a\\b", "https://a\nb"):
            with self.assertRaisesRegex(PluginError, "invalid_origin"):
                https_origin(value)

    def test_minimal_fields(self):
        session = plugin_body(SESSION, {"user": {"id": "a", "email": "ignored"}, "session": {"other": 1}})
        self.assertEqual(session, {"user": {"id": "a"}})
        row = dict(SAMPLE["resource"], metadata={"raw": "ignored"}, annotation={"comment": "ignored"})
        result = plugin_body("/api/v1/resources", {"success": True, "data": {"items": [row]}})
        self.assertEqual(result["data"]["items"], [SAMPLE["resource"]])


if __name__ == "__main__":
    unittest.main()
