using Inspector.Api;
using Npgsql;

var builder = WebApplication.CreateBuilder(args);
var database = builder.Configuration.GetConnectionString("Inspector");
if (!string.IsNullOrWhiteSpace(database))
    builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(database));

var workspace = WorkspaceAccess.Configure(builder);
var visits = builder.Configuration.GetValue<bool>("WorkspaceAuth:VisitsEnabled");
if (visits && !workspace) throw new InvalidOperationException("Field visit access requires workspace authentication.");
var pins = builder.Configuration.GetValue<bool>("WorkspaceAuth:PinsEnabled");
if (pins && !visits) throw new InvalidOperationException("Pin capture requires the private field workspace.");
var app = builder.Build();

app.MapGet("/health/live", () => Results.Ok(new { status = "live" }));
app.MapGet("/health/ready", async (IServiceProvider services, CancellationToken token) =>
{
    var source = services.GetService<NpgsqlDataSource>();
    if (source is null)
        return Results.StatusCode(503);

    try
    {
        // Catalog lookup proves migration 001 exists without granting access to inspections.
        await using var command = source.CreateCommand("SELECT to_regclass('public.observations') IS NOT NULL");
        command.CommandTimeout = 3;
        return await command.ExecuteScalarAsync(token) is true
            ? Results.Ok(new { status = "ready" })
            : Results.StatusCode(503);
    }
    catch (Exception ex) when (ex is NpgsqlException or TimeoutException)
    {
        return Results.StatusCode(503);
    }
});

if (workspace)
{
    await WorkspaceAccess.RequireRestrictedDatabaseRole(app.Services.GetRequiredService<NpgsqlDataSource>(), visits, pins);
    app.Use(async (http, next) =>
    {
        if (http.Request.Path.StartsWithSegments("/api/companies"))
        {
            http.Response.Headers.CacheControl = "private, no-store";
            var limit = http.Features.Get<Microsoft.AspNetCore.Http.Features.IHttpMaxRequestBodySizeFeature>();
            if (limit is { IsReadOnly: false })
                limit.MaxRequestBodySize = http.GetEndpoint()?.Metadata.GetMetadata<PinEndpoints.PinBody>() is not null ? 131072 : 8192;
        }
        await next();
    });
    app.UseAuthentication();
    app.UseAuthorization();
    ProjectEndpoints.Map(app);
    if (visits) FieldEndpoints.Map(app);
    if (pins) PinEndpoints.Map(app);
}

app.Run();
