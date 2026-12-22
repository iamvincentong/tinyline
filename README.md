# tinyline

A small, tidy status line for [Claude Code](https://code.claude.com/docs/en/statusline). It shows your model, folder, git branch, and how much of your limits you have used.

![tinyline in Claude Code](docs/screenshot.svg)

## What it shows

Line 1:

- **Model and effort**, like `[Opus 5.5 · high]`. The effort part is left out if your model has none.
- **Folder** you are working in.
- **Git branch**, like `git:(main)`. Only shown inside a git repository. On a detached HEAD it shows the short commit id.

Line 2, separated by `|`:

- **Context**: how much of the model's full context window is used. Claude Code may compact (summarise older parts) before it reaches 100%, depending on its auto-compact window.
- **Plan usage and when it resets**, like `Weekly ████░░░░░░ 44% (2d 18h / Weekly)`. This means 44% used, and the limit resets in 2 days 18 hours.
  - `5h` (5-hour limit) usually shows on Pro and Max plans.
  - `Weekly` usually shows on Pro, Max and Ultra plans. Ultra usually shows only `Weekly`.
  - `Spend` shows only if your company sets a spend limit.
  - Each one appears only if it applies to you. With an API key you see none.
  - Claude Code sends these numbers after its first reply in a session, so the usage bars and context appear then.
- **⏱ Session time**: how long this session has run.

Bars turn yellow at 70% and red at 90%.

## Install

**1. Install `jq`** (a small tool that reads JSON). macOS 15 and later already include it. Check with `jq --version`. If it is missing:

```sh
brew install jq          # older macOS
sudo apt install jq      # Debian, Ubuntu
```

**2. Download tinyline:**

```sh
mkdir -p ~/.local/bin && curl -fsSL -o ~/.local/bin/tinyline https://raw.githubusercontent.com/iamvincentong/tinyline/main/tinyline && chmod +x ~/.local/bin/tinyline
```

**3. Tell Claude Code to use it.** Add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.local/bin/tinyline",
    "refreshInterval": 60
  }
}
```

If the file already has other settings, put only the `"statusLine"` part inside its outer `{ }`, with a comma after the entry before it.

`refreshInterval` is optional. It refreshes the line every 60 seconds so the session time keeps counting while Claude is idle.

Then **restart Claude Code**.

## Turn off colours

Start Claude Code with `NO_COLOR=1 claude`, or add `export NO_COLOR=1` to your shell profile (for example `~/.zshrc`). Then tinyline prints plain text, with `█` and `░` for the bar. Colours also need a 256-colour terminal; almost all modern ones are.

## Uninstall

Remove the `statusLine` block from `~/.claude/settings.json`, then delete `~/.local/bin/tinyline`. Nothing else was written anywhere.

## Is it safe?

- It reads only what Claude Code sends it. It writes no files.
- It runs `git` only to read the branch name. It never runs `git status`, so there is no dirty marker.
- It strips control characters from names and branches, and cuts them to 40 characters.
- If something is wrong, it still exits cleanly and never breaks your Claude Code.

On a Mac without the Command Line Tools, `/usr/bin/git` is a stub that may offer to install them.

## Requirements

- Claude Code
- `jq` 1.6 or later (tested with 1.7.1)
- A POSIX `sh` (any Mac or Linux has one)
- `git`, optional (only for the branch)

## Run the tests

```sh
sh test/run.sh
```

The tests also need `git`, `iconv`, `od` and `pgrep`, and run under both `/bin/sh` and `dash`.

## License

MIT. See [LICENSE](LICENSE).
