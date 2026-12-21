using System.Globalization;
using System.Security.Claims;
using Npgsql;
using NpgsqlTypes;

namespace Inspector.Api;

// These routes contain visit metadata only. Drawing and photo bytes never flow through this API.
internal static class FieldEndpoints
{
    internal record NewBuilding(string? Name);
    internal record NewVisit(string? VisitedAt);
    internal record Building(Guid Id, string Name);
    internal record Visit(Guid Id, DateTime VisitedAt);

    // One statement snapshot for membership, the entire company/project/building path, and insertion.
    private const string ProjectAccess = """
        WITH project_access AS (
          SELECT m.role, p.company_id, p.id AS project_id
          FROM public.workspace_identities i
          JOIN public.members m ON m.user_id = i.user_id
          JOIN public.projects p ON p.company_id = m.company_id
          WHERE i.issuer = $1 AND i.subject = $2 AND p.company_id = $3 AND p.id = $4
        )
        """;
    private const string BuildingAccess = ProjectAccess + """
        , building_access AS (
            SELECT a.role, b.company_id, b.id AS building_id
            FROM project_access a JOIN public.buildings b
              ON b.company_id = a.company_id AND b.project_id = a.project_id
            WHERE b.id = $5
          )
        """;

    internal static void Map(WebApplication app)
    {
        var route = app.MapGroup("/api/companies/{companyId:guid}/projects/{projectId:guid}/buildings")
            .RequireAuthorization("workspace-visits");
        route.MapGet("", ListBuildings);
        route.MapPut("/{buildingId:guid}", PutBuilding);
        route.MapGet("/{buildingId:guid}/visits", ListVisits);
        route.MapPut("/{buildingId:guid}/visits/{visitId:guid}", PutVisit);
    }

    private static bool ValidSize(int n) => n is >= 1 and <= 100;
    private static IResult InvalidPage() => Results.BadRequest(new { error = "Invalid page size or cursor." });
    private static IResult Conflict() => Results.Conflict(new { error = "This ID is already used for a different draft." });

    // A bare local time (especially during a DST transition) does not uniquely identify a visit.
    // Enforce an explicit offset and at most PostgreSQL's six fractional digits; never silently round.
    private static bool Instant(string? input, out DateTime utc)
    {
        utc = default;
        if (input is null || input.Length is < 20 or > 32 ||
            !(input.EndsWith('Z') || input.LastIndexOfAny(['+', '-']) >= 19) ||
            (input[19] == '.' && (input.Length < 22 || !char.IsAsciiDigit(input[20]))) ||
            !DateTimeOffset.TryParseExact(input, ["yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFK"],
                CultureInfo.InvariantCulture, DateTimeStyles.None, out var time)) return false;
        utc = time.UtcDateTime;
        return utc != DateTime.MinValue && utc != DateTime.MaxValue;
    }

    private static void Bind(NpgsqlCommand cmd, ClaimsPrincipal user, Guid companyId, Guid projectId, Guid? buildingId = null)
    {
        cmd.Parameters.Add(new() { Value = user.FindFirst("iss")!.Value });
        cmd.Parameters.Add(new() { Value = user.FindFirst("sub")!.Value });
        cmd.Parameters.Add(new() { Value = companyId });
        cmd.Parameters.Add(new() { Value = projectId });
        if (buildingId is Guid id) cmd.Parameters.Add(new() { Value = id });
    }

    private static async Task<IResult> ListBuildings(Guid companyId, Guid projectId, Guid? after, int? limit,
        ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        var size = limit ?? 50;
        if (!ValidSize(size)) return InvalidPage();
        await using var cmd = db.CreateCommand(ProjectAccess + """
             SELECT b.id, b.name FROM project_access a LEFT JOIN LATERAL (
               SELECT id, name FROM public.buildings
               WHERE company_id = a.company_id AND project_id = a.project_id
                 AND ($5::uuid IS NULL OR id > $5)
               ORDER BY id LIMIT $6
             ) b ON true ORDER BY b.id
            """);
        Bind(cmd, user, companyId, projectId);
        cmd.Parameters.Add(new() { NpgsqlDbType = NpgsqlDbType.Uuid, Value = (object?)after ?? DBNull.Value });
        cmd.Parameters.Add(new() { Value = size + 1 });
        await using var rows = await cmd.ExecuteReaderAsync(ct);
        if (!await rows.ReadAsync(ct)) return Results.NotFound();
        List<Building> items = [];
        do { if (!rows.IsDBNull(0)) items.Add(new(rows.GetGuid(0), rows.GetString(1))); }
        while (await rows.ReadAsync(ct));
        Guid? nextAfter = null;
        if (items.Count > size) { items.RemoveAt(size); nextAfter = items[^1].Id; }
        return Results.Ok(new { items, nextAfter });
    }

    private static async Task<IResult> ListVisits(Guid companyId, Guid projectId, Guid buildingId,
        string? before, Guid? beforeId, int? limit, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        var size = limit ?? 50;
        DateTime instant = default;
        if (!ValidSize(size) || (before is null) != (beforeId is null) ||
            (before is not null && !Instant(before, out instant))) return InvalidPage();
        await using var cmd = db.CreateCommand(BuildingAccess + """
             SELECT v.id, v.visited_at FROM building_access a LEFT JOIN LATERAL (
               SELECT id, visited_at FROM public.inspections
               WHERE company_id = a.company_id AND building_id = a.building_id
                 AND ($6::timestamptz IS NULL OR (visited_at, id) < ($6, $7))
               ORDER BY visited_at DESC, id DESC LIMIT $8
             ) v ON true ORDER BY v.visited_at DESC, v.id DESC
            """);
        Bind(cmd, user, companyId, projectId, buildingId);
        cmd.Parameters.Add(new() { NpgsqlDbType = NpgsqlDbType.TimestampTz, Value = before is null ? DBNull.Value : instant });
        cmd.Parameters.Add(new() { NpgsqlDbType = NpgsqlDbType.Uuid, Value = (object?)beforeId ?? DBNull.Value });
        cmd.Parameters.Add(new() { Value = size + 1 });
        await using var rows = await cmd.ExecuteReaderAsync(ct);
        if (!await rows.ReadAsync(ct)) return Results.NotFound();
        List<Visit> items = [];
        do { if (!rows.IsDBNull(0)) items.Add(new(rows.GetGuid(0), rows.GetDateTime(1))); }
        while (await rows.ReadAsync(ct));
        Visit? next = null;
        if (items.Count > size) { items.RemoveAt(size); next = items[^1]; }
        return Results.Ok(new { items, next });
    }

    private static async Task<IResult> PutBuilding(Guid companyId, Guid projectId, Guid buildingId, NewBuilding input,
        ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        var name = input.Name?.Trim();
        if (buildingId == Guid.Empty || string.IsNullOrEmpty(name) || name.Length > 160 || name.Any(char.IsControl))
            return Results.BadRequest(new { error = "A building ID and a name (1–160 characters) are required." });
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        await using var cmd = new NpgsqlCommand(ProjectAccess + """
            , inserted AS (
                INSERT INTO public.buildings(company_id, project_id, id, name)
                SELECT company_id, project_id, $5, $6 FROM project_access WHERE role = 'admin'
                ON CONFLICT (company_id, id) DO NOTHING RETURNING id
              )
              SELECT (SELECT role FROM project_access), EXISTS(SELECT 1 FROM inserted)
            """, conn, tx);
        Bind(cmd, user, companyId, projectId, buildingId);
        cmd.Parameters.Add(new() { Value = name });
        bool inserted;
        await using (var row = await cmd.ExecuteReaderAsync(ct))
        {
            await row.ReadAsync(ct);
            if (row.IsDBNull(0)) return Results.NotFound();
            if (row.GetString(0) != "admin") return Results.Forbid();
            inserted = row.GetBoolean(1);
        }
        if (!inserted)
        {
            await using var check = new NpgsqlCommand("""
                SELECT name = $4 FROM public.buildings WHERE company_id = $1 AND project_id = $2 AND id = $3
                """, conn, tx);
            foreach (var v in new object[] {companyId, projectId, buildingId, name}) check.Parameters.Add(new() { Value = v });
            if (await check.ExecuteScalarAsync(ct) is not true) return Conflict();
        }
        await tx.CommitAsync(ct);
        return Results.Json(new Building(buildingId, name), statusCode: inserted ? 201 : 200);
    }

    private static async Task<IResult> PutVisit(Guid companyId, Guid projectId, Guid buildingId, Guid visitId, NewVisit input,
        ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (visitId == Guid.Empty || !Instant(input.VisitedAt, out var at))
            return Results.BadRequest(new { error = "An inspection ID and a timestamp with UTC offset (up to six fractional digits) are required." });
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        await using var cmd = new NpgsqlCommand(BuildingAccess + """
            , inserted AS (
                INSERT INTO public.inspections(company_id, building_id, id, visited_at)
                SELECT company_id, building_id, $6, $7 FROM building_access WHERE role IN ('admin', 'engineer')
                ON CONFLICT (company_id, building_id, id) DO NOTHING RETURNING id
              )
              SELECT (SELECT role FROM building_access), EXISTS(SELECT 1 FROM inserted)
            """, conn, tx);
        Bind(cmd, user, companyId, projectId, buildingId);
        cmd.Parameters.Add(new() { Value = visitId });
        cmd.Parameters.Add(new() { Value = at });
        bool inserted;
        await using (var row = await cmd.ExecuteReaderAsync(ct))
        {
            await row.ReadAsync(ct);
            if (row.IsDBNull(0)) return Results.NotFound();
            if (row.GetString(0) is not ("engineer" or "admin")) return Results.Forbid();
            inserted = row.GetBoolean(1);
        }
        if (!inserted)
        {
            await using var check = new NpgsqlCommand("""
                SELECT visited_at = $4 FROM public.inspections WHERE company_id = $1 AND building_id = $2 AND id = $3
                """, conn, tx);
            foreach (var v in new object[] {companyId, buildingId, visitId, at}) check.Parameters.Add(new() { Value = v });
            if (await check.ExecuteScalarAsync(ct) is not true) return Conflict();
        }
        await tx.CommitAsync(ct);
        return Results.Json(new Visit(visitId, at), statusCode: inserted ? 201 : 200);
    }
}
