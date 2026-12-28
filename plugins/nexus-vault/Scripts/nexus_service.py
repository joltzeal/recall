"""HTTPS client with one origin and a private cookie jar per profile."""
import asyncio
from http.client import HTTPException
from http.cookiejar import Cookie, CookieJar
import json
import re
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPCookieProcessor, HTTPRedirectHandler, ProxyHandler, Request, build_opener

from plugin_process import LIMIT, PluginError, require

SIGN_IN = "/api/auth/sign-in/email"
SESSION = "/api/auth/get-session"
SESSION_COOKIES = {"__Secure-better-auth.session_token", "better-auth.session_token"}
SIGN_OUT = "/api/auth/sign-out"
HEALTH = "/api/health"
RESOURCE_KEYS = {"id", "title", "description", "url", "metadataStatus", "isStarred", "isReadLater",
                 "sourceResourceId", "sourceVaultId", "sourceVaultTitle", "sourceSpaceName"}
LOCATION_KEYS = {"vaultId", "vaultTitle", "vaultName", "spaceName"}


def https_origin(value):
    require(isinstance(value, str) and re.fullmatch(r"https://[a-zA-Z0-9.-]+(?::[0-9]+)?/?", value),
            "invalid_origin")
    parsed = urlsplit(value)
    try:
        port = parsed.port
    except ValueError:
        raise PluginError("invalid_origin") from None
    host = parsed.hostname
    require(host and len(host) <= 253 and port != 0 and all(
        re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
        for label in host.split(".")
    ), "invalid_origin")
    return "https://" + host + (f":{port}" if port and port != 443 else "")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def select_fields(row, keys):
    require(isinstance(row, dict), "provider_unavailable")
    return {key: value for key, value in row.items()
            if key in keys and isinstance(value, (str, bool))}


def resource(row):
    if isinstance(row, dict) and "resource" in row:
        result = select_fields(row, LOCATION_KEYS)
        result["resource"] = select_fields(row["resource"], RESOURCE_KEYS)
        return result
    return select_fields(row, RESOURCE_KEYS)


def plugin_body(path, body):
    if path == SESSION:
        user = body.get("user") if isinstance(body, dict) else None
        return {"user": select_fields(user, {"id"}) if isinstance(user, dict) else {}}
    require(isinstance(body, dict) and body.get("success") is True, "provider_unavailable")
    data = body.get("data")
    require(isinstance(data, dict), "provider_unavailable")
    if path == HEALTH:
        require(data.get("status") == "ok" and data.get("service") == "nexus-vault-api",
                "provider_unavailable")
        return {}
    if path.startswith("/api/v1/vaults/"):
        require(isinstance(data.get("spaces"), list), "provider_unavailable")
        result = {"vault": select_fields(data.get("vault"), {"title"}),
                  "spaces": [select_fields(row, {"id", "name"}) for row in data["spaces"]]}
    else:
        key = "resources" if path == "/api/v1/search" else "items"
        require(isinstance(data.get(key), list), "provider_unavailable")
        if path == "/api/v1/vaults":
            result = {"items": [select_fields(row, {"id", "title"}) for row in data[key]]}
        else:
            result = {key: [resource(row) for row in data[key]]}
            if path == "/api/v1/resources" and data.get("nextCursor") is not None:
                require(isinstance(data["nextCursor"], str), "provider_unavailable")
                result["nextCursor"] = data["nextCursor"]
    return {"success": True, "data": result}


class NexusService:
    def __init__(self, server):
        self.origin = https_origin(server)
        self.clear()

    def clear(self):
        # A cancelled worker may finish later. Its opener belongs to the old session.
        self._cookies = CookieJar()
        self._opener = build_opener(ProxyHandler({}), NoRedirect(), HTTPCookieProcessor(self._cookies))

    def persistent_cookies(self):
        return [{"name": cookie.name, "value": cookie.value, "path": cookie.path, "expires": cookie.expires}
                for cookie in self._cookies
                if cookie.name in SESSION_COOKIES and cookie.secure and not cookie.discard
                and (cookie.has_nonstandard_attr("HttpOnly") or cookie.has_nonstandard_attr("httponly"))
                and cookie.expires is not None and not cookie.is_expired() and cookie.value]

    def restore_cookies(self, records):
        self.clear()
        for record in records:
            require(isinstance(record, dict) and type(record.get("expires")) is int
                    and 0 <= record["expires"] <= 253402300799
                    and all(isinstance(record.get(key), str) and record[key] and record[key].isprintable()
                            for key in ("name", "value", "path"))
                    and record["name"] in SESSION_COOKIES and record["path"].startswith("/")
                    and record["value"].isascii() and ";" not in record["value"], "invalid_profile")
            # Restore host-only cookies for this exact HTTPS origin, never a supplied domain.
            cookie = Cookie(version=0, name=record["name"], value=record["value"],
                            port=None, port_specified=False, domain=urlsplit(self.origin).hostname,
                            domain_specified=False, domain_initial_dot=False,
                            path=record["path"], path_specified=True, secure=True,
                            expires=record["expires"], discard=False, comment=None, comment_url=None,
                            rest={"HttpOnly": None})
            if not cookie.is_expired():
                self._cookies.set_cookie(cookie)
        return bool(self.persistent_cookies())

    async def health(self):
        result = await self.request({"path": HEALTH, "method": "GET", "query": {}}, None)
        require(result["status"] == 200, "provider_unavailable")
        self.clear()

    async def request(self, args, password):
        path = args["path"]
        method = args["method"]
        require((method == "GET" and (path in (SESSION, HEALTH) or path.startswith("/api/v1/")))
                or (method == "POST" and path in (SIGN_IN, SIGN_OUT)), "permission_denied")
        headers = {"Accept": "application/json", "User-Agent": "Recall-NexusVault/0.12.0 (macOS)"}
        if path.startswith("/api/auth/"):
            headers["Origin"] = self.origin
        data = None
        if method == "POST":
            body = {}
            if path == SIGN_IN:
                require(password and args.get("secretFields", {}).get("password"), "permission_denied")
                body = {"email": args["body"]["email"], "password": password}
            headers["Content-Type"] = "application/json"
            data = json.dumps(body).encode()
        query = urlencode(args["query"])
        url = self.origin + path + ("?" + query if query else "")
        req = Request(url, data=data, headers=headers, method=method)
        return await asyncio.to_thread(self._send, self._opener, req, path)

    @staticmethod
    def _send(opener, req, path):
        try:
            with opener.open(req, timeout=6) as reply:
                status = reply.status
                if path in (SIGN_IN, SIGN_OUT):
                    return {"status": status}
                require(reply.headers.get_content_type() == "application/json", "provider_unavailable")
                raw = reply.read(4 * LIMIT + 1)
                require(len(raw) <= 4 * LIMIT, "provider_unavailable")
                body = plugin_body(path, json.loads(raw.decode("utf-8")))
                require(len(json.dumps(body, ensure_ascii=False).encode()) <= LIMIT - 128,
                        "provider_unavailable")
                return {"status": status, "body": body}
        except HTTPError as error:
            error.close()
            return {"status": error.code}
        except (HTTPException, OSError, ValueError, RecursionError):
            raise PluginError("provider_unavailable") from None
