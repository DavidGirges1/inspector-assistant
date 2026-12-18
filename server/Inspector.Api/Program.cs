using Npgsql;

var builder = WebApplication.CreateBuilder(args);
var database = builder.Configuration.GetConnectionString("Inspector");
if (!string.IsNullOrWhiteSpace(database))
    builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(database));

var app = builder.Build();

app.MapGet("/health/live", () => Results.Ok(new { status = "live" }));
app.MapGet("/health/ready", async (IServiceProvider services, CancellationToken token) =>
{
    var source = services.GetService<NpgsqlDataSource>();
    if (source is null)
        return Results.StatusCode(503);

    try
    {
        await using var command = source.CreateCommand("SELECT 1 FROM observations LIMIT 0");
        command.CommandTimeout = 3;
        await command.ExecuteNonQueryAsync(token);
        return Results.Ok(new { status = "ready" });
    }
    catch (Exception ex) when (ex is NpgsqlException or TimeoutException)
    {
        return Results.StatusCode(503);
    }
});

app.Run();
