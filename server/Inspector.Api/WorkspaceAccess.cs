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
        builder.Services.AddAuthorizationBuilder().AddPolicy("workspace-projects", policy => policy
            .RequireAuthenticatedUser()
            .RequireAssertion(ctx => ctx.User.Claims
                .Where(c => c.Type is "scope" or "scp")
                .SelectMany(c => c.Value.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                .Contains("inspector.projects", StringComparer.Ordinal)));
        return true;
    }

    // A fresh DB owner is convenient for schema setup, not for an authenticated API.
    internal static async Task RequireRestrictedDatabaseRole(NpgsqlDataSource db)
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
                 SELECT 1 FROM (VALUES ('public.companies'),('public.buildings'),('public.drawing_revisions'),
                     ('public.inspections'),('public.observations'),('public.photos')) AS t(name)
                 WHERE pg_catalog.has_table_privilege(t.name, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES,MAINTAIN')
                    OR pg_catalog.has_any_column_privilege(t.name, 'SELECT,INSERT,UPDATE,REFERENCES'))
            FROM pg_catalog.pg_roles r, pg_catalog.pg_database d
            WHERE r.rolname = current_user AND d.datname = current_database()
            """);
        cmd.CommandTimeout = 5;
        if (await cmd.ExecuteScalarAsync() is not true)
            throw new InvalidOperationException("Workspace access refused: use the dedicated restricted database role from the workspace setup guide.");
    }
}
