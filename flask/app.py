from flask import Flask, render_template, request, session, redirect, url_for, flash
import psycopg2, os
from psycopg2 import extras
from db_config import DB_CONFIG
from models import db
from admin_module import setup_admin


app = Flask(__name__)
app.secret_key = 'super_secret_key_for_session'

app.config['SQLALCHEMY_DATABASE_URI'] = f"postgresql://{DB_CONFIG['user']}:{DB_CONFIG['password']}@{DB_CONFIG['host']}:{DB_CONFIG['port']}/{DB_CONFIG['dbname']}"
app.config['SQLALCHEMY_TRACK_MODIFICATIONS'] = False

db.init_app(app)
setup_admin(app)

@app.before_request
def security_gate():
    if request.path.startswith('/admin'):
        if session.get('user_type') != 'admin':
            flash("У вас нет прав доступа в этот раздел! Брысь отсюда! 🐾🛑", "danger")
            return redirect(url_for('home'))

def execute_procedure(sql_query, params=None, fetch_data=False):
    conn = None
    result = None
    try:
        conn = psycopg2.connect(**DB_CONFIG)
        cursor_factory = extras.RealDictCursor if fetch_data else None
        cur = conn.cursor(cursor_factory=cursor_factory)
        cur.execute("SET search_path TO mydb, public")
        cur.execute(sql_query, params)
        if fetch_data:
            result = cur.fetchall()
        conn.commit()
        cur.close()
    except Exception as e:
        print(f"Ошибка: {e}")
        if conn: conn.rollback()
        result = {"error": str(e)}
    finally:
        if conn: conn.close()
    return result if fetch_data else {"success": True}


@app.route('/')
def home():
    search_query = request.args.get('search', '').strip()
    search_type = request.args.get('type', 'title')

    if search_query:
        search_functions = {
            'title': 'search_by_title',
            'description': 'search_by_description',
            'genre': 'search_by_genre'
        }

        func_name = search_functions.get(search_type, 'search_by_title')
        query = f"SELECT * FROM {func_name}(%s) WHERE start_time >= CURRENT_TIMESTAMP ORDER BY start_time ASC"
        sessions = execute_procedure(query, (search_query,), fetch_data=True)
    else:
        query = "SELECT * FROM mydb.view_upcoming_sessions WHERE start_time >= CURRENT_TIMESTAMP ORDER BY start_time ASC"
        sessions = execute_procedure(query, fetch_data=True)

    if isinstance(sessions, dict) and "error" in sessions:
        print(f"Ошибка БД: {sessions['error']}")
        sessions = []

    if not isinstance(sessions, list):
        sessions = []
    unique_sessions = {}
    for row in sessions:
        f_id = row['film_id']
        if f_id not in unique_sessions:
            unique_sessions[f_id] = row
    sessions = sorted(unique_sessions.values(), key=lambda x: x['start_time'])
    return render_template('index.html', sessions=sessions)



@app.route('/movie/<int:movie_id>')
def movie_details(movie_id):
    movie = execute_procedure("SELECT * FROM view_public_films WHERE film_id = %s", (movie_id,), fetch_data=True)
    if not movie or isinstance(movie, str):
        return "Фильм спрятался под диван 🐱", 404
    sessions = execute_procedure("SELECT * FROM get_displays(%s)", (movie_id,), fetch_data=True)
    if isinstance(sessions, str) or not sessions:
        print(f"Заметка: Сеансов не найдено или ошибка: {sessions}")
        sessions = []

    poster_filename = f"posters/{movie_id}.jpg"
    if not os.path.exists(os.path.join(app.static_folder, poster_filename)):
        poster_filename = "posters/default.jpg"

    return render_template('movie_details.html', movie=movie[0], sessions=sessions, poster=poster_filename)

@app.route('/seats')
def seats():
    d_id = request.args.get('display_id')
    if not d_id:
        return "Не указан ID сеанса 😿", 400
    try:
        d_id = int(d_id)
        session_res = execute_procedure("SELECT * FROM view_upcoming_sessions WHERE display_id = %s",
            (d_id,), fetch_data=True)
        places_res = execute_procedure(
            "SELECT * FROM get_availabel_places(%s)", (d_id,), fetch_data=True)
        if not session_res:
            return "Сеанс не найден 😿", 404
        return render_template('seats.html',session_info=session_res[0],places=places_res)

    except Exception as e:
        return f"Произошла ошибка: {e}", 500



@app.route('/buy_ticket', methods=['POST'])
def buy():
    user_id = session.get('user_id')
    if not user_id:
        return redirect(url_for('login'))

    display_id = request.form.get('display_id')
    place_id = request.form.get('place_id')

    result = execute_procedure(
        "CALL buy_ticket(%s, %s, %s)",
        (user_id, display_id, place_id), fetch_data=False)

    if isinstance(result, dict) and "error" in result:
        return f"Ошибка: {result['error']}", 400

    return redirect(url_for('my_tickets'))

@app.route('/my_tickets')
def my_tickets():
    user_id = session.get('user_id')
    if not user_id:
        return redirect(url_for('login'))

    tickets = execute_procedure("SELECT * FROM get_user_tickets(%s)", (user_id,), fetch_data=True)
    if isinstance(tickets, dict) and "error" in tickets:
        tickets = []

    return render_template('tickets.html', tickets=tickets)

@app.route('/login', methods=['GET', 'POST'])
def login():
    if request.method == 'POST':
        email = request.form.get('email')
        password = request.form.get('password')

        query = "SELECT * FROM mydb.users WHERE email = %s AND password_hash = MD5(%s)"
        user = execute_procedure(query, (email, password), fetch_data=True)

        if user:
            session['user_id'] = user[0]['user_id']
            session['user_name'] = user[0]['first_name_user']
            session['user_type'] = user[0]['user_type']
            return redirect(url_for('home'))

        return "Ошибка: неверный логин или пароль"

    return render_template('login.html')

@app.route('/register', methods=['GET', 'POST'])
def register():
    if request.method == 'POST':
        first_name = request.form.get('first_name')
        last_name = request.form.get('last_name')
        email = request.form.get('email')
        password = request.form.get('password')

        query = "CALL register_user(%s, %s, %s, %s, %s)"
        res = execute_procedure(query, (email, password, last_name, first_name, 'customer'))

        if "error" in res:
            return f"Ошибка регистрации: {res['error']}"

        return redirect(url_for('login'))

    return render_template('register.html')

@app.route('/logout')
def logout():
    session.clear()
    return redirect(url_for('home'))


if __name__ == '__main__':
    app.run(debug=True)