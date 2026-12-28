"""Interactive, read-only Nexus Vault resource browser for this plugin's development host."""
import argparse
import asyncio
from getpass import GetPassWarning, getpass
from pathlib import Path
import subprocess
import sys
import warnings
import zipfile

from dev_host import COLLECTIONS, DevHost
from local_profile import LocalProfile
from nexus_service import NexusService
from plugin_process import ROOT, PluginError, require

PACKAGE = ROOT / "Releases/NexusVault-0.12.0-arm64.recallplugin"
READ_ACTIONS = {*COLLECTIONS, "vaults", "spaces", "sync", "cached", "clear-cache", "search",
                "online-search", "detail"}
ERRORS = {
    "private_storage": "请检查插件 .local 目录的所有权以及目录 0700、文件 0600 权限。",
    "invalid_profile": "配置无效或本地文件异常，请核对配置或用 --profile 选择其他配置。",
    "profile_busy": "另一个窗口正在使用此配置，请先关闭该窗口。",
    "offline": "当前为离线模式，请先恢复连接。",
    "provider_unavailable": "服务暂时不可用。已有本地缓存时可使用 --offline。",
    "invalid_origin": "请输入完整的 HTTPS 服务源，仅含主机名和可选端口。",
    "unauthorized": "登录失败或会话过期，请重新登录。",
    "invalid_params": "请检查输入。",
    "permission_denied": "当前操作未获授权。",
    "cache_limit": "本批数据超过缓存容量，请改用分页浏览。",
    "conflict": "缓存已更新，请重新打开列表。",
    "terminal_required": "登录需要交互式终端，请在终端窗口中运行。",
}


def display(value):
    return "".join(char for char in value if char.isprintable())


def show_detail(view):
    print(display(view["title"]))
    for line in view["text"].splitlines():
        print(display(line))


def select(title, items):
    print("\n" + display(title))
    for number, item in enumerate(items, 1):
        print(f"{number}. {display(item['title'])}")
    answer = input("选择序号，回车返回首页，q 关闭并保留登录 > ").strip()
    if answer.lower() == "q":
        raise EOFError
    if not answer:
        return None
    require(answer.isascii() and answer.isdecimal() and len(answer) <= 3
            and 1 <= int(answer) <= len(items), "invalid_params")
    return items[int(answer) - 1]


async def home_menu(host):
    home = (await host.invoke("home"))["view"]
    menu = [item for item in home["items"] if item["action"] in READ_ACTIONS]
    menu.append({"action": "global", "title": "全局搜索（仅本地缓存）"})
    if host.offline:
        menu.append({"action": "reconnect", "title": "恢复连接"})
    menu.append({"action": "logout", "title": "退出登录并清除当前配置的本地数据"})
    return menu


async def browse(host):
    menu = await home_menu(host)
    page = None
    while host.account:
        try:
            if page is None:
                choice = select("Nexus Vault · 离线缓存" if host.offline else "Nexus Vault · 只读浏览", menu)
            else:
                choices = [item for item in page["items"] + page["actions"] if item["action"] in READ_ACTIONS]
                choice = select(page["title"], choices)
            page = None
            if not choice:
                continue
            action = choice["action"]
            values = choice.get("values", {})
            if action == "logout":
                if input("确认退出登录并清除本地会话及缓存？[y/N] ").strip().lower() == "y":
                    result = await host.logout()
                    print(display(result["view"]["text"]))
                    return
                continue
            if action == "reconnect":
                await host.reconnect()
                menu = await home_menu(host)
                continue
            if action == "clear-cache":
                if input(display(choice["confirm"]) + " [y/N] ").strip().lower() == "y":
                    result = await host.clear_cache(values["revision"])
                    print(display(result["view"]["text"]))
                continue
            if action == "global":
                query = input("本地关键词 > ").strip()
                if not query:
                    continue
                await host.allow_search(True)
                try:
                    hits = await host.search(query)
                    require(not host.search_error, "provider_unavailable")
                    chosen = select("本地搜索结果", [{"title": hit.title, "hit": hit} for hit in hits])
                    if chosen:
                        show_detail(await host.open_hit(chosen["hit"]))
                finally:
                    await host.allow_search(False)
                continue
            if action in ("online-search", "search") and "query" not in values:
                prompt = "发送至当前服务的关键词" if action == "online-search" else "本地关键词"
                query = input(prompt + " > ").strip()
                if not query:
                    continue
                values = {"query": query}
            result = await host.invoke(action, **values)
            view = result["view"]
            if view["kind"] == "detail":
                show_detail(view)
            else:
                require(view["kind"] == "list")
                page = view
        except (PluginError, TimeoutError) as error:
            print(ERRORS.get(str(error), "读取失败，请检查网络或缩小查询范围。"))


async def connect(args):
    service = NexusService(args.server)
    if args.check:
        await service.health()
        print("Nexus Vault API 健康检查通过。")
        return
    require(sys.stdin.isatty() and sys.stdout.isatty() and sys.stderr.isatty(), "terminal_required")
    profile = LocalProfile(service.origin, args.profile)
    with profile.exclusive():
        host = DevHost(service, profile)
        host.install(args.package)
        host.enable()
        try:
            print(f"Nexus Vault · {service.origin} · {args.profile}")
            if not await host.restore(offline=args.offline):
                require(not args.offline, "unauthorized")
                await service.health()
                with warnings.catch_warnings():
                    warnings.simplefilter("error", GetPassWarning)
                    email = getpass("邮箱（隐藏输入）> ").strip()
                    await host.login(email, password=getpass("密码 > "))
                if not service.persistent_cookies():
                    print("服务仅提供临时会话，下次连接需重新登录。")
            await browse(host)
        except EOFError:
            pass
        finally:
            await host.disable()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Nexus Vault 独立联调")
    parser.add_argument("--server", required=True, help="HTTPS 服务源")
    parser.add_argument("--profile", default="default", help="独立的本地配置名，每个账户使用不同名称")
    parser.add_argument("--package", type=Path, default=PACKAGE if PACKAGE.exists() else None)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="仅检查公开健康接口")
    mode.add_argument("--connect", action="store_true", help="恢复会话或交互登录并浏览资源")
    mode.add_argument("--offline", action="store_true", help="离线浏览此配置的本地缓存")
    try:
        asyncio.run(connect(parser.parse_args()))
    except (KeyboardInterrupt, EOFError):
        parser.exit(130, "已取消。\n")
    except PluginError as error:
        parser.exit(1, ERRORS.get(str(error), "连接失败，请检查开发包、服务及网络。") + "\n")
    except (OSError, ValueError, GetPassWarning, zipfile.BadZipFile, subprocess.SubprocessError):
        parser.exit(1, "连接失败，请检查终端、开发包及网络。\n")
