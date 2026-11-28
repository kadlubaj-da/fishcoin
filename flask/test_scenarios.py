import time
import uuid
from concurrent.futures import ThreadPoolExecutor

import psycopg2
import requests

from db_config import DB_CONFIG, GATEWAY_API_KEY, GATEWAY_URL

FLASK_URL = "http://localhost:5001"


def get_test_context(need_seats=4):
    conn = psycopg2.connect(**DB_CONFIG)
    cur = conn.cursor()
    cur.execute("SET search_path TO mydb")

    cur.execute("SELECT user_id FROM users WHERE status = 'active' ORDER BY user_id LIMIT 2")
    users = [r[0] for r in cur.fetchall()]
    if not users:
        raise RuntimeError("В таблице mydb.users нет активных пользователей!")

    cur.execute(
        "SELECT display_id FROM displays WHERE start_time > CURRENT_TIMESTAMP ORDER BY start_time LIMIT 1"
    )
    row = cur.fetchone()
    if not row:
        raise RuntimeError("Нет будущих сеансов в mydb.displays!")
    display_id = row[0]

    cur.execute(
        "SELECT place_id FROM get_availabel_places(%s) WHERE is_available = TRUE LIMIT %s",
        (display_id, need_seats),
    )
    places = [r[0] for r in cur.fetchall()]
    conn.close()

    if len(places) < need_seats:
        raise RuntimeError(f"Мало свободных мест: нужно {need_seats}, найдено {len(places)}")
    return users, display_id, places


def get_card_ok_state():
    r = requests.get(
        f"{GATEWAY_URL}/api/accounts",
        headers={"X-API-Key": GATEWAY_API_KEY},
        timeout=5,
    )
    accounts = r.json()
    if not isinstance(accounts, list):
        return accounts
    for acc in accounts:
        if acc["accountId"] == "card_ok":
            return acc
    return None


def scenario_1_normal_flow(user_id, display_id, place_id):
    print("\n=== СЦЕНАРИЙ 1: Штатная двухстадийная покупка (Бронь -> Hold -> Capture) ===")
    t0 = time.perf_counter()
    r1 = requests.post(
        f"{FLASK_URL}/api/orders",
        json={"user_id": user_id, "display_id": display_id, "place_ids": [place_id]},
    )

    order_id = r1.json()["order_id"]
    r2 = requests.post(
        f"{FLASK_URL}/api/orders/{order_id}/pay",
        json={"user_id": user_id, "account_id": "card_ok"},
    )
    ms = round((time.perf_counter() - t0) * 1000, 1)
    print(f"Бронь:  {r1.status_code} {r1.json()}")
    print(f"Оплата: {r2.status_code} {r2.json()} | Время цикла: {ms} мс")


def scenario_2_race_condition(users, display_id, place_id):
    print(f"\n=== СЦЕНАРИЙ 2: Гонка потоков (10 параллельных запросов на место #{place_id}) ===")
    t0 = time.perf_counter()

    def try_book(idx):
        uid = users[idx % len(users)]
        resp = requests.post(
            f"{FLASK_URL}/api/orders",
            json={"user_id": uid, "display_id": display_id, "place_ids": [place_id]},
        )
        return resp.status_code, resp.json()

    with ThreadPoolExecutor(max_workers=10) as pool:
        results = list(pool.map(try_book, range(10)))

    ms = round((time.perf_counter() - t0) * 1000, 1)
    ok = [r for r in results if r[0] == 201]
    conflicts = [r for r in results if r[0] == 409]
    print(f"Успешно (201): {len(ok)} | Отклонено (409 Conflict): {len(conflicts)} | Время: {ms} мс")
    if conflicts:
        print(f"Пример отказа: {conflicts[0]}")


def scenario_3_idempotency(user_id, display_id, place_id):
    print("\n=== СЦЕНАРИЙ 3: Сетевые дубли (Redis IN-PROGRESS 409 + REDIS-HIT + 2 вкладки) ===")
    idem = f"test-idem-{uuid.uuid4()}"
    headers = {"X-API-Key": GATEWAY_API_KEY, "Idempotency-Key": idem}
    payload = {"orderId": 999, "accountId": "card_ok", "amount": 10.0, "currency": "BYN", "simulateDelayMs": 2000}

    def send_hold():
        r = requests.post(f"{GATEWAY_URL}/api/payments/hold", headers=headers, json=payload)
        return r.status_code, r.headers.get("X-Idempotency-Cache"), r.json()

    with ThreadPoolExecutor(max_workers=2) as pool:
        f1 = pool.submit(send_hold)
        time.sleep(0.25)
        f2 = pool.submit(send_hold)
        res1, res2 = f1.result(), f2.result()

    res3 = send_hold()
    print(f"Запрос 1 (первичный):    {res1[0]} | Cache: {res1[1]}")
    print(f"Запрос 2 (параллельный): {res2[0]} | Cache: {res2[1]} -> {res2[2]}")
    print(f"Запрос 3 (ретрай после): {res3[0]} | Cache: {res3[1]}")

    ext_id = res1[2].get("externalPaymentId")
    if ext_id:
        requests.post(
            f"{GATEWAY_URL}/api/payments/void",
            headers={"X-API-Key": GATEWAY_API_KEY, "Idempotency-Key": f"void-{idem}"},
            json={"externalPaymentId": ext_id},
        )

    order_id = requests.post(
        f"{FLASK_URL}/api/orders",
        json={"user_id": user_id, "display_id": display_id, "place_ids": [place_id]},
    ).json()["order_id"]

    def pay_tab(key):
        r = requests.post(
            f"{FLASK_URL}/api/orders/{order_id}/pay",
            headers={"Idempotency-Key": key},
            json={"user_id": user_id, "account_id": "card_ok", "simulate_delay_ms": 1500},
        )
        return r.status_code, r.json()

    with ThreadPoolExecutor(max_workers=2) as pool:
        p1 = pool.submit(pay_tab, str(uuid.uuid4()))
        time.sleep(0.2)
        p2 = pool.submit(pay_tab, str(uuid.uuid4()))
        print(f"Вкладка 1 (разные ключи): {p1.result()}")
        print(f"Вкладка 2 (разные ключи): {p2.result()}")


def scenario_4_ttl_expired_void(user_id, display_id, place_id):
    print("\n=== СЦЕНАРИЙ 4: Истечение TTL брони во время 3DS -> компенсационный Void (~62 сек) ===")
    before = get_card_ok_state()
    r1 = requests.post(
        f"{FLASK_URL}/api/orders",
        json={"user_id": user_id, "display_id": display_id, "place_ids": [place_id], "ttl_minutes": 1},
    )
    order_id = r1.json()["order_id"]
    print(f"Создан заказ #{order_id} (TTL = 1 мин). Баланс card_ok до: {before}")
    print("Ждем 56 сек до конца таймера...")
    time.sleep(56)
    print("Отправляем оплату с задержкой 3DS = 6000 мс (Hold успеет, к Capture бронь протухнет)...")
    t0 = time.perf_counter()
    r2 = requests.post(
        f"{FLASK_URL}/api/orders/{order_id}/pay",
        json={"user_id": user_id, "account_id": "card_ok", "simulate_delay_ms": 6000},
    )
    ms = round((time.perf_counter() - t0) * 1000, 1)
    after = get_card_ok_state()
    print(f"Ответ Flask ({ms} мс): {r2.status_code} {r2.json()}")
    print(f"Баланс card_ok после Void: {after}")


if __name__ == "__main__":
    users, d_id, free = get_test_context(4)
    print(f"Пользователи: {users}, Сеанс #{d_id}, Свободные места: {free}")
    scenario_1_normal_flow(users[0], d_id, free[0])
    scenario_2_race_condition(users, d_id, free[1])
    scenario_3_idempotency(users[0], d_id, free[2])
    scenario_4_ttl_expired_void(users[0], d_id, free[3])
    print("\nВсе 4 сценария завершены!")