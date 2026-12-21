# tinyline

A minimal status line for [Claude Code](https://code.claude.com/docs/en/statusline): one POSIX `sh` script, `jq`, and optionally `git`. It writes nothing to disk and costs about 25 ms per redraw.

```
[Opus 5.5 · high] myproject git:(main)
Context ████░░░░░░ 42% | Weekly ████░░░░░░ 42% (3d 11h / Weekly) | ⏱ 452h 22m
```

## What it shows

Line 1: `[<model>[ · <effort>]] <folder>[ git:(<branch>)]`

- model: the model's display name (its id if the name is empty, `?` if neither is usable)
- effort: the current effort level (`low`, `medium`, `high`, `xhigh`, `max`, or any other text Claude Code sends in `effort.level`), shown after the model as `[Opus 5.5 · high]`; left out when Claude Code sends none (models without effort levels)
- folder: the last component of the session's working directory
- branch: the current branch, or the short commit id on a detached HEAD; shown only inside a git repository

Line 2 (left out when it would be empty), joined by ` | `:

- `Context <bar> <n>%`: how full the context window is
- usage windows, chosen by the data Claude Code sends (see below): `<label> <bar> <n>% (<time left> / <label>)`
- `⏱ <duration>`: how long the session has run (`Hh Mm`, or `Mm` under an hour; hours are not folded into days)

Bars have 10 cells, drawn as one solid bar: the filled part in the usage colour, the rest in dark grey. The usage colour (also used for the percentage) is light blue under 70%, yellow from 70%, red from 90%. Labels, the `(<time left> / <label>)` text, the ` | ` separators and the session time are dim. The bar colours need a 256-colour terminal; `NO_COLOR=1` gives a plain bar (see below).

### Usage windows

There is no plan setting. Claude Code sends a `rate_limits` object that holds only the windows that apply to you, and tinyline shows each one that is present, in this order:

| JSON field | Label | Typically |
|---|---|---|
| `rate_limits.five_hour` | `5h` | Pro and Max |
| `rate_limits.seven_day` | `Weekly` | Pro, Max and Ultra |
| `rate_limits.spend_limit` | `Spend` | behind a Claude apps gateway with a spend limit |

Ultra has no five-hour window, so it shows only `Weekly`. A window disappears when Claude Code drops it after its `resets_at` passes, and API-key users see none. When `resets_at` is missing, invalid or not in the future, the text is `(<label>)` instead of the time left. The time left is `Xd Yh`, `Xh Ym` or `Xm`.

## Install

Requires `jq` 1.6 or later built with Oniguruma (the usual builds; tested with jq 1.7.1) and a POSIX `sh`. `git` is optional.

```sh
mkdir -p ~/.local/bin
cp tinyline ~/.local/bin/tinyline
chmod +x ~/.local/bin/tinyline
```

Then add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.local/bin/tinyline",
    "refreshInterval": 60
  }
}
```

`refreshInterval` is optional: it re-runs the script every 60 seconds so the session time keeps ticking while Claude Code is idle.

## Uninstall

Delete the `statusLine` block from `~/.claude/settings.json` and delete the copied `tinyline` file. Nothing else was written anywhere.

## NO_COLOR

Set `NO_COLOR` to any non-empty value (for example `NO_COLOR=1`) to turn colour off, per [no-color.org](https://no-color.org): the bar is then `█` for the filled part and `░` for the rest, and no escape code is printed at all. An empty `NO_COLOR` leaves colour on.

## What it runs

- `git -C <dir> symbolic-ref --short -q HEAD` for the branch
- `git -C <dir> rev-parse --short HEAD`, only when the first command says HEAD is detached (exit status 1)

Both run inside a 1 second watchdog and only for an absolute folder path that holds no control characters. tinyline never runs `git status` (it would run the repository's own fsmonitor and clean filters), so there is no dirty marker.

On a Mac without the Command Line Tools, `/usr/bin/git` is a stub that may prompt you to install them.

## Safety

Everything that comes from Claude Code's JSON or from git (model, effort, folder, branch) is cleaned inside `jq` before it is printed: control, format and line/paragraph-separator characters are removed (`\p{Cc}`, `\p{Cf}`, `\p{Zl}`, `\p{Zp}`), and each string is cut to 40 characters. The shell never prints or evaluates input-derived text. Numbers must be finite and not negative or they are ignored. Bad input never makes it fail: you get `[?] ?`, and with no `jq` on PATH one line, `tinyline: jq not found`; the exit status is always 0.

## Tests

```sh
sh test/run.sh
dash test/run.sh
```

The runner runs every case under both `/bin/sh` and `/bin/dash`, in a temporary directory it removes itself. It needs `jq`, `git`, `iconv`, `od` and `pgrep`.

## License

MIT, see `LICENSE`.
