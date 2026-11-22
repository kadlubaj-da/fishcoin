from flask import session, redirect, url_for, flash, request
from flask_admin.contrib.sqla import ModelView
from flask_admin import Admin, BaseView, expose, AdminIndexView
from models import db, Film, Hall, User, Display, Ticket, Place


class FilmManagementView(BaseView):
    def is_accessible(self):
        return session.get('user_type') in ['admin', 'cashier']

    @expose('/')
    def index(self):
        return self.render('admin/create_movie.html')

    @expose('/submit', methods=['POST'])
    def create_movie_submit(self):
        from app import execute_procedure
        title = request.form.get('title')
        rating = request.form.get('rating')
        duration = request.form.get('duration')
        description = request.form.get('description')
        limit = request.form.get('limit')

        dir_f = request.form.get('dir_first')
        dir_l = request.form.get('dir_last')
        dir_b = request.form.get('dir_birth')

        genres_raw = request.form.get('genres', '')
        genres = [g.strip() for g in genres_raw.split(',')] if genres_raw else []

        actors_raw = request.form.get('actors', '')
        actors = [a.strip() for a in actors_raw.split(';')] if actors_raw else []

        query = "CALL create_new_film(%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
        params = (title, rating, duration, description, limit, dir_f, dir_l, dir_b, genres, actors)

        res = execute_procedure(query, params)

        if isinstance(res, dict) and "error" in res:
            flash(f"Ошибка базы: {res['error']}", 'error')
        else:
            flash(f"Фильм '{title}' успешно добавлен во все таблицы!", 'success')

        return redirect(url_for('.index'))

class MyAdminIndexView(AdminIndexView):
    @expose('/')
    def index(self):
        from app import execute_procedure
        stats = execute_procedure("""
            SELECT 
                (SELECT COUNT(*) FROM mydb.films) as total_films,
                (SELECT COUNT(*) FROM mydb.users) as total_users,
                (SELECT COUNT(*) FROM mydb.tickets) as total_tickets
        """, fetch_data=True)

        current_stats = stats[0] if stats else {'total_films': 0, 'total_users': 0, 'total_tickets': 0}
        return self.render('admin/my_index.html', stats=current_stats)

class ReportsView(BaseView):
    def is_accessible(self):
        return session.get('user_type') == 'admin'

    @expose('/')
    def index(self):
        from app import execute_procedure

        reports = execute_procedure("SELECT * FROM get_sales_report()", fetch_data=True)
        if isinstance(reports, dict) and "error" in reports:
            flash(f"Не удалось загрузить отчет: {reports['error']}", 'error')
            reports = []
        return self.render('admin/reports.html', reports=reports)


class SecureModelView(ModelView):
    def is_accessible(self):
        return session.get('user_type') in ['admin', 'cashier']

    def inaccessible_callback(self, name, **kwargs):
        flash("Доступ только для персонала! 🐾")
        return redirect(url_for('login'))


class DisplayView(SecureModelView):
    can_create = True
    column_list = ['display_id', 'film', 'hall', 'start_time', 'display_time', 'base_price']
    form_columns = ['film', 'hall', 'start_time', 'display_time', 'base_price', 'sold_tickets_count']

    form_args = {
        'sold_tickets_count': {'default': 0},
        'display_time': {'default': 120}
    }

class MovieView(SecureModelView):
    column_list = ['film_id', 'title', 'duration', 'age_limit', 'rating']
    column_searchable_list = ['title', 'description']
    column_filters = ['age_limit', 'rating', 'duration']
    can_create = False


class TicketView(SecureModelView):
    column_list = ['ticket_id', 'display', 'user', 'seat_number', 'purchase_time']
    column_labels = {'display': 'Сеанс', 'user': 'Клиент', 'seat_number': 'Место', 'purchase_time': 'Куплен'}
    can_create = True


class FilmView(SecureModelView):
    column_list = ['film_id', 'title', 'duration', 'age_limit', 'rating']
    can_create = False
    can_delete = True

    def delete_model(self, model):
        try:
            from sqlalchemy import text
            db.session.execute(text("DELETE FROM mydb.genre_has_film WHERE film_film_id = :id"), {'id': model.film_id})
            db.session.execute(text("DELETE FROM mydb.film_has_actors WHERE film_film_id = :id"), {'id': model.film_id})
            db.session.execute(text("DELETE FROM mydb.directors_has_film WHERE film_film_id = :id"),
                               {'id': model.film_id})
            db.session.execute(text("DELETE FROM mydb.displays WHERE fk_film_display = :id"), {'id': model.film_id})

            db.session.delete(model)
            db.session.commit()
            return True
        except Exception as e:
            db.session.rollback()
            flash(f"Ошибка: {str(e)}", 'error')
            return False

class TicketView(SecureModelView):
    column_list = ['ticket_id', 'display', 'user', 'place']
    can_create = True

class AdminOnlyView(SecureModelView):
    def is_accessible(self):
        return session.get('user_type') == 'admin'

class UserView(SecureModelView):
    def is_accessible(self):
        return session.get('user_type') == 'admin'

    can_create = True
    column_list = ['user_id', 'email', 'user_type']
    column_filters = ['user_type']
    form_columns = ['email', 'password_hash', 'user_type']


def setup_admin(app):
    app.config['FLASK_ADMIN_SWATCH'] = 'darkly'
    admin = Admin(app, name='КИНО-КОТИКИ: АДМИН', template_mode='bootstrap4', index_view=MyAdminIndexView())

    admin.add_view(FilmView(Film, db.session, name="Фильмы"))
    admin.add_view(FilmManagementView(name='Добавить шедевр', endpoint='movie_add'))
    admin.add_view(ReportsView(name='Отчеты по продажам', endpoint='reports'))
    admin.add_view(AdminOnlyView(Hall, db.session, name="Залы"))
    admin.add_view(TicketView(Ticket, db.session, name="Билеты"))
    admin.add_view(UserView(User, db.session, name="Пользователи"))
    admin.add_view(DisplayView(Display, db.session, name="Расписание (Сеансы)"))
    return admin