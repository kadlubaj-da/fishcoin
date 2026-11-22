using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using PaymentGateway.Services;
using StackExchange.Redis;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

var dbConnectionString = builder.Configuration["Gateway:DbConnectionString"]
    ?? throw new InvalidOperationException("Gateway:DbConnectionString is missing");
var redisConnectionString = builder.Configuration["Gateway:RedisConnectionString"]
    ?? throw new InvalidOperationException("Gateway:RedisConnectionString is missing");
var expectedApiKey = builder.Configuration["Gateway:ApiKey"]
    ?? throw new InvalidOperationException("Gateway:ApiKey is missing");

builder.Services.AddSingleton<IConnectionMultiplexer>(_ => ConnectionMultiplexer.Connect(redisConnectionString));
builder.Services.AddSingleton<IBankProcessor>(sp =>
    new SimulatedBankProcessor(dbConnectionString, sp.GetRequiredService<ILogger<SimulatedBankProcessor>>()));

var app = builder.Build();
app.UseSwagger();
app.UseSwaggerUI();

var webJson = new JsonSerializerOptions(JsonSerializerDefaults.Web);

// 1. Получение тестовых счетов и статуса транзакции (оба защищены X-API-Key)
app.MapGet("/api/accounts", (
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    IBankProcessor bank) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    return Results.Ok(bank.GetAccounts());
});

app.MapGet("/api/payments/{externalPaymentId}", (
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    string externalPaymentId,
    IBankProcessor bank) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    if (string.IsNullOrWhiteSpace(externalPaymentId))
        return Results.BadRequest(new { error = "ExternalPaymentId is required" });

    var tx = bank.GetTransaction(externalPaymentId.Trim());
    return tx is null ? Results.NotFound(new { error = "Transaction not found" }) : Results.Ok(tx);
});

// 2. Двухстадийные операции: /hold, /capture, /void, /refund
app.MapPost("/api/payments/hold", async (
    HttpContext ctx,
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    [FromHeader(Name = "Idempotency-Key")] string? idempotencyKey,
    [FromBody] HoldRequest req,
    IConnectionMultiplexer redisMux,
    IBankProcessor bank,
    ILogger<Program> logger) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    if (req.OrderId <= 0)
        return Results.BadRequest(new { error = "OrderId must be positive" });

    if (string.IsNullOrWhiteSpace(req.AccountId))
        return Results.BadRequest(new { error = "AccountId is required" });

    if (req.Amount <= 0 || req.Amount > 10_000_000m || decimal.Round(req.Amount, 2) != req.Amount)
        return Results.BadRequest(new { error = "Amount must be positive with at most 2 decimal places" });

    if (!string.Equals(req.Currency, "BYN", StringComparison.Ordinal))
        return Results.BadRequest(new { error = "Only BYN currency is supported" });

    var accountId = req.AccountId.Trim();
    var requestHash = ComputeHash($"hold|{req.OrderId}|{accountId}|{req.Amount:0.00}|{req.Currency}");

    return await ExecuteIdempotentAsync(
        ctx, idempotencyKey, "hold", requestHash, redisMux, logger, webJson,
        compositeKey => bank.HoldAsync(compositeKey, requestHash, req.OrderId, accountId, req.Amount, req.Currency, req.SimulateDelayMs));
});

app.MapPost("/api/payments/capture", async (
    HttpContext ctx,
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    [FromHeader(Name = "Idempotency-Key")] string? idempotencyKey,
    [FromBody] PaymentActionRequest req,
    IConnectionMultiplexer redisMux,
    IBankProcessor bank,
    ILogger<Program> logger) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    if (string.IsNullOrWhiteSpace(req.ExternalPaymentId))
        return Results.BadRequest(new { error = "ExternalPaymentId is required" });

    var extId = req.ExternalPaymentId.Trim();
    var requestHash = ComputeHash($"capture|{extId}");

    return await ExecuteIdempotentAsync(
        ctx, idempotencyKey, "capture", requestHash, redisMux, logger, webJson,
        compositeKey => Task.FromResult(bank.Capture(compositeKey, requestHash, extId)));
});

app.MapPost("/api/payments/void", async (
    HttpContext ctx,
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    [FromHeader(Name = "Idempotency-Key")] string? idempotencyKey,
    [FromBody] PaymentActionRequest req,
    IConnectionMultiplexer redisMux,
    IBankProcessor bank,
    ILogger<Program> logger) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    if (string.IsNullOrWhiteSpace(req.ExternalPaymentId))
        return Results.BadRequest(new { error = "ExternalPaymentId is required" });

    var extId = req.ExternalPaymentId.Trim();
    var requestHash = ComputeHash($"void|{extId}");

    return await ExecuteIdempotentAsync(
        ctx, idempotencyKey, "void", requestHash, redisMux, logger, webJson,
        compositeKey => Task.FromResult(bank.Void(compositeKey, requestHash, extId)));
});

app.MapPost("/api/payments/refund", async (
    HttpContext ctx,
    [FromHeader(Name = "X-API-Key")] string? apiKey,
    [FromHeader(Name = "Idempotency-Key")] string? idempotencyKey,
    [FromBody] PaymentActionRequest req,
    IConnectionMultiplexer redisMux,
    IBankProcessor bank,
    ILogger<Program> logger) =>
{
    if (apiKey != expectedApiKey)
        return Results.Json(new { error = "Invalid or missing X-API-Key" }, statusCode: 401);

    if (string.IsNullOrWhiteSpace(req.ExternalPaymentId))
        return Results.BadRequest(new { error = "ExternalPaymentId is required" });

    var extId = req.ExternalPaymentId.Trim();
    var requestHash = ComputeHash($"refund|{extId}");

    return await ExecuteIdempotentAsync(
        ctx, idempotencyKey, "refund", requestHash, redisMux, logger, webJson,
        compositeKey => Task.FromResult(bank.Refund(compositeKey, requestHash, extId)));
});

app.Run();

// =========================================================
// Двухуровневая идемпотентность без прострела блокировки
// =========================================================
static async Task<IResult> ExecuteIdempotentAsync(
    HttpContext ctx,
    string? idempotencyKey,
    string operation,
    string requestHash,
    IConnectionMultiplexer redisMux,
    ILogger logger,
    JsonSerializerOptions webJson,
    Func<string, Task<BankResult>> action)
{
    if (string.IsNullOrWhiteSpace(idempotencyKey))
        return Results.BadRequest(new { error = "Idempotency-Key header is required" });

    var compositeKey = $"{operation}:{idempotencyKey.Trim()}";
    var redisKey = $"idem:{compositeKey}";
    var redis = redisMux.GetDatabase();

    // Атомарная установка лока в Redis на 30 сек
    var acquired = await redis.StringSetAsync(redisKey, "in_progress", TimeSpan.FromSeconds(30), When.NotExists);
    if (!acquired)
    {
        var existing = await redis.StringGetAsync(redisKey);
        if (existing == "in_progress")
        {
            logger.LogWarning("[REDIS LOCK 409] Concurrent duplicate for {Key}", redisKey);
            ctx.Response.Headers["X-Idempotency-Cache"] = "IN-PROGRESS";
            return Results.Conflict(new { error = "Request with this Idempotency-Key is already in progress" });
        }

        if (!existing.IsNullOrEmpty)
        {
            var cached = JsonSerializer.Deserialize<CachedIdempotencyEntry>(existing!, webJson);
            if (cached is not null)
            {
                if (cached.RequestHash != requestHash)
                {
                    logger.LogWarning("[REDIS HASH MISMATCH 422] Key {Key} reused with different payload", redisKey);
                    ctx.Response.Headers["X-Idempotency-Cache"] = "HASH-MISMATCH";
                    return Results.UnprocessableEntity(new { error = "Idempotency-Key reused with different request parameters" });
                }

                logger.LogInformation("[REDIS HIT] Returning cached response for {Key}", redisKey);
                ctx.Response.Headers["X-Idempotency-Cache"] = "REDIS-HIT";
                return Results.Content(cached.BodyJson, "application/json", statusCode: cached.StatusCode);
            }
        }

        // Защита от прострела: если ключ исчез между SET NX и GET — НЕ проваливаемся без лока
        logger.LogWarning("[REDIS LOCK RACE 409] Lock disappeared during check for {Key}", redisKey);
        ctx.Response.Headers["X-Idempotency-Cache"] = "LOCK-RETRY";
        return Results.Conflict(new { error = "Concurrent request conflict, please retry" });
    }

    try
    {
        var result = await action(compositeKey);

        if (result.CacheIdempotency)
        {
            var entry = new CachedIdempotencyEntry(requestHash, result.StatusCode, result.BodyJson);
            await redis.StringSetAsync(redisKey, JsonSerializer.Serialize(entry, webJson), TimeSpan.FromMinutes(15));
            ctx.Response.Headers["X-Idempotency-Cache"] = result.FromDbCache ? "DB-HIT" : "MISS";
        }
        else
        {
            await redis.KeyDeleteAsync(redisKey);
            ctx.Response.Headers["X-Idempotency-Cache"] = "BYPASS";
        }

        return Results.Content(result.BodyJson, "application/json", statusCode: result.StatusCode);
    }
    catch
    {
        await redis.KeyDeleteAsync(redisKey);
        throw;
    }
}

static string ComputeHash(string raw)
{
    var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(raw));
    return Convert.ToHexString(bytes);
}

record HoldRequest(int OrderId, string AccountId, decimal Amount, string Currency = "BYN", int SimulateDelayMs = 0);
record PaymentActionRequest(string ExternalPaymentId);
record CachedIdempotencyEntry(string RequestHash, int StatusCode, string BodyJson);