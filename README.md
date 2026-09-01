# Claude Usage — macOS menu bar

Shows how much of your Claude subscription usage is **left**, as a percentage,
in the menu bar.

```
                                        ⌘  7d 29%  🔋  Wed 9:41
```

Click it for both windows, their reset times, and the current session's context use:

```
  Account-wide limits — all models share these
  5-hour session   60% left
  resets 10:20 AM, in 1h 39m
  of the 40% used —
        Fable 5    14.0%
        Opus 5      6.0%
        untracked  20.0%
  ────────────────────────────────────────────
  7-day week       29% left
  resets Mon 12:40 PM, in 3d 3h
  of the 72% used —
        Fable 5    31.2%
        Opus 5     12.0%
        Sonnet 5    4.4%
        Haiku 4.5   0.7%
        untracked  23.4%
  ────────────────────────────────────────────
  Session context  66% left  of 200k
  ────────────────────────────────────────────
  Updated 12s ago on Fable 5
  ────────────────────────────────────────────
  Show in menu bar                           ▸
  Break down by model                        ✓
  Quit
```

Every figure is **remaining**, never consumed.

## Install

```bash
bash install.sh
```

Undo it all with `bash uninstall.sh`.

## How it gets the numbers

Claude Code hands its `statusLine` hook a JSON payload on every render, and that
payload contains the same figures `/usage` shows:

```
rate_limits.five_hour.{used_percentage, resets_at}
rate_limits.seven_day.{used_percentage, resets_at}
context_window.{used_percentage, context_window_size}
```

So there are two pieces:

| Piece | Role |
| --- | --- |
| `claude-usage-tap` | Installed as your `statusLine` command. Records the numbers to `~/.claude/usage-menubar/usage.json`, then prints a statusline. |
| `ClaudeUsage.app` | Menu bar app. Reads that file every 5s. `LSUIElement`, so no Dock icon. |

This is the only supported local source. The alternative — reading the OAuth
token out of your Keychain and calling an undocumented endpoint — would break
without warning and is not worth it.

### It updates only while Claude Code is running

The tap fires on statusline renders, so the number moves while you have a
session open and freezes when you don't. The app never pretends otherwise: past
15 minutes the reading greys out and the menu reads *"Last reading 3h ago — no
session since"* instead of *"Updated"*. Open a session and it catches up on the
first API response.

### There is no per-model quota

Worth stating plainly, because it is a common assumption: your limits are
account-wide and model-agnostic. Fable 5, Opus 5 and Sonnet 5 all draw down the
same two windows. Claude Code's own `/usage` is built from exactly these two
rows —

```js
{title:"Current session",limit:e.five_hour},{title:"Current week (all models)",limit:e.seven_day}
```

— and the rate-limit header family carries only `unified-5h-utilization` and
`unified-7d-utilization`. No `opus` or `fable` variant exists. The `(all models)`
wording is a leftover from when Opus had its own weekly bar.

So the menu heads the list with *Account-wide limits* and names the model the
reading came from, rather than implying a Fable-specific allowance.

### Per-model breakdown, and what it is worth

The single account-wide counter is all the API gives, but every render names the
active model — so each **increase** in utilization is spend that can be pinned on
whichever model was live when it was observed. Those become the rows under each
window, in percentage points of the limit (they sum to the consumed share, not
to 100).

It is an approximation, and the menu is built so you can see where it stops
being one. Three things land in **untracked** rather than being guessed at:

| Untracked spend | Why |
| --- | --- |
| Everything before you installed this | The first render only sets a baseline |
| claude.ai, Claude Desktop, another machine | The tap never sees those renders |
| Any window where no session was open | Same |

And one thing is genuinely misattributed: if you switch models between two
renders, that whole interval lands on whichever model was active at the end of
it. Renders are frequent while you are working, so this is small in practice,
but it is not zero — treat the split as a strong indication, not an audit.

Attribution resets when a window rolls, detected by `resets_at` changing.
Turn the rows off with **Break down by model**.

Two other honest gaps, both inherited from the source:

- **Subscribers only.** `rate_limits` is absent on API-key billing, so the app
  sits at `--%`. Context-window use still works.
- **First response of a session.** A brand-new session has no limits data until
  its first API call returns.

## Menu bar readout

`Whichever is lower` is the default, because the window that will actually stop
you is the one to watch. A small `5h` / `7d` marker says which one is showing.
Pin one window instead via **Show in menu bar**.

Colour is the only other signal, and only for warnings: orange at 25% left,
red at 10%. Above that the number carries no colour attribute at all, so the
menu bar draws it in the same colour as the clock and the battery — in either
light or dark mode, without the app trying to guess which one it is in.

Staleness is stated in words in the menu and the tooltip rather than by dimming
the number, which only made it hard to read.

## Keeping your existing statusline

If you already have a `statusLine` command, `install.sh` chains it rather than
replacing it:

```json
"statusLine": {
  "type": "command",
  "command": "~/.local/bin/claude-usage-tap --exec '~/bin/my-line.sh'"
}
```

The tap records usage, pipes the same JSON to your command, and prints your
output. `uninstall.sh` puts the original back.

## Debugging

```bash
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

Prints the cache path, staleness, the menu bar string, and every menu row —
without starting the UI.

To check the tap in isolation:

```bash
echo '{"rate_limits":{"five_hour":{"used_percentage":28,"resets_at":9999999999}}}' \
  | ~/.local/bin/claude-usage-tap
```

## Layout

```
Sources/tap/main.swift        statusLine hook + per-model attribution
Sources/menubar/main.swift    NSStatusItem app
build.sh                      swiftc -> build/
install.sh / uninstall.sh
```

No dependencies beyond the Swift toolchain in Command Line Tools.

## License

MIT — see [LICENSE](LICENSE). Use it, change it, ship it.
