"""
MitmTroll's API for addons
==========================

Addons import it like any module. MitmTroll makes it importable before it loads them (see
LoadAPI.py), from any folder:

    #!files = example

    from mitmtroll import addon_files

    files = addon_files(__file__)

    class Example:
        def response(self, flow):
            files.save("last.json", flow.response.content)

addon_files(__file__)  the folder that the addon's own #!files line names, read as MitmTroll
                       reads it for the addons window; ValueError without a valid one
files.save(name, data) writes bytes or text to a file in the folder, whole or not at all,
                       and creates the folder; returns the file's path
files.path(name)       a file in the folder, e.g. to read or delete it
files.folder           the folder, which may not exist yet; for glob() and the like
file_name(text)        any text, e.g. a URL, as a name that save() takes

Names are file names: no folders, "." or "..", so nothing ends up outside the folder. This
only guards against mistakes: an addon runs with the user's rights and can write anywhere.

MitmTroll passes the folders' location in MITMTROLL_FILES. Without it, e.g. in plain
mitmdump, they're in files/ in mitmproxy's confdir.

Standard library only, and mitmproxy only where it has to: `python3` can import this too.
"""

from __future__ import annotations

import contextlib
import os
import re
import tempfile
from pathlib import Path

__all__ = ["AddonFiles", "addon_files", "file_name", "header"]

# As much of a file as MitmTroll reads for the header.
HEADER_BYTES = 16_384


def header(script: str | os.PathLike) -> dict[str, list[str]]:
    """The #!key = value lines at the top of an addon's file, by lowercase key, as MitmTroll
    reads them: the first line that isn't a comment, usually the docstring, ends them."""
    with open(script, "rb") as file:
        text = file.read(HEADER_BYTES).decode("utf-8", errors="replace").removeprefix("\ufeff")
    keys: dict[str, list[str]] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if not line.startswith("#"):
            break
        if line.startswith("#!") and "=" in line:
            key, _, value = line[2:].partition("=")
            keys.setdefault(key.strip().lower(), []).append(value.strip())
    return keys


def is_folder_name(name: str) -> bool:
    """As MitmTroll's AddonHeader.isFolderName: one plain name, which MitmTroll's options sheet
    can delete the contents of."""
    return bool(name) and not name.startswith(".") and "/" not in name and "\0" not in name


class AddonFiles:
    """One addon's folder for files. See the module's docstring."""

    def __init__(self, name: str) -> None:
        if not is_folder_name(name):
            raise ValueError(f"not a folder name: {name!r}")
        self.name = name

    def __repr__(self) -> str:
        return f"AddonFiles({self.name!r})"

    @property
    def folder(self) -> Path:
        base = os.environ.get("MITMTROLL_FILES")
        if not base:
            from mitmproxy import ctx

            base = os.path.join(os.path.expanduser(ctx.options.confdir), "files")
        return Path(base) / self.name

    def path(self, name: str) -> Path:
        if not name or name in (".", "..") or "/" in name or "\0" in name:
            raise ValueError(f"not a file name: {name!r}")
        return self.folder / name

    def save(self, name: str, data: bytes | str) -> Path:
        target = self.path(name)
        target.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(data, str):
            data = data.encode()
        # Written next to it first, then renamed: whoever reads the file, e.g. the addon after
        # a crash, finds the old version or the new one, never half of it.
        handle, partial = tempfile.mkstemp(dir=target.parent, prefix=".", suffix=".partial")
        try:
            with os.fdopen(handle, "wb") as file:
                file.write(data)
            os.replace(partial, target)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(partial)
            raise
        return target


def addon_files(script: str | os.PathLike) -> AddonFiles:
    """The folder that `script`'s #!files line names. Pass the addon's own __file__."""
    names = header(script).get("files", [])
    file = os.path.basename(script)
    if not names:
        raise ValueError(f"{file} has no #!files line")
    if any(name != names[0] for name in names) or not is_folder_name(names[0]):
        raise ValueError(f"{file}: #!files = {', '.join(names)} isn't one folder name, without / or a leading dot")
    return AddonFiles(names[0])


def file_name(text: str, limit: int = 120) -> str:
    """`text` as a file name: what isn't a letter, digit, ".", "_" or "-" becomes "_"."""
    name = re.sub(r"[^A-Za-z0-9._-]+", "_", text)[:limit].lstrip(".")
    return name if name not in ("", ".", "..") else "file"
