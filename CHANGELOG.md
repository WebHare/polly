# Changelog

Changes in Polly, newest first. Add user-facing changes under `[Unreleased]`; move them to a dated version before publishing a release.

## [Unreleased]

## [0.6.0] - 2026-12-14

### Added

- **Icinga servers** as a new type of source: problems, counts, host details and the All list. Connect with your
  own Icinga Web login (Icinga Web 2 with Icinga DB) or as an API user of the Icinga 2 REST API. Acknowledging,
  downtime, rechecking and opening a check in Icinga Web work with an Icinga Web login.

- **Hide hosts and services in downtime** in the Alerts settings now works: problems in scheduled downtime are left
  out of the overview, the menu bar count and the MCP problem list. It is on by default; **All** still lists them.
- **Hide acknowledged problems** and **Hide soft states** in the Alerts settings now work too. Both are off by
  default. With soft states hidden, Polly also waits for the last retry before notifying.

- **Acknowledge…** and **Schedule downtime…** in the context menu of a problem, a host or a check. On a Mac they
  work on all selected rows at once: one form for all of them, and with "host and all its services" each host is
  put in downtime once.

- **Verify TLS certificate** in the source form now works, on macOS and iOS: turn it off to monitor a server with
  a self-signed certificate. It is on by default.

### Fixed

- The problem counts in a source's line ("1 down", "3 warn") now leave out what the Alerts settings hide, such as
  hosts and services in downtime, so they agree with the overview. MCP `list_sources` and the public status
  count the same way.

### Removed

- The notification rules and quiet hours in the Alerts settings, the Team and Account settings, the
  **Notified** fact in the problem detail and the Icinga 2, Checkmk and Zabbix types: they were drawn but never
  worked.

## [0.5.0] - 2026-12-10

### Added

- On a Mac, rest the pointer on a problem, a host or check in **All**, or a source to see its details in a popover
  beside the panel, without clicking. Move onto the popover to use its buttons.
- Select several problems, hosts or checks (click, Command-click, Shift-click) and recheck them all at once with
  **Recheck N** below the list, or from the context menu.
- The context menu of a problem or check has a group of Copy items: **Copy name** (the host, or host/service),
  **Copy error message** (the full output) and **Copy full details** (state, source, times, fields, link and the
  output), to paste into a ticket or chat. With several rows selected on a Mac, they copy each row on a line of
  its own.

### Changed

- **Ignore host** in the context menu asks for confirmation first. With several rows selected on a Mac, it ignores
  all their hosts at once.
- On a Mac, a click on a problem or check now selects it; double-click to open its detail in the panel. A host in
  **All** opens with its arrow or a double-click.

## [0.4.0] - 2026-12-09

### Added

- **Recheck now** asks Nagios to run a check right away: in the problem detail, and in the context menu of a
  problem (right-click on a Mac, long press on iPhone). Polly refreshes the source a few seconds later.
- A filter bar on Mac and iPhone: **Problems** (the default), one chip per severity, and **All**, which lists every
  check of every Nagios server, also the ones that are fine, per host and with search. The bar stays when all is
  quiet. Polly only fetches all checks while All is chosen.
- Feeds can list the items that are fine in a new `okItems` list (see doc/feed-format.md), and **All** shows them
  per group next to the feed's problems; click one for its details. They never count as problems or notify. The
  WebHare portal's SLA ticket feed lists its OK tickets this way. Older Polly versions keep reading such a feed.

- Choose how often Polly checks each source in its settings: every 5 seconds, 15 seconds, 1 minute (the
  default), 5 minutes or 15 minutes. Each source is checked on its own schedule, so a slow one never holds up
  the others. The interval is shared with your other devices through iCloud.
- macOS: an MCP server, so AI assistants such as Claude Code can ask Polly which servers are down and read the
  checks of a host and their full output. Off by default: turn it on in Settings → MCP, which also shows the
  token and the command that adds Polly to Claude Code. It listens on this Mac only and can only read.
- "Did you know?" tips on the All quiet screen of the Mac panel and the iPhone and iPad Problems tab: a new
  tip every 5 seconds, in a different order at every start. Click one for its explanation, and use ← and → to
  read the others. About Polly (Mac) and Settings → Did You Know? (iPhone and iPad) list them all.

### Changed

- A feed item without a title is shown as "Untitled #<id>" instead of making the whole feed unreadable.
- The overview has no header any more: Polly's mood is a faint drawing in the corner behind the list, so there is
  more room for problems. On iPhone the "Problems" title and the sources button are gone as well; the Sources tab
  is right below.
- macOS: resize the menu bar panel by dragging anywhere along its bottom edge (height) or its bottom-right corner;
  the top no longer resizes it. Double-click that edge to fit the panel to its content again (this replaces the
  Fit button). The name Polly and its version in the bottom right corner of the panel link to Polly on
  GitHub.

## [0.3.0] - 2026-11-30

### Added

- Ignore a host from a problem row or choose it from the source’s host list in Settings → Ignored Hosts. Restore it there to see its problems and receive notifications again.
  Your ignored hosts now survive switching between development and release builds, including older builds that rewrite your settings.
- Feeds: a new source type that shows what a server lists as needing attention, such as SLA tickets, as
  problems next to Nagios and URLs. The JSON format is described in `doc/feed-format.md`.
- "Add to Polly" links (`polly-monitor://add?…`) let web applications open Polly's add form, filled in. See
  `doc/add-to-polly.md`.
- On a Mac, a feed can be a JSON file: choose it with **Browse…**. The source says when the file last changed,
  and counts as stale when it hasn't changed for 15 minutes (adjustable), in case whatever writes it stopped.
- Sources can authenticate with a custom header, such as `X-API-Key` or `Authorization: Bearer …`, instead of
  a username and password.
- Click a source in macOS Settings to see its live status, problems and check details. Source rows now show status or connection errors, with a separate edit button.

- A locally buildable Linux container and Docker Compose setup for the web dashboard, with private
  configuration, non-root operation, HTTPS proxy examples and documented upgrades/rollback. The web
  version is Nagios-only and read-only; native URL checks, commands and notifications remain in the apps.
- A standalone read-only Nagios web service for macOS and Linux, with viewer authentication, a status API,
  source freshness and coverage checks, and a separate configuration file.
- A Polly web dashboard with light/dark themes, the four animated mascot poses, accessible problem details,
  source status and reduced-motion support. TV pages rotate automatically, with manual controls and pauses
  for interaction. The dashboard recovers from connection failures and marks old or incomplete data clearly.
- Linux support for the shared Nagios monitoring core. URL monitoring and Keychain remain Apple-only.
- Edit a source: double-click it or use **Edit…** in its context menu on macOS; tap it on iPhone and iPad.
- Duplicate a source to add a similar one: **Duplicate…** in its context menu, or swipe right on iPhone and iPad.
- **Edit source…** on the "Polly can't reach" screen opens the form for that source.
- Click a source in the macOS menu bar panel to see when it was last refreshed and when it refreshes next, and
  to turn the Nagios server's own notifications on or off for everyone (after a confirmation).
- A source line says "notifications off" when its Nagios server sends no notifications at all.
- Sources follow you to your other Macs, iPhones and iPads through iCloud, with their passwords through iCloud
  Keychain. On by default; turn it off with **Sync sources with iCloud** in the settings. Pausing and
  notifications stay per device.
- Pause a source with **Check in Polly** in its detail in the menu bar panel (or **Pause** in its context menu).
  A paused source stays listed but isn't checked or counted, and the menu bar icon shows a pause sign with the
  number of paused sources. Pausing survives a restart.

### Changed

- The source switch in Settings now disables a source: it disappears from the menu bar panel and the Problems tab
  instead of showing as paused.
- The Nagios notification switch in a source's detail says more clearly that it affects every user of that Nagios.
- Local macOS Debug and Release builds can share a fixed signing identity through an optional local configuration, avoiding repeated Keychain prompts after ad-hoc rebuilds.
- Local macOS Debug builds are named **Polly DEV** and carry a yellow **DEV** ribbon on their app icon.
- The menu bar panel's footer no longer says when the sources were last checked; each source's detail does.

- Explain the ideas for shared on-call duties, escalation and billing in the macOS Team placeholder.
- The Nagios servers and URLs Polly watches are now called sources, so they can't be mistaken for the
  servers they monitor. `polly.yaml` lists them under `sources:`; an existing native-app file is converted at startup. The web service never rewrites its file.
- Polly on macOS is updated through TestFlight and the App Store; **Check for Updates…** is gone.
- A host that is down or unreachable is shown as one problem, "Host down" or "Host unreachable", instead of
  one for every service on it, with a "DOWN" or "UNREACHABLE" pill in its detail. Acknowledge and schedule
  downtime act on the host itself. Turn off "Hide services on hosts that are down" in the Alerts pane on macOS
  to list the services as well.
- The icon in front of a source now only turns red when Polly can't reach it. Critical, warning and
  unknown services and down hosts get a small icon next to their count in the source's status line instead.

- Open the macOS add-source form in a modal using Add above the source list.
- The source form asks for the URL before the name, and the example URL no longer looks filled in.

### Fixed

- Refresh immediately when returning to Polly on iPhone or iPad, and pause polling while inactive.
- Disable downtime presets when an edited start time does not match every possible server date format.
- A URL pasted with a username and password no longer keeps showing them in the URL field on macOS.
- **Add source** on macOS stayed disabled after entering a URL.

## [0.2.0] - 2026-11-15

### Added

- Read what's new from About Polly on macOS and Settings on iPhone and iPad, even when offline.
- Check for updates and install signed releases from within the macOS app.
- See the version and build number on both macOS and iOS.

### Fixed

- The displayed version now matches the version used to build the app.

## [0.1.0] - 2026-11-15

### Added

- Monitor Nagios servers and websites from the macOS menu bar, iPhone and iPad.
- Inspect problems, acknowledge them and schedule downtime, with presets and host-wide options.
- Receive optional notifications for new problems and recoveries.
