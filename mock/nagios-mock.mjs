#!/usr/bin/env node
// Mock Nagios server for testing Polly. No dependencies; needs Node 18+.
//
//   node mock/nagios-mock.mjs [--port 8080] [--interval 15] [--user nagiosadmin] [--password nagios] [--token polly-token]
//                             [--no-auth] [--no-rotate] [--tls]
//
// Serves /nagios/cgi-bin/statusjson.cgi (programstatus, hostcount, servicecount, servicelist, hostlist, host)
// with made-up hosts/services that slowly rotate through OK/WARNING/CRITICAL/UNKNOWN and host DOWN/UNREACHABLE.
// Also serves /nagios/cgi-bin/extinfo.cgi (host and service pages with action/notes links) and /nagios/cgi-bin/cmd.cgi with
// the commands Polly uses: acknowledge a service problem (cmd_typ 34) or a host problem (33), schedule downtime for a host (55), a service
// (56) or all services of a host (86), force a check of a service (7) or a host (96), and turn notifications off (11) or on (12) program-wide. Commands follow Nagios Core 4.5 (cgi/cmd.c, base/commands.c,
// common/downtime.c); see doc/nagios-protocol.md:
// - normal acknowledgements end on any state change (for a host: any change but DOWN <-> UNREACHABLE), sticky ones on recovery; acknowledging an OK service does nothing
// - downtimes are counted in scheduled_downtime_depth while in effect; fixed and flexible downtimes work, triggered
//   downtimes are ignored like a trigger that doesn't exist
// - the CSRF cookie is set once and reused (4.5.12+), or never set (csrf=off, like 4.5.11 and older)
// - program-wide notifications show as enable_notifications in programstatus; commands 11 and 12 need
//   authorized_for_system_commands (systemCommands=off refuses them) and take a comment only when CMT_ asks for one
// --no-rotate starts with automatic rotation paused.
// --tls serves https with a self-signed certificate for localhost (made with openssl at start), like an internal
// Nagios with its own certificate.
//
// Also serves /polly/feed.json: the same checks as a Polly feed (doc/feed-format.md), one item per service that
// is not OK and per host that is down, and one OK item (okItems) per service that is OK. It accepts the Basic login, or --token as "Authorization: Bearer <token>"
// or "X-API-Key: <token>".
//
// Also serves the Icinga 2 REST API under /v1 with the same checks (status/IcingaApplication, status/CIB, objects/hosts,
// objects/services; GET, or POST with X-HTTP-Method-Override: GET), behind the same Basic login. See doc/icinga-protocol.md.
//
// Mock-only, without auth:
//   GET /mock/reset                                       all hosts up, all services OK, no acks or downtimes
//   GET /mock/set?host=H&service=S&status=ok|warning|critical|unknown
//   GET /mock/sethost?host=H&status=up|down|unreachable
//   GET /mock/config?csrf=on|off&dateFormat=us|euro|iso8601|strict-iso8601   how cmd.cgi behaves (reset by /mock/reset)
//   GET /mock/config?notifications=on|off&notificationComment=0|1|2&systemCommands=on|off
//       program-wide notifications; CMT_DISABLE/ENABLE_NOTIFICATIONS in cgi.cfg; authorized_for_system_commands
//   /redirect/<path>                                      302 to /<path>
// Press "h" in the terminal for keyboard controls.

import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import http from "node:http";
import https from "node:https";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomBytes } from "node:crypto";
import { parseArgs } from "node:util";

const { values: opts } = parseArgs({
  options: {
    port: { type: "string", default: "8080" },
    interval: { type: "string", default: "15" },
    user: { type: "string", default: "nagiosadmin" },
    password: { type: "string", default: "nagios" },
    token: { type: "string", default: "polly-token" },
    "no-auth": { type: "boolean", default: false },
    "no-rotate": { type: "boolean", default: false },
    tls: { type: "boolean", default: false },
  },
});
const scheme = opts.tls ? "https" : "http";

/// A self-signed certificate for localhost, so clients have to trust it explicitly.
function selfSignedCertificate() {
  const dir = mkdtempSync(join(tmpdir(), "nagios-mock-"));
  const key = join(dir, "key.pem"), cert = join(dir, "cert.pem");
  execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "30",
    "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1"], { stdio: "ignore" });
  return { key: readFileSync(key), cert: readFileSync(cert) };
}

// statusjson.cgi bit values (nagios include/statusdata.h)
const SERVICE = { pending: 1, ok: 2, warning: 4, unknown: 8, critical: 16 };
const HOST = { pending: 1, up: 2, down: 4, unreachable: 8 };
const SERVICE_NAME = Object.fromEntries(Object.entries(SERVICE).map(([k, v]) => [v, k]));
const HOST_NAME = Object.fromEntries(Object.entries(HOST).map(([k, v]) => [v, k]));

const OUTPUT = {
  [SERVICE.ok]: "OK - all good",
  [SERVICE.warning]: "WARNING - threshold exceeded",
  [SERVICE.critical]: "CRITICAL - service not responding",
  [SERVICE.unknown]: "UNKNOWN - plugin timed out",
};

// ---------------------------------------------------------------------------------------------
// Fake inventory

const inventory = {
  "web1.example.com": ["PING", "HTTP", "HTTPS cert", "Disk /", "Load"],
  "web2.example.com": ["PING", "HTTP", "HTTPS cert", "Disk /", "Load"],
  "db1.example.com": ["PING", "PostgreSQL", "Disk /var", "Replication lag"],
  "mail.example.com": ["PING", "SMTP", "IMAP", "Mail queue"],
  "dns1.example.com": ["PING", "DNS"],
  "backup.example.com": ["PING", "Last backup", "Disk /backup"],
};

const startedAt = Date.now() - 3 * 86400_000;
const hosts = new Map(); // name -> { status, lastChange, ack }
// ack: null or { type: ACK.normal | ACK.sticky, author, comment }
const services = []; // { host, name, status, lastChange, lastCheck, ack }

for (const [host, names] of Object.entries(inventory)) {
  hosts.set(host, { status: HOST.up, lastChange: startedAt, ack: null });
  for (const name of names) {
    services.push({ host, name, status: SERVICE.ok, lastChange: startedAt, lastCheck: Date.now(), ack: null });
  }
}

const findService = (host, name) => services.find((s) => s.host === host && s.name === name);

// include/common.h
const ACK = { none: 0, normal: 1, sticky: 2 };

// Scheduled downtimes (common/downtime.c). service is null for a host downtime. A fixed downtime is in effect from
// start to end; a flexible one from the moment its host or service has a problem within start..end, for `duration`
// seconds (flexStart is set then).
// { id, host, service, start, end, fixed, duration, flexStart, author, comment }
const downtimes = [];
let nextDowntimeId = 1;

function downtimeInEffect(d, now = Date.now()) {
  if (d.fixed) return d.start <= now && now < d.end;
  return d.flexStart != null && now < d.flexStart + d.duration * 1000;
}

/// Drops downtimes that have ended, or flexible ones whose window passed without a problem.
function expireDowntimes(now = Date.now()) {
  for (let i = downtimes.length - 1; i >= 0; i--) {
    const d = downtimes[i];
    const over = d.fixed ? now >= d.end : d.flexStart != null ? now >= d.flexStart + d.duration * 1000 : now > d.end;
    if (over) {
      log(`\x1b[36mdowntime ${d.id} ended: ${d.host}${d.service ? ` / ${d.service}` : ""}\x1b[0m`);
      downtimes.splice(i, 1);
    }
  }
}

/// Nagios' scheduled_downtime_depth: the number of downtimes in effect for this host (service null) or service.
function downtimeDepth(host, service = null) {
  expireDowntimes();
  return downtimes.filter((d) => d.host === host && d.service === service && downtimeInEffect(d)).length;
}

/// Starts pending flexible downtimes of a host or service that just got a problem (check_pending_flex_*_downtime).
function startPendingFlexDowntimes(host, service, now = Date.now()) {
  for (const d of downtimes) {
    if (!d.fixed && d.flexStart == null && d.host === host && d.service === service && d.start <= now && now <= d.end) {
      d.flexStart = now;
      log(`\x1b[36mflexible downtime ${d.id} started: ${host}${service ? ` / ${service}` : ""}\x1b[0m`);
    }
  }
}

const state = {
  rotating: !opts["no-rotate"],
  offline: false, // respond with 503
  auth: !opts["no-auth"],
  requests: 0,
  fault: "none",
  // Both variants exist in the wild: monitor.webhare.net (4.5.11 or older) sends no nagFormId at all and uses ISO dates.
  csrf: true,
  dateFormat: "us",
  // nagios.cfg enable_notifications, changed by DISABLE_NOTIFICATIONS / ENABLE_NOTIFICATIONS.
  notifications: true,
  // cgi.cfg CMT_DISABLE_NOTIFICATIONS / CMT_ENABLE_NOTIFICATIONS: 0 no comment (the default), 1 optional, 2 required.
  notificationComment: 0,
  // cgi.cfg authorized_for_system_commands includes the mock user.
  systemCommands: true,
};

// ---------------------------------------------------------------------------------------------
// State changes

const pick = (arr) => arr[Math.floor(Math.random() * arr.length)];

function setService(svc, status, why = "") {
  if (svc.status === status) return;
  const from = SERVICE_NAME[svc.status];
  svc.status = status;
  svc.lastChange = Date.now();
  log(`${color(status)}${svc.host} / ${svc.name}: ${from} -> ${SERVICE_NAME[status].toUpperCase()}\x1b[0m${why}`);
  // base/checks.c: a normal acknowledgement ends on any state change, a sticky one only on recovery.
  if (svc.ack && (svc.ack.type === ACK.normal || status === SERVICE.ok)) {
    svc.ack = null;
    log(`\x1b[36macknowledgement of ${svc.host} / ${svc.name} removed\x1b[0m`);
  }
  if (status !== SERVICE.ok) startPendingFlexDowntimes(svc.host, svc.name);
}

function setHost(name, status) {
  const host = hosts.get(name);
  if (host.status === status) return;
  const from = HOST_NAME[host.status];
  host.status = status;
  host.lastChange = Date.now();
  const c = status === HOST.up ? "\x1b[32m" : "\x1b[31m";
  log(`${c}host ${name}: ${from} -> ${HOST_NAME[status].toUpperCase()}\x1b[0m`);
  // base/checks.c: a sticky host acknowledgement ends on recovery; a normal one on any change, except between
  // DOWN and UNREACHABLE.
  if (host.ack && (status === HOST.up || (host.ack.type === ACK.normal && from === "up"))) {
    host.ack = null;
    log(`\x1b[36macknowledgement of host ${name} removed\x1b[0m`);
  }
  if (status !== HOST.up) startPendingFlexDowntimes(name, null);
}

/// One rotation step: mostly heal problems, sometimes create new ones.
function rotate() {
  const problems = services.filter((s) => s.status !== SERVICE.ok);
  const downHosts = [...hosts].filter(([, h]) => h.status !== HOST.up);

  if (downHosts.length && Math.random() < 0.3) return setHost(pick(downHosts)[0], HOST.up);
  if (problems.length && Math.random() < 0.45) {
    const svc = pick(problems);
    // Problems often escalate before recovering.
    if (svc.status === SERVICE.warning && Math.random() < 0.3) return setService(svc, SERVICE.critical, " (escalated)");
    return setService(svc, SERVICE.ok);
  }
  if (Math.random() < 0.08) return setHost(pick([...hosts.keys()]), Math.random() < 0.5 ? HOST.down : HOST.unreachable);

  const r = Math.random();
  setService(pick(services), r < 0.55 ? SERVICE.warning : r < 0.85 ? SERVICE.critical : SERVICE.unknown);
}

let timer = setInterval(() => state.rotating && rotate(), Number(opts.interval) * 1000);

// ---------------------------------------------------------------------------------------------
// statusjson.cgi

// include/jsonutils.h
const RESULT = { success: 0, optionInvalid: 3, optionMissing: 4, optionValueInvalid: 6 };
const RESULT_TEXT = { 0: "Success", 3: "Option Invalid", 4: "Option Missing", 6: "Option Value Invalid" };

function envelope(query, data, typeCode = RESULT.success, message = "") {
  return {
    format_version: 0,
    result: {
      query_time: Date.now(),
      cgi: "statusjson.cgi",
      user: opts.user,
      query,
      query_status: "released",
      program_start: startedAt,
      last_data_update: Date.now(),
      type_code: typeCode,
      type_text: RESULT_TEXT[typeCode],
      message,
    },
    data,
  };
}

function parseStatusFilter(value, table) {
  if (!value) return null;
  return new Set(value.split(/[\s+]+/).map((s) => table[s.toLowerCase()]).filter(Boolean));
}

function hostDetails(name, h) {
  return {
    name,
    status: h.status,
    last_state_change: h.lastChange,
    last_check: h.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000),
    plugin_output: h.status === HOST.up ? "PING OK" : "PING CRITICAL - Packet loss = 100%",
    long_plugin_output: "",
    problem_has_been_acknowledged: h.ack != null,
    acknowledgement_type: h.ack?.type ?? ACK.none,
    scheduled_downtime_depth: downtimeDepth(name),
    state_type: 1,
    current_attempt: h.status === HOST.up ? 1 : 10,
    max_attempts: 10,
    next_check: Date.now() + 45_000,
  };
}

function handleQuery(params) {
  const query = params.get("query");
  const details = params.get("details") === "true";

  switch (query) {
    case "programstatus":
      return envelope(query, {
        programstatus: { version: "4.5.0-mock", nagios_pid: process.pid, program_start: startedAt, enable_notifications: state.notifications },
      });

    case "hostcount": {
      const count = { up: 0, down: 0, unreachable: 0, pending: 0 };
      for (const h of hosts.values()) count[HOST_NAME[h.status]]++;
      return envelope(query, { count });
    }

    case "servicecount": {
      const count = { ok: 0, warning: 0, critical: 0, unknown: 0, pending: 0 };
      for (const s of services) count[SERVICE_NAME[s.status]]++;
      return envelope(query, { count });
    }

    case "hostlist": {
      const filter = parseStatusFilter(params.get("hoststatus"), HOST);
      const hostlist = {};
      for (const [name, h] of hosts) {
        if (filter && !filter.has(h.status)) continue;
        hostlist[name] = details ? hostDetails(name, h) : h.status;
      }
      return envelope(query, { selectors: {}, hostlist });
    }

    // One host with all its details; Nagios answers an unknown host with "Option Value Invalid".
    case "host": {
      const name = params.get("hostname");
      if (!name) return envelope(query, undefined, RESULT.optionMissing, "Host information requested, but no host name specified.");
      const h = hosts.get(name);
      if (!h) return envelope(query, undefined, RESULT.optionValueInvalid, `The host '${name}' could not be found.`);
      return envelope(query, { host: hostDetails(name, h) });
    }

    case "servicelist": {
      const filter = parseStatusFilter(params.get("servicestatus"), SERVICE);
      const hostname = params.get("hostname");
      if (hostname && !hosts.has(hostname)) {
        return envelope(query, undefined, RESULT.optionValueInvalid, `The host '${hostname}' could not be found.`);
      }
      const servicelist = {};
      for (const s of services) {
        if (filter && !filter.has(s.status)) continue;
        if (hostname && s.host !== hostname) continue;
        servicelist[s.host] ??= {};
        servicelist[s.host][s.name] = details
          ? {
              host_name: s.host,
              description: s.name,
              status: s.status,
              last_state_change: s.lastChange,
              last_check: s.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000),
              plugin_output: OUTPUT[s.status],
              // Nagios escapes newlines in long output as a literal backslash-n.
              long_plugin_output: `Checked ${s.name} on ${s.host}\\nResponse time 0.042s`,
              problem_has_been_acknowledged: s.ack != null,
              acknowledgement_type: s.ack?.type ?? ACK.none,
              scheduled_downtime_depth: downtimeDepth(s.host, s.name),
              state_type: 1,
              current_attempt: 3,
              max_attempts: 3,
              next_check: Date.now() + 45_000,
            }
          : s.status;
      }
      return envelope(query, { selectors: {}, servicelist });
    }

    default:
      return query
        ? envelope(query, undefined, RESULT.optionValueInvalid, `The query '${query}' is not supported by the mock`)
        : envelope("", undefined, RESULT.optionMissing, "The query option is required");
  }
}

function checkAuth(req) {
  if (!state.auth) return true;
  const header = req.headers.authorization ?? "";
  if (!header.startsWith("Basic ")) return false;
  const [user, ...rest] = Buffer.from(header.slice(6), "base64").toString().split(":");
  return user === opts.user && rest.join(":") === opts.password;
}

function checkFeedAuth(req) {
  if (!state.auth || checkAuth(req)) return true;
  return req.headers.authorization === `Bearer ${opts.token}` || req.headers["x-api-key"] === opts.token;
}

// ---------------------------------------------------------------------------------------------
// Polly feed (doc/feed-format.md)

function feed(req) {
  const origin = `${scheme}://${req.headers.host ?? `localhost:${opts.port}`}`;
  const link = (params) => `${origin}/nagios/cgi-bin/extinfo.cgi?${new URLSearchParams(params)}`;
  const iso = (ms) => new Date(ms).toISOString();
  const items = [];
  for (const [name, h] of hosts) {
    if (h.status === HOST.up) continue;
    items.push({
      id: name,
      group: name,
      title: h.status === HOST.down ? "Host down" : "Host unreachable",
      severity: "critical",
      since: iso(h.lastChange),
      summary: `Host is ${HOST_NAME[h.status].toUpperCase()}`,
      acknowledged: !!h.ack,
      url: link({ type: 1, host: name }),
    });
  }
  // OK services go in okItems, apart from the problems, as older Polly versions refuse severity "ok" in items.
  const okItems = [];
  const item = (s) => ({
    id: `${s.host}/${s.name}`,
    group: s.host,
    title: s.name,
    severity: SERVICE_NAME[s.status],
    since: iso(s.lastChange),
    summary: OUTPUT[s.status],
    details: "Served by the mock's Polly feed.",
    acknowledged: !!s.ack,
    url: link({ type: 2, host: s.host, service: s.name }),
    fields: [{ label: "Host", value: s.host }, { label: "Downtime", value: downtimeDepth(s.host, s.name) ? "yes" : "no" }],
  });
  for (const s of services) {
    if (s.status === SERVICE.pending) continue;
    if (s.status === SERVICE.ok) {
      okItems.push(item(s));
      continue;
    }
    // A deadline, to show how a feed can say when something has to be dealt with.
    items.push({ ...item(s), ...(s.status === SERVICE.critical ? { due: iso(s.lastChange + 4 * 3600_000) } : {}) });
  }
  return { polly: 1, url: `${origin}/nagios/`, okCount: okItems.length, noun: { one: "check", other: "checks" }, items, okItems };
}

// ---------------------------------------------------------------------------------------------
// Icinga 2 REST API (/v1), with the same hosts and services. Follows Icinga 2.14 (lib/remote/objectqueryhandler.cpp,
// lib/remote/filterutility.cpp, lib/icinga/cib.cpp); see doc/icinga-protocol.md.
// - states are numbers: host 0 UP / 1 DOWN, service 0 OK / 1 WARNING / 2 CRITICAL / 3 UNKNOWN. There is no
//   UNREACHABLE state: an unreachable host is DOWN with last_reachable false (its parent is down)
// - numbers come as JSON doubles (2.0), times as seconds since the epoch, 0 or -1 for "never"
// - the output is one string in last_check_result.output, its first line being the short output
// - /v1/status/CIB (cib.cpp): num_hosts_up/down only count reachable hosts, an unreachable one only counts in
//   num_hosts_unreachable; num_hosts_pending overlaps (a host that never ran counts as down too). A service that never
//   ran has state 3, so num_services_unknown includes num_services_pending
// - a filter Icinga can't evaluate answers 404 "No objects found." (objectqueryhandler.cpp); an empty match is 200
// - an attribute the type doesn't have (host_name of a host) replaces that object's attrs with code 400 and a status

const ICINGA_SERVICE_STATE = { [SERVICE.ok]: 0, [SERVICE.warning]: 1, [SERVICE.critical]: 2, [SERVICE.unknown]: 3, [SERVICE.pending]: 3 };
const seconds = (ms) => ms / 1000;

function icingaCheckResult(output, state, checkedAt) {
  return {
    type: "CheckResult", output, state, exit_status: state, active: true, check_source: "icinga-mock",
    command: ["/usr/lib/nagios/plugins/check_mock"], execution_start: seconds(checkedAt), execution_end: seconds(checkedAt) + 0.042,
    schedule_start: seconds(checkedAt), schedule_end: seconds(checkedAt) + 0.042, performance_data: [], vars_before: null, vars_after: null,
  };
}

function icingaHost(name, h) {
  const checkedAt = h.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000);
  const state = h.status === HOST.up ? 0 : 1;
  return {
    __name: name, name, display_name: name, type: "Host",
    state, last_hard_state: state, state_type: 1, last_reachable: h.status !== HOST.unreachable,
    last_state_change: seconds(h.lastChange), last_check: seconds(checkedAt), next_check: seconds(Date.now() + 45_000),
    check_attempt: 1, max_check_attempts: 10,
    acknowledgement: h.ack?.type ?? ACK.none, downtime_depth: downtimeDepth(name),
    enable_notifications: true, action_url: "", notes_url: "",
    last_check_result: h.status === HOST.pending ? null
      : icingaCheckResult(h.status === HOST.up ? "PING OK - Packet loss = 0%, RTA = 0.42 ms" : "PING CRITICAL - Packet loss = 100%", state, checkedAt),
  };
}

function icingaService(s) {
  const checkedAt = s.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000);
  const state = ICINGA_SERVICE_STATE[s.status];
  return {
    __name: `${s.host}!${s.name}`, name: s.name, display_name: s.name, host_name: s.host, type: "Service",
    state, last_hard_state: state, state_type: 1, last_reachable: hosts.get(s.host).status === HOST.up,
    last_state_change: seconds(s.lastChange), last_check: seconds(checkedAt), next_check: seconds(Date.now() + 45_000),
    check_attempt: 1, max_check_attempts: 3,
    acknowledgement: s.ack?.type ?? ACK.none, downtime_depth: downtimeDepth(s.host, s.name),
    enable_notifications: true, action_url: "", notes_url: "",
    // Icinga keeps the plugin's output as it was printed: real newlines between the lines.
    last_check_result: s.status === SERVICE.pending ? null
      : icingaCheckResult(`${OUTPUT[s.status]}\nChecked ${s.name} on ${s.host}\nResponse time 0.042s`, state, checkedAt),
  };
}

const icingaError = (code, status) => [code, { error: code, status }];

/// The filters Polly sends, in Icinga's DSL: clauses joined with &&, each `type.attr == value` or `!=`, where the value
/// is a number, a "string" or a variable from filter_vars. Anything else is refused as Icinga refuses a bad filter:
/// with 404 "No objects found." (the message is only for the mock's log).
function icingaFilter(type, filter, vars = {}) {
  if (!filter) return () => true;
  const clauses = filter.split("&&").map((clause) => {
    const m = clause.trim().match(/^(host|service)\.(\w+)\s*(==|!=)\s*(.+)$/);
    if (!m) throw new Error(`Invalid filter: ${clause.trim()}`);
    const [, prefix, attr, op, raw] = m;
    if (prefix !== type && !(type === "service" && prefix === "host")) throw new Error(`Invalid filter: ${clause.trim()}`);
    let value;
    if (/^-?\d+(\.\d+)?$/.test(raw)) value = Number(raw);
    else if (/^".*"$/.test(raw)) value = raw.slice(1, -1);
    else if (raw in vars) value = vars[raw];
    else throw new Error(`Error: Tried to access undefined script variable '${raw}'`);
    // host.<attr> on a service filter reads the service's host (joined by Icinga itself).
    const read = (o) => (type === "service" && prefix === "host" ? icingaHost(o.host_name, hosts.get(o.host_name)) : o)[attr];
    return (o) => (op === "==" ? read(o) === value : read(o) !== value);
  });
  return (o) => clauses.every((test) => test(o));
}

/// GET /v1/objects/hosts|services[/<name>] with attrs and filter in the query, or POST with
/// X-HTTP-Method-Override: GET and them in a JSON body (filter_vars only works there).
function icingaObjects(type, name, query) {
  const all = type === "host" ? [...hosts].map(([n, h]) => icingaHost(n, h)) : services.map(icingaService);
  let match;
  try {
    match = icingaFilter(type, query.filter, query.filter_vars ?? {});
  } catch (e) {
    log(`\x1b[33micinga filter refused: ${e.message}\x1b[0m`);
    return icingaError(404, "No objects found.");
  }
  let objects = all.filter(match);
  if (name != null) {
    objects = objects.filter((o) => o.__name === name);
    if (objects.length === 0) return icingaError(404, "No objects found.");
  }
  const attrs = query.attrs?.length ? query.attrs : null;
  const results = objects.map((o) => {
    const missing = attrs?.find((a) => !(a in o));
    if (missing) return { type: o.type, name: o.__name, code: 400, status: `Invalid field specified: ${missing}` };
    const { __name, type: _, ...all } = o;
    return { attrs: attrs ? Object.fromEntries(attrs.map((a) => [a, o[a]])) : all, joins: {}, meta: {}, name: o.__name, type: o.type };
  });
  return [200, { results }];
}

function icingaStatus(component) {
  if (component === "IcingaApplication") {
    return [200, { results: [{ name: "IcingaApplication", perfdata: [], status: { icingaapplication: { app: {
      enable_notifications: state.notifications, enable_event_handlers: true, enable_flapping: true, enable_host_checks: true,
      enable_service_checks: true, enable_perfdata: true, node_name: "icinga-mock", pid: process.pid,
      program_start: seconds(startedAt), version: "r2.14.2-1",
    } } } }] }];
  }
  if (component === "CIB") {
    const s = { num_hosts_up: 0, num_hosts_down: 0, num_hosts_pending: 0, num_hosts_unreachable: 0,
                num_services_ok: 0, num_services_warning: 0, num_services_critical: 0, num_services_unknown: 0,
                num_services_pending: 0, num_services_unreachable: 0 };
    for (const h of hosts.values()) {
      if (h.status === HOST.unreachable) s.num_hosts_unreachable++;
      else if (h.status === HOST.up) s.num_hosts_up++;
      else s.num_hosts_down++; // down, or pending: a host that never ran is DOWN
      if (h.status === HOST.pending) s.num_hosts_pending++;
    }
    const byState = ["ok", "warning", "critical", "unknown"];
    for (const svc of services) {
      s[`num_services_${byState[ICINGA_SERVICE_STATE[svc.status]]}`]++;
      if (svc.status === SERVICE.pending) s.num_services_pending++;
      if (hosts.get(svc.host).status !== HOST.up) s.num_services_unreachable++;
    }
    return [200, { results: [{ name: "CIB", perfdata: [], status: s }] }];
  }
  return icingaError(404, "No objects found.");
}

// ---------------------------------------------------------------------------------------------
// Icinga Web 2 with the icingadb module (/icingaweb2/icingadb/...), with the same hosts and services. Follows
// icingadb-web 1.5 (library/Icingadb/Web/Controller.php, Data/JsonResultSetUtils.php, Model/*); see
// doc/icinga-protocol.md.
// - JSON only for exactly "Accept: application/json" (or format=json); otherwise the HTML page
// - a list is a bare JSON array with every row (no paging without limit=), each with its nested state; a service
//   also nests its host
// - soft_state: host 0 UP / 1 DOWN, service 0..3, 99 pending; unreachable is is_reachable false
// - times are ISO 8601 in UTC with milliseconds; flags are true/false
// - every query parameter that isn't format, limit, page, sort or columns is a filter (column=value, y/n for flags)
// - icingadb/tactical: two rows of SUM()s, one for hosts and one for services, that don't tell down from unreachable
// - commands: POST icingadb/host|service/acknowledge|schedule-downtime|check-now?name=..., fields as form data

const iso = (ms) => new Date(ms).toISOString().replace("Z", "+00:00");
const WEB_HOST_STATE = { [HOST.up]: 0, [HOST.down]: 1, [HOST.unreachable]: 1, [HOST.pending]: 99 };
const WEB_SERVICE_STATE = { [SERVICE.ok]: 0, [SERVICE.warning]: 1, [SERVICE.critical]: 2, [SERVICE.unknown]: 3, [SERVICE.pending]: 99 };

function webState(softState, isProblem, reachable, ack, depth, lastChange, checkedAt, attempt, output, longOutput) {
  const pending = softState === 99;
  return {
    state_type: "hard", soft_state: softState, hard_state: softState, previous_soft_state: 0, previous_hard_state: 0,
    check_attempt: attempt, severity: 0, output: pending ? null : output, long_output: pending ? null : longOutput,
    performance_data: null, is_problem: isProblem, is_handled: ack || depth > 0 || !reachable, is_reachable: reachable,
    is_flapping: false, is_overdue: false, is_acknowledged: ack, in_downtime: depth > 0,
    last_update: pending ? null : iso(checkedAt), last_state_change: iso(lastChange), next_check: iso(Date.now() + 45_000),
  };
}

function webHost(name, h) {
  const checkedAt = h.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000);
  const soft = WEB_HOST_STATE[h.status];
  return {
    name, name_ci: name, display_name: name, address: "10.0.0.1", max_check_attempts: 10, notifications_enabled: true,
    state: webState(soft, soft === 1, h.status !== HOST.unreachable, h.ack != null, downtimeDepth(name), h.lastChange, checkedAt,
                    h.status === HOST.up ? 1 : 10,
                    h.status === HOST.up ? "PING OK - Packet loss = 0%, RTA = 0.42 ms" : "PING CRITICAL - Packet loss = 100%", null),
  };
}

function webService(s) {
  const checkedAt = s.checkedAt ?? Date.now() - Math.floor(Math.random() * 60_000);
  const soft = WEB_SERVICE_STATE[s.status];
  return {
    name: s.name, display_name: s.name, max_check_attempts: 3, notifications_enabled: true,
    host: webHost(s.host, hosts.get(s.host)),
    state: webState(soft, soft >= 1 && soft <= 3, hosts.get(s.host).status === HOST.up, s.ack != null, downtimeDepth(s.host, s.name),
                    s.lastChange, checkedAt, 1, OUTPUT[s.status], `Checked ${s.name} on ${s.host}\nResponse time 0.042s`),
  };
}

/// The value at a filter or column path such as host.state.is_problem, from a host or service row.
function webValue(type, row, path) {
  const parts = path.split(".");
  if (parts[0] === type) parts.shift();
  else if (type === "service" && parts[0] === "host") row = row.host, parts.shift();
  else return undefined;
  for (const p of parts) row = row?.[p];
  return row;
}

const WEB_CONTROLS = new Set(["format", "limit", "page", "sort", "columns", "view"]);

function webList(type, params) {
  let rows = type === "host" ? [...hosts].map(([n, h]) => webHost(n, h)) : services.map(webService);
  for (const [key, raw] of params) {
    if (WEB_CONTROLS.has(key)) continue;
    const sample = rows[0] ?? (type === "host" ? webHost("x", { status: HOST.up, lastChange: 0 }) : null);
    if (sample && webValue(type, sample, key) === undefined) {
      // The column is only resolved once the rows are read, after the 200 and "[" went out.
      return [200, `[<br />\n<b>Fatal error</b>: Uncaught ipl\\Orm\\Exception\\InvalidColumnException: Can't resolve column "${key}"`];
    }
    const value = raw === "y" ? true : raw === "n" ? false : raw;
    rows = rows.filter((r) => String(webValue(type, r, key)) === String(value));
  }
  const columns = params.get("columns");
  if (columns && columns !== `${type}.name,${type}.state.output`) {
    rows = rows.map((r) => {
      const out = {};
      for (const path of columns.split(",")) {
        const parts = path.split(".").slice(1);
        let src = r, dst = out;
        parts.forEach((p, i) => {
          if (i === parts.length - 1) dst[p] = src?.[p];
          else (dst[p] ??= {}), (dst = dst[p]), (src = src?.[p]);
        });
      }
      return out;
    });
  }
  return [200, rows];
}

function webTactical() {
  const h = { type: "host_state", hosts_up: 0, hosts_pending: 0, hosts_down_handled: 0, hosts_down_unhandled: 0, hosts_total: 0 };
  for (const [name, host] of hosts) {
    h.hosts_total++;
    const row = webHost(name, host).state;
    if (row.soft_state === 0) h.hosts_up++;
    else if (row.soft_state === 99) h.hosts_pending++;
    else if (row.is_handled || !row.is_reachable) h.hosts_down_handled++;
    else h.hosts_down_unhandled++;
  }
  const s = { type: "service_state", services_ok: 0, services_pending: 0, services_total: 0 };
  for (const kind of ["warning", "critical", "unknown"]) s[`services_${kind}_handled`] = s[`services_${kind}_unhandled`] = 0;
  for (const svc of services) {
    s.services_total++;
    const row = webService(svc).state;
    if (row.soft_state === 0) s.services_ok++;
    else if (row.soft_state === 99) s.services_pending++;
    else s[`services_${["", "warning", "critical", "unknown"][row.soft_state]}_${row.is_handled || !row.is_reachable ? "handled" : "unhandled"}`]++;
  }
  // SUM()s come back as strings from MySQL; the other half of each row is null (a UNION of both summaries).
  const str = (o) => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, typeof v === "number" ? String(v) : v]));
  return [200, [{ ...str(h), services_ok: null }, { ...str(s), hosts_up: null }]];
}

/// multipart/form-data or application/x-www-form-urlencoded, as PHP reads either into $_POST.
function parseFormBody(req, body) {
  const type = req.headers["content-type"] ?? "";
  const boundary = type.match(/boundary=(?:"([^"]+)"|([^;]+))/);
  if (!boundary) return new URLSearchParams(body);
  const fields = new URLSearchParams();
  for (const part of body.split(`--${boundary[1] ?? boundary[2]}`)) {
    const m = part.match(/name="([^"]*)"[^\r\n]*\r\n(?:[^\r\n]+\r\n)*\r\n([\s\S]*)\r\n$/);
    if (m) fields.append(m[1], m[2]);
  }
  return fields;
}

/// Y-m-d\TH:i:s in the user's time zone preference; the mock's user has the mock's own time zone.
function parseWebTime(text) {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})$/.exec(text ?? "");
  return m ? new Date(+m[1], m[2] - 1, +m[3], +m[4], +m[5], +m[6]).getTime() : NaN;
}

/// POST icingadb/host|service/<command>?name=...[&host.name=...] (CommandActions.php). The answer: 200
/// {"status":"success","data":[...]} with a "success" item, or an "error" item when Icinga refused it; 422 with the
/// form's errors per field; 404 when the object doesn't exist.
function webCommand(req, url, type, action, body) {
  if (req.method !== "POST") return [405, { status: "error", message: `Method ${req.method} is not supported` }];
  const p = url.searchParams;
  const hostName = type === "host" ? p.get("name") : p.get("host.name");
  const serviceName = type === "service" ? p.get("name") : "";
  if (!hosts.has(hostName) || (type === "service" && !findService(hostName, serviceName))) {
    return [404, { status: "error", message: type === "host" ? "Host not found" : "Service not found" }];
  }
  const f = parseFormBody(req, body);
  const yes = (name, otherwise = false) => (f.has(name) ? f.get(name) === "y" : otherwise);
  const comment = f.get("comment") ?? "";
  const errors = {};
  const done = (message) => [200, { status: "success", data: [{ type: "success", message }] }];
  const refused = (message) => [200, { status: "success", data: [{ type: "error", message }] }];
  const fail = () => [422, { status: "fail", data: errors }];
  if (action === "check-now") {
    applyCommand({ cmd: type === "host" ? CMD.hostCheck : CMD.serviceCheck, host: hostName, service: serviceName, forced: true });
    return done("Scheduling check..");
  }
  errors.comment = comment.trim() ? [] : ["This field is required."];
  if (action === "acknowledge") {
    for (const k of ["notify", "sticky", "persistent", "expire"]) errors[k] = [];
    if (errors.comment.length) return fail();
    // Icinga 2 refuses to acknowledge a check that is fine; icingadb-web passes that on inside a 200.
    const fine = type === "host" ? hosts.get(hostName).status === HOST.up : findService(hostName, serviceName).status === SERVICE.ok;
    if (fine) return refused(`Command 'acknowledge-problem' failed: No objects found.`);
    applyCommand({ cmd: type === "host" ? CMD.ackHost : CMD.ackService, host: hostName, service: serviceName, author: opts.user,
                   comment, sticky: yes("sticky"), notify: yes("notify", true), persistent: yes("persistent") });
    return done("Acknowledged problem successfully");
  }
  // schedule-downtime
  const start = parseWebTime(f.get("start")), end = parseWebTime(f.get("end"));
  errors.start = Number.isNaN(start) ? ["Invalid date/time"] : [];
  errors.end = Number.isNaN(end) ? ["Invalid date/time"] : !Number.isNaN(start) && end <= start ? ["The end time must be greater than the start time"]
    : end <= Date.now() ? ["The end time must not be in the past"] : [];
  const flexible = yes("flexible");
  const duration = Number(f.get("hours") ?? 2) * 3600 + Number(f.get("minutes") ?? 0) * 60;
  errors.flexible = [];
  errors.child_options = [];
  if (type === "host") errors.all_services = [];
  if (Object.values(errors).some((e) => e.length)) return fail();
  const base = { host: hostName, service: serviceName, author: opts.user, comment, start, end, fixed: !flexible, duration, trigger: 0 };
  applyCommand({ ...base, cmd: type === "host" ? CMD.hostDowntime : CMD.serviceDowntime });
  if (type === "host" && yes("all_services")) applyCommand({ ...base, cmd: CMD.hostServicesDowntime });
  return done("Scheduled downtime successfully");
}

async function handleIcingaWeb(req, url) {
  const route = url.pathname.replace(/^\/icingaweb2\/icingadb\//, "").replace(/\/+$/, "");
  const json = req.headers.accept === "application/json" || url.searchParams.get("format") === "json";
  if (!json) return [200, "<!DOCTYPE html><html><head><title>Icinga Web 2</title></head><body>Icinga DB</body></html>", "text/html"];
  const command = route.match(/^(host|service)\/(acknowledge|schedule-downtime|check-now)$/);
  if (command) return webCommand(req, url, command[1], command[2], req.method === "POST" ? await readBody(req) : "");
  if (route === "hosts") return webList("host", url.searchParams);
  if (route === "services") return webList("service", url.searchParams);
  if (route === "tactical") return webTactical();
  if (route === "host" || route === "service") return [400, { status: "error", message: "This route does not support the requested output format" }];
  return [404, { status: "error", message: `Page not found: ${url.pathname}` }];
}

async function handleIcinga(req, url) {
  const path = url.pathname.replace(/\/+$/, "").split("/").slice(2).map(decodeURIComponent);
  const method = req.method === "POST" && req.headers["x-http-method-override"] ? req.headers["x-http-method-override"].toUpperCase() : req.method;
  if (path[0] === "status" && path.length === 2 && method === "GET") return icingaStatus(path[1]);
  if (path[0] === "objects" && ["hosts", "services"].includes(path[1]) && path.length <= 3 && method === "GET") {
    let query = { attrs: url.searchParams.getAll("attrs"), filter: url.searchParams.get("filter") };
    if (req.method === "POST") {
      try {
        const body = await readBody(req);
        query = { ...query, ...(body ? JSON.parse(body) : {}) };
      } catch {
        return icingaError(400, "Invalid request body: Error: lexical error: invalid char in json text.");
      }
    }
    return icingaObjects(path[1].slice(0, -1), path[2] ?? null, query);
  }
  return icingaError(404, `The requested path '${url.pathname}' could not be found or the request method is not valid for this path.`);
}

// ---------------------------------------------------------------------------------------------
// HTML CGIs (extinfo.cgi, cmd.cgi)

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/'/g, "&#39;").replace(/"/g, "&quot;");
const pad = (n) => String(n).padStart(2, "0");
const DATE_FORMATS = ["us", "euro", "iso8601", "strict-iso8601"];
// Server-local time in the configured Nagios date_format (get_time_string with SHORT_DATE_TIME).
function nagiosTime(d) {
  const [y, m, day] = [d.getFullYear(), pad(d.getMonth() + 1), pad(d.getDate())];
  const time = `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
  switch (state.dateFormat) {
    case "euro": return `${day}-${m}-${y} ${time}`;
    case "iso8601": return `${y}-${m}-${day} ${time}`;
    case "strict-iso8601": return `${y}-${m}-${day}T${time}`;
    default: return `${m}-${day}-${y} ${time}`;
  }
}

/// cmd.c string_to_time: the notation of date_format, read as server-local time. Both ISO variants accept a space
/// or a T. Returns NaN when it doesn't parse.
function parseNagiosTime(value) {
  const iso = state.dateFormat.includes("iso8601");
  const m = (iso ? /^(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)$/ : /^(\d\d)-(\d\d)-(\d{4}) (\d\d):(\d\d):(\d\d)$/).exec(value ?? "");
  if (!m) return NaN;
  const [year, month, day] = iso ? [m[1], m[2], m[3]] : state.dateFormat === "euro" ? [m[3], m[2], m[1]] : [m[3], m[1], m[2]];
  return new Date(year, month - 1, day, m[4], m[5], m[6]).getTime();
}

// Modelled on the page frame of Nagios Core cgi/*.c (document_header); adjust when a real server differs.
function htmlPage(title, bodyClass, body) {
  return `<!DOCTYPE HTML PUBLIC '-//W3C//DTD HTML 4.01 Transitional//EN' 'http://www.w3.org/TR/html4/loose.dtd'>
<html>
<head>
<link rel="shortcut icon" href="/nagios/images/favicon.ico" type="image/ico">
<title>
${title}
</title>
<LINK REL='stylesheet' TYPE='text/css' HREF='/nagios/stylesheets/common.css'>
<LINK REL='stylesheet' TYPE='text/css' HREF='/nagios/stylesheets/${bodyClass}.css'>
</head>
<body CLASS='${bodyClass}'>

${body}
</body>
</html>
`;
}

// Modelled on Nagios Core cgi/extinfo.c (show_service_info and the action/notes links); adjust when a real server differs.
// Modelled on Nagios Core cgi/extinfo.c (show_host_info); only the parts Polly reads. The web hosts have an action URL.
function hostInfoPage(name) {
  const host = hosts.get(name);
  if (!host) return htmlPage("Extended Information", "extinfo", "<P><DIV CLASS='errorMessage'>Error: Host Not Found!</DIV></P>");
  const links = name.startsWith("web")
    ? `<TR><TD ALIGN='right'>
<A HREF='https://runbook.example.com/${name}?src=nagios&type=host' TARGET='_blank'><img src='/nagios/images/action.gif' border=0 alt='Perform Additional Actions On This Host' title='Perform Additional Actions On This Host'></A>
</TD><TD>Extra Actions</TD></TR>`
    : "";
  const label = HOST_NAME[host.status].toUpperCase();
  return htmlPage(
    "Extended Information",
    "extinfo",
    `<table border=0 width=100%>
<tr>
<td align=left valign=top width=33%>
<DIV CLASS='infoBox'>
<DIV CLASS='infoBoxTitle'>Host Information</DIV>
Last Updated: ${esc(new Date().toString())}<BR>
</DIV>
</td>
<td align=center valign=top width=33%>
<DIV CLASS='data'>Host</DIV>
<DIV CLASS='dataTitle'>${esc(name)}</DIV>
</td>
<td align=right valign=bottom width=33%>
<TABLE BORDER='0'>
${links}
</TABLE>
</td>
</tr>
</table>
<BR>
<DIV CLASS='dataTitle'>Host State Information</DIV>
<TABLE BORDER=0 CELLSPACING=0 CELLPADDING=0>
<TR><TD CLASS='dataVar'>Host Status:</TD><TD CLASS='dataVal'><DIV CLASS='host${label}'>&nbsp;&nbsp;${label}&nbsp;&nbsp;</DIV></TD></TR>
</TABLE>
`,
  );
}

function extinfoPage(params) {
  if (params.get("type") === "1") return hostInfoPage(params.get("host"));
  const svc = findService(params.get("host"), params.get("service"));
  if (params.get("type") !== "2" || !svc) {
    return htmlPage("Extended Information", "extinfo", "<P><DIV CLASS='errorMessage'>Error: Service Not Found!</DIV></P>");
  }
  const links = [];
  if (svc.name === "HTTP") {
    // Nagios prints the expanded URL without HTML escaping.
    const href = `https://runbook.example.com/${svc.host}/http?src=nagios&check=HTTP`;
    links.push(`<TR><TD ALIGN='right'>
<A HREF='${href}' TARGET='_blank'><img src='/nagios/images/action.gif' border=0 alt='Perform Additional Actions On This Service' title='Perform Additional Actions On This Service'></A>
</TD><TD>Extra Actions</TD></TR>`);
  }
  if (svc.name === "PING") {
    links.push(`<TR><TD ALIGN='right'>
<A HREF='/nagios/docs/ping.html' TARGET='_blank'><img src='/nagios/images/notes.gif' border=0 alt='View Additional Notes For This Service' title='View Additional Notes For This Service'></A>
</TD><TD>Extra Notes</TD></TR>`);
  }
  const label = SERVICE_NAME[svc.status].toUpperCase();
  return htmlPage(
    "Extended Information",
    "extinfo",
    `<table border=0 width=100%>
<tr>
<td align=left valign=top width=33%>
<DIV CLASS='infoBox'>
<DIV CLASS='infoBoxTitle'>Service Information</DIV>
Last Updated: ${esc(new Date().toString())}<BR>
</DIV>
</td>
<td align=center valign=top width=33%>
<DIV CLASS='data'>Service</DIV>
<DIV CLASS='dataTitle'>${esc(svc.name)}</DIV>
<DIV CLASS='data'>On Host</DIV>
<DIV CLASS='dataTitle'>${esc(svc.host)}</DIV>
</td>
<td align=right valign=bottom width=33%>
<TABLE BORDER='0'>
${links.join("\n")}
</TABLE>
</td>
</tr>
</table>
<BR>
<DIV ALIGN=CENTER>
<TABLE BORDER=0 CELLPADDING=0 WIDTH=100%>
<TR><TD ALIGN=CENTER VALIGN=TOP CLASS='stateInfoPanel'>
<DIV CLASS='dataTitle'>Service State Information</DIV>
<TABLE BORDER=1 CELLSPACING=0 CELLPADDING=0>
<TR><TD>
<TABLE BORDER=0 CELLSPACING=0 CELLPADDING=0>
<TR><TD CLASS='dataVar'>Current Status:</TD><TD CLASS='dataVal'><DIV CLASS='service${label}'>&nbsp;&nbsp;${label}&nbsp;&nbsp;</DIV></TD></TR>
<TR><TD CLASS='dataVar' VALIGN='top'>Status Information:</TD><TD CLASS='dataVal'>${esc(OUTPUT[svc.status])}</TD></TR>
<TR><TD CLASS='dataVar'>In Scheduled Downtime?</TD><TD CLASS='dataVal'><DIV CLASS='downtime${downtimeDepth(svc.host, svc.name) ? "ACTIVE" : "INACTIVE"}'>&nbsp;&nbsp;${downtimeDepth(svc.host, svc.name) ? "YES" : "NO"}&nbsp;&nbsp;</DIV></TD></TR>
</TABLE>
</TD></TR>
</TABLE>
</TD></TR>
</TABLE>
</DIV>
`,
  );
}

// ---------------------------------------------------------------------------------------------
// cmd.cgi, modelled on Nagios Core 4.5 cgi/cmd.c; the effects follow base/commands.c and common/downtime.c.

// include/common.h
const CMD = { serviceCheck: 7, disableNotifications: 11, enableNotifications: 12, ackHost: 33, ackService: 34, hostDowntime: 55, serviceDowntime: 56, hostServicesDowntime: 86, hostCheck: 96 };
const CHECKS = [CMD.serviceCheck, CMD.hostCheck];
const PROGRAM_WIDE = [CMD.disableNotifications, CMD.enableNotifications];
const CMD_TITLE = {
  [CMD.disableNotifications]: "disable notifications",
  [CMD.enableNotifications]: "enable notifications",
  [CMD.ackHost]: "acknowledge a host problem",
  [CMD.ackService]: "acknowledge a service problem",
  [CMD.hostDowntime]: "schedule downtime for a particular host",
  [CMD.serviceDowntime]: "schedule downtime for a particular service",
  [CMD.hostServicesDowntime]: "schedule downtime for all services for a particular host",
  [CMD.serviceCheck]: "schedule a service check",
  [CMD.hostCheck]: "schedule a host check",
};
// The contact alias Nagios uses as author (lock_author_names=1, the default).
const AUTHOR = "Nagios Admin";

const row = (label, input, required = true) =>
  `<tr><td CLASS='${required ? "optBoxRequiredItem" : "optBoxItem"}'>${label}:</td><td><b>${input}</b></td></tr>`;

function commentRows(required = true) {
  return [
    row("Author (Your Name)", `<INPUT TYPE='TEXT' NAME='com_author' VALUE='${esc(AUTHOR)}' READONLY DISABLED>`, required),
    row("Comment", "<INPUT TYPE='TEXT' NAME='com_data' VALUE='' SIZE=40>", required),
  ];
}

/// request_command_data: the form for one command. formId is the CSRF token, or null when there is none.
function commandForm(params, formId) {
  const cmd = Number(params.get("cmd_typ"));
  if (!CMD_TITLE[cmd]) return htmlPage("External Command Interface", "cmd", "<P><DIV CLASS='errorMessage'>Error: An invalid command was specified!</DIV></P>\n");
  const host = params.get("host") ?? "";
  const service = params.get("service") ?? "";
  // Nagios leaves the Host Name and Service rows of these forms unclosed; the parser has to cope.
  const rows = [`<tr><td CLASS='optBoxRequiredItem'>Host Name:</td><td><b><INPUT TYPE='TEXT' NAME='host' VALUE='${esc(host)}'></b></td></tr>`];
  if (PROGRAM_WIDE.includes(cmd)) {
    // print_comment_field: author and comment only when CMT_ in cgi.cfg asks for them; no host or service.
    rows.length = 0;
    if (state.notificationComment) rows.push(...commentRows(state.notificationComment === 2));
    else rows.push("<tr><td CLASS='optBoxItem' colspan=2>There are no options for this command.<br>Click the 'Commit' button to submit the command.</td></tr>");
  } else if (CHECKS.includes(cmd)) {
    // Host, service, the check time prefilled with now and Force Check. print_comment_field adds author and comment
    // only when CMT_ in cgi.cfg asks for them, which the mock doesn't.
    if (cmd === CMD.serviceCheck) rows.push(`<tr><td CLASS='optBoxRequiredItem'>Service:</td><td><b><INPUT TYPE='TEXT' NAME='service' VALUE='${esc(service)}'></b></td></tr>`);
    rows.push(
      row("Check Time", `<INPUT TYPE='TEXT' NAME='start_time' VALUE='${nagiosTime(new Date())}'>`),
      row("Force Check", "<INPUT TYPE='checkbox' NAME='force_check' >", false),
    );
  } else if (cmd === CMD.ackService || cmd === CMD.ackHost) {
    if (cmd === CMD.ackService) rows.push(`<tr><td CLASS='optBoxRequiredItem'>Service:</td><td><b><INPUT TYPE='TEXT' NAME='service' VALUE='${esc(service)}'>`);
    rows.push(
      row("Sticky Acknowledgement", "<INPUT TYPE='checkbox' NAME='sticky_ack' CHECKED>", false),
      row("Send Notification", "<INPUT TYPE='checkbox' NAME='send_notification' CHECKED>", false),
      row("Persistent Comment", "<INPUT TYPE='checkbox' NAME='persistent' >", false),
      ...commentRows(),
    );
  } else {
    if (cmd === CMD.serviceDowntime) rows.push(`<tr><td CLASS='optBoxRequiredItem'>Service:</td><td><b><INPUT TYPE='TEXT' NAME='service' VALUE='${esc(service)}'>`);
    const now = new Date();
    rows.push(
      ...commentRows(),
      "<tr><td CLASS='optBoxItem'><br></td></tr>",
      `<tr><td CLASS='optBoxItem'>Triggered By:</td><td>\n<select name='trigger'>\n<option value='0'>N/A\n${downtimes
        .map((d) => `<option value='${d.id}'>ID: ${d.id}, ${d.service ? `Service '${esc(d.service)}' on host` : "Host"} '${esc(d.host)}' starting @ ${nagiosTime(new Date(d.start))}\n`)
        .join("")}</select>\n</td></tr>`,
      "<tr><td CLASS='optBoxItem'><br></td></tr>",
      row("Start Time", `<INPUT TYPE='TEXT' NAME='start_time' VALUE='${nagiosTime(now)}'>`),
      row("End Time", `<INPUT TYPE='TEXT' NAME='end_time' VALUE='${nagiosTime(new Date(now.getTime() + 7200_000))}'>`),
      row("Type", "<SELECT NAME='fixed'><OPTION VALUE=1>Fixed\n<OPTION VALUE=0>Flexible\n</SELECT>\n", false),
      `<tr><td CLASS='optBoxItem'>If Flexible, Duration:</td><td><table border=0><tr>
<td align=right><INPUT TYPE='TEXT' NAME='hours' VALUE='2' SIZE=2 MAXLENGTH=2></td>
<td align=left>Hours</td>
<td align=right><INPUT TYPE='TEXT' NAME='minutes' VALUE='0' SIZE=2 MAXLENGTH=2></td>
<td align=left>Minutes</td>
</tr></table>
</td></tr>`,
    );
    if (cmd === CMD.hostDowntime) {
      rows.push(row("Child Hosts", "<SELECT name='childoptions'><option value='0'>Do nothing with child hosts\n<option value='1'>Schedule triggered downtime for all child hosts\n<option value='2'>Schedule non-triggered downtime for all child hosts\n</SELECT>\n", false));
    }
  }
  return htmlPage(
    "External Command Interface",
    "cmd",
    `<P><DIV ALIGN=CENTER CLASS='cmdType'>You are requesting to ${CMD_TITLE[cmd]}</DIV></P>
<P>
<DIV ALIGN=CENTER>
<table border=0 width=90%>
<tr>
<td align=center valign=top>
<DIV ALIGN=CENTER CLASS='optBoxTitle'>Command Options</DIV>
<TABLE CELLSPACING=0 CELLPADDING=0 BORDER=1 CLASS='optBox'>
<TR><TD CLASS='optBoxItem'>
<form method='post' action='cmd.cgi'>
${formId ? `<INPUT TYPE='hidden' NAME='nagFormId' VALUE='${formId}'\n` : ""}<TABLE CELLSPACING=0 CELLPADDING=0 CLASS='optBox'>
<tr><td><INPUT TYPE='HIDDEN' NAME='cmd_typ' VALUE='${cmd}'><INPUT TYPE='HIDDEN' NAME='cmd_mod' VALUE='2'></td></tr>
${rows.join("\n")}
<tr><td CLASS='optBoxItem' COLSPAN=2></td></tr>
<tr><td CLASS='optBoxItem'></td><td CLASS='optBoxItem'><INPUT TYPE='submit' NAME='btnSubmit' VALUE='Commit'> <INPUT TYPE='reset' VALUE='Reset'></td></tr>
</table>
</form>
</TD></TR>
</TABLE>
</td>
</tr>
</table>
</DIV>
</P>
<P><DIV CLASS='infoMessage'>Please enter all required information before committing the command.<br>Required fields are marked in red.<br>Failure to supply all required values will result in an error.</DIV></P>`,
  );
}

const resultPage = (body) => htmlPage("External Command Interface", "cmd", body);
const errorPage = (message) => resultPage(`<P><DIV CLASS='errorMessage'>${esc(message)}</DIV></P>\n`);
const SUCCESS_PAGE = resultPage(
  "<P><DIV CLASS='infoMessage'>Your command request was successfully submitted to Nagios for processing.<BR><BR>\nNote: It may take a while before the command is actually processed.<BR><BR>\n<A HREF='javascript:window.history.go(-2)'>Done</A></DIV></P>",
);

/// commit_command_data: checks a posted command and, when it passes, hands it to the "core" (applyCommand).
/// Returns the HTML answer.
function commitCommand(fields, cookies) {
  // 4.5.12+: the token in the form must equal the NagFormId cookie. Older versions only compare when there is a cookie.
  const cookie = cookies.NagFormId;
  const formId = fields.get("nagFormId");
  const formIdOK = cookie ? formId === cookie : !state.csrf;
  if (!formIdOK) return resultPage("<p>Error: Invalid or missing CSRF cookie!</p>\n");

  const cmd = Number(fields.get("cmd_typ"));
  if (!CMD_TITLE[cmd]) return errorPage("Error: An invalid command was specified!");
  const hostName = fields.get("host") ?? "";
  const serviceName = fields.get("service") ?? "";
  // clean_comment_data: semicolons would split the external command.
  const comment = (fields.get("com_data") ?? "").replaceAll(";", " ");
  let error = null;
  // The comment is required for the problem commands, and for the program-wide ones only with CMT_...=2.
  const programWide = PROGRAM_WIDE.includes(cmd);
  // A recheck takes no comment unless CMT_ asks for one.
  if (comment.trim() === "" && !CHECKS.includes(cmd) && (!programWide || state.notificationComment === 2)) error = "Comment was not entered";

  // Authorization: the mock user may command everything that exists, and the program-wide commands when it is
  // in authorized_for_system_commands.
  const hostCommand = [CMD.ackHost, CMD.hostDowntime, CMD.hostServicesDowntime, CMD.hostCheck].includes(cmd);
  const authorized = programWide ? state.systemCommands : hosts.has(hostName) && (hostCommand || findService(hostName, serviceName));
  if (!authorized) return errorPage("Sorry, but you are not authorized to commit the specified command.");

  const command = { cmd, host: hostName, service: serviceName, author: AUTHOR, comment };
  if (programWide) {
    // No options: the external command only carries the scheduled time.
  } else if (CHECKS.includes(cmd)) {
    command.start = parseNagiosTime(fields.get("start_time"));
    command.forced = fields.has("force_check");
    if (!error && (Number.isNaN(command.start) || !command.start)) error = "Start time must be non-zero or bad format has been submitted.";
  } else if (cmd === CMD.ackService || cmd === CMD.ackHost) {
    command.sticky = fields.has("sticky_ack");
    command.notify = fields.has("send_notification");
    command.persistent = fields.has("persistent");
  } else {
    command.start = parseNagiosTime(fields.get("start_time"));
    command.end = parseNagiosTime(fields.get("end_time"));
    command.fixed = Number(fields.get("fixed") ?? 0) > 0;
    command.trigger = Number(fields.get("trigger") ?? 0);
    command.duration = Number(fields.get("hours") ?? 0) * 3600 + Number(fields.get("minutes") ?? 0) * 60;
    // cmd.c only checks that both parse and that the end isn't before the start; the core is stricter.
    if (!error && (Number.isNaN(command.start) || Number.isNaN(command.end) || command.end < command.start)) error = "Start or end time not valid";
  }
  if (error) {
    log(`\x1b[31mcommand refused: ${error}\x1b[0m`);
    return errorPage(error);
  }
  applyCommand(command);
  return SUCCESS_PAGE;
}

/// What the Nagios core does with the external command. Like Nagios, it silently ignores what it can't use.
function applyCommand(c) {
  if (PROGRAM_WIDE.includes(c.cmd)) {
    // enable_all_notifications / disable_all_notifications: a no-op when already in that state.
    state.notifications = c.cmd === CMD.enableNotifications;
    return log(`\x1b[36m${state.notifications ? "ENABLE" : "DISABLE"}_NOTIFICATIONS: notifications are ${state.notifications ? "on" : "off"}\x1b[0m`);
  }
  const what = c.service && ![CMD.hostServicesDowntime, CMD.ackHost, CMD.hostCheck].includes(c.cmd) ? `${c.host} / ${c.service}` : c.host;
  if (CHECKS.includes(c.cmd)) {
    // schedule_service_check / schedule_host_check: the check runs at the scheduled time; the mock runs it at once and
    // keeps the state, so only the time of the last check changes. Without force_check a check that is already planned
    // earlier would win; the mock doesn't plan checks, so it runs either way.
    const target = c.cmd === CMD.serviceCheck ? findService(c.host, c.service) : hosts.get(c.host);
    target.checkedAt = Date.now();
    return log(`\x1b[36m${c.forced ? "SCHEDULE_FORCED" : "SCHEDULE"}_${c.cmd === CMD.serviceCheck ? "SVC" : "HOST"}_CHECK ${what}: checked now\x1b[0m`);
  }
  if (c.cmd === CMD.ackHost) {
    const host = hosts.get(c.host);
    // acknowledge_host_problem: there is nothing to acknowledge on a host that is up.
    if (host.status === HOST.up) return log(`\x1b[33mACKNOWLEDGE host ${what} ignored: the host is up\x1b[0m`);
    host.ack = { type: c.sticky ? ACK.sticky : ACK.normal, author: c.author, comment: c.comment };
    return log(`\x1b[36mACKNOWLEDGE host ${what} (${c.sticky ? "sticky" : "normal"}${c.notify ? ", notify" : ""}) by ${c.author}: ${c.comment}\x1b[0m`);
  }
  if (c.cmd === CMD.ackService) {
    const svc = findService(c.host, c.service);
    // acknowledge_service_problem: there is nothing to acknowledge on an OK service.
    if (svc.status === SERVICE.ok) return log(`\x1b[33mACKNOWLEDGE ${what} ignored: the service is OK\x1b[0m`);
    svc.ack = { type: c.sticky ? ACK.sticky : ACK.normal, author: c.author, comment: c.comment };
    return log(`\x1b[36mACKNOWLEDGE ${what} (${c.sticky ? "sticky" : "normal"}${c.notify ? ", notify" : ""}) by ${c.author}: ${c.comment}\x1b[0m`);
  }
  // cmd_schedule_downtime and downtime_add.
  const start = Math.floor(c.start / 1000) * 1000, end = Math.floor(c.end / 1000) * 1000;
  const duration = c.fixed ? (end - start) / 1000 : c.duration;
  if (c.trigger) return log(`\x1b[33mDOWNTIME ${what} ignored: triggered downtimes are not supported by the mock\x1b[0m`);
  if (start >= end) return log(`\x1b[33mDOWNTIME ${what} ignored: the end is not after the start\x1b[0m`);
  if (!c.fixed && !duration) return log(`\x1b[33mDOWNTIME ${what} ignored: a flexible downtime needs a duration\x1b[0m`);
  const targets =
    c.cmd === CMD.hostDowntime ? [[c.host, null]]
    : c.cmd === CMD.serviceDowntime ? [[c.host, c.service]]
    : services.filter((s) => s.host === c.host).map((s) => [s.host, s.name]);
  const now = Date.now();
  for (const [host, service] of targets) {
    const d = { id: nextDowntimeId++, host, service, start, end, fixed: c.fixed, duration, flexStart: null, author: c.author, comment: c.comment };
    // register_downtime: a flexible downtime starts at once when the host or service already has a problem.
    const problem = service ? findService(host, service).status !== SERVICE.ok : hosts.get(host).status !== HOST.up;
    if (!d.fixed && problem && start <= now && now <= end) d.flexStart = now;
    downtimes.push(d);
  }
  const scope = { [CMD.hostDowntime]: "host", [CMD.serviceDowntime]: "service", [CMD.hostServicesDowntime]: "all services of" }[c.cmd];
  log(`\x1b[36mDOWNTIME ${scope} ${what}, ${c.fixed ? "fixed" : `flexible ${duration} s`} ${nagiosTime(new Date(start))} - ${nagiosTime(new Date(end))} by ${c.author}: ${c.comment}\x1b[0m`);
}

const parseCookies = (header = "") => Object.fromEntries(header.split(/;\s*/).filter(Boolean).map((c) => [c.slice(0, c.indexOf("=")), c.slice(c.indexOf("=") + 1)]));

async function readBody(req) {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  return Buffer.concat(chunks).toString();
}

// ---------------------------------------------------------------------------------------------
// Mock-only control endpoints (no auth)

function handleControl(url) {
  if (url.pathname === "/mock/requests") return [200, { requests: state.requests }];
  if (url.pathname === "/mock/reset") {
    for (const s of services) {
      setService(s, SERVICE.ok, " (mock/reset)");
      s.ack = null;
      s.checkedAt = null;
    }
    for (const [name, h] of hosts) {
      setHost(name, HOST.up);
      h.ack = null;
      h.checkedAt = null;
    }
    downtimes.length = 0;
    state.fault = "none";
    state.csrf = true;
    state.dateFormat = "us";
    state.notifications = true;
    state.notificationComment = 0;
    state.systemCommands = true;
    return [200, { ok: true }];
  }
  if (url.pathname === "/mock/config") {
    const fault = url.searchParams.get("fault");
    if (fault && !["none", "auth", "forbidden", "503", "redirect", "invalid-json", "slow", "hang"].includes(fault)) return [400, { error: "Unknown fault" }];
    if (fault) state.fault = fault;
    const csrf = url.searchParams.get("csrf");
    const dateFormat = url.searchParams.get("dateFormat");
    if ((csrf && !["on", "off"].includes(csrf)) || (dateFormat && !DATE_FORMATS.includes(dateFormat))) {
      return [404, { error: `csrf must be on|off, dateFormat must be ${DATE_FORMATS.join("|")}` }];
    }
    const onOff = ["notifications", "systemCommands"].map((k) => [k, url.searchParams.get(k)]).filter(([, v]) => v);
    const comment = url.searchParams.get("notificationComment");
    if (onOff.some(([, v]) => !["on", "off"].includes(v)) || (comment && !["0", "1", "2"].includes(comment))) {
      return [404, { error: "notifications and systemCommands must be on|off, notificationComment 0|1|2" }];
    }
    if (csrf) state.csrf = csrf === "on";
    if (dateFormat) state.dateFormat = dateFormat;
    for (const [k, v] of onOff) state[k] = v === "on";
    if (comment) state.notificationComment = Number(comment);
    return [200, { ok: true, csrf: state.csrf, dateFormat: state.dateFormat, fault: state.fault, notifications: state.notifications,
                   notificationComment: state.notificationComment, systemCommands: state.systemCommands }];
  }
  if (url.pathname === "/mock/set") {
    const p = url.searchParams;
    const svc = findService(p.get("host"), p.get("service"));
    const status = { ok: SERVICE.ok, warning: SERVICE.warning, critical: SERVICE.critical, unknown: SERVICE.unknown }[p.get("status")];
    if (!svc) return [404, { error: `unknown host/service "${p.get("host")}" / "${p.get("service")}"` }];
    if (!status) return [404, { error: `unknown status "${p.get("status")}"` }];
    setService(svc, status, " (mock/set)");
    return [200, { ok: true, host: svc.host, service: svc.name, status: SERVICE_NAME[status] }];
  }
  if (url.pathname === "/mock/sethost") {
    const p = url.searchParams;
    const status = { up: HOST.up, down: HOST.down, unreachable: HOST.unreachable }[p.get("status")];
    if (!hosts.has(p.get("host"))) return [404, { error: `unknown host "${p.get("host")}"` }];
    if (!status) return [404, { error: `unknown status "${p.get("status")}"` }];
    setHost(p.get("host"), status);
    return [200, { ok: true, host: p.get("host"), status: HOST_NAME[status] }];
  }
  return [404, { error: "not found" }];
}

// ---------------------------------------------------------------------------------------------
// Router

const handler = async (req, res) => {
  state.requests++;
  const url = new URL(req.url, "http://localhost");
  const send = (code, body, headers = {}) => {
    res.writeHead(code, { "Content-Type": "application/json", ...headers });
    res.end(typeof body === "string" ? body : JSON.stringify(body, null, 1));
  };
  const sendHTML = (body, headers = {}) => send(200, body, { "Content-Type": "text/html; charset=utf-8", ...headers });

  if (state.offline) return send(503, '{"error":"mock server is offline"}');
  if (url.pathname.startsWith("/redirect/")) return send(302, '{"redirect":true}', { Location: url.pathname.slice("/redirect".length) + url.search });
  if (url.pathname.startsWith("/mock/")) return send(...handleControl(url));
  if (url.pathname === "/polly/feed.json") {
    if (!checkFeedAuth(req)) return send(401, '{"error":"unauthorized"}');
    return send(200, feed(req));
  }

  if (url.pathname.startsWith("/icingaweb2/")) {
    // Apache's Basic authentication in front of Icinga Web, as on icinga.webhare.net.
    if (!checkAuth(req)) return send(401, "<html><body><h1>Unauthorized</h1></body></html>", { "Content-Type": "text/html", "WWW-Authenticate": 'Basic realm="Icinga Web 2"' });
    if (state.fault === "redirect") return send(302, "", { Location: "/icingaweb2/authentication/login" });
    if (state.fault === "503") return send(503, "<html>Service Unavailable</html>", { "Content-Type": "text/html" });
    if (state.fault === "hang") return;
    if (!url.pathname.startsWith("/icingaweb2/icingadb/")) return send(404, "<html>Not found</html>", { "Content-Type": "text/html" });
    const [code, body, type] = await handleIcingaWeb(req, url);
    return send(code, body, type ? { "Content-Type": type } : {});
  }
  if (url.pathname === "/v1" || url.pathname.startsWith("/v1/")) {
    if (!checkAuth(req)) return send(401, { error: 401, status: "Unauthorized. Please check your user credentials." }, { "WWW-Authenticate": 'Basic realm="Icinga 2"' });
    if (state.fault === "auth") return send(401, { error: 401, status: "Unauthorized. Please check your user credentials." });
    if (state.fault === "forbidden") return send(403, { error: 403, status: "No permission to access this resource." });
    if (state.fault === "503") return send(503, '{"error":"unavailable"}');
    if (state.fault === "redirect") return send(302, '{"redirect":true}', { Location: "/redirect-target" });
    if (state.fault === "invalid-json") return send(200, "{broken");
    if (state.fault === "hang") return;
    return send(...(await handleIcinga(req, url)));
  }

  const cgi = url.pathname.startsWith("/nagios/cgi-bin/") ? url.pathname.slice("/nagios/cgi-bin/".length) : null;
  if (!["statusjson.cgi", "extinfo.cgi", "cmd.cgi"].includes(cgi)) return send(404, '{"error":"not found"}');
  if (!checkAuth(req)) return send(401, '{"error":"unauthorized"}', { "WWW-Authenticate": 'Basic realm="Nagios Access"' });

  if (cgi === "statusjson.cgi") {
    if (state.fault === "auth") return send(401, '{"error":"unauthorized"}');
    if (state.fault === "503") return send(503, '{"error":"unavailable"}');
    if (state.fault === "redirect") return send(302, '{"redirect":true}', { Location: "/redirect-target" });
    if (state.fault === "invalid-json") return send(200, "{broken");
    if (state.fault === "hang") return;
    if (state.fault === "slow") {
      const timer = setTimeout(() => send(200, handleQuery(url.searchParams)), 2000);
      res.once("close", () => clearTimeout(timer));
      return;
    }
    return send(200, handleQuery(url.searchParams));
  }
  if (cgi === "extinfo.cgi") return sendHTML(extinfoPage(url.searchParams));
  // cmd.cgi reads its variables from the query and from a POST body alike (getcgi.c).
  const cookies = parseCookies(req.headers.cookie);
  const fields = new URLSearchParams(url.search);
  if (req.method === "POST") for (const [k, v] of new URLSearchParams(await readBody(req))) fields.append(k, v);
  if (fields.get("cmd_mod") === "2") return sendHTML(commitCommand(fields, cookies));
  // set_cookie (4.5.12+): a new token only when the request doesn't carry one; it has no Path, so it is scoped to
  // /nagios/cgi-bin/. Older versions never set it and only echo a cookie the web UI's JavaScript set.
  let formId = cookies.NagFormId || null;
  const headers = {};
  if (state.csrf && !formId) {
    formId = randomBytes(8).toString("hex");
    headers["Set-Cookie"] = `NagFormId=${formId}; SameSite=Strict; HttpOnly`;
  }
  sendHTML(commandForm(fields, formId), headers);
};
const server = opts.tls ? https.createServer(selfSignedCertificate(), handler) : http.createServer(handler);

// ---------------------------------------------------------------------------------------------
// Terminal UI

function color(status) {
  return { [SERVICE.ok]: "\x1b[32m", [SERVICE.warning]: "\x1b[33m", [SERVICE.critical]: "\x1b[31m", [SERVICE.unknown]: "\x1b[35m" }[status] ?? "";
}

function log(msg) {
  const t = new Date().toLocaleTimeString();
  process.stdout.write(`\x1b[2m${t}\x1b[0m ${msg}\n`);
}

function help() {
  console.log(`
Keys:
  w / c / u   put a random OK service into WARNING / CRITICAL / UNKNOWN
  d / r       mark a random host DOWN / UNREACHABLE
  o           everything OK (all services and hosts)
  n           do one rotation step now
  space       pause / resume automatic rotation (every ${opts.interval}s, currently ${state.rotating ? "on" : "paused"})
  x           toggle offline mode (HTTP 503 for every request)
  a           toggle authentication (currently ${state.auth ? "on" : "off"})
  s           show current state
  h           this help
  q           quit

Without auth: GET /mock/reset, GET /mock/set?host=H&service=S&status=ok|warning|critical|unknown,
  GET /mock/sethost?host=H&status=up|down|unreachable,
  GET /mock/config?csrf=on|off&dateFormat=${DATE_FORMATS.join("|")}, /redirect/<path> (302)
  GET /mock/config?notifications=on|off&notificationComment=0|1|2&systemCommands=on|off
Polly feed: GET /polly/feed.json (Basic login, "Authorization: Bearer ${opts.token}" or "X-API-Key: ${opts.token}")
`);
}

function showState() {
  console.log(
    `\nrotation: ${state.rotating ? "on" : "paused"}  offline: ${state.offline}  auth: ${state.auth ? `${opts.user}:${opts.password}` : "off"}  csrf: ${state.csrf ? "on" : "off"}  dates: ${state.dateFormat}  notifications: ${state.notifications ? "on" : "off"}  requests: ${state.requests}`,
  );
  const marks = (host, service, ack) =>
    [ack ? `ACK${ack.type === ACK.sticky ? " (sticky)" : ""}` : "", downtimeDepth(host, service) ? `DOWNTIME ${downtimeDepth(host, service)}` : ""].filter(Boolean).join(" ");
  for (const [name, h] of hosts) {
    const hc = h.status === HOST.up ? "\x1b[32m" : "\x1b[31m";
    console.log(`  ${hc}${name} [${HOST_NAME[h.status]}]\x1b[0m ${marks(name, null, null)}`);
    for (const s of services.filter((s) => s.host === name)) {
      console.log(`      ${color(s.status)}${SERVICE_NAME[s.status].padEnd(8)}\x1b[0m ${s.name} ${marks(s.host, s.name, s.ack)}`);
    }
  }
  for (const d of downtimes) {
    console.log(`  downtime ${d.id}: ${d.host}${d.service ? ` / ${d.service}` : ""} ${nagiosTime(new Date(d.start))} - ${nagiosTime(new Date(d.end))} ${d.fixed ? "fixed" : `flexible ${d.duration} s`}${downtimeInEffect(d) ? " (in effect)" : ""}`);
  }
  console.log();
}

function forceRandomService(status) {
  const candidates = services.filter((s) => s.status === SERVICE.ok);
  if (!candidates.length) return log("no OK services left");
  setService(pick(candidates), status, " (manual)");
}

function forceRandomHost(status) {
  const candidates = [...hosts].filter(([, h]) => h.status === HOST.up);
  if (!candidates.length) return log("no UP hosts left");
  setHost(pick(candidates)[0], status);
}

const keys = {
  w: () => forceRandomService(SERVICE.warning),
  c: () => forceRandomService(SERVICE.critical),
  u: () => forceRandomService(SERVICE.unknown),
  d: () => forceRandomHost(HOST.down),
  r: () => forceRandomHost(HOST.unreachable),
  o: () => {
    for (const s of services) setService(s, SERVICE.ok, " (manual)");
    for (const name of hosts.keys()) setHost(name, HOST.up);
  },
  n: rotate,
  " ": () => log(`automatic rotation ${(state.rotating = !state.rotating) ? "resumed" : "paused"}`),
  x: () => log(`offline mode ${(state.offline = !state.offline) ? "ON (503)" : "off"}`),
  a: () => log(`authentication ${(state.auth = !state.auth) ? `on (${opts.user}:${opts.password})` : "off"}`),
  s: showState,
  h: help,
  "?": help,
  q: quit,
  "\u0003": quit, // Ctrl-C
};

function quit() {
  clearInterval(timer);
  server.close();
  process.stdin.setRawMode?.(false);
  process.exit(0);
}

server.listen(Number(opts.port), () => {
  const auth = state.auth ? `${encodeURIComponent(opts.user)}:${encodeURIComponent(opts.password)}@` : "";
  console.log(`Mock Nagios listening on ${scheme}://localhost:${opts.port}/nagios/cgi-bin/statusjson.cgi`);
  console.log(`Add it to Polly with:  ${scheme}://${auth}localhost:${opts.port}/`);
  console.log(`Polly feed:            ${scheme}://localhost:${opts.port}/polly/feed.json  (header X-API-Key: ${opts.token})`);
  if (process.stdin.isTTY) {
    process.stdin.setRawMode(true);
    process.stdin.setEncoding("utf8");
    process.stdin.on("data", (key) => keys[key.toLowerCase()]?.());
    help();
  } else {
    console.log("(stdin is not a terminal: keyboard controls disabled)");
  }
});
