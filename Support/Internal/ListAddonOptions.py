"""
List addon options — run by MitmTroll on its own, never loaded into the proxy
=============================================================================

Lists the options that addons register in load(), for the addons window:

    MITMTROLL_LIST_OPTIONS='["/path/Addon.py", ...]' \
        mitmdump -q --set server=false -s ListAddonOptions.py

prints "MITMTROLL-OPTIONS {}" once it runs, then a line per addon, and exits:

    MITMTROLL-OPTIONS {"/path/Addon.py": {"options": [{"name": ..., "type": "sequence of str",
                                          "default": ["..."], "help": ..., "choices": null}]}}
    MITMTROLL-OPTIONS {"/path/Broken.py": {"error": "..."}}

An addon without a line kept mitmdump from getting to it: it hangs, or ended mitmdump.

Defaults are given as the strings that `--set name=value` takes, one per list item.

It imports each addon and calls only its load() hooks, like mitmproxy does when it loads a
script, so nothing else runs: no running(), no configure(), no traffic. It then exits from
within its own load(), before mitmproxy gets any further.
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import sys
import traceback

from mitmproxy import ctx
from mitmproxy.addonmanager import Loader
from mitmproxy.utils import typecheck

import mitmtroll  # noqa: F401  for the addons, as LoadAPI.py does in the proxy

MARKER = "MITMTROLL-OPTIONS "


def strings(value) -> list[str]:
    if value is None:
        return []
    if isinstance(value, bool):
        return ["true" if value else "false"]
    if isinstance(value, (list, tuple)):
        return [str(item) for item in value]
    return [str(value)]


def import_script(path: str):
    # As mitmproxy's own script loader does: the addon's folder is importable while it
    # loads, so that it can import helper modules next to it.
    name = "__mitmtroll_options__." + os.path.splitext(os.path.basename(path))[0]
    folder = os.path.dirname(path)
    sys.path.insert(0, folder)
    try:
        loader = importlib.machinery.SourceFileLoader(name, path)
        module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
        loader.exec_module(module)
        return module
    finally:
        sys.path.remove(folder)


def addons_in(addon):
    """The addon and the ones it lists in `addons`, as mitmproxy walks them."""
    yield addon
    for child in getattr(addon, "addons", None) or []:
        yield from addons_in(child)


def type_name(typespec) -> str:
    # typespec_to_str raises for types like Optional[float], which mitmproxy accepts; this
    # has to print its line, or MitmTroll waits for it to time out.
    try:
        return typecheck.typespec_to_str(typespec)
    except Exception:
        return typespec.__name__ if isinstance(typespec, type) else str(typespec).replace("typing.", "")


def describe(name: str) -> dict:
    option = ctx.options._options[name]
    return {
        "name": name,
        "type": type_name(option.typespec),
        "default": strings(option.default),
        "help": option.help,
        "choices": [str(c) for c in option.choices] if option.choices else None,
    }


def report(result: dict) -> None:
    # On a line of its own, also after an addon's output without a newline.
    sys.stdout.write("\n" + MARKER + json.dumps(result) + "\n")
    sys.stdout.flush()


def load(loader) -> None:
    report({})
    known = set(ctx.options.keys())
    for path in json.loads(os.environ.get("MITMTROLL_LIST_OPTIONS", "[]")):
        try:
            for addon in addons_in(import_script(path)):
                hook = getattr(addon, "load", None)
                if callable(hook):
                    hook(Loader(ctx.master))
        # SystemExit too: sys.exit() in an addon would end the listing of the others.
        except (Exception, SystemExit) as error:
            entry = {"error": "".join(traceback.format_exception_only(error)).strip()}
        else:
            entry = None
        # Options an addon registered before failing still count as taken.
        added = [name for name in ctx.options.keys() if name not in known]
        known.update(added)
        report({path: entry or {"options": [describe(name) for name in sorted(added)]}})
    os._exit(0)
