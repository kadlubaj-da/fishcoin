using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace PaymentGateway.Services;

public interface IBankProcessor
{
    List<AccountView> GetAccounts();
    TransactionView? GetTransaction(string externalPaymentId);
    Task<BankResult> HoldAsync(string idempotencyKey, string requestHash, int orderId, string accountId, decimal amount, string currency, int simulateDelayMs);
    BankResult Capture(string idempotencyKey, string requestHash, string externalPaymentId);
    BankResult Void(string idempotencyKey, string requestHash, string externalPaymentId);
    BankResult Refund(string idempotencyKey, string requestHash, string externalPaymentId);
}

public record AccountView(string AccountId, string CardMask, decimal Balance, decimal HeldAmount, decimal AvailableBalance);
public record TransactionView(string ExternalPaymentId, int OrderId, string AccountId, decimal Amount, string Currency, string Status, string CreatedAt, string UpdatedAt);
public record PaymentResponse(string ExternalPaymentId, int OrderId, string Status, decimal Amount, string Currency, string Message);
public record BankResult(int StatusCode, string BodyJson, bool CacheIdempotency = true, bool FromDbCache = false);

public class SimulatedBankProcessor : IBankProcessor
{
    private static readonly JsonSerializerOptions WebJson = new(JsonSerializerDefaults.Web);

    private readonly string _connectionString;
    private readonly ILogger<SimulatedBankProcessor> _logger;

    public SimulatedBankProcessor(string connectionString, ILogger<SimulatedBankProcessor> logger)
    {
        _connectionString = connectionString;
        _logger = logger;
        InitDatabase();
    }

    private SqliteConnection OpenDb()
    {
        var conn = new SqliteConnection(_connectionString);
        conn.Open();
        using var pragma = conn.CreateCommand();
        pragma.CommandText = "PRAGMA busy_timeout = 5000;";
        pragma.ExecuteNonQuery();
        return conn;
    }

    private void InitDatabase()
    {
        using var conn = OpenDb();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            PRAGMA journal_mode = WAL;

            CREATE TABLE IF NOT EXISTS accounts (
                account_id    TEXT PRIMARY KEY,
                card_mask     TEXT NOT NULL,
                balance_cents INTEGER NOT NULL CHECK (balance_cents >= 0),
                held_cents    INTEGER NOT NULL DEFAULT 0 CHECK (held_cents >= 0 AND held_cents <= balance_cents)
            );

            CREATE TABLE IF NOT EXISTS transactions (
                external_payment_id TEXT PRIMARY KEY,
                order_id            INTEGER NOT NULL,
                account_id          TEXT NOT NULL,
                amount_cents        INTEGER NOT NULL CHECK (amount_cents > 0),
                currency            TEXT NOT NULL,
                status              TEXT NOT NULL,
                created_at          TEXT NOT NULL,
                updated_at          TEXT NOT NULL
            );

            CREATE UNIQUE INDEX IF NOT EXISTS idx_unique_active_order
                ON transactions (order_id)
                WHERE status IN ('authorized', 'captured');

            CREATE TABLE IF NOT EXISTS idempotency_records (
                idempotency_key TEXT PRIMARY KEY,
                request_hash    TEXT NOT NULL,
                status_code     INTEGER NOT NULL,
                response_json   TEXT NOT NULL,
                created_at      TEXT NOT NULL
            );

            INSERT OR IGNORE INTO accounts (account_id, card_mask, balance_cents, held_cents)
            VALUES
                ('card_ok',    '4111 **** **** 1111', 50000,  0),
                ('card_low',   '4111 **** **** 2222', 500,    0),
                ('card_error', '4111 **** **** 9999', 100000, 0);
            """;
        cmd.ExecuteNonQuery();
    }

    public List<AccountView> GetAccounts()
    {
        using var conn = OpenDb();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT account_id, card_mask, balance_cents, held_cents FROM accounts ORDER BY account_id;";

        var list = new List<AccountView>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            var balCents = r.GetInt64(2);
            var heldCents = r.GetInt64(3);
            list.Add(new AccountView(
                r.GetString(0),
                r.GetString(1),
                FromCents(balCents),
                FromCents(heldCents),
                FromCents(balCents - heldCents)
            ));
        }
        return list;
    }

    public TransactionView? GetTransaction(string externalPaymentId)
    {
        using var conn = OpenDb();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT external_payment_id, order_id, account_id, amount_cents, currency, status, created_at, updated_at
            FROM transactions WHERE external_payment_id = $id;
            """;
        cmd.Parameters.AddWithValue("$id", externalPaymentId);

        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;

        return new TransactionView(
            r.GetString(0), r.GetInt32(1), r.GetString(2),
            FromCents(r.GetInt64(3)), r.GetString(4), r.GetString(5),
            r.GetString(6), r.GetString(7)
        );
    }

    public async Task<BankResult> HoldAsync(string idempotencyKey, string requestHash, int orderId, string accountId, decimal amount, string currency, int simulateDelayMs)
    {
        // Задержка строго ДО открытия подключения и пишущей транзакции SQLite!
        var clampedDelay = Math.Clamp(simulateDelayMs, 0, 15000);
        if (clampedDelay > 0)
        {
            _logger.LogInformation("[BANK DELAY] Simulating {Delay}ms delay for Order {OrderId}", clampedDelay, orderId);
            await Task.Delay(clampedDelay);
        }

        if (accountId == "card_error")
        {
            _logger.LogWarning("[BANK ERROR 503] Simulated bank outage for Order {OrderId}", orderId);
            return JsonResult(503, new { error = "Bank processing temporarily unavailable (simulated)" }, cache: false);
        }

        var amountCents = ToCents(amount);

        using var conn = OpenDb();
        using var tx = conn.BeginTransaction(deferred: false);

        // 1. Второй эшелон идемпотентности (в той же транзакции, ДО любых изменений!)
        var dbCached = TryGetDbIdempotency(conn, tx, idempotencyKey, requestHash);
        if (dbCached is not null) return dbCached;

        // 2. Явная проверка, нет ли уже активного платежа по этому order_id (красивый 409 вместо падения индекса)
        using (var dupOrderCmd = conn.CreateCommand())
        {
            dupOrderCmd.Transaction = tx;
            dupOrderCmd.CommandText = "SELECT 1 FROM transactions WHERE order_id = $orderId AND status IN ('authorized', 'captured') LIMIT 1;";
            dupOrderCmd.Parameters.AddWithValue("$orderId", orderId);
            if (dupOrderCmd.ExecuteScalar() is not null)
            {
                _logger.LogWarning("[HOLD CONFLICT 409] Order {OrderId} already has active payment", orderId);
                return JsonResult(409, new { error = $"Order {orderId} already has an active payment" }, cache: false);
            }
        }

        // 3. Проверка счёта и баланса
        using var accCmd = conn.CreateCommand();
        accCmd.Transaction = tx;
        accCmd.CommandText = "SELECT balance_cents, held_cents FROM accounts WHERE account_id = $id;";
        accCmd.Parameters.AddWithValue("$id", accountId);

        using var accReader = accCmd.ExecuteReader();
        if (!accReader.Read())
            return JsonResult(404, new { error = $"Account '{accountId}' not found" }, cache: false);

        var balanceCents = accReader.GetInt64(0);
        var heldCents = accReader.GetInt64(1);
        accReader.Close();

        var externalId = "gw_" + Guid.NewGuid().ToString("N")[..12];
        var now = DateTime.UtcNow.ToString("O");

        if (balanceCents - heldCents < amountCents)
        {
            InsertTransaction(conn, tx, externalId, orderId, accountId, amountCents, currency, "failed", now);
            var failResult = JsonResult(402, new PaymentResponse(externalId, orderId, "failed", amount, currency, "Insufficient funds"));
            SaveDbIdempotency(conn, tx, idempotencyKey, requestHash, failResult.StatusCode, failResult.BodyJson, now);
            tx.Commit();
            _logger.LogWarning("[HOLD FAILED 402] Order {OrderId}, Account {Acc}, Insufficient funds", orderId, accountId);
            return failResult;
        }

        using var holdCmd = conn.CreateCommand();
        holdCmd.Transaction = tx;
        holdCmd.CommandText = "UPDATE accounts SET held_cents = held_cents + $cents WHERE account_id = $id;";
        holdCmd.Parameters.AddWithValue("$cents", amountCents);
        holdCmd.Parameters.AddWithValue("$id", accountId);
        holdCmd.ExecuteNonQuery();

        InsertTransaction(conn, tx, externalId, orderId, accountId, amountCents, currency, "authorized", now);

        var okResult = JsonResult(200, new PaymentResponse(externalId, orderId, "authorized", amount, currency, "Funds held successfully"));
        SaveDbIdempotency(conn, tx, idempotencyKey, requestHash, okResult.StatusCode, okResult.BodyJson, now);
        tx.Commit();

        _logger.LogInformation("[HOLD OK] Tx {TxId}, Order {OrderId}, Amount {Amount} {Cur}", externalId, orderId, amount, currency);
        return okResult;
    }

    public BankResult Capture(string idempotencyKey, string requestHash, string externalPaymentId)
    {
        using var conn = OpenDb();
        using var tx = conn.BeginTransaction(deferred: false);

        var dbCached = TryGetDbIdempotency(conn, tx, idempotencyKey, requestHash);
        if (dbCached is not null) return dbCached;

        var found = FindTx(conn, tx, externalPaymentId);
        if (found is null) return JsonResult(404, new { error = "Transaction not found" }, cache: false);
        if (found.Status != "authorized") return JsonResult(409, new { error = $"Cannot capture transaction in status '{found.Status}'" }, cache: false);

        using var upd = conn.CreateCommand();
        upd.Transaction = tx;
        upd.CommandText = "UPDATE accounts SET balance_cents = balance_cents - $cents, held_cents = held_cents - $cents WHERE account_id = $acc;";
        upd.Parameters.AddWithValue("$cents", found.AmountCents);
        upd.Parameters.AddWithValue("$acc", found.AccountId);
        upd.ExecuteNonQuery();

        var now = DateTime.UtcNow.ToString("O");
        UpdateTxStatus(conn, tx, found.ExternalId, "captured", now);

        var okResult = JsonResult(200, new PaymentResponse(found.ExternalId, found.OrderId, "captured", FromCents(found.AmountCents), found.Currency, "Payment captured"));
        SaveDbIdempotency(conn, tx, idempotencyKey, requestHash, okResult.StatusCode, okResult.BodyJson, now);
        tx.Commit();

        _logger.LogInformation("[CAPTURE OK] Tx {TxId}, Order {OrderId}, Amount {Amount}", found.ExternalId, found.OrderId, FromCents(found.AmountCents));
        return okResult;
    }

    public BankResult Void(string idempotencyKey, string requestHash, string externalPaymentId)
    {
        using var conn = OpenDb();
        using var tx = conn.BeginTransaction(deferred: false);

        var dbCached = TryGetDbIdempotency(conn, tx, idempotencyKey, requestHash);
        if (dbCached is not null) return dbCached;

        var found = FindTx(conn, tx, externalPaymentId);
        if (found is null) return JsonResult(404, new { error = "Transaction not found" }, cache: false);
        if (found.Status != "authorized") return JsonResult(409, new { error = $"Cannot void transaction in status '{found.Status}'" }, cache: false);

        using var upd = conn.CreateCommand();
        upd.Transaction = tx;
        upd.CommandText = "UPDATE accounts SET held_cents = held_cents - $cents WHERE account_id = $acc;";
        upd.Parameters.AddWithValue("$cents", found.AmountCents);
        upd.Parameters.AddWithValue("$acc", found.AccountId);
        upd.ExecuteNonQuery();

        var now = DateTime.UtcNow.ToString("O");
        UpdateTxStatus(conn, tx, found.ExternalId, "voided", now);

        var okResult = JsonResult(200, new PaymentResponse(found.ExternalId, found.OrderId, "voided", FromCents(found.AmountCents), found.Currency, "Hold voided"));
        SaveDbIdempotency(conn, tx, idempotencyKey, requestHash, okResult.StatusCode, okResult.BodyJson, now);
        tx.Commit();

        _logger.LogInformation("[VOID OK] Tx {TxId}, Order {OrderId}, Hold released", found.ExternalId, found.OrderId);
        return okResult;
    }

    public BankResult Refund(string idempotencyKey, string requestHash, string externalPaymentId)
    {
        using var conn = OpenDb();
        using var tx = conn.BeginTransaction(deferred: false);

        var dbCached = TryGetDbIdempotency(conn, tx, idempotencyKey, requestHash);
        if (dbCached is not null) return dbCached;

        var found = FindTx(conn, tx, externalPaymentId);
        if (found is null) return JsonResult(404, new { error = "Transaction not found" }, cache: false);
        if (found.Status != "captured") return JsonResult(409, new { error = $"Cannot refund transaction in status '{found.Status}'" }, cache: false);

        using var upd = conn.CreateCommand();
        upd.Transaction = tx;
        upd.CommandText = "UPDATE accounts SET balance_cents = balance_cents + $cents WHERE account_id = $acc;";
        upd.Parameters.AddWithValue("$cents", found.AmountCents);
        upd.Parameters.AddWithValue("$acc", found.AccountId);
        upd.ExecuteNonQuery();

        var now = DateTime.UtcNow.ToString("O");
        UpdateTxStatus(conn, tx, found.ExternalId, "refunded", now);

        var okResult = JsonResult(200, new PaymentResponse(found.ExternalId, found.OrderId, "refunded", FromCents(found.AmountCents), found.Currency, "Payment refunded"));
        SaveDbIdempotency(conn, tx, idempotencyKey, requestHash, okResult.StatusCode, okResult.BodyJson, now);
        tx.Commit();

        _logger.LogInformation("[REFUND OK] Tx {TxId}, Order {OrderId}, Amount {Amount} returned", found.ExternalId, found.OrderId, FromCents(found.AmountCents));
        return okResult;
    }

    private BankResult? TryGetDbIdempotency(SqliteConnection conn, SqliteTransaction tx, string key, string requestHash)
    {
        using var cmd = conn.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "SELECT request_hash, status_code, response_json FROM idempotency_records WHERE idempotency_key = $k;";
        cmd.Parameters.AddWithValue("$k", key);

        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;

        var savedHash = r.GetString(0);
        if (savedHash != requestHash)
        {
            _logger.LogWarning("[DB HASH MISMATCH 422] Key {Key} reused with different payload", key);
            return JsonResult(422, new { error = "Idempotency-Key reused with different request parameters" }, cache: false);
        }

        _logger.LogInformation("[DB FALLBACK HIT] Key {Key}", key);
        return new BankResult(r.GetInt32(1), r.GetString(2), CacheIdempotency: true, FromDbCache: true);
    }

    private static void SaveDbIdempotency(SqliteConnection conn, SqliteTransaction tx, string key, string requestHash, int statusCode, string bodyJson, string now)
    {
        using var cmd = conn.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = """
            INSERT INTO idempotency_records (idempotency_key, request_hash, status_code, response_json, created_at)
            VALUES ($k, $hash, $code, $json, $dt);
            """;
        cmd.Parameters.AddWithValue("$k", key);
        cmd.Parameters.AddWithValue("$hash", requestHash);
        cmd.Parameters.AddWithValue("$code", statusCode);
        cmd.Parameters.AddWithValue("$json", bodyJson);
        cmd.Parameters.AddWithValue("$dt", now);
        cmd.ExecuteNonQuery();
    }

    private static void InsertTransaction(SqliteConnection conn, SqliteTransaction tx, string id, int orderId, string accId, long amountCents, string currency, string status, string now)
    {
        using var cmd = conn.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = """
            INSERT INTO transactions (external_payment_id, order_id, account_id, amount_cents, currency, status, created_at, updated_at)
            VALUES ($id, $orderId, $accId, $cents, $currency, $status, $now, $now);
            """;
        cmd.Parameters.AddWithValue("$id", id);
        cmd.Parameters.AddWithValue("$orderId", orderId);
        cmd.Parameters.AddWithValue("$accId", accId);
        cmd.Parameters.AddWithValue("$cents", amountCents);
        cmd.Parameters.AddWithValue("$currency", currency);
        cmd.Parameters.AddWithValue("$status", status);
        cmd.Parameters.AddWithValue("$now", now);
        cmd.ExecuteNonQuery();
    }

    private static TxRow? FindTx(SqliteConnection conn, SqliteTransaction tx, string externalId)
    {
        using var cmd = conn.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "SELECT external_payment_id, order_id, account_id, amount_cents, currency, status FROM transactions WHERE external_payment_id = $id;";
        cmd.Parameters.AddWithValue("$id", externalId);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;
        return new TxRow(r.GetString(0), r.GetInt32(1), r.GetString(2), r.GetInt64(3), r.GetString(4), r.GetString(5));
    }

    private static void UpdateTxStatus(SqliteConnection conn, SqliteTransaction tx, string externalId, string newStatus, string now)
    {
        using var cmd = conn.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "UPDATE transactions SET status = $s, updated_at = $dt WHERE external_payment_id = $id;";
        cmd.Parameters.AddWithValue("$s", newStatus);
        cmd.Parameters.AddWithValue("$dt", now);
        cmd.Parameters.AddWithValue("$id", externalId);
        cmd.ExecuteNonQuery();
    }

    private static long ToCents(decimal amount) => decimal.ToInt64(decimal.Round(amount, 2) * 100m);
    private static decimal FromCents(long cents) => cents / 100m;
    private static BankResult JsonResult(int code, object body, bool cache = true) =>
        new(code, JsonSerializer.Serialize(body, WebJson), CacheIdempotency: cache, FromDbCache: false);

    private record TxRow(string ExternalId, int OrderId, string AccountId, long AmountCents, string Currency, string Status);
}