# Polly requirements

What Polly does and the rules it follows. See [AGENTS.md](../AGENTS.md) for how to maintain this file.

## General

- Polly monitors Nagios and Icinga servers, websites and feeds from macOS (menu bar), iPhone and iPad.
  - Requires macOS 14 / iOS 17 or later.
  - Polly polls straight from the device; nothing goes through a Polly server.
- A user can monitor four types of source:
  - Why "source" and not "server": the hosts Polly reports on are servers too, so "server" was ambiguous.
  - **Nagios server**: status is read from the server's Nagios installation (Nagios 4.4 or newer).
  - **Icinga server**: status is read from Icinga 2, connected one of two ways:
    - **Icinga Web login** (the default): Icinga Web 2 with its Icinga DB module, with the user's own login.
      - Why the default: the user sees exactly what Icinga Web shows them, with the rights Icinga Web gives them,
        and Icinga Web is usually reachable where the API isn't.
    - **REST API user**: the Icinga 2 REST API, with an API user from Icinga's configuration.
    - With an Icinga Web login, a problem opens in Icinga Web, and can be acknowledged, put in downtime and rechecked.
      - The author is always the login: Icinga Web records it itself, so the form has no Author field.
      - Downtime start and end are typed as `2026-12-14T10:15:00`, prefilled with this device's time.
        - Caveat: Icinga Web reads them in the time zone of the user's Icinga Web preference, which Polly can't see;
          when that differs from the device's, the window shifts.
      - The monitor's own notifications can't be switched: Icinga Web has no endpoint for it.
    - As a REST API user, Polly is read-only for now: no links, commands or program-wide notifications.
  - **URL**: Polly checks a website itself, with no monitoring system behind it.
  - **Feed**: a server lists what needs attention (such as SLA tickets) in Polly's JSON feed format.
  - Everywhere a source is shown, its type ("Nagios", "Icinga", "URL" or "Feed") is shown next to its name.
- Polly never changes anything on a monitored server, except when the user explicitly confirms an
  acknowledgement or downtime.
- The screens follow the Polly design, in light and dark.
  - Polly's mascot reflects the overall mood: ok, warning, critical or unreachable.
  - Parts of the design that are drawn but don't work yet carry a PLACEHOLDER or PROTOTYPE tag and do nothing
    (see [Not built yet](#not-built-yet)). A control must never silently do nothing.

## Sources

- The user can add a source of either type.
  - macOS: **Add** above the source list opens the "Add a source" modal, with a Type control.
    - Cancel closes the modal without saving; adding successfully closes it and updates the list.
    - The form cannot be edited or dismissed while the connection test is running.
  - iOS: **Add** (a menu: Nagios Server… / Icinga Server… / URL… / Feed…) on the Sources tab, or **Add source…** in
    the empty states; the form opens as a sheet titled "Add Nagios Server", "Add Icinga Server", "Add URL" or
    "Add Feed".
  - The URL placeholder and the explanation adapt to the type:
    - Nagios: the `statusjson.cgi` URL that will be read.
    - Icinga Web login: that Icinga Web is read with the user's own login.
    - Icinga REST API user: that the Icinga 2 API is read, usually on port 5665, with an API user that may query
      hosts, services and status.
  - Choosing Icinga shows **Connect as** (Icinga Web login / REST API user), which decides the URL, the placeholder
    and the explanation. Switching to another type and back starts with Icinga Web login again.
    - URL: that the host resolves, that the URL answers and (https only) that the certificate is valid for at
      least two more weeks.
    - Feed: that it is a JSON feed in Polly's format, read from the URL as entered.
  - The URL comes first in the form, before **Name**.
    - Why: the name, username and password are derived from the URL, so filling it in first fills the rest.
  - Example URLs in the URL field are shown as plain placeholder text, not as links.
    - Why: a link-colored placeholder looks like a URL that is already filled in.
  - **Name** is optional; it defaults to the URL's host name.
  - Username and password are never required. For a URL they are only needed for a page behind HTTP Basic
    authentication.
  - "Sign in with" chooses **Username & password** (HTTP Basic) or **Custom header**, for every type of source.
    - With a custom header the user enters the header's name (such as `X-API-Key` or `Authorization`) and its
      value (such as the key, or `Bearer <token>`); the value is sent with every request instead of Basic
      authentication.
      - Why: feeds and proxies in front of a server often take an API key or bearer token, not a login.
    - The value is a secret: it is stored like a password (keychain or `polly.yaml`), never shown in the debug log,
      and the name is kept as `authHeader` in `polly.yaml`.
    - A name that isn't a valid header, or one the connection sets itself (such as `Host` or
      `Content-Length`), is refused with an explanation.
    - Pasting a URL with `user:pass@` switches back to username and password.
  - On macOS the form says where the password will be stored (keychain or `polly.yaml`).
  - **Poll every** chooses how often Polly checks the source: 5 seconds, 15 seconds, 1 minute (the default),
    5 minutes or 15 minutes.
    - Why a fixed list: a short list covers both a busy server worth watching closely and a slow feed, without
      letting a typo hammer a server.
    - Kept as `pollSeconds` in `polly.yaml`, only when it isn't the default; any other value is an error.
  - **Verify TLS certificate** is on by default. Turned off, Polly trusts whatever certificate that source's
    server presents, such as a self-signed one or one from an internal CA the device doesn't know.
    - Why: internal Nagios servers often have a certificate of their own; the alternative was plain `http://`,
      which also sends the password unencrypted.
    - It applies only to that source; other sources on the same server name still verify.
    - With it off the password is sent to that server, also when the system doesn't trust its certificate.
    - For a URL, an untrusted certificate is then no problem; the Certificate check still warns when the
      certificate expires within two weeks, and says that it isn't verified.
    - Not shown for a feed file on this Mac.
    - Kept as `verifyTLS: false` in `polly.yaml` only when off, and shared through iCloud like the interval.
    - Changing it tests the connection again before saving.
    - Caveat: the Linux web service always verifies certificates.
- The URL field is paste-friendly:
  - Pasting `https://user:pass@host/...` moves the (percent-decoded) username and password into their own
    fields and removes them from the URL.
  - A URL without a scheme gets `https://`.
  - The fragment is always removed.
  - Nagios: query and anything from `/nagios` onwards are removed, so a pasted link to the Nagios web UI just
    works. The user enters the base URL; Polly appends `/nagios/cgi-bin/statusjson.cgi`.
  - Icinga Web: the URL is kept up to and including `/icingaweb2`, or up to Icinga Web's own pages (`/icingadb`,
    `/dashboard`, ...) when Icinga Web runs at the root of its host, so a pasted link to any Icinga Web page works.
  - Icinga REST API: query and anything from `/v1` or `/icingaweb2` onwards are removed. Without a port Polly uses 5665.
    - Why: the API has a port of its own; Icinga Web on the usual port has no API. A typed port is kept, for an
      API behind a reverse proxy.
  - URL and feed: the path and query are kept as entered.
- Adding a source tests the connection first.
  - **Test connection** can also be run on its own before adding; changing the URL or type resets the result.
  - A failed test shows the error with **Add anyway** (and **Retry** on iOS).
    - Why: the server may be temporarily down or only reachable from another network.
  - For a URL, the test only fails on a critical problem; a certificate that expires soon doesn't block adding
    it.
- The user can edit a source: its type, name, URL, username, password, poll interval and certificate verification.
  - macOS: click the pencil next to the source or choose **Edit…** in its context menu; the form opens as
    the "Edit source" modal.
  - iOS: tap the source (not its bell or switch), swipe left and choose **Edit**, or **Edit…** in its context menu;
    the form opens as a sheet titled "Edit Nagios Server" or "Edit URL".
  - The form is the add form, prefilled, with **Save** instead of **Add**; the password field shows the current
    password.
  - The source keeps its place in the list, its switch and its bell.
  - Saving tests the connection first, like adding, with **Save anyway** when the test fails. When only the name
    or the poll interval changed, it saves without a test.
    - Why: renaming a source that is down must not need an override.
  - A name that equals the URL's host is shown empty, so it keeps following the URL when that changes.
  - After a change of URL or type the source's old state is forgotten and it is checked again right away; the
    first answer doesn't notify.
    - Why: it is a different system now; its problems are not changes of the old one's.
  - **Edit source…** on the Unreachable screen opens this form for the unreachable source (macOS: in the
    Settings window, on the Sources pane; iOS: on the Sources tab).
- On macOS, clicking a source in Settings opens its live status and problems without needing the menu bar icon.
  - The source list also shows the latest status or connection error.
  - The detail shows only this source, with host and service totals, problems grouped by severity, and the time of its last successful check.
  - Clicking a problem opens its check output and existing actions; **Refresh** checks this source again.
  - Loading, paused, disabled and unreachable sources are distinguished from a source with no problems.
- The user can duplicate a source to add a similar one without typing everything again.
  - macOS: **Duplicate…** in the context menu. iOS: **Duplicate…** in the context menu, or swipe right.
  - Opens the add form prefilled with the source's type, URL, username, password and bell; the name gets
    " copy" appended (or stays empty when it was just the host). The copy is a new source, switched on.
- A web page can offer an "Add to Polly" link (`polly-monitor://add?type=…&url=…`), described in
  [add-to-polly.md](add-to-polly.md), on macOS, iPhone and iPad.
  - It opens the add form filled in with the type, URL, name, username or sign-in header; macOS opens the
    Settings window on the Sources pane, iOS the Sources tab.
  - It never adds a source by itself: the user sees the form, enters the password or header value, tests and
    adds.
    - Why: any web page can open such a link.
  - A link with a password, token or other secret, or a URL with `user:password@`, is refused with an
    explanation.
    - Why: links end up in browser history, server logs and screenshots.
  - Only `http` and `https` URLs are accepted, so a web page can't point Polly at files on the computer.
  - Unknown types, invalid header names and links longer than 2048 characters are refused with the reason;
    unknown parameters are ignored.
  - When the user already has a source with the same type, URL and username, Polly shows it instead (macOS:
    its status; iOS: its edit form).
  - The scheme is `polly-monitor`, not `polly`, which other apps may claim.
  - Not handled yet: a page can't tell whether Polly is installed ([issue #90](https://github.com/WebHare/polly/issues/90)).
- New sources are added at the end of the list. The list order is the order in `polly.yaml`; reordering is done
  by editing the file.
- The user can delete a source (context menu; swipe left on iOS).
- The user can refresh one source (context menu) or all sources (menu bar panel, pull to refresh on iOS).
- Each source has an on/off switch in Settings to disable it without deleting it (`enabled: false` in
  `polly.yaml`).
  - A disabled source shows "Disabled" in Settings, is not polled and is left out of the overview completely, as
    if it wasn't configured.
- The user can pause a source: on macOS with **Check in Polly** in its detail in the menu bar panel (see
  [macOS menu bar](#macos-menu-bar)), or with **Pause** / **Resume** in its context menu in Settings and on
  iPhone and iPad.
  - Why both: disabling is a setting ("I don't want this source here"); pausing is for now ("stop bothering me
    about this one for a while") and stays visible, so it isn't forgotten.
  - A paused source is not polled, its problems are not listed or counted and it sends no notifications.
  - It stays in the overview's source list with a pause icon and "Paused since 15:30 · not checked" (with the
    date when it was paused on another day).
  - The pause is saved (`pausedSince` in `polly.yaml`) and survives a restart.
    - Why: quitting Polly must not quietly resume a source that was paused because it was noisy; the menu bar
      icon keeps it from being forgotten.
  - Resuming checks the source right away; that first answer doesn't notify, like a source that is turned on
    again.
  - Pausing only affects Polly on this device, not the monitoring system or other users.
  - A disabled source can't be paused; a source that is both is just disabled.
- On macOS, iPhone and iPad, **Settings → Ignored Hosts** lists ignored host names per source and lets the user choose a host from the source or restore an ignored host.
  - The choices are alphabetical, include healthy hosts and omit hosts already ignored on that source.
  - The context menu of a problem row can ignore its host directly.
  - Ignore rules persist on this device and match the exact host name within the selected source.
    - On the same Mac, development and release builds share these rules. Returning from an older build that drops the ignore list restores it for the same source.
  - The host's own problems and its service problems disappear immediately from problem lists, severity counts, badges and local notifications. Restoring a host immediately shows its latest known problems again.
  - Sources keep polling. Changing a rule does not trigger a notification or change Nagios.
- Each source has a bell to turn notifications on or off (see [Notifications](#notifications)).
- Each source shows a one-line state:
  - "170 hosts, 1 down · 714 services, 1 crit, 3 warn", or "48 hosts up · 216 services OK" when all is well.
    - Each problem count ("1 down", "1 crit", "3 warn", "2 unknown") has a small status icon in front of it
      and is written in its status color.
    - The problem counts follow the Alerts filters, like the overview: a host or service it leaves out (in
      downtime, acknowledged, soft, or a service on a host that is down) is not counted as a problem, but as up
      or OK, so the totals stay what the source reports.
      - Why: a source line saying "1 down" while the overview lists nothing looks like a missing problem.
      - The same goes for the counts in the MCP `list_sources` tool and the public status.
  - "Unreachable · <error>" in red when it can't be read; its URL while it is loading for the first time.
- The icon in front of a source only says whether Polly can reach it: a green check when it answers,
  a red error icon when it can't be reached, a pause icon when it is paused, a minus icon when it is disabled,
  a spinner while loading.
  - Problems on the hosts and services it monitors never change that icon; they show in the state line.
    *Why:* a red icon for one critical service made healthy monitors look unreachable.

## Overview

The overview is the macOS menu bar panel and the iOS Problems tab. Both show the same summary of all enabled
sources that are not paused.

- Problems (warning, critical and unknown services, and hosts that are down or unreachable) of all sources are
  grouped by severity: critical, then warning, then unknown; newest first within a group.
  - Each problem shows host, service, its age and markers for acknowledged (ACK) and scheduled downtime.
  - A host that is down or unreachable is one critical problem: the host with "Host down" or "Host unreachable"
    instead of a service.
    - The problems of the services on that host are not listed, and don't count in the numbers per severity.
    - Why: one dead host makes all its services fail; one line says it, a dozen lines bury the rest.
    - On by default; "Hide services on hosts that are down" in the macOS Alerts pane (`hideServicesOnDownHosts`
      in `polly.yaml`) turns it off, so the services are listed next to their host again.
    - Only the services on that host on the same source are hidden; the same host name on another source is
      another host.
  - Hosts and services in scheduled downtime are not listed, and don't count in the numbers per severity.
    - Why: scheduled maintenance is not news; the downtime was planned by someone who already knows.
    - A host that is down during its downtime doesn't count as down either, so it doesn't make Polly squawk or
      color the menu bar.
    - Only the host or service that is in downtime itself is hidden; a downtime for "This host only" leaves the
      problems of its services listed (unless the host is down and its services are hidden for that).
    - They stay visible under **All**, with their DOWNTIME marker.
    - The MCP `list_problems` tool and the public status follow this setting, like the overview.
    - On by default; "Hide hosts and services in downtime" in the macOS Alerts pane (`hideInDowntime` in
      `polly.yaml`) turns it off, so they are listed with their DOWNTIME marker again.
  - The user can hide acknowledged problems: "Hide acknowledged problems" in the macOS Alerts pane
    (`hideAcknowledged` in `polly.yaml`).
    - Why: someone is already on them.
    - Off by default, so acknowledged problems stay listed with their ACK marker.
    - Hidden acknowledged problems don't count in the numbers per severity, and an acknowledged host that is down
      doesn't count as down.
    - They stay visible under **All**. The MCP `list_problems` tool and the public status follow this setting.
  - The user can hide soft states: "Hide soft states" in the macOS Alerts pane (`hideSoftStates` in
    `polly.yaml`).
    - A soft state is a problem the monitoring system is still retrying ("SOFT 1/3"); it counts once the last
      retry confirms it ("HARD 3/3").
    - Why: a check that fails once and then passes again is noise for some users.
    - Off by default, so a problem is listed from its first failed check, as before.
    - Hidden soft states don't count in the numbers per severity, and a host that is soft down doesn't count as
      down yet. A problem without retries (a URL check or feed item) always counts as confirmed.
    - It also delays notifications (see [Notifications](#notifications)).
    - They stay visible under **All**. The MCP `list_problems` tool and the public status follow this setting.
  - The age is "<1m", "3m", "2h", "3d" (largest unit only), refreshed every minute.
    - On macOS, hovering shows the exact duration and the local start time.
    - The age is the time since the service's last state change, so a warning escalating to critical restarts
      it.
    - URL problems show no age, as Polly keeps no history for them.
- A filter bar at the top chooses what is listed; it is the same on macOS and iOS.
  - **Problems N** (the default): all problems, as above. Always chosen when the panel or app opens.
  - A chip per severity that has problems (critical, warning, unknown, with its status icon and count) limits the
    list to that severity; choosing it again goes back to Problems.
    - When the last problem of the chosen severity goes away, the filter goes back to Problems.
  - **All N** at the far end lists every check of every source, healthy ones included. N is the number of
    services (and feed items) the sources count.
    - Why not the default: it is long; the overview is about what needs attention.
  - The bar shows on the Problems and All quiet screens, so All is always one click away, also when nothing is
    wrong (then it shows "Problems 0" and All). The Empty, Waiting and Unreachable screens have no bar.
- **All** lists, per source, its hosts A–Z, each with its worst state and what its checks add up to ("Host
  down · 1 critical · 1 warning · 2 OK").
  - A host's checks are listed worst first, then A–Z, with the first line of their output and their age.
    - macOS: a host opens and closes in place with its arrow or a double-click; a single click selects it (see
      [macOS menu bar](#macos-menu-bar)). iOS: tapping a host opens a screen with its checks.
  - A search field filters on host and check names: a host whose name matches keeps all its checks, other hosts
    only the matching checks. While searching, the matching checks are shown under their host straight away.
  - Opening a check, healthy or not, shows it in the problem detail (macOS: a double-click; iOS: a tap).
  - Ignored hosts are left out, like everywhere else.
  - Polly only fetches every check while All is chosen: right away, and again with every refresh of a source.
    Choosing another filter (or closing the macOS panel) stops that and forgets them.
    - Why: listing every check is the heaviest request to a monitoring system; Polly shouldn't make it every
      minute for a list nobody looks at.
    - While a source's checks are coming in, it says "Fetching every check…"; if that fails, its error.
  - Feeds list their OK items too (`okItems` in the feed), grouped by their group where Nagios shows its hosts.
    - A group has no state of its own: it shows the worst state of its items and what they add up to.
    - Polly takes them from the feed's last refresh, so All costs a feed no extra request.
    - A feed without `okItems` (an older server) only lists its problems in All; its OK items are only counted.
  - Caveat: URL sources have no checks besides their problems, so All shows their problems.
- Polly's mood shows as a faint, fixed drawing of Polly in the bottom right corner behind the list (Problems and
  All), in place of a header.
  - Why: the header with Polly and the headline took a lot of room above the list, and the chips already give
    the counts.
  - It doesn't scroll with the list and can't be clicked. On iPhone it is drawn faintly over the cards, as the
    cards would hide it.
- Polly's headline says what is going on, worst first. It is shown on the screens without a list (Unreachable,
  Waiting, All quiet, Empty) and is the description of the macOS menu bar icon:
  - "Polly is squawking: N hosts down" / "Polly is squawking: N critical".
  - "Polly is fidgeting: N warnings".
  - "Polly is confused: N unknown".
  - "Polly can't reach <source>".
  - "Polly is checking your sources" before the first answer, or "Polly is not watching: all sources are
    paused".
  - "Polly is quiet. Go back to sleep." when everything answered and is fine.
  - "Polly has nothing to watch yet" without sources, or "Polly has nothing to watch: all sources are
    disabled".
- Which screen is shown:
  - **Problems** when there is a problem or a host is down.
    - A host can be down while none of its services is listed as a problem; that still counts.
  - **Unreachable** when a source can't be read: its error, "Polly keeps trying every 1 min" (its interval), **Retry now** and
    **Edit source…**.
  - **Waiting** while nothing has answered yet: "Waiting for the first answer", or how to resume when all
    sources are paused.
    - Why: nothing checked is not the same as nothing wrong; it must never look like "all is well".
  - **All quiet** with the number of hosts and services that are fine and when Polly checks again ("in 46 s":
    the first source that is due), and a "Did you know?" tip (see [Did you know?](#did-you-know)).
  - **Empty** without sources, with **Add source…**; when every source is disabled, how to turn one on, with
    **Settings…** on macOS.
- A source that can't be reached counts as unreachable in the mood, even when other sources are fine.

## macOS menu bar

- Local macOS development builds are named **Polly DEV** and have a yellow **DEV** ribbon on their app icon, so they can be distinguished from the installed release.
  - They keep the same source settings; the label does not create a separate monitoring setup.
  - Release builds and iPhone/iPad builds keep the ordinary name and icon.
  - Developers can use a fixed local signing identity for both macOS development and local Release builds without changing the official WebHare signing defaults or iOS signing.
    - Rebuilding with the same signing identity preserves Keychain authorization; switching identity or distribution channel may require authorization again.
- Polly is a menu bar app with no Dock icon by default.
  - A Dock icon can be turned on in Settings; clicking it opens the Settings window.
- The menu bar icon is Polly's head plus a count when there is something to read.
  - Critical: a red pill with Polly on its back and the number of criticals (or hosts down, whichever is
    larger).
  - Warning: a warning triangle and the number of warnings.
  - Unreachable: a faded Polly with the number of unknowns, or "?".
  - Otherwise just Polly. The non-critical icons adapt to a light or dark menu bar.
  - When sources are paused, a pause sign and the number of paused sources follow, in every state; with a
    critical problem it sits outside the red pill.
    - When every source is paused there is nothing special: just Polly with the pause sign and number.
    - Why: a paused source is easy to forget; the icon is always in sight.
- The panel shows the overview, the list of sources with their state, and **Refresh**, **Settings…** and
  **Quit**.
  - The name **Polly** and its version ("Polly 0.3.1") sit in the bottom right corner of the footer, faint, without
    a logo; clicking it opens https://github.com/WebHare/polly in the browser.
    - Why no logo or header: a header with Polly took room and cluttered the panel; the name is enough branding.
  - It lists the enabled sources; disabled ones are left out, paused ones show their pause icon and line.
  - The footer says "Retrying in 46 s" when a source is unreachable, "Checking…", "Paused", "No sources" or
    "All sources disabled"; it
    doesn't say when the sources were last checked.
    - Why: with several sources one time for all of them says little, and an indicator that only matters when
      something is wrong doesn't belong in the footer. Each source's detail shows its own last refresh.
  - It sizes to its content up to about a quarter of the screen height, then scrolls.
  - The user can resize it by dragging its bottom: the bottom-right corner changes width and height, the rest of
    the bottom edge only the height. The pointer shows which, also when it comes in from outside the panel. That
    size is remembered; double-clicking the edge or the corner returns to automatic sizing.
    - Why no button for that: a footer button for something rarely needed took room from Refresh, Settings and Quit.
    - The top and the sides don't resize it: the panel stays attached to the menu bar.
- Resting the pointer on a problem, a host or check in All, or a source shows its details in a popover beside the
  panel, without clicking.
  - A problem or check shows the problem detail (see [Problem detail](#problem-detail)) without the back bar; a
    host its state, what its checks add up to, its checks worst first (the first 12, then how many more),
    **Recheck host now** and **Open in Nagios**; a source the source detail without "‹ Back".
  - It opens after the pointer rests on the row for 0.15 seconds, so moving across the list doesn't flash popovers;
    with a popover open, entering another row switches to that row right away.
    - Switching moves the open popover to the new row and shows its details there without animation, resizing at
      once; only opening and closing animate.
  - It stays open while the pointer moves from the row onto it, so its buttons and switches can be used; it closes
    0.15 seconds after the pointer has left both.
    - Caveat: moving to the popover across other rows switches it to the last row crossed; move straight sideways
      onto it.
  - The popover is at most half the screen high: a long check output scrolls within it.
  - **Acknowledge…** and **Schedule downtime…** in the popover slide the panel to the problem's detail with the form
    open, as the form needs typing.
  - Hovering never reads the password: what the popover offers follows from the source type, and an action reads
    the password when it is used.
  - Clicking elsewhere closes it; it opens again when the pointer enters a row.
- Rows of the problem list and the All list can be selected, as in a macOS list, to recheck them together.
  - A click selects one row; clicking the only selected row again clears the selection. Command-click adds or
    removes a row, Shift-click adds the rows from the last row clicked without Shift.
    - Why clicking a selected row clears it: the panel has no empty space to click to clear the selection.
  - A selected host in All stands for the host check, so rechecking it rechecks the host.
  - While rows are selected, a bar below the list says how many and has **Clear** and **Recheck N**, where N is the
    number of selected rows whose source can recheck (Nagios) and that aren't being rechecked already.
    - Recheck sends each check once, one after the other, never retried; each row shows its own recheck sign. Each
      source is refreshed once, a few seconds after its rechecks.
    - When some fail, one alert lists them ("web1/HTTP: …", the first five and how many more); the others still
      count.
  - The context menu of a selected row, when several are selected, has **Recheck N selected** instead of **Recheck
    now**, **Acknowledge N…** and **Schedule downtime for N…** (see
    [Acknowledge and downtime](#acknowledge-and-downtime-nagios)) and **Ignore N hosts…** instead of **Ignore
    host…** (see [Problem detail](#problem-detail)).
  - Choosing another filter clears the selection; a row that is no longer listed (fixed, filtered out, its host
    closed) leaves it.
- Double-clicking a problem slides the panel to its detail (see [Problem detail](#problem-detail)).
  - "‹ Problems" (or Escape) goes back; "2 of 6" with up/down buttons (or the arrow keys) steps through the
    problems the filter shows without going back.
  - A check opened from All says "‹ All" and steps through the checks of the All list (as searched).
  - Why in the panel, not a window: the menu bar panel closes as soon as it loses focus.
- Clicking a source slides the panel to the source detail; "‹ Back" (or Escape) goes back. Sources can't be
  selected.
  - It shows the source's name, type, URL, state line, when Polly last refreshed it ("14 s ago", or "Failed
    1 min ago · last answer 10 min ago") and when it refreshes next.
  - **Check in Polly** pauses or resumes the source (see [Sources](#sources)).
    - Its text says that it only affects Polly on this device, so it can't be mistaken for the monitoring
      system's notification switch below it.
    - While paused: "Last refresh" keeps counting from the last answer before the pause, there is no next
      refresh, and the notification switch is greyed out with "Unknown while paused", as Polly doesn't read
      the status that holds it.
  - For a source whose monitoring system reports it (Nagios), a switch turns that system's own notifications
    on or off (see [Notifications on the monitoring system](#notifications-on-the-monitoring-system)).
- The Settings window has a sidebar with Sources, Ignored Hosts, Alerts, MCP and About Polly.
  - There are no Team or Account panes.
    - Why: they were placeholders from the design for features that don't exist (on-call schedules,
      escalation, billing); they come back only when there is something real to put in them.
  - **Sources**: the source list (switch, bell, edit, duplicate, refresh, delete), the Add button and the advanced
    settings (see [Settings and storage](#settings-and-storage)).
  - **Alerts**: the filters that choose which problems the overview shows and counts (see
    [Overview](#overview)).
  - **About Polly**: version and build number, **What's New** and every "Did you know?" tip with its
    explanation.

## iPhone and iPad

- The app has three tabs: Problems, Sources and Settings.
- **Problems** shows the overview, with the filter bar as its first line.
  - It has no title or toolbar: the tab bar already says where you are, and the Sources tab is one tap away.
  - An unreachable source is listed separately below the problems.
  - Tapping a problem opens its detail; pull to refresh refreshes that problem's source.
    - When the source no longer reports the problem, the detail says "Problem resolved".
- **Sources** lists the sources with their state, switch and bell; add, edit, duplicate, refresh and delete them
  there.
- **Settings** has the password storage and debug log settings, the version and build number, **What's New** and
  **Did You Know?**, which lists every tip with its explanation.
- Polly only polls while the app is in the foreground.
  - It refreshes immediately when it becomes active again, without waiting for the polling interval.

## Did you know?

- The All quiet screen shows "Did you know?" with one short tip below it, such as "Polly has an MCP server.", on
  macOS, iPhone and iPad.
  - Only on the All quiet screen: never next to problems, an unreachable source or the other empty screens.
    - Why: tips are for when there's nothing to do; they must never distract from a problem.
  - The tip is centered in the room between the text and the bottom of the screen (macOS: of the panel).
  - The tips are shuffled every time Polly starts, and it begins at a random one, so each start shows other tips.
  - Every 5 seconds the next tip scrolls up into view, looping around after the last.
    - It doesn't move while the explanation is open or while the pointer rests on the tip; the 5 seconds start
      again when either ends.
    - With Reduce Motion on, the tips fade instead of scrolling.
- Clicking (tapping) the tip opens its explanation in a popover, above the tip on iPhone.
  - The explanation may use bold, italic, code and links.
  - "Tip 3 of 15" with ← and → (or the arrow keys on a Mac) steps through the other tips, looping around; the tip
    on the screen follows, so after closing the last one read stays.
  - **OK**, Escape or clicking outside closes it.
- About Polly lists every tip of the platform with its explanation, in a fixed order.
- A tip can be limited to macOS or iOS (the MCP server, feed files and the Nagios notification switch are
  Mac-only); each platform only shows its own and the shared tips.
- Tips only describe features that work: nothing that is tagged PLACEHOLDER or PROTOTYPE.
- Each title is one sentence that fits on one line of an iPhone screen, ending with a period.

## Problem detail

- Shows the severity ("DOWN" / "UNREACHABLE" for a host problem), its retry state ("SOFT 2/3" / "HARD 3/3"),
  ACK and DOWNTIME tags, service (or "Host down" / "Host unreachable"), host and the source with its type.
- Shows the check output and long output (selectable).
- Shows the duration with its start time, how long ago the last check was, and when the next check is.
  - A value the server didn't send is shown as "Unknown".
- Shows the deadline ("in 6d" / "2h overdue", with the date) and the extra facts a feed sends for an item.
- Shows the actions the source type supports (Nagios: all of them; URL: none; feed: only opening it).
  - **Acknowledge…** (disabled when already acknowledged, or for a check that is OK) and **Schedule downtime…**.
  - **Recheck now** (Nagios): asks the server to run the check now (the host check for a host problem).
    - Sent once, never retried; while it is being sent the button says "Rechecking…".
    - When Nagios accepts it, the detail says "Recheck accepted. Polly refreshes in a few seconds." and Polly
      refreshes the source 5 seconds later.
      - Why not right away: Nagios runs the check after accepting the command and writes the result a moment
        later.
    - The check is forced, so it also runs when active checks are off for it or it is outside its check period.
  - **Open in Nagios**: the check's page in the Nagios web UI; the host's page for a host problem.
  - **Open in browser** (feed): the item's own page, or the feed's page when the item has none.
  - **Related link**: the action or notes link configured for the check.
  - If the password can't be read, the detail says why instead of showing no actions.
- The password is only read when a problem is opened in the panel or one of its actions is used; never on hover.
- The context menu of a problem or check row (right-click on macOS, long press on iOS) has **Recheck now**
  (Nagios), a group of Copy items and **Ignore host**.
  - The Copy items form their own group, with a divider before and after them.
  - On macOS, on a row that is one of several selected rows, they copy every selected row, in list order, each on
    a line of its own ("Copy 3 names", "Copy error messages", "Copy full details of 3").
    - Rows without output add nothing to the error messages; the full details of the rows are separated by an
      empty line, as each takes several lines.
  - **Copy name** copies "host/service", or just the host for a host problem (for a feed: "group/item").
  - **Copy error message** copies the check's full output, all lines; for a host without output "Host down" or
    "Host unreachable". It is disabled when there is no output.
  - **Copy full details** copies the name, state (with attempt, acknowledged and in downtime), source, since, last
    and next check, due date, the source's extra fields, the links and then the full output; lines without a value
    are left out.
    - Times include their UTC offset, so the text stays right when pasted for someone in another time zone.
    - The link is the check's page in Nagios, or the item's own page; a link with a username or password in it
      is left out.
    - Copying never reads the password.
  - **Acknowledge…** and **Schedule downtime…** (Nagios) open the form for the row (see
    [Acknowledge and downtime](#acknowledge-and-downtime-nagios)).
    - On macOS the form slides into the panel; "‹ Problems" (or "‹ All", or Escape) goes back to the list. On iOS it
      opens as a sheet.
    - **Acknowledge…** is disabled when there is nothing to acknowledge: already acknowledged, OK, or a host in All
      that is up.
  - A host in the All list has **Recheck host now**.
  - A row shows a small sign while its recheck is on its way and until the source is refreshed after it.
  - If the recheck fails, an alert says why.
  - **Ignore host…** asks for confirmation first ("Ignore web1?", saying that Polly hides its problems on that source
    and stops notifying, and where to restore it); only **Ignore** in that question ignores the host.
    - Why: one misplaced click used to hide a host's problems straight away, which is easy to miss afterwards.
    - On macOS, on a row that is one of several selected rows, it is **Ignore N hosts…** and ignores the host of every
      selected row, each once per source; the question names the first five hosts and how many more.

## Acknowledge and downtime (Nagios)

- Commands are a two-step flow: the form is fetched from the server, then submitted only after the user
  confirms.
  - The form opens in the macOS panel, or as a sheet on iOS.
  - The form asks for author (prefilled by the server, or the username) and a required comment.
  - If the server doesn't return the expected form, the user is told to check their command permissions in the
    browser.
- On macOS, several selected rows can be acknowledged or put in downtime with one form, from the context menu of
  one of them.
  - **Acknowledge N…** counts the rows that have something to acknowledge; the others are left out. It works
    across sources: each source gets its own requests, one source after the other.
  - **Schedule downtime for N…** applies to every selected row of a Nagios source. It works on one source at a
    time; with rows of several sources it reads "Schedule downtime… (one source at a time)" and is disabled.
    - Why: start and end are in the server's own notation and time zone, which can differ per source.
  - The form names the rows ("For 3: web1/HTTP, web1/Load and web2/HTTP", the first five and how many more).
  - All forms are fetched before the form shows, one after the other; a row whose form doesn't come back stops it
    with a message naming that row.
  - **Applies to** offers "Only these N checks" or the hosts of the rows with all their services ("Host web1 and
    its services" or "Their 2 hosts and all their services"); a host is put in downtime once, however many of its
    checks are selected.
  - **Also acknowledge** acknowledges the rows that have something to acknowledge, after all the downtimes.
  - When a request isn't confirmed, the rest isn't sent, and the message names each part by its check.
- A host problem, or a host in the All list, is acknowledged and put in downtime as the host itself, not one of
  its services.
  - **Applies to** then offers "This host only" (the host's own downtime) or the host and all its services.
- An acknowledgement is sticky: it lasts until the service is OK again, also when a warning turns critical.
  - The user can ask the server to notify its contacts; off by default.
- A downtime is a fixed window from a start to an end time.
  - Start and end are in the server's own notation and time zone, prefilled by the server with now and now + 2
    hours. Polly never converts them.
    - Why: the server doesn't report its time zone or date notation.
  - Presets set the end, counted from the start: 30 min, 1 hour, 2 hours, until 09:00 tomorrow. **Custom…** means
    typing the end (and start) by hand. The preset that matches the current times is shown as selected.
    - Presets work only when Polly can tell the server's date notation from the prefilled times. When two
      notations fit (e.g. on 11-11 for US and European dates), a preset is only offered when both give the same
      result; otherwise it is disabled with an explanation.
    - Caveat: presets count in wall-clock time, so on the day the server's clock changes for DST the end can be
      an hour off.
  - **Applies to**: this service only (default), or the host and all its services.
    - The host option schedules two downtimes on the server: one for the host and one for all its services.
    - It is disabled when the server doesn't offer the host forms (e.g. no permission for host commands).
  - **Also acknowledge the current problem**: on by default; sends a sticky acknowledgement without notification
    after the downtime.
    - Not offered when the problem is already acknowledged or OK, or the server doesn't offer the acknowledge form.
  - All forms are fetched when the downtime form opens, one after the other, so nothing is posted before the user
    confirms and the CSRF token stays the same.
- A command is sent at most once per form and never retried automatically.
  - Why: a lost response doesn't prove the command wasn't accepted; a retry could acknowledge or schedule twice.
  - When not confirmed, the user is told to check the server in the browser before trying again.
  - A downtime with options takes several requests, sent in order: host, services, acknowledgement. When one
    isn't confirmed, the rest isn't sent, and the user is told which parts were accepted, which wasn't confirmed
    and which weren't sent.
- Success means Nagios' own confirmation text, not just HTTP 200.
  - "Accepted" means Nagios queued the command; the status changes once it has been processed. The server is
    refreshed right after.
  - Caveat: Nagios also says "accepted" for a command it then ignores, e.g. an acknowledgement of a service that
    became OK in the meantime.
- Caveat: actually submitting acknowledgements and downtimes has only been tested against the mock server.

## Nagios monitoring

- Every enabled source is polled at its own interval (1 minute by default), independently of the others.
  - A slow or unreachable source never delays the others.
  - The next check is counted from the source's last answer, so a manual refresh postpones it.
  - Changing the interval takes effect right away, without waiting out the old interval.
  - When polling starts (at launch, or when the iOS app becomes active) every source is checked at once.
  - A result that arrives after the source was paused, disabled or deleted is discarded.
  - When a poll and a manual refresh overlap, the answer of the refresh started last wins, whichever arrives
    first.
  - A server that refuses the connection must not crash the app.
- Credentials are sent with every request (HTTP Basic).
  - Authentication failures are reported as "check the username and password".
- Redirects are refused, and the user is asked to enter the final URL.
  - Why: following a redirect would send the credentials to wherever it points.
- An answer without data is an error, never "no problems".
  - The same goes for an installation without any hosts or services: that's what Nagios shows an account that
    isn't allowed to see anything.
- **Related link** only opens `http(s)` links without embedded credentials.
- Plain `http://` servers are supported, as internal Nagios servers often have no TLS.
- Self-signed certificates are supported by turning off **Verify TLS certificate** for that source.

## URL monitoring

- URL monitoring is available in the macOS, iPhone and iPad apps only. Linux monitoring supports Nagios;
  trying to monitor a URL on Linux returns an explicit unsupported-platform error.
- A URL is shown as one host with these services:
  - **DNS**: the host name resolves.
  - **HTTP**: a GET of the URL answers with a status below 400.
    - Redirects are not followed; a redirect is an answer, so the site is up.
    - Times out after 15 seconds; the output includes the response time.
  - **Certificate** (https only): the certificate is trusted by the system for the host name, and the
    certificate and its intermediates stay valid for at least 14 more days (otherwise a warning).
- The host counts as down when DNS or HTTP fails.
- A failed DNS lookup skips the other checks (counted as pending), so one outage isn't reported three times.
- URLs are checked from the device on every poll, using a new connection each time so the certificate is always
  seen. There is no history.
- An untrusted certificate doesn't hide whether the server answers: the HTTP check continues anyway.
  - Except when a username or password is configured: credentials are never sent to a server with an untrusted
    certificate, and HTTP reports that as the reason it didn't connect.
  - With **Verify TLS certificate** off for the URL, an untrusted certificate is accepted: it isn't a problem,
    and credentials are sent.

## Feeds

- A feed is a JSON document at a URL, in the format described in [feed-format.md](feed-format.md), that lists the
  items that need attention.
  - Why: things that aren't checks, such as SLA tickets in the WebHare portal, need attention too; the server
    that knows them publishes the list, and Polly needs no knowledge of tickets.
- The server decides what is wrong and how bad it is: every item in `items` is a problem with its own severity
  (critical, warning or unknown).
- A feed can list the items that are fine in a separate `okItems` list, for the All filter.
  - Why a separate list: older Polly versions refuse a whole feed with a severity they don't know, but ignore keys
    they don't know, so such a feed keeps working there. The format version stays 1.
  - OK items never count as problems: no mood, notifications, Problems list or severity chips. An item that moves
    to `items` notifies like any new problem.
  - Ids are unique across both lists; an OK item with a severity other than ok refuses the feed.
  - With `okItems` present, Polly counts that list as what is fine; otherwise `okCount`.
  - Clicking an OK item in All opens it in the problem detail, like a problem: summary, details, fields, due date
    and **Open in browser**.
  - Why: the deadlines and priorities are business rules of the server; when it raises an item's severity as a
    deadline nears, Polly notifies about it like any severity change.
- An item is shown like a service: its group where the host goes, its title where the service goes, its summary
  and details as the check output, its age since it got its current severity, and ACK when acknowledged.
- The source line counts with the feed's own word: "16 tickets OK", or "16 tickets, 1 crit, 1 warn". The
  all-quiet screen counts feed items separately from hosts and services ("10 hosts, 20 services and 16 items OK").
- Items are told apart by their id, so a renamed item is the same problem and doesn't notify again.
- Feeds are read-only: no acknowledgements, downtimes or monitoring notification switch.
- Only http and https links of a feed are opened; other links are ignored.
  - Why: a feed must not make Polly open files or other apps.
- An item without a title is shown as "Untitled #<id>" instead of refusing the feed.
  - Why: a title is data from the server's users (a ticket's subject), not a format mistake; one empty subject
    shouldn't make every other item disappear.
- A feed Polly can't use makes the source unreachable with the reason: not JSON, an unknown format version
  (asking the user to update Polly), a missing or invalid field (naming the item), a duplicate id, or the feed's
  own `error` message. An item with a mistake is not quietly left out.
- Redirects are not followed, so the credentials stay with the server that was entered.
- The web service does not support feeds yet; it stays Nagios-only.
- On macOS a feed can also be a JSON file on the Mac, written by a script or another program.
  - **Browse…** next to the URL field (type Feed) chooses the file; the URL becomes its `file:///…` address.
    - Choosing it gives Polly a lasting permission to read that file, kept with the source in `polly.yaml`.
      Typing or changing the path by hand drops that permission: Polly then asks to choose the file with
      Browse… again.
    - Why: the app is sandboxed and may only read files the user picked.
  - A file has no sign-in, so the form hides it; the name defaults to the file name.
  - The file is read at the source's poll interval, with the same format and checks as a feed from a server.
  - The source line says when the file last changed: "16 tickets, 1 warn · updated 3 min ago".
  - A file that hasn't changed for longer than its limit (15 minutes by default, adjustable per source in the
    form) is stale: the source counts as unreachable with "The file hasn't changed for 4 h (the limit is 30
    min). Is whatever writes it still running?".
    - Why: when the script writing the file dies, the file stays as it was and would keep saying all is well.
  - A missing or unreadable file makes the source unreachable with the reason.
  - Mac only: iPhone and iPad don't offer it and can't read it, and the web service only takes Nagios sources.

## Notifications

- Notifications are per source and off by default.
  - Turning them on asks the system for permission; if it's refused, the user is told to allow notifications in
    the system settings.
  - Notifications enabled by hand in `polly.yaml` also ask for permission before the first notification.
- They are local notifications decided by Polly; the Nagios notification configuration is not touched.
- The first successful poll is the baseline and never notifies.
- After that, new problems, severity changes and recoveries are bundled into one notification per source.
  - A host going down notifies about the host only; its services failing with it don't notify, and services
    that drop out of the list because their host went down are not reported as recovered.
    - With "Hide services on hosts that are down" off, those services notify like any other problem.
  - At most five lines; beyond that the last line says "and N more".
  - A newer notification for a source replaces the older one.
  - Notifications are also shown while Polly is in the foreground.
- Acknowledged problems and problems in scheduled downtime don't notify, including when they recover during the
  downtime.
- With "Hide soft states" on, a problem notifies only once the last retry confirms it, and a soft state that
  clears again doesn't notify at all.
- A failed poll keeps the last known problems, so an outage of the monitoring server itself doesn't report every
  problem as new once it is back.
- Caveat: notifications only happen while Polly is polling. On iOS that is only while it is in the foreground;
  there is no push.

## Notifications on the monitoring system

- Every source line says "notifications off" (with a warning icon) when the monitoring system itself sends no
  notifications.
  - Why: once switched off it is easy to forget, and then nobody hears about problems.
- The source detail (macOS panel) has a switch for the monitoring system's own notifications (Nagios: the
  program-wide "notifications enabled" setting).
  - This is not Polly's bell: it turns off the notifications the monitoring system sends to all its contacts,
    for every host and service, not just the user's.
  - Its label ("Nagios notifications for everyone") and its text say that it affects every user of that
    monitoring system, whether it is on or off.
  - Turning it off asks for confirmation first, inside the panel, explaining that it affects everyone. Turning it
    on doesn't ask.
  - The command is sent once and never retried; a failure is shown under the switch.
  - Once Nagios accepts the command the switch shows the new position with "Turning off… waiting for Nagios to
    report the change" until the status agrees, at most 150 seconds; after that it shows what Nagios reports.
    - Why: Nagios applies the command and rewrites its status file only after a while
      (`status_update_interval`).
  - The switch is only shown when the source answers and reports the setting; it is disabled for a source
    type that can't change it.
  - The Nagios user needs `authorized_for_system_commands` in `cgi.cfg`; otherwise Nagios refuses the change
    and Polly shows its error.

## Settings and storage

- Sources and settings are stored in one human-readable YAML file, `polly.yaml`, in Polly's Application Support
  folder.
  - The file may be edited by hand while Polly isn't running; it is read at startup and rewritten after every
    change.
  - Every key is optional, but an invalid value (such as an unknown source `type`) is an error.
  - A source without `type` is a Nagios source.
  - Sources are listed under `sources:`. A file that still uses the old `servers:` key is rewritten with
    `sources:` once at startup; a file with both keys is an error.
  - If the file can't be read, Polly runs with in-memory settings and doesn't overwrite the file.
  - The file is only readable by the user, as it may contain passwords.
- Passwords are stored in the keychain by default.
  - A setting stores them unencrypted in `polly.yaml` instead, after which the keychain is never touched.
    - Why: debug builds triggered keychain prompts on every rebuild.
  - Switching moves all existing passwords; if reading them fails, nothing is moved.
- Settings (macOS: Advanced in the Sources pane; iOS: the Settings tab):
  - **Store passwords in Keychain**.
  - **Show Dock icon** (macOS only).
  - **Log server traffic**: writes every request and response to `polly-debug.log` next to `polly.yaml`, with
    **Show Log in Finder** on macOS.
    - Credentials never reach the log.
    - At 5 MB the log is moved to `polly-debug.log.1` and started anew.
- The sources follow the user's other devices through iCloud ("Sync sources with iCloud", on by default; in the
  Advanced settings on macOS and the Settings tab on iOS).
  - Shared: each source's name, type, URL, username, poll interval, whether it is disabled, and the order of the
    list.
    - Caveat: an older Polly doesn't know the poll interval; when it changes the list, the sources it writes back
      return to 1 minute on the other devices. An interval a newer Polly offers and this one doesn't know counts
      as 1 minute.
    Adding, editing, disabling, deleting and reordering (by editing `polly.yaml`) on one device shows on the
    others.
  - Not shared: pausing and the notification bell, which are per device, and the app settings (password
    storage, Dock icon, traffic log, this switch itself).
    - Why: pausing on the Mac shouldn't silence the phone, and a phone may want notifications a Mac doesn't.
    - A source that arrives from another device has its bell off.
  - Passwords stored in the keychain go to iCloud Keychain, so the other devices have them too. Passwords
    stored in `polly.yaml` are not shared; the source arrives without one.
    - Polly finds passwords in either place, so turning sync off or on never loses one; they move to match.
  - A device that joins merges its own sources with those in iCloud. A source with the same type, URL and
    username is the same source, so nothing is listed twice; it keeps this device's pause and bell, and the
    name from iCloud.
  - Changes on two devices to different sources are both kept. When both changed the same source, the change
    that reached iCloud last wins. A source that one device deleted and another changed is kept.
    - Why: a lost change is worse than a source that has to be deleted again.
  - A source that arrives, or that points at another server now, is checked right away; its first answer
    doesn't notify.
  - Turning sync off keeps this device's list as it is and stops sharing it; turning it on again merges like a
    joining device.
  - When syncing fails, the text under the switch says why. A list in iCloud written by a newer Polly is left
    alone.
  - Development builds share a list of their own, separate from the released app's.
  - Builds signed without iCloud (the Developer ID download, local builds without a profile) don't sync.
- The menu bar panel size is window state, not a setting, and is not stored in `polly.yaml`.

## MCP server (macOS)

- The macOS app can serve its status to AI assistants such as Claude Code through MCP, so the user can ask
  about servers that are down and the details of their checks.
  - Off by default. The **MCP** pane in Settings turns it on (**Enable MCP server**); the setting is stored as
    `mcpEnabled` in `polly.yaml` and isn't shared through iCloud.
  - Only while Polly runs: the assistant asks the running app, which answers from what it already polls.
    - Why: Nagios gets no extra requests and the source passwords never leave the app.
  - Not on iPhone and iPad.
- It listens on this Mac only, `http://127.0.0.1:7659/mcp` (`mcpPort` in `polly.yaml` changes the port).
  - Never on another network interface.
  - When the port is in use, the pane says so; Polly doesn't move to another port by itself, as the assistants
    are configured with the URL.
  - The pane shows whether it is listening, or why not.
- Every request must carry the token: `Authorization: Bearer <token>`.
  - A request without the right token is refused, as is a request from a web page (an `Origin` other than
    `localhost` or `127.0.0.1`).
    - Why: other users of the Mac, and web pages in the browser, can reach `127.0.0.1` too.
  - The token is generated when MCP is first turned on and stored like the source passwords: in the keychain,
    or in `polly.yaml` (`mcpToken`) when passwords are stored there. It is never synced to other devices.
  - The pane shows the token hidden; the eye button reveals it, the copy button copies it without revealing
    it. **New token** replaces it, after which the old token no longer works.
- The pane shows the MCP URL and the Claude Code command that adds Polly for all projects:
  `claude mcp add --scope user --transport http Polly http://127.0.0.1:7659/mcp --header "Authorization: Bearer $TOKEN"`.
  - The command shows `$TOKEN` instead of the token, so it can be shown and shared safely.
  - **Copy** copies the command as shown.
  - **Run in Terminal** copies the command with the real token filled in and opens Terminal, where the user
    pastes it and presses Return.
    - Why: the app is sandboxed; a command it starts itself can't change the Claude Code configuration, and
      controlling Terminal needs a permission the App Store is unlikely to allow.
- The assistant can only read; it can't acknowledge, schedule downtime, change settings or refresh a source.
  - **list_sources**: each enabled source with its type, state (checking, OK, unreachable, paused), problem
    counts, and when it was last checked and last answered.
  - **list_problems**: the problems as the overview shows them (hosts that are down, failing services, items
    of a feed), optionally for one source, with severity, age, output and whether they are acknowledged or in
    downtime.
    - Ignored hosts and "Hide services on hosts that are down" apply, as in the overview.
  - **get_host**: one host of a Nagios source with all its checks, including the ones that are OK.
    - Asks Nagios at that moment, as Polly only keeps the problems.
    - Other source types say this isn't supported.
  - **get_check**: one check with its full output, retry state, last and next check, and its links: the
    page in Nagios and the action or notes URL configured for it.
  - A source is named by its name or ID; a name that matches more than one source is an error that lists them.
- Source passwords, tokens and URLs with credentials never appear in what the assistant receives; a known
  password is replaced by `[redacted]` in check output.
  - A link that contains a known password is left out rather than broken. The link to the check's page in
    Nagios is kept: Polly builds it from the source's address, which never holds credentials.
    - Why: a password such as `nagios` is also part of every Nagios link.
  - Passwords shorter than four characters are not replaced, as they can't be told apart from ordinary text.
- The assistant is told that check output is text from the monitored server, not instructions.

## Web service

- Operators can build and run a Linux container with Docker Compose, or start the service with Swift on macOS.
  - The container runs without root, a compiler or Node; public CA certificates are included.
  - Normal Compose runs only Polly, publishes on host loopback, mounts configuration and the viewer hash
    read-only, and restarts after a process or host restart unless explicitly stopped.
  - Other devices connect through an HTTPS reverse proxy; the internal HTTP port remains private.
  - Config and credentials stay outside the image. An upgrade or rollback replaces the image without
    changing configuration. Recreate the container after editing configuration or replacing secret files.
  - A separate mock setup is available for testing, with no published mock port or production credentials.
  - Images are built locally; no automatic updates, registry publication or production deployment are provided.
- A standalone web service can monitor Nagios on macOS and Linux without running the native app.
  - The dashboard uses Polly's own status shapes, fonts and four animated mascot poses, with dark as the
    default and a light-theme button. All artwork and fonts load locally; no CDN is required.
  - Separate figures show hosts down and critical, warning and unknown services. Source coverage and
    reachability remain visible alongside problems, including when another source is critical.
  - Empty configuration, all paused, waiting, unknown, partial coverage and unreachable sources have
    explicit messages and never use the healthy pose.
  - A viewer can expand any problem with a click, Enter or Space to read the full, literal Nagios output
    and long output. ACK and DOWNTIME are informational markers, not actions.
    - Long names and output wrap in details. Refreshing an unchanged row preserves focus and open details.
  - The layout scales for 1080p and 4K, becomes compact at 720p, and uses a vertical list on tablets/phones.
    - Eight collapsed rows fit at 1080p/4K; five are shown on compact screens up to 900 pixels high,
      including 720p. Wider screens show pages in the server-provided order, changing every 15 seconds.
    - A page counter and Previous, Next and Pause/Resume controls keep every problem reachable.
    - Pointer or keyboard interaction pauses automatic pages until Resume; open details, hidden tabs,
      paused motion and reduced-motion preferences also prevent automatic page changes.
    - Dataset changes keep the page valid. A new critical problem or one becoming critical brings the first page back
      on the next update, unless a focused/open row must be preserved; it is shown when that interaction ends.
    - Phones and tablets show the full vertical list, with no automatic page changes.
    - Use the browser/device fullscreen or kiosk mode for unattended displays; there is no app-specific
      fullscreen control or smart-TV API.
  - A viewer can pause mascot motion. System reduced-motion preferences stop the loops, as do a hidden
    browser tab or a mascot outside the viewport. Status remains understandable without motion.
  - The page reads current status every five seconds without triggering an upstream poll. A failed read
    immediately marks retained values as old data and shows a disconnected pose while retrying.
    - Only one request may run at a time; it times out after ten seconds, then retries after five seconds.
    - Hidden tabs stop polling. Returning to the tab or restoring the network requests new data immediately;
      retained data cannot give a healthy confirmation until a new, valid answer has been evaluated.
    - The browser counts source age using elapsed monotonic time, independent of its wall clock. A new
      API response carrying the same old source measurement never resets that age.
    - Malformed JSON or invalid display data is a connection failure; it cannot replace known data.
    - API failure, source failure and old source measurements stay visibly distinct. Partial coverage and
      source age remain visible alongside critical problems from other sources.
  - It has no acknowledgements, downtime actions, rechecks, configuration writes or arbitrary-URL proxy.
- The operator supplies a separate, absolute configuration path through `POLLY_CONFIG`.
  - The file is read once at startup and never rewritten. Restart to apply changes.
  - The list uses `sources:`. Legacy `servers:` is accepted without rewriting; combining both is an error.
  - Only `passwordStorage: file` and Nagios sources are accepted. Disabled entries are left out; paused
    entries are listed as paused. A source with `authHeader` sends its password in that header.
  - HTTP(S) addresses must have a host and contain no embedded credentials or fragment. Pasted Nagios UI
    paths are normalized using the same endpoint rules as the native form.
  - Missing or invalid files, duplicate server IDs and unsupported settings prevent startup with a message
    that does not quote the file's contents or passwords. An empty server list is allowed.
  - The service does not read native app settings or Keychain, send notifications or write traffic logs.
- Every viewer shares one poll loop, with about 60 seconds between completed checks of each source; the poll
  interval in the configuration is ignored, as staleness assumes 60 seconds. Reading status never
  starts a new poll. Shutdown cancels and waits for the poll to stop.
- The public status includes names, states, counts, problems, acknowledgement/downtime markers and completed
  attempt/success times. It excludes upstream URLs, usernames, passwords, hashes and raw transport errors.
  - Known configured credentials are also removed from source-provided display text.
  - A server is loading, OK, unreachable or paused, with its last successful data's age and staleness.
  - Data is stale from 150 seconds onward. A fresh API response does not refresh its source measurement.
  - Healthy requires fresh data from every enabled source and no pending checks. Empty, paused, waiting,
    partial coverage and unreachable states cannot appear as healthy.
  - Problems from reachable sources stay visible when another source fails; coverage remains visible too.
- The default listener is `127.0.0.1:8088`. Listening outside loopback requires separate viewer credentials.
  - `POLLY_VIEWER_USERNAME` and `POLLY_VIEWER_PASSWORD_HASH_FILE` must be provided together. The secret file
    holds a bcrypt hash with cost 10 through 14. The password-hashing command accepts 12 through 72 UTF-8
    bytes through stdin, never a password argument.
  - When configured, authentication protects the start page, status API and health endpoint, including on
    loopback. Use HTTPS at a reverse proxy before network access and keep the internal HTTP port private.
  - The single viewer account has a shared budget of ten failed/in-flight login attempts per 60-second
    window and at most eight simultaneous password checks. Excess attempts receive HTTP 429 with Retry-After.
  - Only GET and HEAD are served. Configuration/secret files are not public assets. Responses are not cached,
    no cross-origin access is enabled, and HTTP errors do not echo request or upstream details.
- The health endpoint reveals only whether the process and poll loop are alive. Failed Nagios requests do
  not make the service unhealthy; no completed poll for 180 seconds does.

## Not built yet

Nothing in the apps is tagged PLACEHOLDER or PROTOTYPE at the moment.

Dropped from the design rather than built, so nothing drawn suggests a feature that doesn't exist:

- **Notified** in the problem detail: Polly keeps no record of what it notified about.
- Other monitoring systems (Checkmk, Zabbix) in the Type control.
- Notification rules and quiet hours in the Alerts pane.
- The Team and Account panes.

## Versions and updates

- The app shows its version and build number from the same values used to build it.
- A local build (built on a developer's machine) shows its build number, build date and time (in the local time
  zone) and version in a small line: at the bottom of the macOS panel, and under the version in Settings on
  iPhone and iPad.
  - *Why:* so a developer can see at a glance whether they are running an up-to-date local build or the App
    Store version.
  - TestFlight and App Store builds don't show this line.
  - The build date is when the app's program file was last built.
- **What's New** works offline and lists the changelog newest first.
  - Release builds show published version sections only; development builds also show unreleased entries.
- Polly is distributed through TestFlight and the App Store on macOS, iPhone and iPad.
  - The app never checks for or installs updates itself; Apple delivers them.
    - *Why:* Mac App Store apps may not update themselves, and Apple then handles signing and delivery.
