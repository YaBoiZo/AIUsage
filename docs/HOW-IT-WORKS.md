# AI Usage: how it works

Design notes and internals. For install and basics, see the [README](../README.md).

Tracks how much of each AI subscription you have **left**, across a Mac menu
bar app, a Notification Center widget and an iPhone widget.

**Direction matters, and the two layers deliberately disagree:**

- *Stored* (`state.json`, all collectors): percent **used**, because that is what
  every provider's API reports. Converting at the source would mean three
  chances to invert something twice.
- *Displayed* (every bar and number): percent **left**. A full bar is healthy;
  an almost-empty bar means you are nearly out.

The flip happens only at render time — `remainingPercent` in Swift,
`remainingOf()` in the iPhone widget. Severity follows remaining: hazard stripes
appear below 25% left, dense below 10%.

```
~/.aiusage/state.json        the single normalised snapshot everything reads
~/.aiusage/providers.json    which AIs to track  <- edit this to add one
~/.aiusage/manual/<id>.json  hand-fed numbers for providers with no local data
~/.aiusage/raw/claude.json   cache written by the Claude Code statusLine hook
```

---

## Where the numbers come from

| Provider | Windows | Source | Live? |
|---|---|---|---|
| **Claude** | 5-hour session, weekly | `GET /api/oauth/usage`; Claude Code's `/usage` refreshes the token | yes — always |
| **Codex** | 5-hour (300 min), weekly (10080 min) | local app-server `account/rateLimits/read` | always — live on every poll |
| **Grok** | billing period (e.g. weekly) | `GET /billing?format=credits` | yes — live on every poll |

Codex is read by launching the bundled CLI's app-server
(`~/.codex/plugins/.plugin-appserver/codex app-server`) and calling
`account/rateLimits/read` over JSON-RPC on stdio. The numbers are account-wide,
so they include usage from the Codex desktop app, not just the CLI. No
credentials are handled and no model tokens are spent. Its reply uses camelCase
(`usedPercent`, `windowDurationMins`, `resetsAt`) and does **not** put the
5-hour window in a fixed slot — `primary` is the weekly window on some plans —
so windows are always identified by duration, never by position.

The old rollout-log parser is kept as a fallback for installs without the
app-server.

Claude is read from `https://api.anthropic.com/api/oauth/usage`, authorised with
the OAuth access token already in the login keychain
(`Claude Code-credentials`). That read is **strictly read-only**: the collector
never refreshes the token and never writes the keychain back, because refreshing
rotates the refresh token and a bad write would sign Claude Code out. The token
is the **CLI's**, and it only refreshes when the CLI runs — the desktop app keeps
its own credentials in a separate encrypted store (`Claude Safe Storage`) and
never touches it. Relying on "Claude Code refreshes it on next use" therefore
left Claude stale for three weeks for someone who works in the desktop app.

So when the token has expired, the collector runs `claude -p /usage`. That is a
*local* Claude Code command (`supportsNonInteractive`): no model call, no quota.
Claude Code authenticates it normally, refreshing its own token as a side
effect, and the JSON read then succeeds. The command's text output is also
parsed as a fallback reading. It is throttled to one attempt per 10 minutes, so
a signed-out CLI can't be spawned every cycle. Failures are now written to
`~/.aiusage/collector.log` instead of being swallowed. This endpoint reports `utilization` (not `used_percentage` as
the hook does) and ISO-8601 reset times (not epoch seconds).

### Why readings go stale, and what prevents it

Codex never goes stale because ChatGPT.app runs constantly and keeps refreshing
its token. Claude and Grok only refresh when **their own CLI runs**, and their
refresh tokens expire — Claude's in about **four days**. Go a few days without
running them and the credential dies for good:

- Claude's keychain item becomes empty strings with `expiresAt: 0`;
- Grok **deletes** `~/.grok/auth.json` outright the next time it runs and finds
  it cannot refresh, so a late nudge destroys the credential you were trying to
  save.

Two mitigations:

1. **Keepalive** (`run_keepalive()`): every 12 hours, while the credential is
   *still valid*, the collector runs the vendor's cheapest command purely so the
   vendor rotates its own token — `claude -p /usage` (a local command, no model
   call, no quota) and `grok models`. It deliberately does nothing when a token
   is already dead, to avoid triggering Grok's credential deletion.
2. **Honest UI**: a provider whose credentials are gone gets
   `"needs_auth": true` and a message like `signed out - run: claude auth login`.
   The panel shows that message instead of a number, and the menu bar drops its
   bar entirely. A figure nobody can refresh is not data.

Claude also warns 24h before its refresh token expires rather than after.

**Caveat:** the keepalive keeps a *live* credential alive. It cannot revive a
dead one — if you are away longer than the refresh window with everything shut
down, you will still have to sign in by hand.

### When Claude reads `stale`

Check `~/.aiusage/collector.log` first — failures are logged there, and repeats
are suppressed for 6 hours so one persistent fault can't bury everything else.

The usual cause is that the **Claude Code CLI is signed out**. Its token lives
in the `Claude Code-credentials` keychain item; when signed out, `accessToken`
and `refreshToken` are empty strings and `expiresAt` is `0` (not a past date).
A signed-out CLI also makes `claude -p /usage` print a *cost summary* instead of
plan usage, which looks exactly like the output format having changed — so the
collector calls `claude auth status` to tell the two apart before blaming the
format. Fix:

```bash
claude auth login
```

The desktop app signing in does **not** fix this: it keeps separate credentials
in `Claude Safe Storage` and never populates the CLI's keychain item.

**Do not poll this endpoint hard — it returns HTTP 429.** Responses are cached
in `~/.aiusage/raw/claude_api.json` and re-fetched at most once every
`CLAUDE_API_MIN_INTERVAL` (120s); a throttled or failed read reuses the last
good response rather than dropping back to the far older hook cache. The
LaunchAgent owns the 5-minute refresh cadence, and the menu bar app only
re-reads the file on its timer — it must never spawn a collector run per tick,
which is what caused the throttling in the first place.

Note that python.org's macOS Python ships without a working CA bundle, so
`urlopen` fails with `CERTIFICATE_VERIFY_FAILED` unless pointed at the certifi
bundle it also ships — see `ssl_context()`. Verification is never disabled.

Both Claude and Codex report *used* percent natively, so nothing is inverted.

Both are polled live every 5 minutes whether or not you are using either tool.
Anything older than an hour is still flagged **stale** in the UI rather than
silently shown as fact — which now means a genuine failure worth checking in
`~/.aiusage/collector.log`, not normal idle behaviour.

---

## Components

### Collector — `collector/aiusage_collect.py`

Merges every provider into `~/.aiusage/state.json` and mirrors it to iCloud.
Runs every 5 minutes via LaunchAgent, plus on demand from the menu bar app.

### Claude hook — `collector/claude_statusline.py`

Registered as `statusLine` in `~/.claude/settings.json`. Caches the rate-limit
block on every render and prints a footer line:

```
Opus 5  Applications  ctx 31%  5h 42%  7d 18%
```

### Menu bar app — `menubar/` → `/Applications/AI Usage Menu.app`

Dark-only. The menu bar face is a stack of thin horizontal bars, one per
provider in that provider's colour — deliberately not a ring or a filled
capsule, both of which read as the battery icon. Clicking opens a panel with one
card per provider: the 0–100% used bar, and a **disclosure arrow** that expands
to the per-window breakdown with reset countdowns.

It uses `NSStatusItem` rather than SwiftUI's `MenuBarExtra` because
`MenuBarExtra` renders its label as a monochrome template image, which would
strip the per-provider colours.

Build with `menubar/build.sh` — no Xcode project, no signing, no Dock icon.

### Notification Center widget — `widget/`

A real WidgetKit extension (`local.aiusage.widget`) embedded in a small host app
installed at `/Applications/AI Usage.app`. Small / medium / large, same dark
palette. Widgets can't expand, so the large size always shows the per-window
detail that the menu bar app hides behind its arrow.

The extension is sandboxed and **cannot** read `~/.aiusage/state.json`. The
collector therefore also mirrors the snapshot into the extension's own
container:

```
~/Library/Containers/local.aiusage.widget/Data/Documents/state.json
```

That directory is created by macOS the first time the widget runs, so the widget
shows "No usage data" until the host app has been launched once and the
collector has ticked.

`widget/genproject.py` regenerates `AIUsage.xcodeproj` — re-run it after adding
or removing a source file, then rebuild.

### iPhone widget — `iphone/AI Usage.js`

A [Scriptable](https://apps.apple.com/app/scriptable/id1405459188) widget reading
the iCloud-synced snapshot.

- **Small** — the single most-constrained provider
- **Medium** — one bar per provider
- **Large** — every provider broken down by window (widgets can't expand, so the
  large size just always shows what the Mac hides behind the arrow)

---

## iPhone setup

1. Install **Scriptable** from the App Store on both the iPhone and, once, sign
   into the same iCloud account.
2. Copy `iphone/AI Usage.js` into
   `iCloud Drive/Scriptable/` on the Mac.
3. Run the collector once — it writes `aiusage-state.json` into the same folder
   as soon as that folder exists.
4. On the iPhone: long-press the home screen → **+** → Scriptable → pick a size →
   add → tap the widget → set **Script** to *AI Usage* and **When Interacting**
   to *Run Script*.

---

## Grok

Grok **does** expose subscription usage — it is just not a CLI subcommand. The
TUI's `/usage` view calls the same endpoint its `billing.rs` extension uses:

```
GET https://cli-chat-proxy.grok.com/v1/billing?format=credits
Authorization: Bearer <key from ~/.grok/auth.json>
x-grok-client-mode: shell
x-grok-client-version: <~/.grok/version.json>
```

It returns `config.creditUsagePercent` (percent **used**),
`config.currentPeriod` (`type`, `start`, `end`) and `subscriptionTier`, e.g.

```json
{"config": {"creditUsagePercent": 42.0,
            "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY",
                              "end": "2026-01-08T00:00:00+00:00"}},
 "subscriptionTier": "<plan name>"}
```

`~/.grok/auth.json` is read-only here; `grok` refreshes it itself. When it is
missing the collector logs `grok: signed out ... run: grok login` and falls back
to a hand-set `set_manual.py` reading if one exists.

Note `grok usage` (added in 1.0.70) is **not** this — it prints per-session
token and cost totals, not subscription quota. The ACP methods
`x.ai/session/usage` and `x.ai/billing` return `-32601` on `grok agent stdio`;
they are internal to the TUI.

**Running any `grok` command can trigger an auto-update** (`auto_update = true`
in `~/.grok/config.toml`), and the 1.0.4 → 1.0.70 update deleted
`~/.grok/auth.json`, silently signing Grok out.

## Adding another AI

Edit `~/.aiusage/providers.json` (the menu bar app's **Add AI** button opens it):

```json
{
  "id": "grok",
  "name": "Grok",
  "source": "manual",
  "accent": "#C678DD",
  "enabled": true
}
```

`source` is one of `claude`, `codex`, or `manual`.

For a `manual` provider, write `~/.aiusage/manual/grok.json`:

```json
{
  "updated_at": 1786860000,
  "plan": "<plan name>",
  "windows": [
    { "id": "2h", "label": "2-hour window", "used_percent": 40, "resets_at": 1786870000 }
  ]
}
```

Anything can write that file — a shortcut, a cron job, a script that scrapes a
dashboard. The UI adapts to however many windows you give it.

To add a provider with a *new* live source, add a `collect_<name>()` function in
`aiusage_collect.py` and register it in the `COLLECTORS` dict.

---

## Alerts, heartbeat, history

**Alerts.** A credential warning you only see by opening the panel is no use.
`Alerts.swift` posts desktop notifications (sign-in needed, sign-in expiring,
collector stalled) via `UNUserNotificationCenter`, falling back to
`osascript display notification`.

**But do not rely on them.** This bundle is ad-hoc signed, and such a bundle
cannot reliably register as a notification client — on this machine it does not
appear in `com.apple.ncprefs` at all, so nothing is delivered. The dependable
channel is therefore the menu bar itself:

- a coloured **attention dot** beside the bars — red when a provider needs
  signing in, amber when the collector has stalled. Always visible, needs no
  permission, cannot be suppressed by Focus;
- the **tooltip** lists every provider's state, including sign-in messages.

**Heartbeat.** The snapshot carries `interval_seconds` (matching the
LaunchAgent). If `generated_at` is older than three intervals the UI treats the
collector as stopped — otherwise a dead collector and unchanging numbers look
identical, since both simply freeze. The panel then shows a **Not updating**
banner with a Restart button that `launchctl kickstart`s the agent.

**Rollover.** A cached reading whose window has passed its reset time is never
served (`rolled_over()`): it describes a period that no longer exists, and
typically shows you as nearly out when the budget has just been restored.

**History and burn rate.** Every poll appends to `~/.aiusage/history.jsonl`
(trimmed to 30 days). `burn_rate()` fits percentage-points-per-hour over the
last 6 hours and the panel projects when you would run out, but only when that
falls before the window resets. It needs at least 3 samples spanning 15 minutes,
so it reads blank for the first while after install. It also detects a window
reset mid-series and measures only from the reset onward — otherwise the rate
comes out negative and meaningless.

## Signing back in from the panel

A provider with `needs_auth` is clickable: the panel confirms, then opens
**Terminal** and runs the command the collector shipped in `auth_command`
(`claude auth login`, `grok login`). Each click gets its own Terminal window, so
two sign-ins run side by side rather than queueing.

The UI never hardcodes a vendor's CLI — add a provider to `AUTH_COMMANDS` in the
collector and the panel picks it up with no UI change. These are interactive
browser logins, so Terminal is deliberate: the user drives them, and nothing
here ever handles the credential.

macOS will ask once for permission for *AI Usage Menu* to control Terminal.


## Neon

Bars glow in their own colour, and the glow tracks how much is **left**:
bright and alive when full, faint when nearly out (`Theme.glow(remaining:)`,
`Palette.glow(_:)`). Intensity is a deliberately redundant encoding of the same
number the bar length already shows — it is what makes the menu bar readable at
a glance, where the bar is only a few points tall.

Two shadow passes are used, a tight core plus a wider bloom; a single shadow
reads as a drop shadow rather than emitted light. The menu bar image is drawn
with a few points of `bleed` padding so the bloom is not clipped.

Accents were brightened at the same time — the original muted set read as grey
against the dark panel.

## Colour rules

**Hue means which AI. Texture means how bad.** These two jobs are kept strictly
separate: an earlier version recoloured full bars to red, which made a maxed-out
provider look like whichever provider owns a warm accent, and made two
maxed-out providers impossible to tell apart.

So a bar is *always* its provider's colour, and severity is carried by diagonal
hazard stripes drawn over it:

- under 75% — solid accent, no stripes
- 75–90% — sparse stripes (7pt pitch, 35% black)
- 90%+ — dense hazard stripes (4pt pitch, 55% black)
- stale data — 45% opacity plus a `stale` badge

A maxed Claude is orange-and-black; a maxed Codex is blue-and-black. Both scream
"full", neither is mistakable for the other. This also survives colour-blindness
and the menu bar's tiny bar height, where hue alone is unreliable.

Because hue is the *only* identity cue, no two providers may sit close in hue.
`ACCENT_PALETTE` in the collector holds hues ordered by separation, and any
provider added without an `accent` is automatically assigned the next unused
one:

```
#D97757 orange   #4A9EFF blue     #C678DD violet   #3FB950 green
#E5C07B gold     #56D4C4 teal     #F778BA pink
```

## macOS greys out desktop widgets

If the Notification Center widget looks washed out whenever a window is in
front, that is macOS, not this widget — the system desaturates *all* desktop
widgets when the desktop is not focused. Change it in **System Settings →
Desktop & Dock → Widgets → Widget style** (the stored value is
`com.apple.widgets widgetAppearance`), or view the widget from Notification
Center instead, where it always stays in full colour.

---

## Management

```bash
./install.sh          # rebuild + reload everything
launchctl bootout gui/$UID/local.aiusage.menubar     # stop the app
launchctl bootout gui/$UID/local.aiusage.collector   # stop the collector
```

Collector errors land in `~/.aiusage/collector.log`.
