# Vaka

A macOS menu bar app that stops the Mac sleeping while a long-running CLI job is
working — including with the lid closed.

macOS 14+, Apple Silicon, no third-party dependencies, no App Sandbox.

> ### Status: lid-close blocking is UNVERIFIED on Apple Silicon
>
> `pmset -a disablesleep 1` is the documented way to stop lid-close sleep, and it
> is what this app drives. But there are credible reports that Apple Silicon Macs
> on Ventura and later sleep from the lid sensor regardless, in a path neither
> `pmset disablesleep` nor `caffeinate` can block.
>
> **This has not yet been confirmed working on an M-series Mac.** Idle-sleep
> blocking (lid open) *is* verified working — see [Verified](#verified).
>
> If you try lid-closed mode, please open an issue with your Mac model and macOS
> version, working or not. That is currently the most useful contribution to this
> repo.

## The two mechanisms

They are genuinely separate, and conflating them is the usual way this goes wrong:

| Behaviour | Blocked by | Privilege |
|---|---|---|
| Idle sleep (no input for N minutes) | `ProcessInfo.beginActivity` | none |
| Lid-close / clamshell sleep | `pmset -a disablesleep 1` | root |

`caffeinate` only does the first. It does **not** stop lid-close sleep, whatever
Stack Overflow says.

- **Keep awake (lid open)** — `beginActivity` only. Works immediately, no setup.
- **Keep awake (lid closed)** — both. Needs the one-time sudoers rule below.

## Build

```bash
./build.sh --install --run
```

`--install` copies to `/Applications`, `--run` relaunches. Omit both to just
build into `dist/`. The script signs with an Apple Development identity if one
exists (`security find-identity -v -p codesigning`), falling back to ad-hoc;
override with `VAKA_SIGN_IDENTITY`.

SwiftPM builds a bare executable, so `build.sh` assembles the `.app` around it —
`LSUIElement` has to live in a real bundle `Info.plist` for the Dock icon to stay
away.

To start it at login: System Settings → General → Login Items → add `Vaka.app`.

## One-time setup for lid-closed mode

Lid-close blocking is root-only. Without this step the app still runs, and
"Keep awake (lid open)" still works — clamshell mode just reports that the rule
is missing.

Create the rule **with `visudo`**, never a text editor. An unvalidated syntax
error in a sudoers file can lock you out of `sudo` entirely:

```bash
sudo visudo -f /etc/sudoers.d/vaka
```

Contents — substitute your own short username:

```
YOUR_USERNAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep *
```

The username must match `whoami` exactly or the rule silently never matches, so
generate the line rather than typing it:

```bash
echo "$(whoami) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep *"
```

Then check it from the menu: **Diagnostics → Test sudo access**. It runs the real
authorised command (`disablesleep 0`, which is a no-op when disarmed) and reports
back. Diagnostics can also copy the rule line, pre-filled with the current user.

**The tradeoff, stated plainly:** any process running as you can now toggle sleep
prevention silently. It authorises exactly one binary with exactly one flag
pattern — not general root — and on a personal laptop that beats typing a
password twenty times a day. On a machine you don't fully control, build the
`SMAppService` daemon instead.

## Auto-arm

Toggle **Auto-arm while Claude Code runs**. Off by default.

While the watched process exists, Vaka arms; after 3 consecutive misses (~30s at
the default 10s poll) it disarms. The hysteresis matters — Claude Code between
turns can briefly not match, and disarming there sleeps the machine mid-session.

### The pattern is `pgrep -x claude`, not `pgrep -f claude`

Measured on this machine with a live session:

```
pgrep -f claude   →  13 processes
pgrep -x claude   →   1 process
```

`-f` matches the whole command line, so it picks up every Claude **Desktop**
helper (`Claude Helper (Renderer)`, `(Plugin)`, …) *and* any shell whose argv
merely contains a `.claude` path — a `/bin/zsh -c source ~/.claude/...` matched.
`-x` matches the process name exactly and hits only the CLI. It is also
case-sensitive, so it does not match Claude Desktop's own `Claude` process.

Caveat worth knowing: Claude Desktop keeps a `claude` process alive for each open
agent session, so auto-mode stays armed while a session is open, not only while a
turn is actually running.

Rules only disarm what they armed: a mode you set by hand is never overridden,
and picking "Off" during a live session suppresses auto-arm until that session
ends.

## Safety rails

`disablesleep 1` **persists across reboots**, so a crash while armed would
otherwise leave the Mac permanently unable to sleep — discovered when the battery
hits 0%.

- **Sentinel file** (`~/Library/Application Support/Vaka/armed`) — written
  *before* arming and cleared *after* a confirmed disarm. That ordering is
  deliberate: writing it after a successful arm leaves a window where the machine
  is armed with no record of it. A stale sentinel costs one harmless
  `disablesleep 0` at next launch; a missing one costs a flat battery. On launch,
  if it exists, Vaka disarms and starts in `off`.
- **Termination handler** — synchronous disarm on `applicationWillTerminate`,
  plus `SIGTERM`/`SIGINT`/`SIGHUP` handlers. `SIGKILL` is uncatchable by design;
  that is what the sentinel covers.
- **Battery guard** — refuses clamshell below 30% on battery, and disarms an
  armed session below 15%. On AC power, or on a Mac with no battery, neither
  applies. When auto-mode wants clamshell but the battery gate refuses, it falls
  back to lid-open mode rather than doing nothing.
- **Kernel readback** — the menu shows the real `SleepDisabled` value parsed from
  `pmset -g`, not what Vaka believes it set, and flags a mismatch.
- **Failed disarm never lies** — if `pmset` fails on the way down, the mode does
  not change, the sentinel is kept, and you get the manual fix command.

## Tunables

```bash
defaults write com.birkirlauf.vaka VakaPollSeconds -float 5
```

| Key | Default |
|---|---|
| `VakaWatchPattern` | `claude` |
| `VakaWatchExactName` | `true` (`pgrep -x`; `false` uses `-f`) |
| `VakaPollSeconds` | `10` (floor of 2) |
| `VakaMissesBeforeDisarm` | `3` |
| `VakaArmMinBatteryPercent` | `30` |
| `VakaDisarmBatteryPercent` | `15` |
| `VakaAutoTargetClamshell` | `true` |

Log: `~/Library/Application Support/Vaka/vaka.log` (capped at 256 KB).

Test hook — sets the mode at launch so the checklist can be run without the menu:

```bash
VAKA_INITIAL_MODE=idle /Applications/Vaka.app/Contents/MacOS/Vaka
```

## Verified

| Check | Result |
|---|---|
| No Dock icon, no window | `ApplicationType=UIElement` |
| `pmset -g assertions` shows Vaka in idle mode | `PreventUserIdleSystemSleep` + `PreventUserIdleDisplaySleep`, named "Vaka: long-running task" |
| Idle mode does not touch `SleepDisabled` | stays `0` |
| Clamshell without the sudoers rule | fails in ms via `sudo -n`, `SleepDisabled` stays `0`, sentinel rolled back |
| Battery guard | refused clamshell at 23% on battery with an accurate message |
| Auto-arm | armed 1s after the watched process appeared (2s poll) |
| Auto-disarm hysteresis | disarmed after 3 misses, not before |
| Clamshell→idle fallback under battery gate | armed idle-only, `SleepDisabled` stayed `0` |
| Sentinel crash recovery | detected on launch, retried, kept the sentinel when it could not disarm |
| `SIGTERM` | assertion released, process exited |

Still needs a human, because they need the sudoers rule and a closed lid:

- `pmset -g | grep SleepDisabled` → `1` in clamshell mode, `0` after quitting
- Lid closed 10 min, machine still reachable over SSH/Tailscale
- `kill -9` while genuinely armed → relaunch clears `SleepDisabled`
- Battery drop below 15% while armed → auto-disarm

## Known limitation: notifications

macOS refuses notification authorization to this app on this machine — ad-hoc
signed, Apple Development signed, run from `dist/` and from `/Applications`, with
the request delayed past launch. Not MDM-managed, Notification Center running.
The log line is:

```
notification authorization failed — Notifications are not allowed for this application
```

So critical events (battery auto-disarm, failed crash recovery, failed disarm)
escalate to a **modal `NSAlert`**, which needs no permission and is verified to
fire. Every event also lands in the menu and the log. Nothing is silent — it just
is not a banner.

If you later notarize the app or grant it notifications manually, banners resume
automatically; no code change needed.

## Other things worth knowing

- **Thermals.** Lid closed under sustained load means the chassis — which is the
  heatsink — is also the thing you have insulated. Fine for a Claude Code
  session, not fine while compiling simultaneously. Suspect throttling before
  blaming the app for a slow run.
- **`sudo -n` failing quietly** is the most likely setup bug. Diagnostics → Test
  sudo access reports the exit status; the log has the detail.
- Sandbox is off and there is no entitlements file, so it cannot silently come
  back.
