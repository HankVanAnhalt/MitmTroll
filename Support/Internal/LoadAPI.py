"""
Load API — loaded by MitmTroll itself, before every other addon
===============================================================

Makes `import mitmtroll` work in addons, wherever they are: while mitmproxy loads this file,
its folder is importable, and once imported, the module stays in sys.modules, where later
imports find it. See mitmtroll.py.
"""

import mitmtroll  # noqa: F401

addons: list = []
