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
-- Table mydb.users
-- -----------------------------------------------------
CREATE TABLE users (
  user_id SERIAL PRIMARY KEY,
  email VARCHAR(45) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  last_name_user VARCHAR(45) NOT NULL,
  first_name_user VARCHAR(45) NOT NULL,
  user_type VARCHAR(10) NOT NULL CONSTRAINT check_user_type CHECK (user_type IN ('customer', 'admin', 'guest', 'cashier')),
  status VARCHAR(20) NOT NULL DEFAULT 'active' CONSTRAINT check_user_status CHECK (status IN ('active', 'blocked', 'deleted')),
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
-- Table mydb.orders
-- -----------------------------------------------------
CREATE TABLE IF NOT EXISTS mydb.orders (
    order_id      SERIAL PRIMARY KEY,
    fk_user_order INT NOT NULL REFERENCES mydb.users(user_id),
    status        VARCHAR(20) NOT NULL DEFAULT 'pending'
                  CONSTRAINT check_order_status CHECK (status IN ('pending', 'paid', 'cancelled', 'expired', 'refunded')),
    total_amount  NUMERIC(10, 2) NOT NULL DEFAULT 0.00 CONSTRAINT chack_total_amount CHECK (total_amount >= 0),
    created_at    TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at    TIMESTAMP WITHOUT TIME ZONE NOT NULL
);

-- -----------------------------------------------------
-- Table mydb.tickets
-- -----------------------------------------------------
CREATE TABLE tickets (
  ticket_id         SERIAL PRIMARY KEY,
  price             NUMERIC(8, 2) NOT NULL DEFAULT 0.00,
  qr                VARCHAR(45),
  buy_time          TIMESTAMP WITHOUT TIME ZONE,
  fk_display_ticket INT NOT NULL REFERENCES displays(display_id),
  fk_place_ticket   INT NOT NULL REFERENCES places(place_id),
  fk_user_ticket    INT NOT NULL REFERENCES users(user_id),
  fk_order_intent   INT REFERENCES orders(order_id),
  status            VARCHAR(20) NOT NULL DEFAULT 'held'
                    CONSTRAINT check_ticket_status CHECK (status IN ('held', 'paid', 'cancelled', 'expired', 'refunded'))
);


-- -----------------------------------------------------
-- Table mydb.payments
-- -----------------------------------------------------
CREATE TABLE IF NOT EXISTS mydb.payments (
    payment_id          SERIAL PRIMARY KEY,
    fk_order_payment    INT NOT NULL REFERENCES mydb.orders(order_id),
    amount              NUMERIC(10, 2) NOT NULL CONSTRAINT check_amount CHECK (amount >= 0),
    currency            VARCHAR(3) NOT NULL DEFAULT 'BYN',
    status              VARCHAR(20) NOT NULL DEFAULT 'pending'
                        CONSTRAINT check_payment_status CHECK (status IN ('pending', 'authorized', 'captured', 'failed', 'refunded')),
    created_at          TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at          TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
    external_payment_id VARCHAR(100),
    idempotency_key     VARCHAR(100) NOT NULL UNIQUE
);

-- -----------------------------------------------------
-- Table mydb.points
-- -----------------------------------------------------
CREATE TABLE points (
point_id SERIAL PRIMARY KEY,
point_count INT NOT NULL CONSTRAINT check_point_count CHECK (point_count >= 0), 
fk_user_point INT NOT NULL,

CONSTRAINT fk_user_point FOREIGN KEY (fk_user_point) REFERENCES users(user_id) ON DELETE NO ACTION ON UPDATE NO ACTION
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
