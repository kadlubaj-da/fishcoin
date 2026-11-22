from flask_sqlalchemy import SQLAlchemy

db = SQLAlchemy()

class Film(db.Model):
    __tablename__ = 'films'
    __table_args__ = {"schema": "mydb"}
    film_id = db.Column(db.Integer, primary_key=True)
    title = db.Column(db.String(255))
    rating = db.Column(db.Numeric(3, 1))
    description = db.Column(db.Text)
    duration = db.Column(db.Integer)
    age_limit = db.Column(db.String(10))

    def __str__(self):
        return self.title

    def __repr__(self):
        return f"{self.title}"

class Hall(db.Model):
    __tablename__ = 'halls'
    __table_args__ = {"schema": "mydb"}
    hall_id = db.Column(db.Integer, primary_key=True)
    hall_name = db.Column(db.String(100))
    capacity = db.Column(db.Integer)

    def __repr__(self):
        return f"{self.hall_name}"

class Place(db.Model):
    __tablename__ = 'places'
    __table_args__ = {"schema": "mydb"}
    place_id = db.Column(db.Integer, primary_key=True)
    row_num = db.Column(db.Integer, nullable=False)
    place_num = db.Column(db.Integer, nullable=False)
    seat_type = db.Column(db.String(10), nullable=False)
    fk_hall_place = db.Column(db.Integer, db.ForeignKey('mydb.halls.hall_id'), nullable=False)

    hall = db.relationship('Hall', backref='places')

    def __repr__(self):
        return f"Ряд {self.row_num}, Место {self.place_num} ({self.seat_type})"

class User(db.Model):
    __tablename__ = 'users'
    __table_args__ = {"schema": "mydb"}
    user_id = db.Column(db.Integer, primary_key=True)
    email = db.Column(db.String(255), unique=True)
    password_hash = db.Column(db.String(255))
    user_type = db.Column(db.String(50))


class Display(db.Model):
    __tablename__ = 'displays'
    __table_args__ = {"schema": "mydb"}

    display_id = db.Column(db.Integer, primary_key=True)
    fk_film_display = db.Column(db.Integer, db.ForeignKey('mydb.films.film_id'), nullable=False)
    fk_hall_display = db.Column(db.Integer, db.ForeignKey('mydb.halls.hall_id'), nullable=False)
    display_time = db.Column(db.Integer, nullable=False)
    start_time = db.Column(db.DateTime, nullable=False)
    base_price = db.Column(db.Numeric(10, 2), nullable=False)
    sold_tickets_count = db.Column(db.Integer, default=0)

    film = db.relationship('Film', backref='displays_rel')
    hall = db.relationship('Hall', backref='displays_rel')

    def __repr__(self):
        try:
            film_title = self.film.title if self.film else f"ID:{self.fk_film_display}"
            time_str = self.start_time.strftime('%d.%m %H:%M') if self.start_time else "No time"
            return f"Сеанс {film_title} | {time_str}"
        except:
            return f"Display ID: {self.display_id}"

class Ticket(db.Model):
    __tablename__ = 'tickets'
    __table_args__ = {"schema": "mydb"}

    ticket_id = db.Column(db.Integer, primary_key=True)
    fk_display_ticket = db.Column(db.Integer, db.ForeignKey('mydb.displays.display_id'))
    fk_user_ticket = db.Column(db.Integer, db.ForeignKey('mydb.users.user_id'))
    fk_place_ticket = db.Column(db.Integer, db.ForeignKey('mydb.places.place_id')) # Связь с местом

    place = db.relationship('Place', backref='tickets')
    display = db.relationship('Display', backref='tickets')