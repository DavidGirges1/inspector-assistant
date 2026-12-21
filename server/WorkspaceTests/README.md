# Workspace projects API (opt-in)

The offline Flutter app **does not need this API**. Without configuration only the health routes exist. Do not enable workspace routes on a public host just to run the local pilot.

## Server contract

| Request | Authorized member | Result |
| --- | --- | --- |
| `GET /api/companies/{companyId}/projects?limit=50&after={lastId}` | Engineer or admin | `{"items":[{"id":"…","name":"Site A","timeZone":"Africa/Cairo"}],"nextAfter":null}`. Omit `after` for the first page. Limit is 1–100. |
| `PUT /api/companies/{companyId}/projects/{clientGeneratedUuid}` | Admin | Send `{"name":"Site A","timeZone":"Africa/Cairo"}`. 201 creates; exact retry returns 200; a different name or zone at that ID returns 409 without overwriting. |

All calls use the caller's OIDC **access token** in the Authorization bearer header with the exact scope `inspector.projects` (`scope` or `scp`). Bad/missing token → 401; authenticated nonmember → 404; engineer trying to create → 403. The API looks up the exact issuer and subject, then the current company membership for each request. Token role claims, email addresses and caller-supplied author IDs do not grant access. Name and time zone belong to the project, not to an observation. The projects-only configuration serves no inspection, drawing, observation or photo data. The separate opt-in below exposes building names and visit timestamps only.

An insert checks the admin membership and writes the row in one PostgreSQL statement. After a demotion or removal has committed, a subsequent statement cannot create a project for that user. A request already admitted concurrently can complete. A client may repeat a lost PUT response using the original UUID; do not retry a conflicting payload with a new UUID unless the user actually wants another project.

## Configure only in a dedicated environment

1. Apply `database/001_initial.sql` on a new database. For an existing Inspector database, back it up first, verify `public.members` and `public.projects` belong to that database, and apply **only** `database/002_workspace_identities.sql` exactly once with the migration owner. Compose initializers run only on first volume creation. **Never** erase or recreate a volume to install a migration.
2. Provision a dedicated, non-owner PostgreSQL login. Example for a new role on the Inspector database (set its password using the database's normal private credential provisioning):

   ```sql
   CREATE ROLE inspector_api LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
   GRANT CONNECT ON DATABASE inspector TO inspector_api;
   GRANT USAGE ON SCHEMA public TO inspector_api;
   GRANT SELECT ON public.members, public.workspace_identities TO inspector_api;
   GRANT SELECT, INSERT ON public.projects TO inspector_api;
   ```

   Do not grant membership in other roles, workspace metadata writes except project INSERT, or permission to read drawings or photos. The server checks its dedicated role at startup when workspace access is enabled. The default development Compose database owner intentionally **cannot** activate it. Store the runtime connection string outside source control.
3. Use a reviewed HTTPS OpenID Connect provider with signed, expiring RS256 or ES256 access tokens and a **dedicated API audience**, not the browser client ID, and the `inspector.projects` scope. Keep TLS verification enabled. An operator must verify and link the provider's exact issuer and case-sensitive subject to the intended internal member UUID, then grant membership in the intended company. There is no self-registration or trust-on-first-login. Changing providers needs an explicit identity-link migration, not a login by matching email.
4. Set `WorkspaceAuth__Enabled=true`, `WorkspaceAuth__Issuer=<exact issuer>`, `WorkspaceAuth__Audience=<dedicated API audience>`, and `ConnectionStrings__Inspector=<restricted runtime connection>` in the private process environment. Use HTTPS at the reverse proxy; keep Kestrel and PostgreSQL private. A real provider, access policy and credentials must be supplied independently before claiming hosted accounts work.

## Test the contract

Build first, then run from the repository root:

```sh
dotnet restore server/Inspector.Api/Inspector.Api.csproj --locked-mode
dotnet build server/Inspector.Api/Inspector.Api.csproj -c Release --no-restore
python3 server/WorkspaceTests/test_projects.py
```

The integration test starts a fresh PostgreSQL 17 cluster and a disposable local HTTPS OIDC provider. It binds loopback only, uses generated secrets, and stops its services afterward. Run unprivileged on Linux with OpenSSL, Python 3, PostgreSQL 17 tools and .NET 10. Use `PG_BIN` or `DOTNET_EXE` for nonstandard binary locations. It exercises real HTTP response codes, membership revocation, current role checks, validation, same-ID concurrency and database state; it does not authenticate against a live provider.

## Optional building and visit metadata

Leave `WorkspaceAuth__VisitsEnabled` unset for the public/offline preview. To test a private, authenticated team workspace, use the same verified membership and dedicated audience above. Apply `database/003_field_lookup_indexes.sql` once as the schema owner; on an existing busy database schedule the index build in a maintenance window. Never reinitialize an existing volume. In addition to the restricted project grants give the dedicated runtime role **only** `SELECT, INSERT ON public.buildings, public.inspections`. Enable both `WorkspaceAuth__Enabled=true` and `WorkspaceAuth__VisitsEnabled=true`. A projects-only server deliberately refuses this more privileged role. Roll back by stopping the field instance, disabling the visit flag and revoking the two additional table grants; keep historical rows and indexes intact.

The separate `inspector.visits` token scope (plus current company membership) is required for every route below. The project routes still require `inspector.projects`; neither scope implies the other. The Flutter pilot does not consume these routes yet.

Base path: `/api/companies/{companyId}/projects/{projectId}/buildings`.

| Method and path | Actor | Contract |
| --- | --- | --- |
| GET base | Member | Building names and IDs; `limit` 1–100 (default 50); use the returned `nextAfter` as `after`. |
| PUT base/{buildingId} | Admin | `{"name":"North wing"}`; use a stable client-generated UUID. |
| GET base/{buildingId}/visits | Member | Most recent first. Page by the exact `next.visitedAt` and `next.id` as `before` and `beforeId`; both required together. Equal timestamps are ordered by UUID. |
| PUT base/{buildingId}/visits/{visitId} | Engineer or admin | `{"visitedAt":"2026-12-21T12:34:56+02:00"}`. Requires an explicit offset (or Z), max six fractional digits. The response uses UTC. A **reinspection** uses a new UUID; it never edits the previous visit. |

For both PUTs: new row → 201; same URI and equivalent normalized content → 200, including after a lost response; different content at that URI → 409 without overwrite. A missing project/building or no company membership returns 404. A member with insufficient role gets 403; an unsigned-in caller gets 401. A completed membership revocation takes effect on the next request. Drawing revisions, file keys, observations, photos, invitations and team sync are **not exposed** by this increment. Never submit live field records to the synthetic test environment.

## Optional drawing selection and first pin capture

This is a private server capability, not Flutter sync. Keep `WorkspaceAuth__PinsEnabled` off unless a verified workspace and the visit feature above are already enabled. Supplying the flag never grants a caller access: each call additionally needs the `inspector.pins` scope and current membership. All identifiers in the path are checked together. File keys, drawings, photos and identity identifiers are not returned.

Base path: `/api/companies/{companyId}/projects/{projectId}/buildings/{buildingId}`.

| Method and path | Result |
| --- | --- |
| GET base/drawing-revisions | Visible revisions: `id`, `revision`, `pageCount`. Files must already be provisioned by a trusted operator; this does not upload or publish a drawing. |
| GET base/visits/{visitId}/observations | Visible, note-backed, non-deleted pins: `id`, `drawingRevisionId`, `page`, `x`, `y`, `note`, `version`. Both lists use the same `limit`, `after` and `nextAfter` UUID cursor as building lists. Cursor order is **not** report numbering. |
| PUT base/visits/{visitId}/observations/{pinId} | Create with `{"drawingRevisionId":"…","page":1,"x":0.25,"y":0.6,"note":"Check this joint."}`. Coordinates are finite fractions of the displayed page from its top-left. Page is one-based and cannot exceed that revision's page count. No title or author field. An engineer or admin may capture; the author is always derived from verified identity. |

201 = accepted; repeating the same URI/author/revision/page/coordinates/note at version 1 returns 200. Changed input, another author's reused ID, a subsequently edited record, or a tombstone returns 409; none are overwritten. Retain the local operation on 409 for review. Text (including line breaks) is preserved; blank notes or notes over 12,000 UTF-16 code units are rejected, never truncated. Photo-only drafts still work locally and should remain local until the photo publishing contract exists. This API does not issue report numbers, upload files, edit or delete observations, or provide an incremental cross-device sync feed.

**Install privately.** Back up an existing database and apply `database/004_inspection_attribution.sql` **once** as the trusted migration owner, in a maintenance window. It holds a short write lock while copying existing (company, author) references, replaces the FK to mutable membership with a historical attribution FK, and requires a current member on every new author assignment. Revoking a membership now leaves the original author and previous pins intact. The API role has no access to the attribution table and cannot change or remove an observation. Use these **column** grants in addition to the field grants; do not grant per-table SELECT or INSERT:

```sql
GRANT SELECT(company_id,building_id,id,revision,page_count)
  ON public.drawing_revisions TO inspector_api;
GRANT SELECT(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note,version,deleted_at),
      INSERT(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note)
  ON public.observations TO inspector_api;
```

**Turn off without data loss.** Stop the pin-enabled instance, unset the pin flag, revoke the exact two column-grant lists above (use `REVOKE … FROM inspector_api`), and restart the narrower visit-only service. Keep migration 004 and all data; reverting to a live-membership FK would be incorrect after an author leaves. Do not use the schema owner as the API account, expose a fixture issuer, or enable the routes on the public preview while testing.
