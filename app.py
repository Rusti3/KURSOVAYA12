from pathlib import Path
from datetime import timedelta
import os
import secrets
import xml.etree.ElementTree as ET

import psycopg
import requests
from flask import Flask, render_template, request, session, send_file, abort
from bs4 import BeautifulSoup
from psycopg.rows import dict_row
from waitress import serve

import imports

app = Flask(__name__)
app.json.ensure_ascii = False
home = Path(os.environ['LOCALAPPDATA']) / 'KinoSQL'
posters = home / 'art'
posters.mkdir(exist_ok=True, parents=True)
key = home / 'session.key'
if not key.exists():
    key.write_bytes(secrets.token_bytes(32))
app.secret_key = key.read_bytes()
app.config.update(MAX_CONTENT_LENGTH=5_000_000, SESSION_COOKIE_SAMESITE='Strict',
                  PERMANENT_SESSION_LIFETIME=timedelta(days=7),
                  TRUSTED_HOSTS=['127.0.0.1', 'localhost'])


def connect():
    db = psycopg.connect(host=os.getenv('PGHOST','127.0.0.1'),
                         port=os.getenv('PGPORT','55462'),
                         dbname=os.getenv('PGDATABASE','kino20'),
                         user=os.getenv('PGUSER','kino_web'),
                         password=os.getenv('PGPASSWORD'), row_factory=dict_row)
    db.execute('set local role kino_web')
    if session.get('token'):
        db.execute("select set_config('kino.token',%s,true)", (session['token'],))
    return db


@app.before_request
def check_request():
    if request.method == 'POST' and request.headers.get('X-Kino') != 'local':
        abort(403)


@app.errorhandler(503)
def waiting(error):
    return {'error':'Модель не загружена. Проверьте установку проекта.'}, 503


@app.get('/')
def index():
    return render_template('index.html')


genres = dict(zip(
    'Action Adventure Animation Children Comedy Crime Documentary Drama Fantasy Film-Noir Horror IMAX Musical Mystery Romance Sci-Fi Thriller War Western'.split(),
    'Боевик Приключения Анимация Семейный Комедия Криминал Документальный Драма Фэнтези Нуар Ужасы IMAX Мюзикл Детектив Мелодрама Фантастика Триллер Военный Вестерн'.split()
))


@app.get('/api/catalog')
def catalog():
    with connect() as db:
        films = db.execute('''select movie_id as id, coalesce(title_ru,title_en,title) as name,
            coalesce(title_en,title) as original, release_year as year, genres, stars::float, votes
            from catalog order by votes desc nulls last, movie_id''').fetchall()
    for film in films:
        film['genres'] = ', '.join(genres.get(g, 'Прочее') for g in film['genres']) or 'Прочее'
    return films


@app.get('/api/home')
def data():
    with connect() as db:
        user = db.execute('select user_id,login from users').fetchone() if session.get('token') else None
        uid = user['user_id'] if user else None
        today = db.execute('select movie_id from popular order by pos').fetchall()
        ratings = db.execute('select movie_id, rating from ratings join catalog using(movie_id) where user_id=%s', (uid,)).fetchall()
        recs = db.execute('''select movie_id as id, predicted_rating as score
            from recommendations where user_id=%s
            order by predicted_rating desc, imdb_votes desc nulls last, movie_id''', (uid,)).fetchall()
    return dict(login=user['login'] if user else None, popular=[f['movie_id'] for f in today],
                ratings={r['movie_id']:r['rating'] for r in ratings}, recs=recs)


@app.post('/api/auth')
def auth():
    login = request.form.get('login', '').strip()
    password = request.form.get('password', '')
    signup = request.form.get('action') == 'register'
    if not 2 <= len(login) <= 32 or '\0' in login:
        return {'error':'Введите логин от 2 до 32 символов.'}, 400
    if len(password)<10 or len(password.encode())>72 or '\0' in password:
        return {'error':'Пароль должен содержать от 10 символов до 72 байт.'}, 400
    with connect() as db:
        if signup and not db.execute('select valid_password(%s,%s) as ok',
                                     (login,password)).fetchone()['ok']:
            return {'error':'Нужно 10 символов без учета пробелов. Пароль не должен совпадать с логином или состоять из повторов одного символа.'}, 400
        token = db.execute('select sign_in(%s,%s,%s) as token',
                           (login,password,signup)).fetchone()['token']
        if not token:
            if signup:
                return {'error':'Логин занят. Выберите другой или войдите в свой профиль.'}, 409
            return {'error':'Неверный логин или пароль.'}, 401
        if session.get('token'):
            db.execute('select sign_out()')
    session.clear()
    session['token'] = token
    session.permanent = True
    return {'ok':True}


@app.post('/api/logout')
def logout():
    with connect() as db:
        db.execute('select sign_out()')
    session.clear()
    return {'ok':True}


def profile(db):
    user = db.execute('select user_id,login from users').fetchone()
    if not user:
        session.clear()
        abort(401)
    return user['user_id']


@app.errorhandler(401)
def expired(error):
    return {'error':'Войдите в профиль заново.'}, 401


def save(scores):
    with connect() as db:
        uid = profile(db)
        db.execute('select pg_advisory_xact_lock(%s)', (uid,))
        if not db.execute('select model_id from model_runs limit 1').fetchone():
            abort(503)
        db.cursor().executemany('''insert into ratings(user_id,movie_id,rating) values(%s,%s,%s)
            on conflict (user_id,movie_id) do update
            set rating=excluded.rating''',
            [(uid,mid,score) for mid,score in scores.items()])
        db.execute('call recommend()')


@app.post('/api/rate')
def rate():
    if not session.get('token'):
        abort(401)
    scores = request.get_json()
    if not isinstance(scores, dict) or not scores or len(scores)>20:
        abort(400)
    for mid, score in scores.items():
        if not mid.isdecimal() or len(mid)>6 or type(score) not in (int,float) or not 0.5<=score<=5 or not float(score*2).is_integer():
            abort(400)
    with connect() as db:
        ids = [int(mid) for mid in scores]
        count = db.execute('select count(*) as n from catalog where movie_id=any(%s)', (ids,)).fetchone()
        if count['n'] != len(ids):
            return {'error':'Фильма нет в доступном каталоге.'}, 400
    save(scores)
    return {'ok':True}


@app.post('/api/import')
def upload():
    with connect() as db:
        profile(db)
    try:
        file = request.files.get('file')
        if file:
            rows, label = imports.read_csv(file.read()), 'Letterboxd CSV'
        else:
            rows, label = imports.profile(request.form.get('url',''), 'visible' in request.form)
    except (ValueError, KeyError, UnicodeError):
        return {'error':'Проверьте ссылку на профиль или формат файла ratings.csv.'}, 400
    except (requests.RequestException, imports.Error, ET.ParseError):
        return {'error':'Площадка не открыла оценки. Проверьте доступ к профилю или попробуйте позже.'}, 502
    with connect() as db:
        films = db.execute('select movie_id, title, title_en, title_ru, release_year, tmdb from catalog').fetchall()
        scores = imports.match(rows, films)
    if scores:
        save(scores)
    return {'count':len(scores), 'source':label}


@app.get('/art/20m/<int:mid>')
def poster(mid):
    with connect() as db:
        film = db.execute('select imdb, tmdb from catalog where movie_id=%s', (mid,)).fetchone()
    if not film or not film['imdb']:
        abort(404)
    path = posters / (film['imdb']+'.webp')
    jpeg = path.with_suffix('.jpg')
    if jpeg.exists():
        return send_file(jpeg, max_age=86400)
    if not path.exists():
        try:
            r = requests.get(f"https://images.metahub.space/poster/small/{film['imdb']}/img", timeout=5)
            if r.status_code == 404 and film['tmdb']:
                page = requests.get(f"https://www.themoviedb.org/movie/{film['tmdb']}",timeout=5)
                tag = BeautifulSoup(page.content,'html.parser').select_one('meta[property="og:image"]')
                if tag and tag.get('content','').startswith('https://media.themoviedb.org/t/p/'):
                    r = requests.get(tag['content'], timeout=5)
            if not r.ok or not r.headers.get('Content-Type','').startswith('image/'):
                abort(404)
            if r.headers['Content-Type'].startswith('image/jpeg'):
                path = jpeg
            path.write_bytes(r.content)
        except requests.RequestException:
            abort(404)
    return send_file(path, max_age=86400)


if __name__ == '__main__':
    import sys, threading, webbrowser
    if '--open' in sys.argv:
        threading.Timer(1, webbrowser.open, ['http://127.0.0.1:5088/']).start()
    serve(app, host='127.0.0.1', port=5088, threads=8)
