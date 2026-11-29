# Contributing

MitmTroll is a one-person project, maintained in spare time. Issues are welcome, and so
are forks. Pull requests are limited to collaborators.

## Issues

Bug reports and ideas are welcome. For a bug, use the
[bug report form](https://github.com/HankVanAnhalt/MitmTroll/issues/new?template=bug_report.yml),
which asks for what's needed.

Read log excerpts before you post them. MitmTroll hides the WireGuard private key and
mitmweb's token, but addons may log decrypted traffic, including cookies, tokens and
personal data.

If a problem also happens with plain mitmproxy, without MitmTroll, it belongs to the
[mitmproxy project](https://github.com/mitmproxy/mitmproxy).

## Pull requests

Only collaborators can open pull requests. MitmTroll decrypts its users' traffic, so
every line that ships has to be reviewed with that in mind, and one person can only do so
much of that.

If you have a fix, open an issue that describes it. A link to the commit in your fork
helps. If the change fits, I'll make it here myself and credit you in the commit.

## Forks

MitmTroll is MIT-licensed, so you're free to fork it and take it in your own direction.
If you publish a fork, please make clear that it's not the original, so that people know
where to report its problems.

## Addons

Built-in addons stay few and general. To share an addon, publish it in a GitHub
repository of your own: MitmTroll can sync addons from any repository (see
[Addons](README.md#addons)), so others can use yours without it being part of
MitmTroll.

## Security

Please don't report a vulnerability in a public issue. See [SECURITY.md](SECURITY.md).
