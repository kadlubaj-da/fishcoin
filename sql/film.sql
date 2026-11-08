SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

-- -----------------------------------------------------
-- Schema mydb
-- -----------------------------------------------------
DROP SCHEMA IF EXISTS mydb CASCADE;
CREATE SCHEMA mydb;
SET search_path TO mydb;

-- -----------------------------------------------------
-- Table mydb.timestamps
-- -----------------------------------------------------
CREATE TABLE timestamps (
  create_time TIMESTAMP WITHOUT TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  update_time TIMESTAMP WITHOUT TIME ZONE
);

-- -----------------------------------------------------
-- Table mydb.users
-- -----------------------------------------------------
CREATE TABLE users (
  user_id SERIAL PRIMARY KEY,
  email VARCHAR(45) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  last_name_user VARCHAR(45) NOT NULL,
  first_name_user VARCHAR(45) NOT NULL,
  user_type VARCHAR(10) NOT NULL CONSTRAINT check_user_type CHECK (user_type IN ('customer', 'admin', 'guest', 'cashier')),
  created_at TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- -----------------------------------------------------
-- Table mydb.genres
-- -----------------------------------------------------
CREATE TABLE genres (
  genre_id SERIAL PRIMARY KEY,
  genre_name VARCHAR(45) NOT NULL UNIQUE
);

-- -----------------------------------------------------
-- Table mydb.actors
-- -----------------------------------------------------
CREATE TABLE actors (
  actor_id SERIAL PRIMARY KEY,
  last_name_actor VARCHAR(255) NOT NULL,
  first_name_actor VARCHAR(255) NOT NULL,
  birthdate_actor DATE NOT NULL
);

-- -----------------------------------------------------
-- Table mydb.features
-- -----------------------------------------------------
CREATE TABLE features (
  feature_id SERIAL PRIMARY KEY,
  feature_name VARCHAR(255) NOT NULL UNIQUE
);

-- -----------------------------------------------------
-- Table mydb.directors
-- -----------------------------------------------------
CREATE TABLE directors (
  director_id SERIAL PRIMARY KEY,
  last_name_director VARCHAR(255) NOT NULL,
  first_name_director VARCHAR(255) NOT NULL,
  birthdate_director DATE NOT NULL
);

-- -----------------------------------------------------
-- Table mydb.films
-- -----------------------------------------------------
CREATE TABLE films (
  film_id SERIAL PRIMARY KEY,
  title VARCHAR(255) NOT NULL,
  rating NUMERIC(3,1) NOT NULL CONSTRAINT check_rating CHECK (rating >= 0.0 AND rating <= 10.0),
  duration INT NOT NULL CONSTRAINT check_duration CHECK (duration > 0),
  description TEXT NOT NULL,
  age_limit VARCHAR(3) NOT NULL CONSTRAINT check_age_limit CHECK (age_limit IN ('0+', '6+', '12+', '16+', '18+'))
);

-- -----------------------------------------------------
-- Table mydb.halls
-- -----------------------------------------------------
CREATE TABLE halls (
  hall_id SERIAL PRIMARY KEY,
  hall_name VARCHAR(45) NOT NULL,
  capacity INT NOT NULL CONSTRAINT check_capacity CHECK (capacity > 0)
);

-- -----------------------------------------------------
-- Table mydb.displays
-- -----------------------------------------------------
CREATE TABLE displays (
  display_id SERIAL PRIMARY KEY,
  start_time TIMESTAMP WITHOUT TIME ZONE NOT NULL,
  display_time INT NOT NULL,
  base_price NUMERIC(8,2) NOT NULL CONSTRAINT check_base_price CHECK (base_price >= 0),
  fk_film_display INT NOT NULL,
  fk_hall_display INT NOT NULL,
  sold_tickets_count INT NOT NULL DEFAULT 0,

  CONSTRAINT fk_film_display FOREIGN KEY (fk_film_display) REFERENCES films(film_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_hall_display FOREIGN KEY (fk_hall_display) REFERENCES halls(hall_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.places
-- -----------------------------------------------------
CREATE TABLE places (
  place_id SERIAL PRIMARY KEY,
  row_num INT NOT NULL,
  place_num INT NOT NULL,
  seat_type VARCHAR(10) NOT NULL CONSTRAINT check_seat_type CHECK (seat_type IN ('standart', 'vip', 'disabled', 'broken')),
  fk_hall_place INT NOT NULL, 

  CONSTRAINT uk_hall_row_place UNIQUE (fk_hall_place, row_num, place_num),
  CONSTRAINT fk_hall_place FOREIGN KEY (fk_hall_place) REFERENCES halls(hall_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.tickets
-- -----------------------------------------------------
CREATE TABLE tickets (
  ticket_id SERIAL PRIMARY KEY,
  qr VARCHAR(45) NOT NULL,
  fk_display_ticket INT NOT NULL,
  fk_place_ticket INT NOT NULL,
  fk_user_ticket INT NOT NULL,

  CONSTRAINT fk_display_ticket FOREIGN KEY (fk_display_ticket) REFERENCES displays(display_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_place_ticket FOREIGN KEY (fk_place_ticket) REFERENCES places(place_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_user_ticket FOREIGN KEY (fk_user_ticket) REFERENCES users(user_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.points
-- -----------------------------------------------------
CREATE TABLE points (
point_id SERIAL PRIMARY KEY,
point_count INT NOT NULL CONSTRAINT check_point_count CHECK (point_count >= 0), 
fk_user_point INT NOT NULL UNIQUE,

CONSTRAINT fk_user_point FOREIGN KEY (fk_user_point) REFERENCES users(user_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);
-- -----------------------------------------------------
-- Table mydb.sales
-- -----------------------------------------------------
CREATE TABLE sales (
sale_id SERIAL PRIMARY KEY,
sale_type VARCHAR(25) NOT NULL CONSTRAINT check_sale_type CHECK (sale_type IN ('child', 'student', 'seasonal', 'promocode')),
sale_name VARCHAR(50) NOT NULL,
sale_nominal NUMERIC(8,2) NOT NULL CONSTRAINT check_sale_nominal CHECK (sale_nominal > 0)
);
-- -----------------------------------------------------
-- Table mydb.discounts
-- -----------------------------------------------------
CREATE TABLE discount (
discount_id SERIAL PRIMARY KEY,
discount_status VARCHAR(25) NOT NULL CONSTRAINT check_discount_status CHECK (discount_status IN ('','','','')),
buy_time TIMESTAMP WITHOUT TIME ZONE DEFAULT CURRENT_TIMESTAMP,
ticket_price NUMERIC(8,2) NOT NULL CONSTRAINT check_ticket_price CHECK (ticket_price > 0), 
final_price NUMERIC(8,2) NOT NULL CONSTRAINT check_final_price CHECK (final_price > 0),
points_used INT NOT NULL,
points_earned INT NOT NULL,
fk_ticket_discount INT NOT NULL,
fk_user_discount INT NOT NULL,
fk_sale_discount INT NOT NULL,

CONSTRAINT fk_ticket_discount FOREIGN KEY (fk_ticket_discount) REFERENCES tickets(ticket_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
CONSTRAINT fk_user_discount FOREIGN KEY (fk_user_discount) REFERENCES users(user_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
CONSTRAINT fk_sale_discount FOREIGN KEY (fk_sale_discount) REFERENCES sales(sale_id) ON DELETE NO ACTION ON UPDATE NO ACTION

);
-- -----------------------------------------------------
-- Table mydb.film_has_actors
-- -----------------------------------------------------
CREATE TABLE film_has_actors (
  film_film_id INT NOT NULL,
  actors_actor_id INT NOT NULL,
  PRIMARY KEY (film_film_id, actors_actor_id),
  
  CONSTRAINT fk_film_actors_film FOREIGN KEY (film_film_id) REFERENCES films(film_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_film_actors_actor FOREIGN KEY (actors_actor_id) REFERENCES actors(actor_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.genre_has_film
-- -----------------------------------------------------
CREATE TABLE genre_has_film (
  genre_genre_id INT NOT NULL,
  film_film_id INT NOT NULL,
  PRIMARY KEY (genre_genre_id, film_film_id),

  CONSTRAINT fk_genre_film_genre FOREIGN KEY (genre_genre_id) REFERENCES genres(genre_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_genre_film_film FOREIGN KEY (film_film_id) REFERENCES films(film_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.directors_has_film
-- -----------------------------------------------------
CREATE TABLE directors_has_film (
  directors_director_id INT NOT NULL,
  film_film_id INT NOT NULL,
  PRIMARY KEY (directors_director_id, film_film_id),

  CONSTRAINT fk_directors_film_director FOREIGN KEY (directors_director_id) REFERENCES directors(director_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_directors_film_film FOREIGN KEY (film_film_id) REFERENCES films(film_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.features_has_film
-- -----------------------------------------------------
CREATE TABLE features_has_film (
  features_feature_id INT NOT NULL,
  film_film_id INT NOT NULL,
  PRIMARY KEY (features_feature_id, film_film_id),

  CONSTRAINT fk_features_film_feature FOREIGN KEY (features_feature_id) REFERENCES features(feature_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_features_film_film FOREIGN KEY (film_film_id) REFERENCES films(film_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);

-- -----------------------------------------------------
-- Table mydb.features_has_hall
-- -----------------------------------------------------
CREATE TABLE features_has_hall (
  features_feature_id INT NOT NULL,
  hall_hall_id INT NOT NULL,
  PRIMARY KEY (features_feature_id, hall_hall_id),

  CONSTRAINT fk_features_hall_feature FOREIGN KEY (features_feature_id) REFERENCES features(feature_id) ON DELETE NO ACTION ON UPDATE NO ACTION,
  CONSTRAINT fk_features_hall_hall FOREIGN KEY (hall_hall_id) REFERENCES halls(hall_id) ON DELETE NO ACTION ON UPDATE NO ACTION
);
