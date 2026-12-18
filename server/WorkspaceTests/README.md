# Workspace projects API (opt-in)

The offline Flutter app **does not need this API**. Without configuration only the health routes exist. Do not enable workspace routes on a public host just to run the local pilot.

## Server contract

| Request | Authorized member | Result |
| --- | --- | --- |
| `GET /api/companies/{companyId}/projects?limit=50&after={lastId}` | Engineer or admin | `{"items":[{"id":"…","name":"Site A","timeZone":"Africa/Cairo"}],"nextAfter":null}`. Omit `after` for the first page. Limit is 1–100. |
| `PUT /api/companies/{companyId}/projects/{clientGeneratedUuid}` | Admin | Send `{"name":"Site A","timeZone":"Africa/Cairo"}`. 201 creates; exact retry returns 200; a different name or zone at that ID returns 409 without overwriting. |

All calls use the caller's OIDC **access token** in the Authorization bearer header with the exact scope `inspector.projects` (`scope` or `scp`). Bad/missing token → 401; authenticated nonmember → 404; engineer trying to create → 403. The API looks up the exact issuer and subject, then the current company membership for each request. Token role claims, email addresses and caller-supplied author IDs do not grant access. Name and time zone belong to the project, not to an observation. No inspection, drawing or photo data is served here.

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
