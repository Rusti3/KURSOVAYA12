$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$env:Path = "$env:ProgramFiles\PostgreSQL\18\bin;$env:Path"
$env:PGHOST = '127.0.0.1'
$env:PGPORT = '55462'
$env:PGUSER = 'kino_owner'
$env:PGCLIENTENCODING = 'UTF8'
$dir = "$env:LOCALAPPDATA\KinoSQL"
$data = "$dir\data"

if (!(Test-Path "$data\PG_VERSION")) {
    if (!(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    initdb -D $data -U kino_owner --encoding=UTF8 --locale=C --auth=reject
    if ($LASTEXITCODE) { throw 'initdb failed' }
    "host all all 127.0.0.1/32 sspi include_realm=0 map=kino" | Set-Content "$data\pg_hba.conf" -Encoding ASCII
    "kino $env:USERNAME kino_owner","kino $env:USERNAME kino_web" | Set-Content "$data\pg_ident.conf" -Encoding ASCII
    "port=55462","listen_addresses='127.0.0.1'" | Add-Content "$data\postgresql.conf" -Encoding ASCII
}
pg_ctl -D $data status | Out-Null
if ($LASTEXITCODE) {
    pg_ctl -D $data -l "$dir\postgres.log" -w start
    if ($LASTEXITCODE) { throw "See $dir\postgres.log" }
}
$exists = psql -X -w -d postgres -Atc "select 1 from pg_database where datname='kino20'"
if ($LASTEXITCODE) { throw 'Database unavailable' }
if (!$exists) {
    createdb kino20
    if ($LASTEXITCODE) { throw 'createdb failed' }
}
$env:PGDATABASE = 'kino20'
python -c "import flask,psycopg,waitress,requests,bs4,playwright"
if ($LASTEXITCODE) {
    python -m pip install -r requirements.txt
    if ($LASTEXITCODE) { throw 'Install Python 3.11 and check the connection.' }
}
$ready = psql -X -w -Atc "select to_regclass('public.model_runs')"
if ($LASTEXITCODE) { throw 'Cannot connect to KinoSQL' }
if (!$ready) {
    Write-Host 'Downloading MovieLens 20M and IMDb data...'
    python get_data.py "$data\ml-20m"
    if ($LASTEXITCODE) { throw 'Check access to Kaggle and IMDb.' }
    Write-Host 'Loading saved model and MovieLens data...'
    Push-Location $data
    try { psql -X -w -1 -v ON_ERROR_STOP=1 -f "$PSScriptRoot\kino.sql" }
    finally { Pop-Location }
    if ($LASTEXITCODE) { throw 'SQL setup failed' }
}
$env:PGUSER = 'kino_web'
$url = 'http://127.0.0.1:5088/'
function Test-KinoSite {
    try { return (Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 2).StatusCode -eq 200 }
    catch { return $false }
}
if (Test-KinoSite) {
    Start-Process $url
} else {
    Write-Host "KinoSQL - $url"
    python -B app.py --open
}
