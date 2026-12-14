# The Icinga 2 API, as Polly understands it

How Polly talks to an Icinga 2 server: which requests it sends to the REST API, what it expects back and the quirks
that matter. Unlike Nagios, Icinga 2 has a documented JSON API
([Icinga 2 REST API](https://icinga.com/docs/icinga-2/latest/doc/12-icinga2-api/)); this document records which
parts Polly uses and what the documentation leaves out.

Sources:

1. **The Icinga 2 source** (`lib/remote/*handler.cpp`, `lib/remote/filterutility.cpp`, `lib/icinga/cib.cpp`,
   `lib/icinga/*.ti`). This document was checked against `master` of 9 December 2026 (`d377baf`); get it with
   `git clone https://github.com/Icinga/icinga2.git` into a directory of its own.
2. **The mock server**, [mock/nagios-mock.mjs](../mock/nagios-mock.mjs), which serves the same hosts and services
   under `/v1` as it does through its Nagios CGIs.

> **Not verified against a real server yet.** Everything here comes from the source and the mock. icinga.webhare.net
> is the server to check it against; its API port was not reachable from the development Mac when this was written.

When a real server turns out to behave differently from this document, update the mock first, then the client
(see "Changing the mock" in [DEVELOPERS.md](../DEVELOPERS.md)), and then this document.

## Address and login

- The API listens on its own port, **5665** by default, separately from Icinga Web 2. Polly adds `:5665` when the
  user types no port, and cuts a pasted link back at `/v1` or `/icingaweb2`. A path before `/v1` stays, for an API
  behind a reverse proxy.
- **HTTP Basic** with an `ApiUser` from the Icinga configuration (`api-users.conf`), not an Icinga Web login. The
  user needs `objects/query/Host`, `objects/query/Service` and `status/query`. Client certificates are not
  supported.
- The API's certificate is issued by Icinga's own CA, so most servers need **Verify TLS certificate** turned off,
  or the CA trusted on the device.

## Requests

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

## Answers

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

## States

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

## Where the mock differs

- It understands only the filters Polly sends: clauses joined with `&&`, each `host.<attr>` or `service.<attr>` with
  `==` or `!=` against a number, a string or a `filter_vars` variable.
- It has no pending hosts or services, no flapping and no dependencies other than "unreachable" set by hand.
- It accepts the same Basic login as its Nagios CGIs.
