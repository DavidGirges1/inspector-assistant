# One iPhone, one origin: field pilot and release handoff

**Result to deliver:** one authenticated HTTPS link the engineer can open in Safari and add to the Home Screen. The installed app uses its verified local shell and on-device database. No App Store account, TestFlight, APK, IPA, GitHub web ZIP, additional backend or paid service is needed. Don't distribute a temporary origin: changing hostname, port, Safari profile or Home Screen installation can separate the user from their local records.

**Audience and first data:** this is an invited, synthetic-only trial. The shell can be fetched only with the approved web credential while online. That is not an app account, remote wipe, team sync or cloud backup. It cannot revoke files already cached on the phone. Offline is possible *after* an online preparation; it cannot bootstrap a new installation in Airplane Mode. Real inspection records must wait for on-device acceptance, reviewed recovery and the owner's authorization.

### 1. Confirm boundaries before touching the host

- Establish the exact accepted commit on protected `DavidGirges1/inspector-assistant:main`. Confirm incoming changes, existing clients, storage, available local Flutter resource budget, and the two manual-only workflows. Require protected main, trusted review and no force pushes: a web bundle runs on an origin with access to its device-local drafts. A checksum does not make unreviewed JavaScript trustworthy. If the accepted work is not yet on main, review/integrate it first. Do not publish unreviewed main or run a PR in this pipeline.
- Confirm the owner-approved **dedicated** hostname, valid TLS chain/renewal, actual Nginx service and one invited engineer. Use ordinary HTTPS basic access over TLS for this template; supply credentials privately, never in chat or a URL. If using an SSO gateway or VPN instead, adapt and verify the probe and real Safari asset/update requests before activation. A public hostname alone is not authorization to expose the app. Do not reuse another product's hostname, CDN cache rules, database, upload folder, APK feed, credentials or shared runner.
- Keep the existing `127.0.0.1:18567` private preview and its `/srv/inspector-assistant` tree untouched. The iPhone shell has its own `/srv/inspector-iphone`. No code here installs, enables or changes anything by itself. Do not move an existing Android tag, touch v1.0.3 draft assets, or publish an Android release to deploy iPhone web changes.
- The two build/publish identities below must be **different, non-login, unprivileged**. Use the host's existing isolated build scheduler if available instead of a second mechanism. Never run repository build scripts as root, expose signing credentials to the builder, put it in docker/sudo groups, or run two large builds against the shared VPS at once. Constrain CPU/RAM, disk and network for the builder and verify it cannot access private services or secrets. If that separation, resources, matching toolchain or the selected hostname is unavailable, stop at a local package.

### 2. Prepare one restricted origin and one pilot-specific pipeline

Run once, as the authorized operator, only after confirming names and paths are **free or already dedicated to this pilot**. These commands are examples for Ubuntu/systemd, not for an existing unrelated account. Do not overwrite an installed controller, current link or live vhost. Keep a snapshot of this app's previous release configuration.

1. Use Python 3.12+, git, curl, unzip tools and the pinned Flutter **3.50.3** Linux SDK (validate the official archive SHA-256 from the reviewed `.github/workflows/checks.yml`). Give the unprivileged builder its *own* prewarmed SDK at `/opt/inspector-iphone-flutter`, with writable cache, matching git ownership and locked dependencies. Do not point the builder at an Android signing environment, shared writable toolchain or SDK used by other apps. Reserve disk for checkout/Flutter/build and at least two verified releases.
2. Create service users/groups as appropriate; the build user needs the artifact group as primary group, the publisher read-only group membership. From the approved, **read-only** checkout as operator:

```sh
# Only for unused identities/paths; never repurpose an existing unrelated user.
groupadd --system inspector-iphone-artifact
useradd --system --no-create-home --home-dir /var/cache/inspector-iphone --gid inspector-iphone-artifact --shell /usr/sbin/nologin inspector-iphone-build
useradd --system --no-create-home --user-group --home-dir /nonexistent --groups inspector-iphone-artifact --shell /usr/sbin/nologin inspector-iphone-publish
install -d -m 0755 -o root -g root /etc/inspector-iphone /var/lib/inspector-iphone
install -d -m 2750 -o inspector-iphone-build -g inspector-iphone-artifact /var/lib/inspector-iphone/inbox
install -d -m 0700 -o inspector-iphone-build -g inspector-iphone-artifact /var/cache/inspector-iphone
install -d -m 0755 -o inspector-iphone-publish -g inspector-iphone-publish /srv/inspector-iphone /srv/inspector-iphone/releases
# Trusted small controller; later app pushes cannot update these operator-owned files.
for f in ops/release/iphone_pilot.py ops/release/public_web.py ops/contabo-preview/release.py apps/inspector/tool/private_preview/start_preview.py; do
  install -D -m 0644 "$f" "/opt/inspector-iphone-control/$f"
done
install -m 0644 ops/contabo-preview/iphone/inspector-iphone-*.service ops/contabo-preview/iphone/inspector-iphone-build.timer /etc/systemd/system/
systemctl daemon-reload
```

3. Set `INSPECTOR_IPHONE_ORIGIN=https://<approved-host>` (no path or credential) in root-owned `/etc/inspector-iphone/origin.env`. Store an independent publish probe credential in `/etc/inspector-iphone/probe.netrc`, owned by the publisher, mode 0400, single exact `machine HOST login USER password PASSWORD` entry, **not** accessible to the builder. Use dedicated pilot accounts for the human and probe in `/etc/inspector-iphone/pilot.htpasswd` (operator-owned, readable by Nginx only). No secrets in Git, command history, logs, manifests or Flutter defines.
4. Configure only the approved new TLS vhost, using [iphone-pilot.nginx.conf.example](../ops/contabo-preview/iphone-pilot.nginx.conf.example), real certificate/key paths, no other host changes. Do not use the private preview nginx.conf as a public vhost. No TLS bypass, directory listing, API, launchers, or uploads. Configure valid DNS and TLS for the same host incl. IPv6 if published. Disable edge HTTP cache, JavaScript/HTML rewriting and bot interstitials on this dedicated origin; do not bypass its access gate. Worker script, app files and WASM must have exact bytes. Check shared Nginx configuration and unrelated site health before/after a **graceful reload**. Revert only the new vhost if this fails. Independent static nginx and deployed APK remain untouched.
5. Verify the installed unit identities, resource/permission limits, private toolchain hygiene, clean bootstrap, correct `Content-Type: application/wasm` from the MIME map, expected 401 on anonymous `GET /`, certificate and renewal. If the effective sandbox allows lateral access or cannot run Flutter tests, fix the dedicated build sandbox; do not weaken production access.

### 3. One-shot synthetic canary, then opt in

Allow **only** this invited, synthetic trial; leave the timer disabled. A manual systemd start below builds a candidate and can switch only this credential-gated pilot; it is **not** a production release, approval to use customer records, or permission to move any Android channel. If no host-wide lock is configured yet, first independently confirm no other VPS build is running or queued and coordinate exclusive use during this one-shot. From reviewed source run the inexpensive ops tests **under a separate unprivileged test/build identity**, never in a root Codex shell (the TLS fixture creates its own ephemeral certificate on 127.0.0.1). Then trigger one local release, with no GitHub Actions:

```sh
(cd ops/release && INSPECTOR_TEST_NGINX=/usr/sbin/nginx INSPECTOR_TEST_MIME=/etc/nginx/mime.types python3 -B -m unittest -v test_iphone_pilot test_iphone_https)
install -m 0644 /dev/null /etc/inspector-iphone/allow-pilot-publication
systemctl start inspector-iphone-build.service
# Builder's OnSuccess schedules the separate publisher. Wait for and inspect BOTH results.
systemctl show inspector-iphone-build.service inspector-iphone-publish.service -p User -p Result -p ExecMainStatus
journalctl -u inspector-iphone-build -u inspector-iphone-publish -n 70 --no-pager
readlink /srv/inspector-iphone/current
```

`iphone_pilot.py build` polls the hard-pinned GitHub main ref anonymously, checks out exactly that SHA and invokes existing `publish_release.py web` (**not** `github-pilot`, no Android keys). The existing web path runs locked dependency resolution, prepares SQLite/Drift, checks formatting, analysis, Flutter tests, builds local-only Flutter assets, seals and packs the flat archive and emits a receipt. A new push during the build supersedes it. A duplicate poll does not rebuild a SHA. Failed builds hold that SHA, not every future change; inspect the cause and clear only its `failed-<SHA>` file as the builder if deliberately retrying after an environmental failure.

`iphone_pilot.py publish` is an operator-installed controller running as the **separate** publisher. It re-reads the approved remote head, copies a bounded archive, checks receipt, source SHA and sealed asset hashes, writes **only the sealed allowlist** plus the release worker and source receipt under an immutable commit+digest directory, and rechecks for a newer push immediately before switching the symlink. The archive, exclusions and secrets are not public. The stable origin checks the anonymous privacy gate on the home page **and the static assets** (including worker, app JS, manifest and WASM), then authenticated build identity, manifest, worker, file helper, WASM, MIME/isolation headers and real 404s against the release. A failed post-switch probe restores the last pointer (or unpublishes first boot) and writes `/srv/inspector-iphone/HOLD`. Read the actual public hostname from the approved vhost, not an example URL.

Now perform [real iPhone acceptance](ios-pwa-acceptance.md), including the **installed Home Screen icon** rather than a Safari tab alone. Use one synthetic PDF, note, pin and images. Confirm cold offline reopening, edits, readback, actual supported file exports, independent .iab restore, and an online staged update across *two genuine web shells on this same origin*. If a previous accepted browser shell or second real change isn't available yet, leave that gate **pending** instead of publishing a dummy Android/tag update. Keep a non-production parallel record. The local browser database can still be cleared or evicted; an unencrypted .iab contains the original document and photos. After the trial, user must explicitly choose whether to use the pilot with real inspections.

**Shared build slot is a release gate.** This is a shared 6-vCPU / approx. 11 GiB VPS: Inspector's 4 GiB build and two unrelated 5 GiB builds can exhaust RAM. A per-app lock or the unit's CPU and memory limits do not serialize other apps. Identify the **existing, stable, shared advisory flock** already held by all heavy Contabo builds, verify all use the same inode and compatible lock, and give the dedicated builder read-only open access. Put `INSPECTOR_SHARED_BUILD_LOCK=/absolute/existing/lock` in root-owned `/etc/inspector-iphone/shared-slot.env`. The helper never creates the lock and, if busy, defers without starting Flutter. Test once while another app holds the slot, then once when free. Do not invent a fresh private lock to satisfy the gate. If there is a single existing external scheduler instead, let that scheduler serialize this one-shot and **leave our timer disabled**. If neither exists, **manual one-shot only** until the owner approves one shared cross-app scheduling arrangement. Nothing in this branch changes existing apps or introduces a global scheduler.

**Only once owner, a genuine two-web-shell real-iPhone acceptance, and cross-app serialization checks pass**, if protected main is the intended automatic release channel:

```sh
install -m 0644 /dev/null /etc/inspector-iphone/allow-automatic-updates
systemctl enable --now inspector-iphone-build.timer
systemctl list-timers inspector-iphone-build.timer
```

Normal reviewed pushes are noticed locally roughly every five minutes **after** the previous build exits (not a public webhook). Existing GitHub workflows remain manual. Conditional role-based authorizations and build checks must remain on main. For tighter gatekeeping, do not enable the timer: run the oneshot after each approved merge. If the repo becomes private, pause and obtain a restricted read-only checkout mechanism; never copy a broad token/signing key into this job.

**What users see:** content-changing web releases get a new sealed-shell identity even if the Android `versionCode` is unchanged. Checks occur on visits/foreground and while the web app is open, not on a guaranteed iOS background schedule. The working version remains available while a complete update downloads. Save work, close all Inspector tabs/windows and relaunch the **same Home Screen app** to activate. No forced refresh or reinstall. Different Git commits with identical sealed contents need not generate a user-visible update.

### Rollback, maintenance and evidence

- For an issue: stop the timer; coordinate with any active build or publisher. Keep receipts and used archives and back up synthetic drafts. With `PREVIOUS` set to a previously confirmed release **directory name** in this web pilot, run:
  ```sh
  systemctl stop inspector-iphone-build.timer
  sudo -u inspector-iphone-publish python3 -B /opt/inspector-iphone-control/ops/release/iphone_pilot.py rollback --base /srv/inspector-iphone "$PREVIOUS"
  ```
  This takes the publisher lock and **holds** automatic publication. Check authenticated HTTPS `/SOURCE_COMMIT`, shell assets and the engineer's saved test draft. Existing cached devices don't reverse instantly; if a newer client changed the draft schema, use a compatible forward fix instead of serving a reader that cannot open those drafts. Never delete browser storage. If necessary, disable only the pilot vhost; never restart unrelated services.
- Do not resume a rejected main SHA. After the cause is fixed on reviewed main, consciously remove only the operator hold, run one successful manual canary, then re-enable the timer. Retain at least current, previous and field-tested receipts. Monitor the dedicated builder cache/inbox and release disk usage; prune only positively identified **old pilot** candidates not current, previous, queued or needed for rollback (never clear phone storage).
- Record full source SHA, archive SHA-256, worker hash, actual URL, anonymous/authenticated HTTP results and device/OS, first-install/offline update results, old→new release, and where the verified independent .iab was stored. A passing server, successful synthetic Nginx fixture or WebKit automation is not a real iPhone pass. No cloud workspace, native signing, restored customer data, real site deployment or store listing is implied by these scripts.
