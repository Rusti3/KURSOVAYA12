import csv
import io
import re
from urllib.parse import parse_qs, urlparse
import xml.etree.ElementTree as ET

import requests
from bs4 import BeautifulSoup
from playwright.sync_api import sync_playwright, Error


def match(rows, catalog):
    def key(name, year):
        name = (name or '').casefold().replace('ё', 'е')
        name = re.sub(r'\b(the|an|a)\b', '', name)
        return re.sub(r'[\W_]', '', name), str(year)

    titles = {}
    tmdb = {}
    for film in catalog:
        if film['tmdb']:
            tmdb[str(film['tmdb'])] = film['movie_id']
        for field in ('title', 'title_en', 'title_ru'):
            if film[field]:
                titles[key(film[field], film['release_year'])] = film['movie_id']

    result = {}
    for name, alt, year, score, movie in rows:
        mid = tmdb.get(movie) if movie else titles.get(key(name, year)) or titles.get(key(alt, year))
        if mid and 0.5 <= score <= 5 and (2*score).is_integer():
            result.setdefault(mid, score)
    return result


def read_csv(data):
    text = data.decode('utf-8-sig')
    rows = []
    for row in csv.DictReader(io.StringIO(text)):
        if row.get('Rating'):
            rows.append((row['Name'], '', row['Year'], float(row['Rating']), None))
    return rows


def kinopoisk(page, user):
    base = f'https://www.kinopoisk.ru/user/{user}/votes/list/ord/year/vs/vote/'

    def load(url):
        page.goto(url, wait_until='domcontentloaded', timeout=20000)
        page.wait_for_selector('.item .nameRus', timeout=12000)
        return BeautifulSoup(page.content(), 'html.parser')

    first = load(base)
    pages = re.findall(r'/page/(\d+)/', str(first))
    last = max(map(int, pages), default=1)
    rows = []
    for num in range(last, 0, -1):
        soup = first if num == 1 else load(base + f'page/{num}/')
        years = []
        for film in soup.select('.item'):
            ru = film.select_one('.nameRus')
            en = film.select_one('.nameEng')
            vote = film.select_one('.vote')
            if not ru or not vote or not vote.text.strip().isdigit():
                continue
            year = re.search(r'\((\d{4})\)', ru.text)
            if year:
                years.append(int(year[1]))
                rows.append((en.text.strip() if en else '', ru.text[:year.start()].strip(),
                             year[1], int(vote.text)/2, None))
        if years and max(years) > 2015:
            break
    return rows


def letterboxd(page, user, visible):
    base = f'https://letterboxd.com/{user}/'
    rows = []
    for num in range(1, 101):
        url = base + f'films/by/release-earliest/page/{num}/'
        page.goto(url, wait_until='domcontentloaded', timeout=20000)
        if visible and num == 1:
            page.wait_for_selector('li.griditem, li.poster-container',timeout=90000)
        soup = BeautifulSoup(page.content(), 'html.parser')
        cards = soup.select('li.griditem, li.poster-container')
        if not cards:
            break
        for card in cards:
            title = card.select_one('[data-item-full-display-name], [data-film-name]')
            stars = card.select_one('.rating')
            if not title or not stars:
                continue
            name = title.get('data-item-full-display-name') or title['data-film-name']
            year = re.search(r'\((\d{4})\)$', name)
            rating = re.search(r'rated-(\d+)', ' '.join(stars.get('class', [])))
            if year and int(year[1]) > 2015:
                return rows, 'Letterboxd'
            if rating:
                rows.append((name.split(' (')[0], '', year[1] if year else title.get('data-film-release-year'),
                             int(rating[1])/2, None))
        if not soup.select_one('a.next'):
            return rows, 'Letterboxd'
    if rows:
        return rows, 'Letterboxd, часть страниц'
    response = requests.get(base+'rss/', timeout=12, allow_redirects=False)
    response.raise_for_status()
    for item in ET.fromstring(response.content).iter('item'):
        score = item.findtext('{*}memberRating')
        movie = item.findtext('{*}movieId')
        if score and movie:
            rows.append((item.findtext('{*}filmTitle'), '', item.findtext('{*}filmYear'), float(score), movie))
    return rows, 'Letterboxd, только последние записи RSS'


def profile_link(url):
    link = urlparse(url.strip())
    if link.scheme == 'https' and link.hostname == 'sso.kinopoisk.ru' and link.path == '/install':
        targets = parse_qs(link.query).get('retpath', [])
        if len(targets) != 1:
            raise ValueError
        link = urlparse(targets[0])
        if link.hostname not in ('www.kinopoisk.ru', 'kinopoisk.ru'):
            raise ValueError
    if link.scheme not in ('http', 'https'):
        raise ValueError
    if link.hostname in ('www.kinopoisk.ru', 'kinopoisk.ru'):
        user = re.fullmatch(r'/user/(\d+)(?:/votes)?/?', link.path)
    elif link.hostname in ('letterboxd.com', 'www.letterboxd.com'):
        user = re.fullmatch(r'/([a-zA-Z0-9_-]+)(?:/films)?/?', link.path)
    else:
        raise ValueError
    if not user:
        raise ValueError
    return link.hostname, user[1]


def profile(url, visible=False):
    host, user = profile_link(url)
    if host.endswith('kinopoisk.ru'):
        visible = False
    with sync_playwright() as p:
        with p.chromium.launch(channel='chrome', headless=not visible) as browser:
            page = browser.new_page(locale='ru-RU')
            if host.endswith('kinopoisk.ru'):
                return kinopoisk(page, user), 'Кинопоиск'
            return letterboxd(page, user, visible)
