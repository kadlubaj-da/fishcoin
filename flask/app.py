from __future__ import annotations
import hashlib
import json
import os
import threading
import time
import uuid

import psycopg2
from psycopg2 import extras
import redis
import requests
from flask import Flask, flash, jsonify, redirect, render_template, request, session, url_for

from admin_module import setup_admin
from db_config import DB_CONFIG, GATEWAY_API_KEY, GATEWAY_URL, REDIS_HOST, REDIS_PORT
from models import db

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
PARENT_DIR = os.path.dirname(BASE_DIR)

TEMPLATE_DIR = (
    os.path.join(BASE_DIR, "templates")
    if os.path.isdir(os.path.join(BASE_DIR, "templates"))
    else os.path.join(PARENT_DIR, "templates")
)
STATIC_DIR = (
    os.path.join(BASE_DIR, "static")
    if os.path.isdir(os.path.join(BASE_DIR, "static"))
    else os.path.join(PARENT_DIR, "static")
)

app = Flask(__name__, template_folder=TEMPLATE_DIR, static_folder=STATIC_DIR)
app.secret_key = os.environ.get("FLASK_SECRET_KEY", "super_secret_key_for_session")

app.config["SQLALCHEMY_DATABASE_URI"] = (
    f"postgresql://{DB_CONFIG['user']}:{DB_CONFIG['password']}"
    f"@{DB_CONFIG['host']}:{DB_CONFIG['port']}/{DB_CONFIG['dbname']}"
)
app.config["SQLALCHEMY_TRACK_MODIFICATIONS"] = False

db.init_app(app)
setup_admin(app)

redis_client = redis.Redis(host=REDIS_HOST, port=REDIS_PORT, decode_responses=True)


def get_db_connection():
    conn = psycopg2.connect(**DB_CONFIG)
    return conn


def execute_procedure(sql_query, params=None, fetch_data=False):
    conn = None
    result = None
    try:
        conn = get_db_connection()
        cursor_factory = extras.RealDictCursor if fetch_data else None
        cur = conn.cursor(cursor_factory=cursor_factory)
        cur.execute("SET search_path TO mydb, public")
        cur.execute(sql_query, params)
        if fetch_data:
            result = cur.fetchall()
        conn.commit()
        cur.close()
        return result if fetch_data else {"success": True}
    except Exception as e:
        print(f"Ошибка БД: {e}")
        if conn:
            conn.rollback()
        return {"error": str(e), "pgcode": getattr(e, "pgcode", None)}
    finally:
        if conn:
            conn.close()


def invalidate_seats_cache(display_id: int):
    try:
        redis_client.delete(f"seats_cache:{display_id}")
    except Exception as e:
        print(f"Redis cache invalidate error: {e}")


def get_seats_cached(display_id: int):
    cache_key = f"seats_cache:{display_id}"
    try:
        cached = redis_client.get(cache_key)
        if cached:
            return json.loads(cached)
    except Exception as e:
        print(f"Redis read error: {e}")

    places = execute_procedure("SELECT * FROM get_availabel_places(%s)", (display_id,), fetch_data=True)
    if isinstance(places, list):
        try:
            redis_client.setex(cache_key, 30, json.dumps(places))
        except Exception as e:
            print(f"Redis write error: {e}")
    return places


def call_gateway(method: str, path: str, idempotency_key: str, payload=None, timeout=20):
    headers = {
        "X-API-Key": GATEWAY_API_KEY,
        "Idempotency-Key": idempotency_key,
        "Content-Type": "application/json",
    }
    url = f"{GATEWAY_URL}{path}"
    resp = requests.request(method, url, headers=headers, json=payload, timeout=timeout)
    try:
        body = resp.json()
    except ValueError:
        body = {"raw": resp.text}
    return resp.status_code, body, resp.headers.get("X-Idempotency-Cache", "")


@app.before_request
def security_gate():
    if request.path.startswith("/admin"):
        if session.get("user_type") != "admin":
            flash("У вас нет прав доступа в этот раздел! Брысь отсюда! 🐾🛑", "danger")
            return redirect(url_for("home"))


# =========================================================
# Публичные маршруты (афиша, детали, схема зала)
# =========================================================
@app.route("/")
def home():
    search_query = request.args.get("search", "").strip()
    search_type = request.args.get("type", "title")

    if search_query:
        search_functions = {
            "title": "search_by_title",
            "description": "search_by_description",
            "genre": "search_by_genre",
        }
        func_name = search_functions.get(search_type, "search_by_title")
        query = f"SELECT * FROM {func_name}(%s) WHERE start_time >= CURRENT_TIMESTAMP ORDER BY start_time ASC"
        sessions = execute_procedure(query, (search_query,), fetch_data=True)
    else:
        query = "SELECT * FROM mydb.view_upcoming_sessions WHERE start_time >= CURRENT_TIMESTAMP ORDER BY start_time ASC"
        sessions = execute_procedure(query, fetch_data=True)

    if not isinstance(sessions, list):
        sessions = []
    unique_sessions = {}
    for row in sessions:
        f_id = row["film_id"]
        if f_id not in unique_sessions:
            unique_sessions[f_id] = row
    sessions = sorted(unique_sessions.values(), key=lambda x: x["start_time"])
    return render_template("index.html", sessions=sessions)


@app.route("/movie/<int:movie_id>")
def movie_details(movie_id):
    movie = execute_procedure("SELECT * FROM view_public_films WHERE film_id = %s", (movie_id,), fetch_data=True)
    if not movie or isinstance(movie, dict):
        return "Фильм спрятался под диван 🐱", 404
    sessions = execute_procedure("SELECT * FROM get_displays(%s)", (movie_id,), fetch_data=True)
    if not isinstance(sessions, list):
        sessions = []

    poster_filename = f"posters/{movie_id}.jpg"
    if not os.path.exists(os.path.join(app.static_folder, poster_filename)):
        poster_filename = "posters/default.jpg"

    return render_template("movie_details.html", movie=movie[0], sessions=sessions, poster=poster_filename)


@app.route("/seats")
def seats():
    d_id = request.args.get("display_id")
    if not d_id:
        return "Не указан ID сеанса 😿", 400
    d_id = int(d_id)
    session_res = execute_procedure("SELECT * FROM view_upcoming_sessions WHERE display_id = %s", (d_id,), fetch_data=True)
    places_res = get_seats_cached(d_id)
    if not session_res or isinstance(session_res, dict):
        return "Сеанс не найден 😿", 404
    return render_template("seats.html", session_info=session_res[0], places=places_res)


# =========================================================
# Ядро бронирования (Redis SET NX + create_booking_order)
# =========================================================
def create_booking_core(user_id: int, display_id: int, place_ids: list[int], ttl_minutes: int = 15):
    place_ids = sorted(set(int(p) for p in place_ids))
    if not place_ids:
        return 400, {"error": "Не выбраны места"}

    # 1. Быстрая пре-блокировка в Redis (SET NX на 5 сек на время SQL-транзакции)
    locked_keys = []
    try:
        for pid in place_ids:
            lock_key = f"seat_lock:{display_id}:{pid}"
            if not redis_client.set(lock_key, str(user_id), nx=True, ex=5):
                for lk in locked_keys:
                    redis_client.delete(lk)
                return 409, {"error": f"Место {pid} прямо сейчас бронируется другим пользователем (Redis SET NX)"}
            locked_keys.append(lock_key)
    except redis.RedisError as e:
        print(f"Redis lock warning: {e}")

    # 2. Долговечная фиксация брони в PostgreSQL (под защитой частичного индекса 23505)
    conn = None
    try:
        conn = get_db_connection()
        cur = conn.cursor()
        cur.execute("SET search_path TO mydb, public")
        cur.execute(
            "CALL mydb.create_booking_order(%s, %s, %s::int[], %s, %s::int, %s::numeric)",
            (user_id, display_id, place_ids, ttl_minutes, None, 0),
        )
        row = cur.fetchone()
        conn.commit()
        cur.close()
        invalidate_seats_cache(display_id)
        return 201, {"order_id": row[0], "total_amount": float(row[1])}
    except psycopg2.errors.UniqueViolation:
        if conn:
            conn.rollback()
        return 409, {"error": "Одно из выбранных мест уже забронировано или куплено (23505)"}
    except Exception as e:
        if conn:
            conn.rollback()
        return 400, {"error": str(e)}
    finally:
        if conn:
            conn.close()
        for lk in locked_keys:
            try:
                redis_client.delete(lk)
            except Exception:
                pass


# =========================================================
# Ядро двухстадийной оплаты (Hold -> проверка TTL -> Capture / Void)
# =========================================================
def pay_order_core(
    user_id: int,
    order_id: int,
    account_id: str = "card_ok",
    idempotency_key: str | None = None,
    simulate_delay_ms: int = 0,
):
    idem_key = idempotency_key or str(uuid.uuid4())
    conn = None
    try:
        conn = get_db_connection()
        cur = conn.cursor(cursor_factory=extras.RealDictCursor)
        cur.execute("SET search_path TO mydb, public")

        # Проверяем существование заказа и срок брони
        cur.execute(
            """
            SELECT o.order_id, o.fk_user_order, o.status, o.total_amount, o.expires_at,
                   (o.expires_at > CURRENT_TIMESTAMP) AS is_alive,
                   MIN(t.fk_display_ticket) AS display_id
            FROM mydb.orders o
            LEFT JOIN mydb.tickets t ON t.fk_order_intent = o.order_id
            WHERE o.order_id = %s AND o.fk_user_order = %s
            GROUP BY o.order_id
            """,
            (order_id, user_id),
        )
        order = cur.fetchone()
        if not order:
            return 404, {"error": "Заказ не найден"}
        if order["status"] != "pending":
            return 409, {"error": f"Заказ уже находится в статусе '{order['status']}'"}
        if not order["is_alive"]:
            cur.execute("CALL mydb.expire_pending_orders()")
            conn.commit()
            if order["display_id"]:
                invalidate_seats_cache(order["display_id"])
            return 409, {"error": "Время бронирования заказа истекло"}

        # Если с таким же idempotency_key уже была попытка в БД мерчанта — возвращаем информацию
        cur.execute("SELECT * FROM mydb.payments WHERE idempotency_key = %s", (idem_key,))
        existing_pay = cur.fetchone()
        if existing_pay:
            if existing_pay["status"] == "captured":
                return 200, {
                    "status": "paid",
                    "order_id": order_id,
                    "external_payment_id": existing_pay["external_payment_id"],
                    "note": "Idempotent replay from merchant journal",
                }
            return 409, {"error": f"Платеж с этим ключом уже в статусе '{existing_pay['status']}'"}

        # Вставляем pending-попытку (второй частичный индекс idx_unique_active_payment_per_order защитит от 2 вкладок!)
        cur.execute(
            """
            INSERT INTO mydb.payments (fk_order_payment, amount, currency, status, idempotency_key)
            VALUES (%s, %s, 'BYN', 'pending', %s)
            RETURNING payment_id
            """,
            (order_id, order["total_amount"], idem_key),
        )
        payment_id = cur.fetchone()["payment_id"]
        conn.commit()
    except psycopg2.errors.UniqueViolation:
        if conn:
            conn.rollback()
        return 409, {"error": "По этому заказу уже выполняется или завершена активная оплата"}
    except Exception as e:
        if conn:
            conn.rollback()
        return 500, {"error": str(e)}
    finally:
        if conn:
            conn.close()

    # --- СТАДИЯ 1: HOLD в C#-шлюзе ---
    try:
        hold_code, hold_body, hold_cache = call_gateway(
            "POST",
            "/api/payments/hold",
            f"hold-{idem_key}",
            payload={
                "orderId": order_id,
                "accountId": account_id,
                "amount": float(order["total_amount"]),
                "currency": "BYN",
                "simulateDelayMs": int(simulate_delay_ms),
            },
        )
    except requests.RequestException as e:
        execute_procedure("UPDATE mydb.payments SET status = 'failed' WHERE payment_id = %s", (payment_id,))
        return 503, {"error": f"Платежный шлюз недоступен: {e}"}

    if hold_code != 200:
        execute_procedure(
            "UPDATE mydb.payments SET status = 'failed', external_payment_id = %s WHERE payment_id = %s",
            (hold_body.get("externalPaymentId"), payment_id),
        )
        return hold_code, {"error": hold_body.get("message") or hold_body.get("error", "Ошибка холдирования"), "gateway": hold_body}

    ext_id = hold_body["externalPaymentId"]
    execute_procedure(
        "UPDATE mydb.payments SET status = 'authorized', external_payment_id = %s WHERE payment_id = %s",
        (ext_id, payment_id),
    )

    # --- ПРОВЕРКА АКТУАЛЬНОСТИ БРОНИ ПОСЛЕ HOLD (пока могла идти задержка 3DS) ---
    conn = None
    try:
        conn = get_db_connection()
        cur = conn.cursor(cursor_factory=extras.RealDictCursor)
        cur.execute("SET search_path TO mydb, public")
        cur.execute(
            "SELECT status, (expires_at > CURRENT_TIMESTAMP) AS is_alive FROM mydb.orders WHERE order_id = %s FOR UPDATE",
            (order_id,),
        )
        fresh = cur.fetchone()
        still_valid = fresh and fresh["status"] == "pending" and fresh["is_alive"]

        if not still_valid:
            # Бронь протухла во время оплаты -> КОМПЕНСАЦИЯ (VOID в шлюзе)
            conn.rollback()
            cur.close()
            conn.close()
            conn = None

            void_code, void_body, _ = call_gateway(
                "POST", "/api/payments/void", f"void-{idem_key}", payload={"externalPaymentId": ext_id}
            )
            execute_procedure("CALL mydb.expire_pending_orders()")
            execute_procedure("UPDATE mydb.payments SET status = 'refunded' WHERE payment_id = %s", (payment_id,))
            if order["display_id"]:
                invalidate_seats_cache(order["display_id"])
            return 409, {
                "error": "Срок бронирования истек во время подтверждения оплаты. Средства разблокированы (Void).",
                "void_status": void_code,
                "gateway": void_body,
            }

        # --- СТАДИЯ 2: CAPTURE в C#-шлюзе ---
        cap_code, cap_body, cap_cache = call_gateway(
            "POST", "/api/payments/capture", f"cap-{idem_key}", payload={"externalPaymentId": ext_id}
        )
        if cap_code != 200:
            conn.rollback()
            # Откатываем холд компенсацией
            call_gateway("POST", "/api/payments/void", f"void-{idem_key}", payload={"externalPaymentId": ext_id})
            execute_procedure("UPDATE mydb.payments SET status = 'failed' WHERE payment_id = %s", (payment_id,))
            return cap_code, {"error": "Не удалось списать средства (Capture)", "gateway": cap_body}

        # Финальная фиксация в БД мерчанта (триггер trg_increment_tickets сработает здесь на статус 'paid'!)
        cur.execute("UPDATE mydb.payments SET status = 'captured' WHERE payment_id = %s", (payment_id,))
        cur.execute("UPDATE mydb.orders SET status = 'paid' WHERE order_id = %s", (order_id,))
        cur.execute(
            """
            UPDATE mydb.tickets
            SET status = 'paid',
                buy_time = CURRENT_TIMESTAMP,
                qr = MD5(fk_display_ticket::TEXT || fk_place_ticket::TEXT || ticket_id::TEXT || CURRENT_TIMESTAMP::TEXT)
            WHERE fk_order_intent = %s AND status = 'held'
            """,
            (order_id,),
        )
        conn.commit()
        if order["display_id"]:
            invalidate_seats_cache(order["display_id"])
        return 200, {
            "status": "paid",
            "order_id": order_id,
            "external_payment_id": ext_id,
            "hold_cache": hold_cache,
            "capture_cache": cap_cache,
        }
    except Exception as e:
        if conn:
            conn.rollback()
        # Компенсационный возврат, если сбой произошел при записи после Capture
        try:
            call_gateway("POST", "/api/payments/refund", f"comp-ref-{idem_key}", payload={"externalPaymentId": ext_id})
        except Exception:
            pass
        return 500, {"error": f"Ошибка фиксации после оплаты: {e}"}
    finally:
        if conn:
            conn.close()


# =========================================================
# HTML-маршруты заказов и оплаты (для браузера)
# =========================================================
@app.route("/buy_ticket", methods=["POST"])
def buy():
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    display_id = int(request.form.get("display_id"))
    raw_places = request.form.getlist("place_ids") or [request.form.get("place_id")]
    place_ids = [int(p) for p in raw_places if p]
    ttl = int(request.form.get("ttl_minutes", 15))

    code, data = create_booking_core(user_id, display_id, place_ids, ttl_minutes=ttl)
    if code != 201:
        flash(data["error"], "danger")
        return redirect(url_for("seats", display_id=display_id))

    return redirect(url_for("order_pay_page", order_id=data["order_id"]))


@app.route("/order/<int:order_id>")
def order_pay_page(order_id):
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    orders = execute_procedure(
        """
        SELECT o.*, EXTRACT(EPOCH FROM (o.expires_at - CURRENT_TIMESTAMP))::INT AS seconds_left,
               f.title AS film_title, d.start_time, h.hall_name
        FROM mydb.orders o
        JOIN mydb.tickets t ON t.fk_order_intent = o.order_id
        JOIN mydb.displays d ON d.display_id = t.fk_display_ticket
        JOIN mydb.films f ON f.film_id = d.fk_film_display
        JOIN mydb.halls h ON h.hall_id = d.fk_hall_display
        WHERE o.order_id = %s AND o.fk_user_order = %s
        LIMIT 1
        """,
        (order_id, user_id),
        fetch_data=True,
    )
    if not orders or isinstance(orders, dict):
        return "Заказ не найден", 404

    tickets = execute_procedure(
        """
        SELECT t.ticket_id, t.price, t.status, p.row_num, p.place_num, p.seat_type
        FROM mydb.tickets t
        JOIN mydb.places p ON p.place_id = t.fk_place_ticket
        WHERE t.fk_order_intent = %s
        ORDER BY p.row_num, p.place_num
        """,
        (order_id,),
        fetch_data=True,
    )
    return render_template("order_pay.html", order=orders[0], tickets=tickets)


@app.route("/order/<int:order_id>/pay", methods=["POST"])
def order_pay_submit(order_id):
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    account_id = request.form.get("account_id", "card_ok")
    delay_ms = int(request.form.get("simulate_delay_ms", 0) or 0)
    code, data = pay_order_core(user_id, order_id, account_id=account_id, simulate_delay_ms=delay_ms)

    if code == 200:
        flash("Оплата прошла успешно! Билеты оформлены.", "success")
        return redirect(url_for("my_tickets"))

    flash(f"Оплата не завершена ({code}): {data.get('error')}", "danger")
    return redirect(url_for("order_pay_page", order_id=order_id))


@app.route("/order/<int:order_id>/cancel", methods=["POST"])
def order_cancel_submit(order_id):
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    info = execute_procedure(
        """
        SELECT o.status, MIN(t.fk_display_ticket) AS display_id
        FROM mydb.orders o
        LEFT JOIN mydb.tickets t ON t.fk_order_intent = o.order_id
        WHERE o.order_id = %s AND o.fk_user_order = %s
        GROUP BY o.order_id
        """,
        (order_id, user_id),
        fetch_data=True,
    )
    if not info:
        return "Заказ не найден", 404

    if info[0].get("status") != "pending":
        flash("Отменить можно только неоплаченную бронь! Для оплаченных билетов используйте возврат.", "warning")
        return redirect(url_for("my_tickets"))

    res = execute_procedure("CALL mydb.cancel_order(%s)", (order_id,))
    if info[0].get("display_id"):
        invalidate_seats_cache(info[0]["display_id"])
    flash("Бронь отменена." if "error" not in res else res["error"], "info")
    return redirect(url_for("my_tickets"))


@app.route("/order/<int:order_id>/refund", methods=["POST"])
def order_refund_submit(order_id):
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    pay = execute_procedure(
        """
        SELECT p.payment_id, p.external_payment_id, MIN(t.fk_display_ticket) AS display_id
        FROM mydb.payments p
        JOIN mydb.orders o ON o.order_id = p.fk_order_payment
        LEFT JOIN mydb.tickets t ON t.fk_order_intent = o.order_id
        WHERE o.order_id = %s AND o.fk_user_order = %s AND o.status = 'paid' AND p.status = 'captured'
        GROUP BY p.payment_id
        """,
        (order_id, user_id),
        fetch_data=True,
    )
    if not pay:
        flash("Не найден оплаченный платеж для возврата", "danger")
        return redirect(url_for("my_tickets"))

    p = pay[0]
    ref_code, ref_body, _ = call_gateway(
        "POST",
        "/api/payments/refund",
        f"ref-{p['payment_id']}",
        payload={"externalPaymentId": p["external_payment_id"]},
    )
    if ref_code != 200:
        flash(f"Ошибка возврата в шлюзе: {ref_body}", "danger")
        return redirect(url_for("my_tickets"))

    execute_procedure("CALL mydb.cancel_order(%s)", (order_id,))
    execute_procedure("UPDATE mydb.payments SET status = 'refunded' WHERE payment_id = %s", (p["payment_id"],))
    if p.get("display_id"):
        invalidate_seats_cache(p["display_id"])
    flash("Возврат средств выполнен, билеты аннулированы.", "success")
    return redirect(url_for("my_tickets"))


@app.route("/my_tickets")
def my_tickets():
    user_id = session.get("user_id")
    if not user_id:
        return redirect(url_for("login"))

    tickets = execute_procedure(
        """
        SELECT t.ticket_id, t.qr AS qr_code, t.buy_time, t.fk_order_intent AS order_id,
               f.title AS film_title, h.hall_name, d.start_time, p.row_num, p.place_num, p.seat_type
        FROM mydb.tickets t
        JOIN mydb.displays d ON t.fk_display_ticket = d.display_id
        JOIN mydb.films f ON d.fk_film_display = f.film_id
        JOIN mydb.places p ON t.fk_place_ticket = p.place_id
        JOIN mydb.halls h ON d.fk_hall_display = h.hall_id
        WHERE t.fk_user_ticket = %s AND t.status = 'paid'
        ORDER BY d.start_time DESC, t.buy_time DESC
        """,
        (user_id,),
        fetch_data=True,
    )
    pending_orders = execute_procedure(
        """
        SELECT o.order_id, o.total_amount, o.expires_at, f.title AS film_title, d.start_time
        FROM mydb.orders o
        JOIN mydb.tickets t ON t.fk_order_intent = o.order_id
        JOIN mydb.displays d ON d.display_id = t.fk_display_ticket
        JOIN mydb.films f ON f.film_id = d.fk_film_display
        WHERE o.fk_user_order = %s AND o.status = 'pending' AND o.expires_at > CURRENT_TIMESTAMP
        GROUP BY o.order_id, f.title, d.start_time
        ORDER BY o.created_at DESC
        """,
        (user_id,),
        fetch_data=True,
    )
    return render_template(
        "tickets.html",
        tickets=tickets if isinstance(tickets, list) else [],
        pending_orders=pending_orders if isinstance(pending_orders, list) else [],
    )


# =========================================================
# REST API для автотестов (гонка потоков, дубли, TTL)
# =========================================================
@app.route("/api/orders", methods=["POST"])
def api_create_order():
    body = request.get_json(silent=True) or {}
    user_id = session.get("user_id") or body.get("user_id")
    if not user_id:
        return jsonify({"error": "user_id is required"}), 401
    code, data = create_booking_core(
        int(user_id),
        int(body["display_id"]),
        body["place_ids"],
        ttl_minutes=int(body.get("ttl_minutes", 15)),
    )
    return jsonify(data), code


@app.route("/api/orders/<int:order_id>/pay", methods=["POST"])
def api_pay_order(order_id):
    body = request.get_json(silent=True) or {}
    user_id = session.get("user_id") or body.get("user_id")
    if not user_id:
        return jsonify({"error": "user_id is required"}), 401
    idem = request.headers.get("Idempotency-Key") or body.get("idempotency_key")
    code, data = pay_order_core(
        int(user_id),
        order_id,
        account_id=body.get("account_id", "card_ok"),
        idempotency_key=idem,
        simulate_delay_ms=int(body.get("simulate_delay_ms", 0)),
    )
    return jsonify(data), code


# =========================================================
# Авторизация (с проверкой status = 'active')
# =========================================================
@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        email = request.form.get("email")
        password = request.form.get("password")

        query = "SELECT * FROM mydb.users WHERE email = %s AND password_hash = MD5(%s) AND status = 'active'"
        user = execute_procedure(query, (email, password), fetch_data=True)

        if isinstance(user, list) and user:
            session["user_id"] = user[0]["user_id"]
            session["user_name"] = user[0]["first_name_user"]
            session["user_type"] = user[0]["user_type"]
            return redirect(url_for("home"))

        return "Ошибка: неверный логин, пароль или аккаунт заблокирован", 401

    return render_template("login.html")


@app.route("/register", methods=["GET", "POST"])
def register():
    if request.method == "POST":
        first_name = request.form.get("first_name")
        last_name = request.form.get("last_name")
        email = request.form.get("email")
        password = request.form.get("password")

        query = "CALL register_user(%s, %s, %s, %s, %s)"
        res = execute_procedure(query, (email, password, last_name, first_name, "customer"))

        if "error" in res:
            return f"Ошибка регистрации: {res['error']}", 400

        return redirect(url_for("login"))

    return render_template("register.html")


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("home"))


# =========================================================
# Фоновый воркер: раз в 60 сек чистит просроченные брони
# =========================================================
def start_expiration_worker():
    def worker_loop():
        while True:
            time.sleep(60)
            res = execute_procedure("CALL mydb.expire_pending_orders()")
            if "error" in res:
                print(f"[WORKER ERROR] {res['error']}")
            else:
                try:
                    for key in redis_client.scan_iter("seats_cache:*"):
                        redis_client.delete(key)
                except Exception:
                    pass

    t = threading.Thread(target=worker_loop, daemon=True)
    t.start()


if __name__ == "__main__":
    if not app.debug or os.environ.get("WERKZEUG_RUN_MAIN") == "true":
        start_expiration_worker()
    app.run(host="0.0.0.0", port=5001, debug=True)