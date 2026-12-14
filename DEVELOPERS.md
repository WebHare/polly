# Developing Polly

How to build and run Polly and the mock Nagios server it is tested against. For what Polly does, see
[README.md](README.md) and [doc/requirements.md](doc/requirements.md); for how it is built and why, see
[doc/architecture.md](doc/architecture.md).

## Requirements

- Xcode 27 or later. Polly targets macOS 14+ and iOS 17+. App Store Connect refuses iOS and iPadOS builds
  made with an SDK older than iOS 27 from April 2027 (ITMS-90725), so uploads must use Xcode 27.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- Node.js 18 or later, for the mock Nagios server. It has no npm dependencies.
- For VS Code: we think you need the
  [SweetPad](https://marketplace.visualstudio.com/items?itemName=sweetpad.sweetpad) extension to build, run
  and debug the app from VS Code.

If `xcode-select -p` points to the Command Line Tools instead of Xcode, prefix the `xcodebuild` commands
below with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

### Signing

Builds default to the WebHare bv team (`DEVELOPMENT_TEAM = MF6WPNPK5H` in `Config/Signing.xcconfig`, referenced by `project.yml`). To let Xcode
create the signing certificate and profiles, add an Apple ID that is a member of that team in Xcode →
Settings → Accounts. Simulator builds don't need this.

For local macOS builds without WebHare team access, create `Local.xcconfig` next to `project.yml` with an existing Apple Development certificate and its team ID:

```xcconfig
CODE_SIGN_STYLE[sdk=macosx*] = Manual
DEVELOPMENT_TEAM[sdk=macosx*] = YOUR_CERTIFICATE_TEAM_ID
CODE_SIGN_IDENTITY[sdk=macosx*] = Apple Development: Your Name (CERTIFICATE_ID)
// Without a provisioning profile with iCloud, leave out the iCloud entitlements; such a build doesn't sync.
POLLY_MACOS_ENTITLEMENTS = App/macOS/Polly.entitlements
```

Find the exact certificate name with `security find-identity -v -p codesigning`; use the team that issued that certificate. `Local.xcconfig` is ignored by Git and optionally included for both Debug and Release. Xcode, SweetPad and `xcodebuild` read it without regenerating the project. The macOS conditions leave iOS signing unchanged. Keep this file on the development machine only; official builds use a clean checkout with the WebHare defaults.

Build both local configurations without command-line signing overrides. In particular, `CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` takes precedence over the local file and returns to ad-hoc signing. Using the same stable certificate and bundle identifier allows Keychain permission to survive rebuilds and switching between Polly DEV and the local Release. Changing to a different signing identity or distribution channel may require authorization again. A local Release is not an official TestFlight or App Store release. See [issue #77](https://github.com/WebHare/polly/issues/77).

### iCloud

Polly shares the source list through iCloud key-value storage and keeps passwords in iCloud Keychain (see
`SourceSync` in PollyKit). That needs, for the App ID `nl.webhare.polly` in the WebHare bv team:

- The **iCloud** capability with key-value storage enabled. Key-value storage needs no CloudKit container.
- Provisioning profiles generated after that, for development and App Store, on both platforms. The App Store
  profiles in the `APPSTORE_PROFILE_IOS` and `APPSTORE_PROFILE_MACOS` secrets (maintained by WebHare's
  portal) must be regenerated, or TestFlight builds fail on the new entitlements.

The entitlements are in `App/macOS/Polly-iCloud.entitlements` and `App/iOS/Polly.entitlements`: the key-value
store `$(TeamIdentifierPrefix)nl.webhare.polly` and the keychain group `$(AppIdentifierPrefix)nl.webhare.polly`,
the same on both platforms so they share both. A macOS build signed without such a profile (your own
certificate, ad-hoc, the Developer ID DMG from CI) is killed at launch with these entitlements, so it uses
`App/macOS/Polly.entitlements` through `POLLY_MACOS_ENTITLEMENTS` and doesn't sync. Its keychain passwords stay
on the Mac.

Debug builds use their own list in iCloud (`sources-debug`), so test sources never reach your real devices.
To test syncing, run a Debug build signed with the team on the Mac and one in the iOS Simulator signed in to the
same Apple Account; **Features → Trigger iCloud Sync** in the Simulator pulls changes right away.

## The Xcode project

`project.yml` is the source of truth. Regenerate `Polly.xcodeproj` after you add or remove files, or after
editing `project.yml`:

```sh
xcodegen generate
```

The generated project is committed, so you only need XcodeGen when the file list changes.

## 1. Start the mock Nagios server

```sh
node mock/nagios-mock.mjs                # http://localhost:8080, login nagiosadmin / nagios
```

The mock imitates a Nagios server, with made-up hosts and services that slowly rotate through
OK/WARNING/CRITICAL/UNKNOWN and host DOWN/UNREACHABLE. Leave it running in its own terminal. On startup it
prints the URL to add to Polly.

Options:

| Option | Default | |
|---|---|---|
| `--port` | `8080` | Port to listen on |
| `--interval` | `15` | Seconds between automatic status changes |
| `--user`, `--password` | `nagiosadmin`, `nagios` | Basic auth login |
| `--no-auth` | | Accept requests without a login |
| `--no-rotate` | | Start with automatic status changes paused |
| `--tls` | | Serve https with a self-signed certificate for `localhost`, made with `openssl` at start |
| `--token` | `polly-token` | Secret accepted by the Polly feed as `X-API-Key` or `Authorization: Bearer` |

While it runs, press keys in its terminal to change what Polly sees:

| Key | Effect |
|---|---|
| `w` / `c` / `u` | Put a random OK service into WARNING / CRITICAL / UNKNOWN |
| `d` / `r` | Mark a random host DOWN / UNREACHABLE |
| `o` | Everything OK |
| `n` | Do one rotation step now |
| space | Pause or resume automatic rotation |
| `x` | Offline mode: answer every request with HTTP 503 |
| `a` | Turn authentication on or off |
| `s` | Show the current state |
| `h` | Help |
| `q` | Quit |

Keyboard controls only work when the mock runs in a terminal, not when it is started with `&`.

## 2. Run the app

### macOS

Debug builds produce **Polly DEV.app**, with a yellow DEV ribbon on the Dock/Finder icon. Release builds
remain **Polly.app**; iOS is unchanged. Both macOS builds retain the same bundle identifier, settings and
Keychain entries, so this visual distinction does not create a separate monitoring configuration.

The development icon is generated from the existing exported release icons, with the same yellow ribbon
as Office42 and Application42. After regenerating the original design icons, run (requires `rsvg-convert`):

```sh
python3 /absolute/path/to/polly/scripts/generate-dev-icon.py
python3 /absolute/path/to/polly/scripts/generate-dev-icon.py --check
```

In Xcode: open `Polly.xcodeproj`, choose the **Polly** scheme with **My Mac** as destination, and press Run.
In VS Code, use SweetPad.

From the project root, build and launch the signed Debug app:

```sh
./start
```

Quit any running copy of Polly first. The launcher uses the signing configuration described above.

Polly is a menu bar app with no Dock icon, so look for its icon in the menu bar rather than for a window.
Open **Servers** from there to add a server.

### iPhone and iPad simulator

In Xcode: choose the **Polly** scheme with an iPhone or iPad simulator as destination, and press Run.

From the command line (use any simulator from `xcrun simctl list devices available`):

```sh
xcodebuild -project Polly.xcodeproj -scheme Polly -destination 'platform=iOS Simulator,name=iPhone 16' \
  -derivedDataPath .build/DerivedData build
xcrun simctl boot "iPhone 16"; open -a Simulator
xcrun simctl install "iPhone 16" .build/DerivedData/Build/Products/Debug-iphonesimulator/Polly.app
xcrun simctl launch "iPhone 16" nl.webhare.polly
```

The simulator shares the Mac's network, so `localhost` reaches the mock there too. Polly only polls while
it is in the foreground on iOS.

## 3. Add the mock to Polly

Add a server and paste this URL:

```
http://nagiosadmin:nagios@localhost:8080/
```

Polly moves the username and password into their own fields. Use the URL the mock prints if you changed
the port or login, or leave out `nagiosadmin:nagios@` when the mock runs with `--no-auth`.

Besides the status, the mock serves the check page (`extinfo.cgi`) with action and notes links, and the
acknowledge and downtime forms (`cmd.cgi`, for a service, a host and all services of a host) with their CSRF token
and cookie. Commands change the mock's state the way they change Nagios: a normal acknowledgement ends on the next
state change and a sticky one on recovery, and downtimes count in `scheduled_downtime_depth` while they are in
effect. Press `s` to see the acknowledgements and downtimes. What the mock leaves out is listed under "Where the
mock differs" in [doc/nagios-protocol.md](doc/nagios-protocol.md).

The same mock is also an Icinga server, with the same hosts and services and the same login: it serves Icinga Web's
Icinga DB pages under `/icingaweb2` and the Icinga 2 REST API under `/v1`. To try it, add an **Icinga** source with
the URL `http://localhost:8080/icingaweb2` (Icinga Web login), or `http://localhost:8080` as a REST API user (with
the port, or Polly uses Icinga's 5665). See [doc/icinga-protocol.md](doc/icinga-protocol.md) for what it does and
leaves out.

## Tests

Unit tests:

```sh
swift test --package-path Packages/PollyKit
```

`MockIntegrationTests` runs the real `NagiosClient` against the mock, and its nested `Icinga` suite the real
`IcingaClient` against the mock's Icinga 2 API; `IcingaWeb` does the same for `IcingaWebClient`. The suite is skipped unless
`POLLY_MOCK_URL` is set. Start the mock with rotation paused, so that statuses don't change during a test:

```sh
node mock/nagios-mock.mjs --no-rotate &
POLLY_MOCK_URL=http://localhost:8080 swift test --package-path Packages/PollyKit --filter MockIntegrationTests
```

`MockTLSIntegrationTests` (Apple platforms only) checks "Verify TLS certificate" against a mock with a self-signed
certificate. It is skipped unless `POLLY_MOCK_TLS_URL` is set:

```sh
node mock/nagios-mock.mjs --no-rotate --port 8443 --tls &
POLLY_MOCK_TLS_URL=https://localhost:8443 swift test --package-path Packages/PollyKit --filter MockTLSIntegrationTests
```

`MCPListenerTests` and `MCPServiceTests` open real sockets on `127.0.0.1` (a random port), so they need no
mock. To try the MCP server of a running app with Claude Code without changing your Claude Code configuration,
put the server in a temporary file and point one session at it:

```sh
printf '{"mcpServers":{"Polly":{"type":"http","url":"http://127.0.0.1:7659/mcp","headers":{"Authorization":"Bearer %s"}}}}' "$TOKEN" > /tmp/polly-mcp.json
echo "Which servers are down?" | claude -p --strict-mcp-config --mcp-config /tmp/polly-mcp.json --allowedTools "mcp__Polly__list_problems"
```

The tests put the mock into a known state through endpoints that need no login:

| Endpoint | Effect |
|---|---|
| `GET /mock/reset` | All hosts up, all services OK, no acknowledgements or downtimes, default `cmd.cgi` behaviour |
| `GET /mock/set?host=H&service=S&status=ok\|warning\|critical\|unknown` | Set one service's status |
| `GET /mock/sethost?host=H&status=up\|down\|unreachable` | Set one host's status |
| `GET /mock/config?csrf=on\|off&dateFormat=us\|euro\|iso8601\|strict-iso8601` | `csrf=off` behaves like Nagios 4.5.11 and older (no CSRF token, as on monitor.webhare.net); `dateFormat` is Nagios' `date_format` (monitor.webhare.net uses `iso8601`) |
| `GET /mock/config?notifications=on\|off&notificationComment=0\|1\|2&systemCommands=on\|off` | `notifications` is the program-wide `enable_notifications`; `notificationComment` is `CMT_DISABLE_NOTIFICATIONS`/`CMT_ENABLE_NOTIFICATIONS` in `cgi.cfg` (0 no comment field, 1 optional, 2 required); `systemCommands=off` takes the user out of `authorized_for_system_commands` |
| `/redirect/<path>` | Answers with a 302 redirect to `/<path>` |

The mock also serves its problems as a [Polly feed](doc/feed-format.md) at `/polly/feed.json`: one item per
service that is not OK and per host that is down, with a deadline on critical items. Add it to Polly as a
**Feed** with the custom header `X-API-Key` and the value `polly-token` (or `Authorization` with
`Bearer polly-token`, or the Basic login).

`URLMonitorNetworkTests` checks real websites, including badssl.com's broken certificates. It is skipped
unless `POLLY_NETWORK_TESTS` is set:

```sh
POLLY_NETWORK_TESTS=1 swift test --package-path Packages/PollyKit --filter URLMonitorNetworkTests
```

CI runs the unit tests and builds the macOS app ([.github/workflows/build.yml](.github/workflows/build.yml),
see [Continuous integration](#continuous-integration)), and checks that the iOS app compiles
([.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)). The Linux CI job (amd64 and arm64),
which runs the full portable suite and real HTTP mock integration with `scripts/test-linux.py` and tests the
container image, is disabled for now; run `scripts/test-linux.py` locally when you change shared code. Run the native mock integration and
external network tests locally when you change the client; those are not enabled in macOS CI.

### Changing the mock

The mock is developed together with the client. When a real Nagios turns out to behave differently, first
change the mock to match, watch the integration tests fail, and then fix the client. To find out what a real
server sends, turn on `debugLog` (see "Debugging" in [doc/architecture.md](doc/architecture.md#debugging)) and compare its requests and responses with
the mock's. [doc/nagios-protocol.md](doc/nagios-protocol.md) describes what Polly sends and expects; update it
too.

### Linux tests

With Docker and Python 3 installed, run this from any directory (replace the checkout path):

```sh
python3 /absolute/path/to/polly/scripts/test-linux.py
```

The runner uses `swift:6.4.2-noble` and `node:22.14.0-bookworm-slim`, starts its own mock on an isolated
container network, waits for readiness, and runs the entire PollyKit suite with `POLLY_MOCK_URL` set. It
fails if the real HTTP integration suite did not pass, even if Swift exits successfully. No host port is
published. Its containers and network are removed in `finally`; on macOS it starts OrbStack only if stopped
and stops it again afterwards. Build artifacts remain in `.build/linux`.

Verified on Linux arm64 with Swift 6.4.2: 100 tests, none skipped, including all 12 real HTTP mock tests.
Swift 6.2.4 hit the upstream [concurrent cancellation deadlock](https://github.com/swiftlang/swift-corelibs-foundation/issues/5412);
6.4.2 includes the fix. The Apple builds remain on Swift 6.2. Linux's per-task redirect delegate is also
ignored, so Polly uses a short-lived session delegate there, retaining the supplied configuration and
cookie storage. This costs connection reuse; revisit it if polling becomes frequent.

Nagios parsing, credentials in requests, redirects, refused connections, commands, settings, polling,
summaries and certificate-date parsing are tested on both platforms. The concurrency stress test uses
real HTTP: Linux's custom URLProtocol implementation cannot reliably simulate concurrent delayed
callbacks or redirect callbacks.

Only these 14 tests require Apple APIs and are absent on Linux:

- `CertificateTests.untrustedCertificateIsInvalid`
- `URLKindTests.statusCountsOneHostWithAServicePerCheck` and `httpStatusCodes`
- `TransportTests.urlMonitorReportsAHealthySite`, `urlMonitorReportsServerErrorsAndSendsCredentials`,
  `urlMonitorDoesNotFollowRedirects` and `urlMonitorSkipsTheRestWhenDNSFails`
- `DNSResolverTests.resolvesLiteralAddressesWithoutANetwork` and `failsForAnInvalidName`
- All four `URLMonitorNetworkTests`: `healthySite`, `readsTheExpiryOfARealChain`,
  `brokenCertificatesStillShowWhetherTheServerAnswers` and `unresolvableHost`
- `ServerStoreTests.realKeychainRoundTrip`

Linux adds `BackendPlatformTests.unsupportedURLBackendFailsThroughEveryCaller`, which verifies the
explicit unsupported error in the factory, monitor and server form. Apple-only code also includes
Keychain storage, `ServerStore.makeDefault()` and the long localized duration formatter; Linux callers
must provide their own store configuration and use the portable compact duration format.

Native verification used macOS arm64, Swift 6.2 / Xcode 26.0.1: 109 tests executed with mock integration and
Keychain enabled, plus the four external URL checks separately. Both the universal macOS Release build
and iOS Simulator Release build pass. CI also verifies all 100 portable tests on Linux amd64 with Swift
6.4.2, including real HTTP mock integration. Physical iOS devices have not been verified.
The opt-in Keychain test uses a unique temporary service and deletes its own credentials:

```sh
POLLY_KEYCHAIN_TESTS=1 swift test --package-path /absolute/path/to/polly/Packages/PollyKit --filter realKeychainRoundTrip
```

## Web service

`Packages/PollyWeb` is a separate executable package. It uses Vapor 4.122.3 and its committed lockfile;
native apps still depend only on PollyKit. Build with Apple Swift 6.2 or Linux Swift 6.4.2. The bundled
HTML/CSS/JavaScript dashboard uses the same-origin status API. Its fonts and artwork require no internet
connection. The browser uses one request at a time, a ten-second timeout and a five-second retry interval.
Hidden tabs stop polling and revalidate immediately on return. Source age advances monotonically between
answers and across repeated measurements; the display clock does not need to match the server clock.

TV pages contain eight rows (five at viewport heights up to 900px), preserve server order, and rotate every
15 seconds. Pointer/keyboard interaction pauses rotation until Resume. Open details, motion off, system
reduced motion and hidden tabs pause it too; Previous/Next remain available. Tablet/phone widths below
1100px show the full list. Use native browser fullscreen/kiosk controls on the chosen display device.

Copy [examples/polly-web.yaml](examples/polly-web.yaml) to a private location outside the checkout. Set its
Nagios URLs and credentials, use file permissions `600`, and leave `passwordStorage: file`. The service
reads the file at startup without rewriting it. Use `sources:` for the source list; the legacy `servers:`
key is accepted without rewriting, but do not combine both keys. Even paused sources must use `type: nagios`; URL monitoring
and Keychain are unavailable to the service. Native traffic logging and notification settings are ignored.

Start on loopback from any directory, replacing the absolute paths:

```sh
POLLY_CONFIG=/absolute/path/to/polly.yaml swift run --package-path /absolute/path/to/polly/Packages/PollyWeb polly-web serve --hostname 127.0.0.1 --port 8088
```

Open `http://127.0.0.1:8088/`. `/api/status` returns display-only JSON; all timestamps are ISO 8601. It
distinguishes empty, paused, waiting, partial, unreachable, problems and OK. Per-server age increases
without changing the last source measurement. Data becomes stale at 150 seconds; pending checks and
incomplete coverage cannot produce OK. `/healthz` returns only a process/poller status; an upstream outage
does not fail liveness, but a poll loop without a completed round for 180 seconds does. Ctrl-C or SIGTERM
stops the listener and awaits cancellation of the poll loop.

### Viewer authentication

Create a bcrypt hash through stdin, with no password in shell history or process arguments. Build first,
then use Python's hidden terminal prompt (replace both paths). `pipefail` prevents a failed prompt or hash
command from being mistaken for a valid secret file:

```sh
swift build --package-path /absolute/path/to/polly/Packages/PollyWeb
set -o pipefail
umask 077
python3 -c 'import getpass; print(getpass.getpass("Viewer password: "))' | /absolute/path/to/polly/Packages/PollyWeb/.build/debug/polly-web hash-password > /absolute/path/to/viewer.hash
```

Passwords must contain 12 through 72 UTF-8 bytes without newlines. The command produces cost-12 bcrypt;
the service accepts costs 10 through 14. Extra command arguments and oversized stdin are rejected without
echoing the input. Set both authentication variables even for local testing:

```sh
POLLY_CONFIG=/absolute/path/to/polly.yaml POLLY_VIEWER_USERNAME=viewer POLLY_VIEWER_PASSWORD_HASH_FILE=/absolute/path/to/viewer.hash /absolute/path/to/polly/Packages/PollyWeb/.build/debug/polly-web serve --hostname 127.0.0.1 --port 8088
```

The browser asks for the viewer credentials, which are separate from the Nagios credentials. The same guard
protects HTML, API and health. Network binds (including `--bind` and `-H`) are refused without authentication.
For a network deployment, terminate HTTPS at a reverse proxy and keep Polly's internal HTTP port private;
use the container and reverse-proxy examples below. Do not place passwords in URLs.

The single viewer account has a global budget of ten failures/in-flight attempts per 60 seconds and eight
concurrent password checks, avoiding unbounded tracking of spoofable client IPs. A burst can return 429
with `Retry-After: 60`. This also applies to health clients using the viewer credentials.

### Service tests

```sh
swift test --package-path /absolute/path/to/polly/Packages/PollyWeb
python3 /absolute/path/to/polly/scripts/test-web.py
python3 /absolute/path/to/polly/scripts/test-linux.py
```

`test-web.py` builds the server, starts two mocks on free loopback ports and checks real authenticated
requests, source aggregation, private paths, refused writes, final CLI bind validation and graceful shutdown.
It also checks password-input rejection, sanitized YAML errors and an unreachable source alongside a critical
source while process health stays OK.
The mock's `/mock/requests` endpoint proves that additional viewers do not cause additional Nagios requests.
The fixtures are read-only files; their contents are checked after running. Every process is stopped in
`finally`. Linux runs the same check inside the Swift container against two isolated Node containers,
installs Python only in that disposable test container and uses the committed dependency versions.
No production monitor is used.

The final tested architecture/browser matrix is recorded under [Container verification](#container-verification).
The earlier core-only results above are historical. CI runs the service and image on native Linux amd64
and arm64 runners; it also guards the native macOS and iOS Simulator builds. Physical-device testing and
production deployment are separate from these software checks.

## Linux container installation

Requirements: Docker Engine with Compose v2 or later, Git, and an ordinary non-root operator account
that can run Docker. The runtime uses Swift 6.4.2 on Ubuntu 24.04. The Swift standard library is statically
linked; the compiler is absent from the final image, and Node is only a test dependency.
Build on the architecture you intend to run. Cross-compiling alone is not runtime verification.

Clone the source and build a commit-tagged local image (substitute your checkout path):

```sh
git clone https://github.com/unilynx/maggie.git /absolute/path/to/polly
```

```sh
export POLLY_REVISION=$(git -C /absolute/path/to/polly rev-parse HEAD)
export POLLY_IMAGE=polly-web:$POLLY_REVISION
docker build --build-arg REVISION="$POLLY_REVISION" --tag "$POLLY_IMAGE" /absolute/path/to/polly
```

The image label records the source revision. Build from a clean checkout; a revision label cannot describe
uncommitted changes. Base images and Swift dependencies are pinned; Ubuntu security packages are resolved
at build time, so record the resulting image ID too. No registry or release is needed.

Keep configuration and the viewer hash outside the checkout. Create a private directory, copy
[the example](examples/polly-web.yaml), and edit the Nagios URL/account there. These are the upstream
credentials, not the viewer account. Both files must be readable by the container UID. With an ordinary
non-root operator, retain ownership and use that UID/GID as below; do not make the files world-readable.
On a root-operated server, provision ownership for UID/GID 10001 instead.

```sh
umask 077
mkdir -p /absolute/private/polly
cp /absolute/path/to/polly/examples/polly-web.yaml /absolute/private/polly/polly.yaml
chmod 600 /absolute/private/polly/polly.yaml
```

Generate a separate viewer password hash without placing the password in argv or history. Python runs
on the operator's machine; it is not needed in the service image. Keep the same `POLLY_IMAGE` value from
the build, or use the explicit image tag in a new shell:

```sh
set -o pipefail
umask 077
python3 -c 'import getpass; print(getpass.getpass("Viewer password: "))' | docker run --rm -i "$POLLY_IMAGE" hash-password > /absolute/private/polly/viewer.hash
```

Start the service with read-only mounts. These environment values are paths and a username, never the
password or hash. Save them in a private operator shell file if desired; keep actual secret contents in
the mounted files. Non-root UID/GID mapping is necessary on Linux bind mounts: Compose does not remap file
ownership for you. Compose's required variables and `create_host_path: false` fail early on missing files.

```sh
export POLLY_CONFIG=/absolute/private/polly/polly.yaml
export POLLY_VIEWER_USERNAME=viewer
export POLLY_VIEWER_PASSWORD_HASH_FILE=/absolute/private/polly/viewer.hash
export POLLY_UID=$(id -u)
export POLLY_GID=$(id -g)
docker compose --file /absolute/path/to/polly/compose.yaml up --detach --no-build
```

Open `http://127.0.0.1:8088/` on that host and enter the viewer credentials. The default publish address is
host loopback even though Polly listens on `0.0.0.0` inside its isolated container. `localhost` inside the
container is not your host or another container. Use a reachable Nagios DNS name; the mock fixture uses
the Compose service name `mock`. Change the host port with `POLLY_PORT` when necessary.

### HTTPS and restart behavior

For another display on the LAN or internet, run a reverse proxy on the same host. The supplied
[examples/Caddyfile](examples/Caddyfile) terminates HTTPS and proxies to `127.0.0.1:8088`; replace
`polly.example.com` with your hostname, configure its DNS and permit the proxy's certificate/HTTPS ports.
Only the proxy should be reachable from viewers. Keep port 8088 unpublished on external interfaces.
Do not put the viewer password in the URL. A proxy in a different container requires its own shared
network and `polly:8088` backend, not `127.0.0.1`; the supplied example deliberately runs on the host.
Follow your proxy's service management for automatic restart. No host service is installed by this repo.

Compose uses `restart: unless-stopped`, a read-only root filesystem, no Linux capabilities and a small
writable temporary filesystem. Docker restarts the service after process exit or host restart unless an
operator stopped it. A failed health request alone does not trigger Docker restart. `/healthz` requires
viewer authentication; upstream Nagios failures do not fail process health, but a poll loop without a
completed round for 180 seconds does. Existing external monitoring can check it over HTTPS.

After a configuration or viewer-hash change, recreate the container so a file replaced atomically is
mounted again. Config is read only at startup. The service never rewrites the file or migrates native
application settings.

```sh
docker compose --file /absolute/path/to/polly/compose.yaml up --detach --no-build --force-recreate
```

### Upgrade and rollback

Record the currently running image before upgrading:

```sh
docker compose --file /absolute/path/to/polly/compose.yaml images
```

Keep that old tag/image locally. Fetch the desired source revision in your checkout, build a **new**
commit-tagged image with the earlier build command, set `POLLY_IMAGE` to it and recreate with the command
above. Check the rendered dashboard and authenticated `/api/status` and `/healthz`. For rollback, set
`POLLY_IMAGE` back to the recorded old tag and recreate again, with exactly the same config/hash mounts.
There is no database or configuration conversion in the web service. Do not prune the previous image
until the upgrade has been verified. No automatic update or registry publication is configured.

### Diagnosis

- **Startup exits or restarts repeatedly:** `docker compose --file /absolute/path/to/polly/compose.yaml logs --tail 50 polly` shows sanitized errors. Check absolute file paths, file ownership matching the configured non-root UID, valid YAML, `passwordStorage: file`, Nagios sources and the readable bcrypt hash. Do not paste raw configuration into tickets.
- **401:** the browser needs the viewer account, not Nagios credentials. Both HTML/assets and API/health are protected. **429:** wait 60 seconds after a burst of failed logins; correct the credentials in automated clients too.
- **Polly unreachable from another device:** loopback exposure is intentional. Check the HTTPS proxy, DNS and firewall. Never fix this by publishing plaintext Basic authentication on the LAN.
- **A source is unreachable:** check DNS, routing, Nagios credentials and TLS trust from the container network. Container `localhost` is not your host. Public CA certificates are included; for an internal CA, build a derived image that installs your public CA certificate into the system trust store. Never disable certificate validation.
- **Partial, stale or disconnected:** source failure and browser-to-Polly failure are distinct. Retained data is marked old; 150-second-old measurements cannot become healthy just because HTTP still answers. Check the source strip and the proxy/service logs. A proxy must not cache the status API.
- **Config edits have no effect:** recreate the container; a bind-mounted file replaced by an editor may still refer to the old inode until recreation.
- **Architecture or shared-library errors:** use a locally built image for your host architecture and the supplied runtime stage. Copying only the binary to an arbitrary Linux distribution omits required runtime libraries.

### Container verification

Local acceptance on 17 November 2026 used runtime source revision `2e8e14e`:

| Environment | Executed verification |
| --- | --- |
| macOS arm64, Xcode 26.0.1 / Swift 6.2 | 119 core tests executed (123 registered, four opt-in external URL checks skipped), 14 web tests, real HTTP/source recovery and temporary Keychain |
| macOS Release | Universal arm64 + x86_64 build |
| iOS Simulator Release | arm64 + x86_64 build; no physical-device run |
| Linux arm64, Swift 6.4.2, OrbStack VM | 110 core tests, 14 web tests, real HTTP integration and production Compose image |
| Linux amd64, Swift 6.4.2, OrbStack emulation | Production image built and executed, authenticated HTTP, exact assets, restart, config preservation and CA trust; native CI covers the full package suites |
| Chromium 159.0.8154.6, Playwright 1.65.1 on macOS arm64 | 14 fixtures, six viewports, light/dark, both motion settings, HTTP failures/lifecycle, plus both production images after render |

Both binaries' ELF machine types were measured (arm64 183, amd64 62). The 60m22s three-tab soak from the
previous phase remains valid for the unchanged production assets; its browser was Chromium 158.0.8127.18.
No Safari, Firefox, physical TV or physical iOS device is claimed. The HTTPS proxy example was validated
with Caddy 2.10.2; a public hostname/certificate deployment was not performed. CI uses native Linux runners
for both architectures, plus macOS tests/builds and the iOS Simulator build.

Install the pinned browser dependency with the commands in [Dashboard development and tests](#dashboard-development-and-tests), then run:

```sh
python3 /absolute/path/to/polly/scripts/test-container.py
```

The runner builds the final image, creates temporary private config/hash files, starts Compose with the
separate mock override and checks real HTTP from another container. It compares every served asset byte
with the checkout, checks auth/private routes/refused writes, non-root/read-only operation, real TLS CA
trust, restart and config preservation, then renders the actual service in Chromium light/dark. Its own
Compose containers/network are stopped in `finally`; the built image remains available for inspection.
It requires a running Docker engine and never stops an engine another task might be using.
`POLLY_TEST_IMAGE` sets the retained image tag; `POLLY_TEST_PLATFORM=linux/amd64` or `linux/arm64` selects the
build platform. Record `docker image inspect <tag>`'s ID/architecture with the test result; emulation is
reported as emulation, not native hardware coverage. No real monitor or production configuration is used.

For a manually running demo, use the same start instructions with a private copy of
[examples/polly-web.mock.yaml](examples/polly-web.mock.yaml) and add
`--file /absolute/path/to/polly/compose.mock.yaml` after the normal Compose file. The mock has no host
port and is absent from normal Compose. Stop your demo with `docker compose` using the same two files and
`down`. On macOS without Docker, use the Swift start and hashing commands in [Web service](#web-service).

## Continuous integration

`.github/workflows/build.yml` tests PollyKit and PollyWeb on Linux amd64 and arm64 runners, including
real Nagios HTTP integration and a build/start/restart test of the production container. A pinned
Playwright/Chromium installation checks the dashboard, keyboard access, layouts and recovery. The macOS job
runs in parallel and tests both Swift packages, real HTTP/source recovery, the iOS Simulator build and a
universal macOS Release build. The required `build` job fails unless the Linux, browser and macOS jobs all
passed. The Linux jobs cache their Swift debug builds per architecture, Swift version and `Package.resolved`.
The container build compiles the Swift dependencies in a separate layer, which CI keeps in the GitHub Actions
cache (`--cache-from`/`--cache-to type=gha`), so only the Polly targets compile when the manifests are unchanged.
The separate iOS workflow still builds for devices without signing.
The macOS, iOS and TestFlight jobs run on GitHub's `xcode-27` runner image (Xcode 27, still a preview image),
because App Store Connect requires the iOS 27 SDK or later for uploads from April 2027.

The macOS `Polly-<version>-<run>.dmg` artifact is for testing, not distribution. Apple apps are distributed
through TestFlight and the App Store. CI does not publish web images or deploy the dashboard.

Without signing secrets the app is **ad-hoc signed**. It runs, but macOS refuses to open it after downloading:
open it once via System Settings → Privacy & Security → **Open Anyway**, or run
`xattr -dr com.apple.quarantine /Applications/Polly.app`. Each build also counts as a new app for the keychain,
so expect keychain prompts after updating (or set `passwordStorage: file`).

With these repository secrets and variables the app and DMG are signed with a **Developer ID** and notarized,
so they open without warnings. WebHare's portal (`webhare_portal`, `data/github-projects.yaml`) maintains them
for `WebHare/polly`, the same way as for `WebHare/agent-radar`; set them by hand only on a fork.

| Name                         | Kind     | Contents                                                                   |
| ---------------------------- | -------- | -------------------------------------------------------------------------- |
| `MACOS_CERTIFICATE_P12`      | secret   | base64 of the exported "Developer ID Application" certificate + key (.p12) |
| `MACOS_CERTIFICATE_PASSWORD` | secret   | password of that .p12                                                      |
| `NOTARY_API_KEY`             | secret   | base64 of an App Store Connect API key (.p8) with the Developer role       |
| `NOTARY_API_KEY_ID`          | variable | that key's Key ID                                                          |
| `NOTARY_API_ISSUER_ID`       | variable | the Issuer ID shown above the App Store Connect API keys list              |

Only the team's Account Holder can create a Developer ID Application certificate.

The **TestFlight** workflow (started by hand, see [TestFlight](#testflight)) uploads the iOS and macOS builds and uses:

| Name                            | Kind     | Value                                                                                             |
| ------------------------------- | -------- | ------------------------------------------------------------------------------------------------- |
| `APPSTORE_CERTIFICATE_P12`      | secret   | base64 of one .p12 with the Apple Distribution and Mac Installer Distribution certificates + keys |
| `APPSTORE_CERTIFICATE_PASSWORD` | secret   | password of that .p12                                                                             |
| `APPSTORE_PROFILE_IOS`          | secret   | base64 of the "App Store Connect" profile for `nl.webhare.polly` (.mobileprovision)               |
| `APPSTORE_PROFILE_MACOS`        | secret   | base64 of the "Mac App Store Connect" profile for `nl.webhare.polly` (.provisionprofile)          |
| `APPSTORE_API_KEY`              | secret   | base64 of an App Store Connect API key (.p8) with the App Manager role                            |
| `APPSTORE_API_KEY_ID`           | variable | that key's Key ID                                                                                 |
| `APPSTORE_API_ISSUER_ID`        | variable | the Issuer ID (the same as `NOTARY_API_ISSUER_ID`)                                                |

The certificates and profiles expire after a year and have to be renewed by hand.

## Versions, changelog and distribution

`project.yml` owns `MARKETING_VERSION` (currently 0.6.0) and `CURRENT_PROJECT_VERSION` (6).
Both platforms read those values from the built Info.plist. Bump both before each release, move the
`CHANGELOG.md` entries from `[Unreleased]` into a dated section for that version, then regenerate and commit
the Xcode project. Release builds hide unreleased notes; Debug builds include them.

Polly is distributed through TestFlight and the App Store on both macOS and iOS; Apple handles updates and the
app has no updater of its own. The macOS app therefore needs no sandbox exceptions beyond `network.client`.
The DMG that the **Build** workflow attaches to each run is for testing only. Do not publish DMGs, a GitHub
release or an update feed.

The 0.2.0 build briefly carried a Sparkle updater; it was removed before any release was published. Its EdDSA
key backup stays in 1Password but is not used; do not configure it as a GitHub secret.

### TestFlight

`scripts/testflight-macos.sh` and `scripts/testflight-ios.sh` build the current checkout with fastlane
(`fastlane/Fastfile`, lanes `mac beta` and `ios beta`) and upload it to TestFlight. Run either with `--help`
for the options. They install fastlane into `vendor/bundle` on first use and need a current Ruby
(`brew install ruby`; macOS ships 2.6).

- **Credentials**: an App Store Connect API key with the App Manager role, given as `ASC_KEY_ID`, `ASC_ISSUER_ID`
  and `ASC_KEY_PATH` (the path to the `.p8` file; never commit it). Locally the builds are signed automatically
  with the certificates of the Apple ID signed in to Xcode, and fastlane uses the key to upload. A `--dry-run`
  without a key uses only the Apple ID and uploads nothing.
- **Version and build number** come from `project.yml`. TestFlight refuses a build number it already has for
  that platform, so bump `CURRENT_PROJECT_VERSION` first, or pass `--build-number auto` for an in-between
  beta (the latest TestFlight build of that platform + 1; the repository is not changed).
- **What to Test** is this version's dated `CHANGELOG.md` section, or `[Unreleased]` while the version is not
  dated yet, as plain text. Override it with `--notes-file`.
- **Testers**: `--groups` (or `POLLY_TESTFLIGHT_GROUPS`) adds the build to TestFlight groups; `--external`
  also distributes it to their external testers, which submits it for beta review.
- The builds are exported to `build/testflight/` (`Polly-osx.pkg` or `Polly-ios.ipa`, plus dSYMs).
- iOS: automatic signing needs at least one iOS device registered in the team, even for an App Store build.
- **From GitHub**: Actions → **TestFlight** → Run workflow (or `gh workflow run testflight.yml -f platform=both`)
  builds the chosen branch and uploads it with `--build-number auto`. It signs manually with a fixed Apple
  Distribution and Mac Installer Distribution certificate and the App Store profiles from the repository secrets
  (see [Continuous integration](#continuous-integration)), because automatic signing on a clean runner would create a new
  development certificate in the team account on every run. Setting `POLLY_PROFILE_NAME` to the name of an
  installed App Store profile does the same locally.
  - The inputs are `platform` (`both`, `ios` or `macos`), `groups` (comma-separated TestFlight groups; the
    internal testers always get the build) and `external` (also distribute to the groups' external testers,
    which submits the build for beta review).
  - Testers see the build once App Store Connect has processed it, usually within half an hour.
  - When a job fails, the gym build logs are attached to the run as an artifact.

#### Renewing the TestFlight signing secrets

WebHare's portal fills the secrets in the tables under [Continuous integration](#continuous-integration) from its registry; after changing a registry value,
run the portal's GitHub sync before rerunning the workflow.

- **Certificate .p12**: one file with two identities, each a certificate *with its private key*:
  "Apple Distribution: WebHare bv" (signs the apps) and "3rd Party Mac Developer Installer: WebHare bv" (signs
  the macOS `.pkg`; Apple's site calls it Mac Installer Distribution).
  - In Keychain Access, open **My Certificates**, select both certificate rows (collapsed, so each brings its
    own key along) and export them as one .p12. Selecting rows in the flat list easily exports both keys but
    only one certificate.
  - Check the export before storing it; both names must be listed:
    `openssl pkcs12 -legacy -in Certificates.p12 -nokeys | grep friendlyName`.
  - Keychain encrypts .p12 files with RC2-40, which OpenSSL 3 only reads with `-legacy`. Without it, the error
    ("unsupported", "MAC verification failed") looks like a wrong password, but isn't.
  - If two separate exports each hold one identity, import both into a throwaway keychain
    (`security create-keychain`, `security import`) and write one .p12 with
    `security export -k <keychain> -t identities -f pkcs12`.
- **Profiles**: an iOS "App Store Connect" profile (`.mobileprovision`) and a macOS "Mac App Store Connect"
  profile (`.provisionprofile`) for `nl.webhare.polly`, both using the Apple Distribution certificate. They
  expire after a year or when that certificate is replaced; the current ones expire on 16 November 2027.
- **API key**: an App Store Connect API key with the App Manager role (the notarization key's Developer role
  cannot upload builds). It can be created in App Store Connect → Users and Access → Integrations, without
  developer.apple.com.

Validate locally before a PR:

```sh
swift test --package-path Packages/PollyKit
python3 -m unittest discover -s scripts -p 'test_*.py'
xcodebuild -project Polly.xcodeproj -scheme Polly -configuration Release -destination 'platform=macOS' \
  -derivedDataPath .build/DerivedData build
xcodebuild -project Polly.xcodeproj -scheme Polly -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/DerivedData-iOS CODE_SIGNING_ALLOWED=NO build
```

Without a usable signing certificate, append `CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual POLLY_MACOS_ENTITLEMENTS=App/macOS/Polly.entitlements` to the macOS build command for compile-only verification. Do not use that fallback for an installed app that should retain Keychain permission between builds.

### Dashboard development and tests

The production public directory is `Packages/PollyWeb/Sources/PollyWeb/Public`. Keep test fixtures and
original design exports outside it. The authenticated FileMiddleware serves only that bundled directory;
WOFF2 gets an explicit MIME type because Vapor 4.122.3 does not define one. Inline script/style is not
allowed by the production CSP. Generated SVG styles are external CSS classes, preserving the exact pivots.

Use absolute checkout paths in these commands:

```sh
python3 /absolute/path/to/polly/scripts/generate-web-design.py --check
node --test /absolute/path/to/polly/scripts/web/*.test.mjs
```

Omit `--check` to regenerate. The five original export hashes are verified before generation, and the
Node tests compare SVG trees, origins and animation timings directly to the archived source. See
[design provenance and fonts](doc/design/polly-web/README.md).

For manual inspection, start the loopback-only preview (Ctrl-C stops it):

```sh
python3 /absolute/path/to/polly/scripts/preview-web.py
```

The printed URL supports `?state=quiet`, `warning`, `critical`, `unknown`, `unreachable`, `empty`, `paused`,
`waiting`, `partial`, `long`, `five`, `eight`, `nine` and `many` (107 problems). `/__test__/dom.html` runs the actual DOM suite; the page must
say PASS. `/__test__/reference.html` shows the original animation SVG and CSS without executing the design
runtime. Only that development reference permits inline styles. These routes do not exist in PollyWeb.

The development-only npm lockfile pins Playwright 1.65.1 and its matching Chromium. Install from any
working directory (Linux CI adds `--with-deps` to the browser install for system packages):

```sh
npm --prefix /absolute/path/to/polly ci
node /absolute/path/to/polly/node_modules/playwright/cli.js install chromium
npm --prefix /absolute/path/to/polly test
npm --prefix /absolute/path/to/polly run test:browser
```

Individual runners also accept `POLLY_PLAYWRIGHT=/absolute/path/to/playwright/index.mjs` when using an
explicit external installation. CI uses the committed lockfile, never a floating `npx` package version.

It starts/stops its own preview, exercises the real DOM, keyboard focus, literal XSS output, motion controls,
reduced motion and offscreen pausing, and rejects external asset requests. The viewport matrix is
1920×1080, 1280×720, 1728×873, 3840×2160, 1024×1366 and 390×844 in both themes and motion preferences. Screenshots
are saved to `/tmp/polly-browser-screens`, or `POLLY_SCREENSHOTS`. Final distribution verification uses
Chromium 159.0.8154.6 via stable Playwright 1.65.1. The earlier 60-minute recovery soak used Chromium
158.0.8127.18 via Playwright 1.66.0-alpha-2026-11-09; it remains evidence for unchanged dashboard assets,
not a claim that the new browser completed that soak. Manual inspection also used desktop Chrome.

Recovery and long-running checks (each runner owns and stops its mock/service/browser in `finally`):

```sh
POLLY_PLAYWRIGHT=/absolute/path/to/playwright/index.mjs node /absolute/path/to/polly/scripts/test-web-reliability.mjs
POLLY_PLAYWRIGHT=/absolute/path/to/playwright/index.mjs node /absolute/path/to/polly/scripts/test-web-lifecycle.mjs
python3 /absolute/path/to/polly/scripts/test-web-upstream-faults.py
POLLY_PLAYWRIGHT=/absolute/path/to/playwright/index.mjs node /absolute/path/to/polly/scripts/test-web-soak.mjs
```

The browser fault runner uses a real loopback HTTP status mock, not request interception: 401, 503,
redirect, malformed JSON/schema, slow/hanging replies, listener restart and browser offline/online.
It checks rendered status after recovery, manual/automatic pages, reduced motion and deterministic
visibility events. The lifecycle runner also checks unchanged screenreader announcements and restored-page
revalidation. The upstream runner uses the real Swift service and two Nagios mocks, including
source recovery after a real polling interval, service restarts and unchanged read-only configuration.
`GET /mock/config?fault=none|auth|503|redirect|invalid-json|slow|hang` changes only status responses;
control endpoints stay reachable, and `/mock/reset` clears the fault.

The soak takes at least 60 real minutes in three tabs (1080p, 720p and 4K/reduced motion). It changes
HTTP modes every two minutes, samples active/max timers and requests, DOM size and Chromium heap after
garbage collection, and fails on overlaps, timer growth, more than 10 MB retained heap growth, a failed
rendered-state assertion or an asset change during the run. The JSON report defaults to
`/tmp/polly-phase4-soak.json` (`POLLY_SOAK_REPORT` overrides it). On macOS it prevents idle sleep only
while the runner is alive. An interrupted or short run is not acceptance evidence. These are browser
and software measurements; they do not certify a physical TV, Safari or Firefox.
