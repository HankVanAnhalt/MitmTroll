# Security

## Reporting a vulnerability

Please don't report a vulnerability in a public issue. Use
[private vulnerability reporting](https://github.com/HankVanAnhalt/MitmTroll/security/advisories/new)
instead, and include what is affected, how to reproduce it and what an attacker could do.

MitmTroll is maintained by one person in spare time, so there's no fixed response time,
but security reports come first.

## Scope

In scope is MitmTroll itself: the app, the Homebrew formula, the scripts and the built-in
addons. For example:

- keys, tokens or decrypted traffic leaking, e.g. into logs or to other devices
- hosts being decrypted that no enabled addon asked for
- someone other than the user being able to use the tunnel, the proxy or mitmweb

Not in scope:

- **mitmproxy itself.** Report those to the
  [mitmproxy project](https://github.com/mitmproxy/mitmproxy/security).
- **Addons that aren't built in.** Report those to their authors.

## Supported versions

Only the latest release is supported. Fixes land on `main` first and ship with the next
release.
