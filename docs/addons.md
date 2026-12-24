# Writing addons

Addons are ordinary [mitmproxy addons](https://docs.mitmproxy.org/stable/addons/overview/)
with a header that says which hosts to decrypt.

```python
#!name = Example
#!desc = Marks responses from the example API.
#!hostname = api.example.com

from mitmproxy import ctx, http


def load(loader):
    loader.add_option("example_tag", str, "MitmTroll", "Value of the x-seen-by header.")


def response(flow: http.HTTPFlow) -> None:
    flow.response.headers["x-seen-by"] = ctx.options.example_tag
```

Saved in the addon folder (Addons window › Show) and switched on there, it decrypts
`api.example.com` and marks its responses. mitmproxy reloads it on every edit. Options like
`example_tag` are set with the slider button next to the addon while it's switched on;
applying restarts mitmproxy. mitmproxy's own options go in
`~/Library/Application Support/MitmTroll/mitmproxy/config.yaml` and apply after pausing and
resuming. Leave out `mode`, `confdir`, `allow_hosts` and `scripts`: MitmTroll sets them.

Addons can import the standard library, mitmproxy, MitmTroll's API and modules next to
them; nothing else is installed. Files and folders starting with `_` aren't loaded as
addons, e.g. for such modules. What addons log at level info or above shows up in the live
log.

To read an enabled addon's options, MitmTroll also imports it in a separate mitmdump and
calls only its `load()`. So code at module level and in `load()` must not act: no network
requests, no writing files, no threads or tasks. Start those in `running()`.

## The header

`#!key = value` lines in the comments at the top of the file, in the first 16 KiB. The first
line that is neither empty nor a comment, usually the docstring, ends the header. Keys are
case-insensitive; unknown keys are ignored.

- `#!name`, `#!desc`: shown in the addons window. Without a name, the file name.
- `#!hostname`: hosts to decrypt, separated by commas; several lines add up. `*` stands
  for any characters, dots included, `?` for one character: `*.example.com` matches
  `api.example.com` and `a.b.example.com`, but not `example.com`. Without a port, a host is
  decrypted on every port; `example.com:8443` only on 8443.
- `#!files`: a folder for the addon's files, as one name like `watch`: not empty, not
  starting with `.`, without `/`; several `#!files` lines must name the same one. See
  [Files](#files). The slider button next to the addon shows and deletes what's in it,
  also while it's off.

Only enabled addons' hosts are decrypted. An addon without `#!hostname` sees connections
and DNS lookups but decrypts nothing itself.

## Hooks

| Hook | Called when | Typical use |
| --- | --- | --- |
| `request(flow)` | a request arrives from the device | change it, or set `flow.response` to answer it |
| `response(flow)` | the server's response arrives | change or log it |
| `dns_request(flow)` | a device looks up a name | answer it, e.g. to block the name |
| `next_layer(nextlayer)` | a connection starts, before decryption | block or route whole connections |
| `load(loader)`, `running()` | the addon is loaded, the proxy is up | set up state and options |
| `mitmtroll_status()` | the status page is read, with Details on | return a list of lines for its own section |

HTTP hooks only run for decrypted hosts, but for those of all enabled addons: check the
host before changing a flow. Match hosts with `flow.request.pretty_host`: in the tunnel,
`flow.request.host` and `flow.server_conn.address` hold the server's IP address. Hooks can
be functions or methods of a class in `addons = [...]`. See mitmproxy's
[event hooks](https://docs.mitmproxy.org/stable/api/events.html).

`mitmtroll_status()` has to be a method of a class in `addons = [...]`; the section is named
after the class. Each item becomes a line with `str()`, at most 50; an exception is shown in
place of the lines. It runs on mitmproxy's event loop, so return right away. Keep the lines
free of secrets: anyone with the tunnel's key can open the status page.

## MitmTroll's API

Addons in any folder import it like a module of their own:

```python
from mitmtroll import addon_files, file_name
```

### Files

MitmTroll keeps a folder for each addon that names one with `#!files`. The addon saves to it
through the API, without knowing where it is. For example:

- a cache, so that the addon works right after a restart, even offline: a downloaded
  block list
- state that has to outlive a restart: which warnings were already sent, and when
- what the addon found, to read later: responses that look like ads, a report of what
  happened before an error

```python
#!files = saver

from mitmtroll import addon_files

files = addon_files(__file__)


def response(flow):
    files.save(f"{flow.id}.json", flow.response.content)
```

| | |
| --- | --- |
| `addon_files(__file__)` | the folder that the addon's own `#!files` line names; `ValueError` without a valid one |
| `files.save(name, data)` | writes `bytes`, or `str` as UTF-8, and replaces an existing file. Creates the folder. Returns the file's `Path`. Writes a hidden temporary file ending in `.partial` first and renames it, so the file is never half written |
| `files.path(name)` | the file's `Path`, e.g. to read or delete it; creates nothing |
| `files.folder` | the folder as a `Path`, to list what's in it, e.g. `files.folder.glob("*.txt")`. It exists from the first `save()` on; before that, `glob()` finds nothing |
| `file_name(text)` | `text`, e.g. a URL, as a name that `save()` takes: anything but letters, digits, `.`, `_` and `-` becomes `_`, cut to 120 characters, without leading dots; `file` if nothing is left |

`save()` and `path()` take a file name: an empty name, `.`, `..` or one with `/` raises
`ValueError`, so nothing ends up outside the folder by mistake. An addon still runs with your
rights and can write anywhere. Addons that name the same folder share it.

The folders are in `~/Library/Application Support/MitmTroll/addon-files`, apart from
mitmproxy's confdir with its private keys.

Outside MitmTroll, the API is in MitmTroll's `Internal` folder:
`MitmTroll.app/Contents/Resources/Internal`, or [Support/Internal](../Support/Internal) in
the sources. In plain mitmdump, load its `LoadAPI.py` before the addons; the folders are
then in `files/` in the confdir. For an addon's own tests with `python3`, put the `Internal`
folder on `PYTHONPATH` and set `MITMTROLL_FILES` to a folder; each addon's folder is then
in there.
