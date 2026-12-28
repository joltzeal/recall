"""Single-event-loop lifecycle harness. Uses synthetic data unless a service is supplied."""
import asyncio
from dataclasses import dataclass
from uuid import UUID, uuid4

from plugin_process import REQUIRED, PluginError, require, run_plugin, verified_image

COLLECTIONS = {"stash": "resource-stash", "stars": "resource-stars",
               "read-later": "resource-read-later", "resources": "resources"}
REFRESH = {*COLLECTIONS, "sync", "online-search"}
LOCAL_ACTIONS = {"home", "search", "cached", "detail", "clear-cache", "global"}

SAMPLE = {
    "vaultTitle": "开发资料", "spaceName": "语言",
    "resource": {"id": "00000000-0000-4000-a000-000000000001",
                 "title": "Swift 中文指南", "url": "https://example.invalid/swift"},
}


@dataclass(frozen=True)
class Hit:
    title: str
    source: str
    resource_id: str = ""
    ticket: object = None


class DevHost:
    def __init__(self, service=None, profile=None):
        if profile is not None:
            require(service and profile.origin == service.origin, "invalid_profile")
        self._service = service
        self._profile = profile
        self.offline = False
        self._image = None
        self.enabled = False
        self.search_enabled = False
        self.account = None
        self._cache = {}
        self._pending = {}
        self._ticket = None
        self._session_lock = asyncio.Lock()
        self._generation = 0
        self.timeout = 15
        self.search_error = None

    def install(self, archive=None):
        require(self._image is None, "already_installed")
        self._image = verified_image(archive)

    def enable(self):
        require(self._image is not None, "uninstalled")
        self.enabled = True

    def _persist(self, account, snapshot):
        if self._profile:
            cookies = self._service.persistent_cookies()
            if cookies:
                self._profile.save(account, cookies, *snapshot)
            else:
                self._profile.forget()

    async def restore(self, *, offline=False):
        async with self._session_lock:
            require(self.enabled and self._profile and self.account is None, "invalid_profile")
            state = self._profile.load()
            if state is None:
                return False
            if not self._service.restore_cookies(state["cookies"]):
                self._profile.forget()
                return False
            account = state["account"]
            snapshot = (state["revision"], state["rows"])
            try:
                if not offline:
                    await self._call("session", {}, account=account)
                    self._persist(account, snapshot)
            except PluginError as error:
                self._service.clear()
                if str(error) == "unauthorized":
                    self._profile.forget()
                    return False
                raise
            self._cache[account] = snapshot
            self.account = account
            self.offline = offline
            return True

    async def reconnect(self):
        require(self.offline and self.account, "unauthorized")
        await self._call("session", {}, account=self.account)
        self.offline = False

    async def _invalidate(self, search_only=False):
        self._ticket = None
        tasks = [task for task, action in self._pending.items()
                 if task is not asyncio.current_task() and (not search_only or action in ("global", "detail"))]
        for task in tasks:
            del self._pending[task]
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)

    async def disable(self):
        self._generation += 1
        self.offline = False
        self.enabled = False
        self.search_enabled = False
        self.account = None
        if self._service:
            self._service.clear()
            self._cache.clear()
        await self._invalidate()

    async def uninstall(self):
        self._image = None
        self._cache.clear()
        await self.disable()
        if self._profile:
            self._profile.forget()

    async def allow_search(self, allowed):
        require(self.enabled, "disabled")
        self.search_enabled = allowed
        if not allowed:
            await self._invalidate(search_only=True)

    async def login(self, account="reader", *, password=None):
        if self._service:
            require(account.strip() and password, "invalid_account")
            email = account.strip()
        else:
            require(account in ("reader", "guest") and password is None, "invalid_account")
            email = account + "@example.invalid"
        generation = self._generation
        async with self._session_lock:
            require(self.enabled and self._generation == generation, "disabled")
            require(not self._service or self.account is None, "invalid_account")
            self.account = None
            await self._invalidate()
            require(self._generation == generation, "cancelled")
            handle = "secret-" + uuid4().hex
            values = {"email": email, "password": handle}
            try:
                return await self._call("login", values, password=password)
            finally:
                if self._service and self.account is None:
                    self._service.clear()

    async def logout(self):
        generation = self._generation
        async with self._session_lock:
            require(self.enabled and self._generation == generation, "disabled")
            require(self.account is not None, "unauthorized")
            account = self.account
            self.account = None
            await self._invalidate()
            require(self._generation == generation, "cancelled")
            try:
                if self.offline:
                    self.offline = False
                    return {"view": {"kind": "text", "text": "已清除本地会话和缓存。"}}
                return await self._call("logout", {}, account=account)
            finally:
                self._cache.pop(account, None)
                if self._service:
                    self._service.clear()
                if self._profile:
                    self._profile.forget()

    async def clear_cache(self, revision):
        result = await self._call("clear-cache", {"revision": revision}, account=self.account)
        await self._invalidate(search_only=True)
        return result

    async def invoke(self, action, **values):
        require(not self.offline or action in LOCAL_ACTIONS, "offline")
        require(action in ("home", "session", "search", "cached", "detail", "vaults", "spaces", *REFRESH),
                "permission_denied")
        return await self._call(action, values, account=self.account)

    async def search(self, query):
        ticket = self._ticket = object()
        self.search_error = None
        hits = []
        note = "Swift 中文笔记"
        if not self._service and all(term.casefold() in note.casefold() for term in query.split()):
            hits.append(Hit(note, "工作区样例"))
        if not (self.enabled and self.search_enabled and self.account and query.strip()):
            return hits
        try:
            result = await self._call("global", {"query": query}, account=self.account)
            if ticket is not self._ticket:
                return []
            items = result.get("items")
            require(result.get("source") == "Nexus Vault" and isinstance(items, list) and len(items) <= 10)
            matches = []
            for item in items:
                require(isinstance(item, dict) and item.get("action") == "detail"
                        and isinstance(item.get("title"), str) and isinstance(item.get("id"), str)
                        and item.get("values") == {"id": item["id"]})
                matches.append(Hit(item["title"], result["source"], item["id"], ticket))
            hits.extend(matches)
        except (PluginError, TimeoutError, OSError) as error:
            if ticket is self._ticket:
                self.search_error = "timeout" if isinstance(error, TimeoutError) else "unavailable"
            elif self._ticket is not None:
                return []
        return hits

    async def open_hit(self, hit):
        require(self.enabled and self.account and self.search_enabled
                and hit.ticket is not None and hit.ticket is self._ticket, "expired_result")
        result = await self._call("detail", {"id": hit.resource_id}, account=self.account)
        require(hit.ticket is self._ticket, "expired_result")
        return result["view"]

    async def _call(self, action, values, account=None, password=None):
        require(self.enabled, "disabled")
        if self.offline and not self._service.persistent_cookies():
            await self.logout()
            raise PluginError("unauthorized")
        if action == "global":
            grants = ["storage.private", "search.provide"]
            method, params = "search", values
        else:
            grants = ["extension.page", "storage.private"] if self.offline and action != "session" else REQUIRED
            method, params = "invoke", {"action": action, "values": values}
        if action not in ("home", "login"):
            require(account is not None, "unauthorized")

        calls = []
        cursor = values.get("cursor")
        verified = None
        expired = False

        async def respond(name, args):
            nonlocal cursor, verified, expired, password
            require(self.enabled and asyncio.current_task() in self._pending, "cancelled")
            if name == "host.network.request":
                require("network.request" in grants and "secrets.private" in grants, "permission_denied")
                self._authorize(action, values, args, calls, cursor)
                try:
                    result = await self._network(args, account, values, password)
                except PluginError:
                    if action != "logout":
                        raise
                    result = {"status": 503}
                password = None
                body = result.get("body") or {}
                expired = result["status"] == 401
                if args["path"] == "/api/auth/get-session" and result["status"] == 200:
                    verified = (body.get("user") or {}).get("id")
                    expired = not isinstance(verified, str) or not verified or (account is not None and verified != account)
                    if expired:
                        result = {"status": 401}
                if action == "sync":
                    cursor = (body.get("data") or {}).get("nextCursor")
            elif name == "host.session.clear":
                require((action == "logout" or expired) and calls[-1:] == ["host.network.request"]
                        and args == {"clearStorage": True}, "permission_denied")
                self._cache.pop(account, None)
                self.account = None
                self.offline = False
                if self._service:
                    self._service.clear()
                if self._profile:
                    self._profile.forget()
                await self._invalidate()
                result = {}
            else:
                require(account and account == self.account and action in (LOCAL_ACTIONS | REFRESH)
                        and args.get("key") == "resources.v1", "permission_denied")
                if name == "host.storage.get":
                    require(not calls and len(args) == 1, "permission_denied")
                    revision, rows = self._cache.get(account, (0, []))
                    result = {"revision": revision, "value": rows}
                else:
                    require(name == "host.storage.set", "permission_denied")
                    if action == "clear-cache":
                        require(calls == ["host.storage.get"] and args.get("value") == []
                                and args.get("expectedRevision") == values["revision"], "permission_denied")
                    else:
                        require(action in REFRESH and len(calls) >= 2
                                and calls[-1] == "host.network.request" and not expired, "permission_denied")
                    result = self._replace(account, args)
            calls.append(name)
            return result

        task = asyncio.create_task(run_plugin(
            self._image, method, params, grants, account is not None, respond, self.timeout
        ))
        self._pending[task] = action
        try:
            result = await task
            require(task in self._pending and self.enabled, "cancelled")
            if action == "login":
                require(calls == ["host.network.request"] * 2 and verified and not expired, "unauthorized")
                self._persist(verified, self._cache.get(verified, (0, [])))
                self.account = verified
            if action == "session":
                require(verified == account and not expired, "unauthorized")
                if self.account == account:
                    self._persist(account, self._cache.get(account, (0, [])))
            if action == "logout":
                require(calls == ["host.network.request", "host.session.clear"])
            return result
        except asyncio.CancelledError:
            if asyncio.current_task().cancelling():
                raise
            raise PluginError("cancelled") from None
        finally:
            self._pending.pop(task, None)

    def _replace(self, account, args):
        revision, _ = self._cache.get(account, (0, []))
        require(set(args) == {"key", "expectedRevision", "value"}
                and isinstance(args["value"], list) and len(args["value"]) <= 500)
        require(args["expectedRevision"] == revision, "conflict")
        snapshot = (revision + 1, args["value"])
        self._persist(account, snapshot)
        self._cache[account] = snapshot
        return {"revision": revision + 1}

    @staticmethod
    def _authorize(action, values, args, calls, cursor):
        def check(method, path, **fields):
            request = {"originSetting": "server", "session": "private", "method": method,
                       "path": path, "query": {}, **fields}
            require(args == request, "permission_denied")

        def identifier(key):
            try:
                return str(UUID(values[key]))
            except (KeyError, ValueError, TypeError, AttributeError):
                raise PluginError("invalid_params") from None

        if action == "login" and not calls:
            check("POST", "/api/auth/sign-in/email", body={"email": values["email"]},
                  secretFields={"password": values["password"]})
        elif (action == "login" and len(calls) == 1) or (action == "session" and not calls):
            check("GET", "/api/auth/get-session")
        elif action == "logout" and not calls:
            check("POST", "/api/auth/sign-out", body={})
        elif action == "vaults" and not calls:
            check("GET", "/api/v1/vaults")
        elif action == "spaces" and not calls:
            check("GET", "/api/v1/vaults/" + identifier("vaultId"))
        elif action == "online-search" and calls == ["host.storage.get"]:
            check("GET", "/api/v1/search", query={"q": values["query"].strip()})
        else:
            scope = values.get("collection") if action == "sync" else action
            require(scope in COLLECTIONS and calls[:1] == ["host.storage.get"], "permission_denied")
            if len(calls) > 1:
                require(action == "sync" and scope == "resources" and cursor and len(calls) <= 3
                        and all(call == "host.network.request" for call in calls[1:]), "permission_denied")
            query = {}
            if scope == "resources":
                key = "spaceId" if "spaceId" in values else "vaultId"
                query = {key: identifier(key), "limit": "24"}
                if cursor:
                    query["cursor"] = cursor
            check("GET", "/api/v1/" + COLLECTIONS[scope], query=query)

    async def _network(self, args, account, values, password):
        if self._service:
            return await self._service.request(args, password)
        path = args["path"]
        if path == "/api/auth/get-session":
            user = account or values["email"].split("@")[0]
            return {"status": 200, "body": {"user": {"id": user}}}
        if path.startswith("/api/auth/"):
            return {"status": 200}
        require(path == "/api/v1/search", "permission_denied")
        query = args["query"]["q"]
        matches = [SAMPLE] if query.casefold() in SAMPLE["resource"]["title"].casefold() else []
        return {"status": 200, "body": {"success": True, "data": {"resources": matches}}}
