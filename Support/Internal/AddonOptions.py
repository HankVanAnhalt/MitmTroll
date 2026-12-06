"""
Addon options — loaded by MitmTroll itself, not listed in the addons window
===========================================================================

Sets the addon options chosen in the addons window. MitmTroll passes them as JSON, with
the strings `--set` would take, one per list item; none for an empty list or None:

    --set 'mitmtroll_addon_options={"example_tag": ["MitmTroll"], "example_hosts": ["a", "b"]}'

Why not `--set example_tag=...` directly: mitmproxy reads config.yaml after the command line,
and for options that addons register later, the file's values win. This addon sets the
values after config.yaml, so the addons window wins.

When an addon reloads and registers an option with a different type, default or help
text, mitmproxy resets that option to its default. This addon sets it again then.
"""

from __future__ import annotations

import json
import logging

from mitmproxy import ctx

log = logging.getLogger(__name__)

OPTION = "mitmtroll_addon_options"


class AddonOptions:
    # mitmproxy names addons after their class, once each: a user's addon with a class of the
    # same name, loaded first, would take this one's place.
    name = "mitmtroll_addonoptions"

    def __init__(self) -> None:
        self.values: dict[str, list[str]] = {}
        # Setting an option calls configure() again.
        self.applying = False

    def load(self, loader) -> None:
        loader.add_option(OPTION, str, "{}", "Addon options from MitmTroll's addons window, as JSON. Set by MitmTroll.")

    def configure(self, updated: set[str]) -> None:
        if self.applying:
            return
        if OPTION in updated:
            self.values = json.loads(ctx.options.mitmtroll_addon_options)
            names = list(self.values)
        else:
            # An option registered again with another definition is back at its default.
            names = [n for n in updated & self.values.keys() if n in ctx.options and not ctx.options.has_changed(n)]
        for name in names:
            self.apply(name)

    def apply(self, name: str) -> None:
        self.applying = True
        try:
            # Options no addon has registered yet are set once one does. The name alone
            # makes a list empty, or an optional value None.
            specs = [f"{name}={value}" for value in self.values[name]] or [name]
            ctx.options.set(*specs, defer=True)
        except Exception as error:
            # Not only OptionsError: for a type --set doesn't take, such as float, mitmproxy
            # raises NotImplementedError, which would also stop the options after this one.
            log.warning(f"Couldn't set the option {name} from the addons window: {error}")
        finally:
            self.applying = False


addons = [AddonOptions()]
