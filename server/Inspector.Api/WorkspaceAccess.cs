using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;
using Npgsql;

namespace Inspector.Api;

internal static class WorkspaceAccess
{
    internal static bool Configure(WebApplicationBuilder builder)
    {
        if (!builder.Configuration.GetValue<bool>("WorkspaceAuth:Enabled")) return false;

        var issuer = builder.Configuration["WorkspaceAuth:Issuer"];
        var audience = builder.Configuration["WorkspaceAuth:Audience"];
        if (!Uri.TryCreate(issuer, UriKind.Absolute, out var uri) || uri.Scheme != "https" ||
            uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0 ||
            string.IsNullOrWhiteSpace(audience))
            throw new InvalidOperationException("Workspace access requires an exact HTTPS OIDC issuer and a dedicated API audience.");

        builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme).AddJwtBearer(o =>
        {
            o.Authority = issuer;
            o.RequireHttpsMetadata = true;
            o.Audience = audience;
            o.MapInboundClaims = false;
            o.IncludeErrorDetails = false;
            o.TokenValidationParameters = new TokenValidationParameters
            {
                ValidateIssuer = true, ValidIssuer = issuer, ValidateAudience = true, ValidAudience = audience,
                RequireSignedTokens = true, ValidateIssuerSigningKey = true, ValidateLifetime = true,
                RequireExpirationTime = true, IgnoreTrailingSlashWhenValidatingAudience = false, ClockSkew = TimeSpan.FromSeconds(30),
                ValidAlgorithms = [SecurityAlgorithms.RsaSha256, SecurityAlgorithms.EcdsaSha256]
            };
            o.Events = new JwtBearerEvents
            {
                OnTokenValidated = context =>
                {
                    var subs = context.Principal?.FindAll("sub").ToArray();
                    if (context.SecurityToken.Issuer != issuer || context.Principal?.FindFirst("iss")?.Value != issuer ||
                        subs is not { Length: 1 } ||
                        string.IsNullOrWhiteSpace(subs[0].Value) || subs[0].Value.Length > 512)
                        context.Fail("Invalid workspace identity.");
                    return Task.CompletedTask;
                }
            };
        });
        var auth = builder.Services.AddAuthorizationBuilder();
        foreach (var (policyName, scope) in new[] {
            ("workspace-projects", "inspector.projects"), ("workspace-visits", "inspector.visits"),
            ("workspace-pins", "inspector.pins")
        })
            auth.AddPolicy(policyName, policy => policy.RequireAuthenticatedUser()
                .RequireAssertion(ctx => ctx.User.Claims.Where(c => c.Type is "scope" or "scp")
                    .SelectMany(c => c.Value.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                    .Contains(scope, StringComparer.Ordinal)));
        return true;
    }

    // A fresh DB owner is convenient for schema setup, not for an authenticated API.
    internal static async Task RequireRestrictedDatabaseRole(NpgsqlDataSource db, bool visits, bool pins)
    {
        await using var cmd = db.CreateCommand("""
            SELECT NOT (r.rolsuper OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication OR r.rolbypassrls)
              AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members WHERE member = r.oid)
              AND NOT pg_catalog.pg_has_role(r.oid, d.datdba, 'MEMBER')
              AND NOT pg_catalog.has_schema_privilege('public', 'CREATE')
              AND pg_catalog.has_table_privilege('public.members', 'SELECT')
              AND pg_catalog.has_table_privilege('public.workspace_identities', 'SELECT')
              AND pg_catalog.has_table_privilege('public.projects', 'SELECT')
              AND pg_catalog.has_table_privilege('public.projects', 'INSERT')
              AND NOT pg_catalog.has_table_privilege('public.projects', 'UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
              AND NOT pg_catalog.has_any_column_privilege('public.projects', 'UPDATE,REFERENCES')
              AND NOT EXISTS (
                 SELECT 1 FROM (VALUES ('public.members'),('public.workspace_identities')) AS t(name)
                 WHERE pg_catalog.has_table_privilege(t.name, 'INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
                    OR pg_catalog.has_any_column_privilege(t.name, 'INSERT,UPDATE,REFERENCES'))
              AND NOT EXISTS (
                 SELECT 1 FROM (VALUES ('public.companies'), ('public.photos')) AS t(name)
                 WHERE pg_catalog.has_table_privilege(t.name, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
                    OR pg_catalog.has_any_column_privilege(t.name, 'SELECT,INSERT,UPDATE,REFERENCES'))
              AND NOT EXISTS (
                 SELECT 1 FROM (VALUES ('public.buildings'), ('public.inspections')) AS t(name)
                 WHERE CASE WHEN $1::boolean THEN
                      NOT pg_catalog.has_table_privilege(t.name, 'SELECT')
                   OR NOT pg_catalog.has_table_privilege(t.name, 'INSERT')
                   OR pg_catalog.has_table_privilege(t.name, 'UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
                   OR pg_catalog.has_any_column_privilege(t.name, 'UPDATE,REFERENCES')
                 ELSE pg_catalog.has_table_privilege(t.name, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
                   OR pg_catalog.has_any_column_privilege(t.name, 'SELECT,INSERT,UPDATE,REFERENCES') END)
              -- Pin access deliberately uses column grants: the file key and DB-generated history are never writable.
              AND NOT EXISTS (
                SELECT 1 FROM pg_catalog.pg_class t JOIN pg_catalog.pg_namespace n ON n.oid=t.relnamespace
                WHERE n.nspname='public' AND t.relname IN ('drawing_revisions','observations','inspection_authors')
                  AND pg_catalog.has_table_privilege(t.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN'))
              AND NOT EXISTS (
                SELECT 1 FROM pg_catalog.pg_attribute a JOIN pg_catalog.pg_class t ON t.oid=a.attrelid
                JOIN pg_catalog.pg_namespace n ON n.oid=t.relnamespace
                WHERE n.nspname='public' AND t.relname IN ('drawing_revisions','observations','inspection_authors')
                  AND a.attnum>0 AND NOT a.attisdropped AND (
                    pg_catalog.has_column_privilege(t.oid,a.attnum,'SELECT') IS DISTINCT FROM
                      ($2::boolean AND ((t.relname='drawing_revisions' AND a.attname IN ('company_id','building_id','id','revision','page_count'))
                        OR (t.relname='observations' AND a.attname IN ('company_id','building_id','inspection_id','id','drawing_revision_id','author_id','page','x','y','note','version','deleted_at'))))
                    OR pg_catalog.has_column_privilege(t.oid,a.attnum,'INSERT') IS DISTINCT FROM
                      ($2::boolean AND t.relname='observations' AND a.attname IN ('company_id','building_id','inspection_id','id','drawing_revision_id','author_id','page','x','y','note'))
                    OR pg_catalog.has_column_privilege(t.oid,a.attnum,'UPDATE,REFERENCES')))
              AND (NOT $2::boolean OR (pg_catalog.to_regclass('public.inspection_authors') IS NOT NULL AND EXISTS (
                SELECT 1 FROM pg_catalog.pg_trigger WHERE tgname='require_active_inspection_author'
                  AND tgrelid='public.observations'::regclass AND tgenabled IN ('A','O'))))
            FROM pg_catalog.pg_roles r, pg_catalog.pg_database d
            WHERE r.rolname = current_user AND d.datname = current_database()
            """);
        cmd.Parameters.Add(new() { Value = visits });
        cmd.Parameters.Add(new() { Value = pins });
        cmd.CommandTimeout = 5;
        if (await cmd.ExecuteScalarAsync() is not true)
            throw new InvalidOperationException("Workspace access refused: use the dedicated restricted database role from the workspace setup guide.");
    }
}
