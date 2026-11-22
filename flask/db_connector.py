
import psycopg2
from psycopg2 import extras
from db_config import DB_CONFIG


def execute_procedure(sql_query, params=None, fetch_data=False):
    conn = None
    result = None

    try:
        conn = psycopg2.connect(**DB_CONFIG)
        cursor_factory = extras.RealDictCursor if fetch_data else None
        cur = conn.cursor(cursor_factory=cursor_factory)
        cur.execute("SET search_path TO mydb")
        cur.execute(sql_query, params)

        if fetch_data:
            result = cur.fetchall()

        conn.commit()
        cur.close()

    except (Exception, psycopg2.Error) as error:
        print(f"Ошибка БД: {error}")
        if conn:
            conn.rollback()
        result = {"error": str(error)}

    finally:
        if conn:
            conn.close()

    return result if fetch_data else {"success": True} if result is None or "error" not in result else result


def get_schedule():
    query = "SELECT * FROM mydb.get_upcoming_displays()"
    return execute_procedure(query, fetch_data=True)


def buy_ticket_backend(display_id, user_id, place_id):
    query = "CALL buy_ticket(%s, %s, %s)"
    return execute_procedure(query, (display_id, user_id, place_id), fetch_data=False)