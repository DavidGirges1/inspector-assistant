using System.Security.Claims;
using System.Text.Json.Serialization;
using Npgsql;
using NpgsqlTypes;

namespace Inspector.Api;

internal static class PinEndpoints
{
    // Used by the body-limit middleware for text notes; unrelated endpoints retain the smaller limit.
    internal sealed class PinBody;
    [JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Disallow)]
    internal record Capture(Guid? DrawingRevisionId, int? Page, double? X, double? Y, string? Note);
    internal record Drawing(Guid Id, string Revision, int PageCount);
    internal record Pin(Guid Id, Guid DrawingRevisionId, int Page, double X, double Y, string Note, long Version);

    private const string Building = """
        WITH b AS (
          SELECT m.user_id, b.company_id, b.id AS building_id
          FROM public.workspace_identities i
          JOIN public.members m ON m.user_id=i.user_id
          JOIN public.buildings b ON b.company_id=m.company_id
          WHERE i.issuer=$1 AND i.subject=$2 AND b.company_id=$3 AND b.project_id=$4 AND b.id=$5
        )
        """;
    private const string Visit = Building + """
        , v AS (
           SELECT b.*, s.id AS visit_id FROM b JOIN public.inspections s
             ON s.company_id=b.company_id AND s.building_id=b.building_id WHERE s.id=$6
          )
        """;

    internal static void Map(WebApplication app)
    {
        var group = app.MapGroup("/api/companies/{companyId:guid}/projects/{projectId:guid}/buildings/{buildingId:guid}")
            .RequireAuthorization("workspace-pins");
        group.MapGet("/drawing-revisions", Drawings);
        group.MapGet("/visits/{visitId:guid}/observations", Pins);
        group.MapPut("/visits/{visitId:guid}/observations/{pinId:guid}", Put).WithMetadata(new PinBody());
    }

    private static void Scope(NpgsqlCommand cmd, ClaimsPrincipal actor, Guid company, Guid project, Guid building, Guid? visit = null)
    {
        cmd.Parameters.Add(new() { Value = actor.FindFirst("iss")!.Value });
        cmd.Parameters.Add(new() { Value = actor.FindFirst("sub")!.Value });
        foreach (var id in new[] { company, project, building }) cmd.Parameters.Add(new() { Value = id });
        if (visit.HasValue) cmd.Parameters.Add(new() { Value = visit.Value });
    }

    private static async Task<IResult> Page<T>(NpgsqlCommand cmd, Guid? after, int size,
        Func<NpgsqlDataReader, T> read, Func<T, Guid> idOf, CancellationToken ct)
    {
        if (size is < 1 or > 100) return Results.BadRequest(new { error = "Choose a limit from 1 to 100." });
        cmd.Parameters.Add(new() { NpgsqlDbType = NpgsqlDbType.Uuid, Value = (object?)after ?? DBNull.Value });
        cmd.Parameters.Add(new() { Value = size + 1 });
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct)) return Results.NotFound();
        List<T> items = [];
        do { if (!r.IsDBNull(0)) items.Add(read(r)); } while (await r.ReadAsync(ct));
        Guid? nextAfter = null;
        if (items.Count > size) { items.RemoveAt(size); nextAfter = idOf(items[^1]); }
        return Results.Ok(new { items, nextAfter });
    }

    private static async Task<IResult> Drawings(Guid companyId, Guid projectId, Guid buildingId,
        Guid? after, int? limit, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(Building + """
             SELECT d.id,d.revision,d.page_count FROM b LEFT JOIN LATERAL (
               SELECT id,revision,page_count FROM public.drawing_revisions
               WHERE company_id=b.company_id AND building_id=b.building_id AND ($6::uuid IS NULL OR id>$6)
               ORDER BY id LIMIT $7
             ) d ON true ORDER BY d.id
            """);
        Scope(cmd,user,companyId,projectId,buildingId);
        return await Page(cmd,after,limit??50,r=>new Drawing(r.GetGuid(0),r.GetString(1),r.GetInt32(2)),d=>d.Id,ct);
    }

    private static async Task<IResult> Pins(Guid companyId, Guid projectId, Guid buildingId, Guid visitId,
        Guid? after, int? limit, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(Visit + """
             SELECT o.id,o.drawing_revision_id,o.page,o.x,o.y,o.note,o.version FROM v LEFT JOIN LATERAL (
               SELECT id,drawing_revision_id,page,x,y,note,version FROM public.observations
               WHERE company_id=v.company_id AND building_id=v.building_id AND inspection_id=v.visit_id
                 AND deleted_at IS NULL AND btrim(note, E' \t\n\r') <> '' AND ($7::uuid IS NULL OR id>$7)
               ORDER BY id LIMIT $8
             ) o ON true ORDER BY o.id
            """);
        Scope(cmd,user,companyId,projectId,buildingId,visitId);
        return await Page(cmd,after,limit??50,r=>new Pin(r.GetGuid(0),r.GetGuid(1),r.GetInt32(2),
            r.GetDouble(3),r.GetDouble(4),r.GetString(5),r.GetInt64(6)),p=>p.Id,ct);
    }

    private static async Task<IResult> Put(Guid companyId, Guid projectId, Guid buildingId, Guid visitId,
        Guid pinId, Capture input, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (pinId == Guid.Empty || input.DrawingRevisionId is not Guid drawing || drawing == Guid.Empty ||
            input.Page is not int page || page < 1 || input.X is not double x || input.Y is not double y ||
            !double.IsFinite(x) || !double.IsFinite(y) || x is < 0 or > 1 || y is < 0 or > 1 ||
            string.IsNullOrWhiteSpace(input.Note) || input.Note.Length > 12000 || input.Note.Contains('\0'))
            return Results.BadRequest(new { error = "Choose a valid drawing page, a point on it, and a note (1–12000 characters)." });

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        await using var cmd = new NpgsqlCommand(Visit + """
            , d AS (
                SELECT v.*,r.id AS revision_id,r.page_count FROM v JOIN public.drawing_revisions r
                  ON r.company_id=v.company_id AND r.building_id=v.building_id WHERE r.id=$7
              ), ins AS (
                INSERT INTO public.observations(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note)
                SELECT company_id,building_id,visit_id,$8,revision_id,user_id,$9,$10,$11,$12 FROM d WHERE $9 <= page_count
                ON CONFLICT (company_id,id) DO NOTHING RETURNING id
              )
              SELECT (SELECT page_count FROM d),EXISTS(SELECT 1 FROM ins)
            """,conn,tx);
        Scope(cmd,user,companyId,projectId,buildingId,visitId);
        foreach (var value in new object[] { drawing,pinId,page,x,y,input.Note }) cmd.Parameters.Add(new() { Value=value });
        bool inserted;
        try
        {
            await using var r = await cmd.ExecuteReaderAsync(ct);
            await r.ReadAsync(ct);
            if (r.IsDBNull(0)) return Results.NotFound();
            if (page > r.GetInt32(0)) return Results.BadRequest(new { error = "Page is outside this drawing revision." });
            inserted=r.GetBoolean(1);
        }
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation &&
            ex.ConstraintName == "inspection_author_active") { return Results.NotFound(); }

        if (!inserted)
        {
            // READ COMMITTED: wait for a concurrent insert's result, then compare its current persisted content.
            await using var check = new NpgsqlCommand(Visit + """
                 SELECT EXISTS (
                   SELECT 1 FROM v JOIN public.observations o ON o.company_id=v.company_id AND o.building_id=v.building_id
                     AND o.inspection_id=v.visit_id AND o.author_id=v.user_id
                   WHERE o.drawing_revision_id=$7 AND o.id=$8 AND o.page=$9 AND o.x=$10 AND o.y=$11
                     AND o.note=$12 AND o.version=1 AND o.deleted_at IS NULL)
                """,conn,tx);
            Scope(check,user,companyId,projectId,buildingId,visitId);
            foreach (var value in new object[] { drawing,pinId,page,x,y,input.Note }) check.Parameters.Add(new() { Value=value });
            if (await check.ExecuteScalarAsync(ct) is not true)
                return Results.Conflict(new { error = "The observation ID is already in use; no data was overwritten." });
        }
        await tx.CommitAsync(ct);
        return Results.Json(new Pin(pinId,drawing,page,x,y,input.Note,1),statusCode:inserted?201:200);
    }
}
