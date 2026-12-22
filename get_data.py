import csv
import gzip
import hashlib
import shutil
import sys
import zipfile
from pathlib import Path

import requests

folder = Path(sys.argv[1])
folder.mkdir(exist_ok=True, parents=True)
if '--ratings-only' not in sys.argv:
    with zipfile.ZipFile(Path(__file__).with_name('model.zip')) as model:
        for name in ('parameters.csv','movie_bias.csv','movie_factors.csv'):
            model.extract(name,folder.parent/'model')
archive = folder / 'movielens.zip'
url = 'https://www.kaggle.com/api/v1/datasets/download/grouplens/movielens-20m-dataset'
with requests.get(url, stream=True, timeout=90) as response:
    response.raise_for_status()
    with archive.open('wb') as out:
        shutil.copyfileobj(response.raw, out)
with archive.open('rb') as f:
    if hashlib.file_digest(f, 'sha256').hexdigest() != '6739291bf6688a7726d73b1826bfdee354bd763a5f2956cb16f98882cf2792b8':
        raise ValueError('Проверьте версию архива MovieLens 20M на Kaggle')
with zipfile.ZipFile(archive) as z:
    for name in ('movie', 'rating', 'link'):
        with z.open(name+'.csv') as src, (folder/(name+'s.csv')).open('wb') as dest:
            shutil.copyfileobj(src, dest)

if '--ratings-only' in sys.argv:
    sys.exit(0)

with (folder/'links.csv').open(encoding='utf8') as f:
    ids = {'tt'+row['imdbId'].zfill(7):row['movieId'] for row in csv.DictReader(f)}


def imdb_rows(table):
    url = f'https://datasets.imdbws.com/title.{table}.tsv.gz'
    with requests.get(url, stream=True, timeout=90) as response:
        response.raise_for_status()
        with gzip.open(response.raw, 'rt', encoding='utf8') as lines:
            for line in lines:
                imdb, _, fields = line.partition('\t')
                if imdb in ids:
                    yield ids[imdb], fields.rstrip('\n').split('\t')


print('Loading IMDb votes...')
votes = {mid:row[1] for mid,row in imdb_rows('ratings')}
with (folder/'audience.csv').open('w', newline='', encoding='utf8') as f:
    csv.writer(f, lineterminator='\n').writerows((mid, votes.get(mid, 0)) for mid in ids.values())

print('Loading Russian and English titles...')
ru, en = {}, {}
for mid, row in imdb_rows('akas'):
    title, region, language, types = row[1:5]
    if 'imdbDisplay' not in types:
        continue
    if region=='RU' and language in ('ru',r'\N'):
        ru[mid] = title
    if region=='US' and language in ('en',r'\N'):
        en[mid] = title
with (folder/'titles.csv').open('w', newline='', encoding='utf8') as f:
    writer = csv.writer(f)
    for mid in ids.values():
        if mid in ru or mid in en:
            writer.writerow([mid, ru.get(mid), en.get(mid)])
