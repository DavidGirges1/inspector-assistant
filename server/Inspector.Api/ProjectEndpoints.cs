using System.Security.Claims;
using Npgsql;
using NpgsqlTypes;

namespace Inspector.Api;

internal static class ProjectEndpoints
{
    internal record CreateProject(string? Name, string? TimeZone);
    internal record Project(Guid Id, string Name, string TimeZone);

    internal static void Map(WebApplication app)
    {
        var group = app.MapGroup("/api/companies/{companyId:guid}/projects").RequireAuthorization("workspace-projects");
        group.MapGet("", List);
        group.MapPut("/{projectId:guid}", Create);
    }

    private static async Task<IResult> List(Guid companyId, Guid? after, int? limit,
        ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        var size = limit ?? 50;
        if (size is < 1 or > 100) return Results.BadRequest(new { error = "Choose a limit from 1 to 100." });

        await using var cmd = db.CreateCommand("""
            SELECT p.id, p.name, p.time_zone
            FROM public.workspace_identities i
            JOIN public.members m ON m.user_id = i.user_id
            LEFT JOIN LATERAL (
              SELECT id, name, time_zone FROM public.projects
              WHERE company_id = m.company_id AND ($4::uuid IS NULL OR id > $4)
              ORDER BY id LIMIT $5
            ) p ON true
            WHERE i.issuer = $1 AND i.subject = $2 AND m.company_id = $3
            ORDER BY p.id
            """);
        BindMember(cmd, user, companyId);
        cmd.Parameters.Add(new() { NpgsqlDbType = NpgsqlDbType.Uuid, Value = (object?)after ?? DBNull.Value });
        cmd.Parameters.Add(new() { Value = size + 1 });
        await using var rows = await cmd.ExecuteReaderAsync(ct);
        if (!await rows.ReadAsync(ct)) return Results.NotFound();

        List<Project> items = [];
        do
        {
            if (!rows.IsDBNull(0)) items.Add(new(rows.GetGuid(0), rows.GetString(1), rows.GetString(2)));
        } while (await rows.ReadAsync(ct));
        Guid? nextAfter = null;
        if (items.Count > size)
        {
            items.RemoveAt(size);
            nextAfter = items[^1].Id;
        }
        return Results.Ok(new { items, nextAfter });
    }

    private static async Task<IResult> Create(Guid companyId, Guid projectId, CreateProject input,
        ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        var name = input.Name?.Trim();
        var zone = input.TimeZone;
        if (projectId == Guid.Empty || string.IsNullOrEmpty(name) || name.Length > 160 ||
            name.Any(char.IsControl) || string.IsNullOrWhiteSpace(zone) || zone.Length > 128 || zone.Any(char.IsControl))
            return Results.BadRequest(new { error = "A project ID, a name (1–160 characters), and an IANA time zone are required." });

        await using var connection = await db.OpenConnectionAsync(ct);
        await using var tx = await connection.BeginTransactionAsync(ct);
        // Authorization and INSERT share one statement snapshot: a completed revocation is never
        // admitted on a subsequent write. A write already admitted may finish concurrently.
        await using var create = new NpgsqlCommand("""
            WITH actor AS (
              SELECT m.role FROM public.workspace_identities i
              JOIN public.members m ON m.user_id = i.user_id
              WHERE i.issuer = $1 AND i.subject = $2 AND m.company_id = $3
            ), valid_zone AS (
              SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = $6) AS ok
            ), inserted AS (
              INSERT INTO public.projects (company_id, id, name, time_zone)
              SELECT $3, $4, $5, $6 FROM actor, valid_zone WHERE role = 'admin' AND ok
              ON CONFLICT (company_id, id) DO NOTHING RETURNING id
            )
            SELECT (SELECT role FROM actor), (SELECT ok FROM valid_zone), EXISTS (SELECT 1 FROM inserted)
            """, connection, tx);
        BindMember(create, user, companyId);
        create.Parameters.Add(new() { Value = projectId });
        create.Parameters.Add(new() { Value = name });
        create.Parameters.Add(new() { Value = zone });
        bool inserted;
        await using (var reader = await create.ExecuteReaderAsync(ct))
        {
            await reader.ReadAsync(ct);
            if (reader.IsDBNull(0)) return Results.NotFound();
            if (reader.GetString(0) != "admin") return Results.Forbid();
            if (!reader.GetBoolean(1)) return Results.BadRequest(new { error = "Unknown time zone." });
            inserted = reader.GetBoolean(2);
        }
        if (!inserted)
        {
            // Separate statement: an overlapping committed insert is now visible at READ COMMITTED.
            await using var existing = new NpgsqlCommand("""
                SELECT name = $3 AND time_zone = $4 FROM public.projects WHERE company_id = $1 AND id = $2
                """, connection, tx);
            existing.Parameters.Add(new() { Value = companyId });
            existing.Parameters.Add(new() { Value = projectId });
            existing.Parameters.Add(new() { Value = name });
            existing.Parameters.Add(new() { Value = zone });
            if (await existing.ExecuteScalarAsync(ct) is not true)
                return Results.Conflict(new { error = "This project ID already belongs to a different draft." });
        }
        await tx.CommitAsync(ct);
        return Results.Json(new Project(projectId, name, zone), statusCode: inserted ? 201 : 200);
    }

    private static void BindMember(NpgsqlCommand cmd, ClaimsPrincipal user, Guid companyId)
    {
        cmd.Parameters.Add(new() { Value = user.FindFirst("iss")!.Value });
        cmd.Parameters.Add(new() { Value = user.FindFirst("sub")!.Value });
        cmd.Parameters.Add(new() { Value = companyId });
    }
}
