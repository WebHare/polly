# Icinga, as Polly understands it

How Polly talks to Icinga 2. A source connects one of two ways: through **Icinga Web 2** and its Icinga DB module
with the user's own login (`type: icinga`), or through the **Icinga 2 REST API** as an API user (`type: icinga-api`).
This document records which parts of each Polly uses, and what their documentation leaves out.

When a real server turns out to behave differently from this document, update the mock first, then the client
(see "Changing the mock" in [DEVELOPERS.md](../DEVELOPERS.md)), and then this document.

# Icinga Web (icingadb-web)

Sources:

1. **The icingadb-web source**, tag `v1.5.2` (`15edb53e`); get it with
   `git clone https://github.com/Icinga/icingadb-web.git` into a directory of its own. Mainly
   `library/Icingadb/Web/Controller.php`, `library/Icingadb/Data/JsonResultSetUtils.php`, `library/Icingadb/Model/`
   and `doc/09-Automation.md`. Icinga Web 2 itself and the ipl libraries were not checked; what comes from them is
   marked below.
2. **icinga.webhare.net** (Icinga 2.16, Icinga DB 1.6, Icinga Web 2.14, icingadb-web 1.5): Apache Basic
   authentication in front, with Icinga Web roles that limit what each login sees.
3. **The mock server**, [mock/nagios-mock.mjs](../mock/nagios-mock.mjs), under `/icingaweb2`.

> **Reading verified against icinga.webhare.net** on 14 December 2026: the connection test, the problems and the counts
> (150 hosts, 573 services) of a real login, and the details of one host with all its services (MCP `get_host`).
> The All list, errors and the edge cases (pending, unreachable, a broken body) come from the icingadb-web source and
> the mock only.

## Address and login (Icinga Web)

- The URL is Icinga Web's own address, such as `https://icinga.example.com/icingaweb2`; Polly appends
  `icingadb/<page>`.
- **HTTP Basic** with the user's own login, checked by the web server in front of Icinga Web. Icinga Web's own
  login form (a session cookie) is not supported: an unauthenticated request is then redirected to
  `authentication/login`, which Polly reports as a redirect.
- Icinga Web keeps a user's rights in its PHP session until that ends, so a change of role can take a while.

## Requests (Icinga Web)

| What | Request |
|---|---|
| Connection test | `GET icingadb/tactical` |
| Status | in parallel: `icingadb/tactical`, `icingadb/hosts?host.state.is_problem=y`, `icingadb/services?service.state.is_problem=y` |
| Host choices (ignored hosts) | `icingadb/hosts?columns=host.name` |
| One host (MCP `get_host`) | `icingadb/hosts?host.name=<name>`, then `icingadb/services?host.name=<name>` |
| All checks | `icingadb/hosts`, then `icingadb/services` |

- **JSON only with exactly `Accept: application/json`** (or `format=json`); Icinga Web compares the whole header
  [Icinga Web 2, not checked]. Without it, the answer is the HTML page.
- **Every query parameter is a filter**, except `format`, `limit`, `page`, `sort`, `columns` and `view`. So Polly
  adds nothing else (no cache-buster). Filter values are percent-encoded strictly, as `&`, `|`, `!` and
  parentheses are filter syntax.
- **No paging without `limit`:** the JSON answer has every row, streamed in batches of 1000.
- `columns` limits the answer to those fields, unless it equals the page's default (`host.name,host.state.output`).
- The detail pages (`icingadb/host`, `icingadb/service`) don't answer JSON (400).

## Answers (Icinga Web)

- A bare JSON array of rows, without a total. Each row has its object's columns and a nested `state`; a service row
  also nests its `host` (with its own `state`). Relations without values are left out.
- `name` is what links and filters use; `display_name` is the label. Polly uses `name`.
- `max_check_attempts` is on the object, `check_attempt` in `state`.
- `state.soft_state`: host 0 UP, 1 DOWN; service 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN; **99 for a check that
  never ran** (pending). There is no UNREACHABLE state: `is_reachable` false is.
- `state_type` is `"hard"` or `"soft"`. Flags (`is_problem`, `is_acknowledged`, `in_downtime`, `is_reachable`) are
  true/false; a few columns that aren't converted are `"y"`/`"n"`.
- Times are ISO 8601 strings in UTC with milliseconds (`2026-12-14T09:31:05.123+00:00`); `last_update` is the last
  check and is null for a pending check. `long_output` and `output` may be null.
- Icinga DB knows *whether* a check is in downtime, not in how many; Polly shows it as one.
- **`icingadb/tactical`** is two rows (a UNION): one with the `hosts_*` counts and the `services_*` columns null, one
  the other way round. The counts are SQL `SUM()`s and may come as strings (`"3"`). Down hosts are split into
  `hosts_down_handled` and `hosts_down_unhandled`, which include unreachable hosts, so Polly takes down and
  unreachable from the hosts it fetched.
- **Errors:** 401 from the web server for a wrong login; `{"status": "error", "message": "..."}` with 403, 404 or
  400 from Icinga Web [Icinga Web 2, not checked].
- **A status of 200 doesn't mean the body is complete.** Icinga Web sends the status, the headers and `[` before it
  reads the rows, so a failure (such as a filter on a column that doesn't exist) shows as a body that isn't valid
  JSON. Polly treats that as an error.

## Commands (Icinga Web)

`doc/09-Automation.md` and `library/Icingadb/Common/CommandActions.php`.

| What | Request |
|---|---|
| Acknowledge | `POST icingadb/service/acknowledge?name=<service>&host.name=<host>`, or `icingadb/host/acknowledge?name=<host>` |
| Downtime | `POST icingadb/service/schedule-downtime?...` or `icingadb/host/schedule-downtime?name=<host>` |
| Recheck | `POST icingadb/service/check-now?...` or `icingadb/host/check-now?name=<host>` (no fields; forced, now) |

- Fields go in the body as `multipart/form-data`; flags are `y`/`n`. No CSRF token is needed for API requests.
- **Acknowledge:** `comment` (required), `notify`, `sticky`, `persistent`, `expire`. Polly sends all of them, as a
  missing one keeps the form's default. With Icinga Notifications installed, `notify`, `sticky` and `expire` don't
  exist and the acknowledgement is sticky.
- **Downtime:** `comment`, `start` and `end` as `Y-m-d\TH:i:s` in the user's time zone preference, `flexible`
  (Polly: `n`), `child_options` (Polly: `0`, ignore), and for a host `all_services`, which covers the host's
  services in the same request.
- The list routes (`icingadb/services/acknowledge?<filter>`) also exist, but target every object their filter
  matches, all of them without a filter; Polly uses the single-object routes.
- **Answers:** 200 `{"status": "success", "data": [{"type": "success", "message": "..."}]}`. When Icinga itself
  refuses the command, Icinga Web still answers 200 and `"success"`, with `{"type": "error"}` instead
  (`CommandForm.php`), so Polly only counts a `"success"` item as success. 422
  `{"status": "fail", "data": {"<field>": ["..."]}}` for a form error; 403 without the permission
  (`icingadb/command/...`); 404 for an object that doesn't exist; 405 for anything but POST.
- Not verified against icinga.webhare.net yet; only against the source and the mock.

## Where the mock differs (Icinga Web)

- It knows only the filters Polly sends: `column=value` on a host or service column, or on the service's host,
  with `y`/`n` for flags. `sort`, `limit` and `page` are ignored.
- What it sends for a filter on an unknown column (a broken body after `[`) is what the source suggests, not
  something seen on a real server.

# The Icinga 2 REST API

Sources:

1. **The Icinga 2 source** (`lib/remote/*handler.cpp`, `lib/remote/filterutility.cpp`, `lib/icinga/cib.cpp`,
   `lib/icinga/*.ti`). This document was checked against `master` of 9 December 2026 (`d377baf`); get it with
   `git clone https://github.com/Icinga/icinga2.git` into a directory of its own.
2. **The mock server**, [mock/nagios-mock.mjs](../mock/nagios-mock.mjs), which serves the same hosts and services
   under `/v1` as it does through its Nagios CGIs.

> **Not verified against a real server yet.** Everything here comes from the source and the mock. icinga.webhare.net
> is the server to check it against; its API port was not reachable from the development Mac when this was written.

## Address and login (REST API)

- The API listens on its own port, **5665** by default, separately from Icinga Web 2. Polly adds `:5665` when the
  user types no port, and cuts a pasted link back at `/v1` or `/icingaweb2`. A path before `/v1` stays, for an API
  behind a reverse proxy.
- **HTTP Basic** with an `ApiUser` from the Icinga configuration (`api-users.conf`), not an Icinga Web login. The
  user needs `objects/query/Host`, `objects/query/Service` and `status/query`. Client certificates are not
  supported.
- The API's certificate is issued by Icinga's own CA, so most servers need **Verify TLS certificate** turned off,
  or the CA trusted on the device.

## Requests (REST API)

| What | Request |
|---|---|
| Connection test | `GET /v1/status/IcingaApplication` |
| Status | in parallel: `GET /v1/status/CIB`, hosts with `host.state != 0`, services with `service.state != 0`, and `GET /v1/status/IcingaApplication` for program-wide notifications |
| Host choices (ignored hosts) | hosts, attribute `name` only |
| One host (MCP `get_host`) | the host with `host.name == name`, then its services with `service.host_name == name` |
| All checks | every host, then every service |

Object queries are `POST /v1/objects/hosts` or `/v1/objects/services` with `X-HTTP-Method-Override: GET` and a JSON
body `{"attrs": [...], "filter": "...", "filter_vars": {...}}`. Only a body can carry `filter_vars`, so a host name is
passed as a variable and never becomes part of the filter text.

Attributes asked for: `name`, `host_name` (services only), `state`, `state_type`, `last_reachable`,
`last_state_change`, `last_check`, `next_check`, `check_attempt`, `max_check_attempts`, `acknowledgement`,
`downtime_depth` and `last_check_result`.

## Answers (REST API)

- Success: `{"results": [{"name": "web1!HTTP", "type": "Service", "attrs": {...}, "joins": {}, "meta": {}}]}`. A filter
  that matches nothing answers 200 with an empty `results`.
- Errors: `{"error": 403, "status": "..."}` with the same HTTP status. 401 means a wrong login; 403 a missing
  permission (`MissingPermissionError`).
- **A filter Icinga can't evaluate answers 404 "No objects found."**, not 400 (`objectqueryhandler.cpp`).
- **An attribute the type doesn't have fails per object**: that object comes back as
  `{"type": "Host", "name": "web1", "code": 400, "status": "Invalid field specified: host_name"}` without `attrs`,
  in an answer that is otherwise 200. Polly treats such an object as an error for the whole answer, and never asks a
  host for `host_name`.
- Every number is a JSON double (`2.0`). Times are seconds since the epoch, with fractions; 0 or -1 mean never.

## States (REST API)

- Host `state`: 0 UP, 1 DOWN. There is no UNREACHABLE state: a host whose parent is down is DOWN with
  `last_reachable` false, and Polly shows it as unreachable.
- Service `state`: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN.
- **A check that never ran still has a state**: UNKNOWN for a service (`state_raw` defaults to `ServiceUnknown` in
  `checkable.ti`), DOWN for a host. Only `last_check_result` being null shows that it is pending, so Polly drops
  those from the problems.
- `acknowledgement`: 0 none, 1 normal, 2 sticky. `downtime_depth`: the number of downtimes in effect.
  `state_type`: 0 soft, 1 hard.
- The output is one string, `last_check_result.output`, with real newlines. Polly shows the first line as the output
  and the rest as the long output.

## Counts (`/v1/status/CIB`)

`CIB::CalculateHostStats` and `CalculateServiceStats` don't count each object once:

- `num_hosts_up` and `num_hosts_down` only count reachable hosts; an unreachable host only counts in
  `num_hosts_unreachable`. `num_hosts_pending` overlaps: a host that never ran also counts as down.
- `num_services_unknown` includes the services that never ran, which `num_services_pending` counts again.
  `num_services_unreachable` overlaps with the states.

So Polly takes up and pending hosts from the CIB, down and unreachable hosts from the host problems it fetched, and
subtracts the pending services from the unknown ones. The CIB counts every object, whatever the API user may see.

## Where the mock differs (REST API)

- It understands only the filters Polly sends: clauses joined with `&&`, each `host.<attr>` or `service.<attr>` with
  `==` or `!=` against a number, a string or a `filter_vars` variable.
- It has no pending hosts or services, no flapping and no dependencies other than "unreachable" set by hand.
- It accepts the same Basic login as its Nagios CGIs.
