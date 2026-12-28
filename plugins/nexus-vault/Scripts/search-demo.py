"""Offline search across a synthetic note and the local Nexus Vault plugin."""
import argparse
import asyncio
from pathlib import Path
import subprocess
import zipfile

from dev_host import DevHost
from plugin_process import PluginError


async def demo(query, enabled, archive):
    host = DevHost()
    try:
        if enabled:
            host.install(archive)
            host.enable()
            await host.login()
            await host.invoke("online-search", query="Swift")
            await host.allow_search(True)
        for hit in await host.search(query):
            print(f"[{hit.source}] {hit.title}")
            if hit.resource_id:
                detail = await host.open_hit(hit)
                print(detail["text"])
        if host.search_error:
            raise PluginError(host.search_error)
        if enabled:
            await host.logout()
    finally:
        await host.uninstall()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="使用合成数据演示独立插件搜索")
    parser.add_argument("query", nargs="?", default="Swift 中文")
    parser.add_argument("--disabled", action="store_true", help="模拟关闭插件")
    parser.add_argument("--package", type=Path, help="验证并运行本项目的开发包")
    args = parser.parse_args()
    if not args.query.strip() or len(args.query.encode()) > 512:
        parser.error("请输入 1 至 512 字节的搜索词")
    try:
        asyncio.run(demo(args.query.strip(), not args.disabled, args.package))
    except (PluginError, OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile):
        parser.exit(1, "演示失败，请检查本地发布构建、开发包和 macOS 沙箱支持。\n")
