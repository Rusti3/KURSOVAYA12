const $ = id => document.getElementById(id)
const paths = {
  star:'M12 2l3.1 6.4 7 1-5.1 5 .9 7-5.9-3.3-6.2 3.3 1.1-7-5.1-5 7-1z',
  user:'M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M4 21a8 7 0 0 1 16 0',
  upload:'M12 16V3m-6 6 6-6 6 6 M3 15v4q0 2 2 2h14q2 0 2-2v-4',
  left:'M15 5l-7 7 7 7', right:'M9 5l7 7-7 7', close:'M6 6l12 12M6 18L18 6', plus:'M12 4v16M4 12h16'
}
const icon = name => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${paths[name]}"/></svg>`
document.querySelectorAll('[data-icon]').forEach(i => i.outerHTML=icon(i.dataset.icon))
const escapeText = text => String(text).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
const modal=$('modal'), content=$('content')
let data, catalog, films, section, selection, offset=0, limit=24, timer
async function api(path, body){
  const options = body ? {method:'POST',headers:{'X-Kino':'local'},body} : {}
  if(body && !(body instanceof FormData)){
    options.headers['Content-Type']='application/json'
    options.body=JSON.stringify(body)
  }
  const response=await fetch('/api/'+path,options)
  const result=await response.json().catch(()=>({error:'Не удалось обработать запрос. Проверьте данные.'}))
  if(response.status===401 && (path==='rate' || path==='import')) await refresh()
  if(!response.ok) throw Error(result.error)
  return result
}
function notice(text){
  $('toast').textContent=text
  $('toast').hidden=false
  clearTimeout(timer)
  timer=setTimeout(()=>$('toast').hidden=true,4200)
}
function show(html){
  content.innerHTML=html+'<div class="error" role="alert"></div>'
  if(!modal.open) modal.showModal()
  modal.scrollTop=0
}
function failure(err){
  if(modal.open) content.querySelector('.error').textContent=err.message
  else notice(err.message)
}
modal.onclick=e=>{
  const box=modal.getBoundingClientRect()
  if(e.target===modal && (e.clientX<box.left || e.clientX>box.right || e.clientY<box.top || e.clientY>box.bottom))modal.close()
}
async function refresh(){
  if(!catalog){
    catalog=await api('catalog')
    films=new Map(catalog.map(f=>[f.id,f]))
    const genres=new Set(catalog.flatMap(f=>f.genres.split(', ')))
    for(const g of [...genres].sort()) $('genre').add(new Option(g,g))
  }
  data=await api('home')
  for(const f of catalog) delete f.score
  for(const r of data.recs) films.get(r.id).score=r.score
  const login=data.login||'Войти'
  $('account').setAttribute('aria-label',login)
  $('account').querySelector('span').textContent=login
  draw()
}
function draw(){
  const page=location.hash.slice(1)||'home'
  const welcome=page==='home' && !data.recs.length
  section=welcome?'popular':page
  document.querySelectorAll('nav a').forEach(a=>a.classList.toggle('current',a.hash==='#'+page))
  $('hero').hidden=$('arrows').hidden=!welcome
  $('filters').hidden=$('add').hidden=$('subtitle').hidden=welcome
  $('list').classList.toggle('inner',!welcome)

  if(welcome){
    $('title').textContent='Популярные фильмы'
    selection=data.popular.map(id=>films.get(id))
  }else if(section==='home'){
    $('title').textContent='Для вас'
    $('subtitle').textContent='Сначала фильмы с самым высоким прогнозом для вас.'
    selection=data.recs.map(r=>films.get(r.id))
  }else if(section==='rated'){
    $('title').textContent='Мои оценки'
    $('subtitle').textContent='Фильмы, которые вы оценили. Нажмите на постер, чтобы изменить оценку.'
    selection=catalog.filter(f=>data.ratings[f.id]).sort((a,b)=>data.ratings[b.id]-data.ratings[a.id])
  }else{
    $('title').textContent='Каталог фильмов'
    $('subtitle').textContent='Средние оценки зрителей MovieLens. Выберите фильм, чтобы оценить его.'
    selection=catalog
  }
  cards()
}
function poster(f,badge=''){
  return `<span class="cover"><span class="placeholder">${escapeText(f.name)}</span><img loading="lazy" src="/art/20m/${f.id}" alt="" onerror="this.remove()">${badge}</span>`
}
function matchLabel(score){
  const color=score<2.5?'low':score<4?'medium':'high'
  return `<span class="match ${color}">Подходит вам на <strong>${score.toFixed(2).replace('.',',')} из 5</strong></span>`
}
function cards(){
  const personal=section==='home'
  const carousel=section==='popular'
  let list=selection
  if(!carousel){
    const term=$('search').value.toLowerCase().replaceAll('ё','е').trim()
    const genre=$('genre').value
    const year=Number($('period').value)
    if(year) list=list.filter(f=>f.year>=year && f.year<year+10)
    if(genre) list=list.filter(f=>f.genres.includes(genre))
    if(term) list=list.filter(f=>(f.name+' '+f.original).toLowerCase().replaceAll('ё','е').includes(term))
  }
  const cols=getComputedStyle($('grid')).gridTemplateColumns.split(' ').length
  $('prev').disabled=offset===0
  $('next').disabled=offset+cols>=list.length
  $('more').hidden=carousel || limit>=list.length
  const visible=carousel?list.slice(offset,offset+cols):list.slice(0,limit)
  $('grid').innerHTML=visible.map(f=>{
    const rated=section==='rated'
    const value=rated?data.ratings[f.id]:f.stars
    const badge=personal?'':`<span class="badge ${rated?'personal':''}">${icon('star')}${value==null?'—':value.toFixed(1).replace('.',',')}</span>`
    return `<button class="card" onclick="detail(${f.id})">${poster(f,badge)}
      ${personal?matchLabel(f.score):''}
      <b>${escapeText(f.name)}</b><small>${f.year||'Год неизвестен'} · ${f.genres.split(',')[0]}</small></button>`
  }).join('')
  if(!list.length) $('grid').innerHTML=section==='rated'&&!Object.keys(data.ratings).length?
    `<div class="empty">Здесь появятся ваши оценки.<button class="red" onclick="choose()">Оценить фильмы</button></div>`:'<div class="empty">По этому запросу ничего не найдено.</div>'
}
function reset(){
  $('search').value=''; $('genre').value=''; $('period').value=''; offset=0;limit=24
}
window.onhashchange=()=>{if(!data)return;reset();draw();window.scrollTo(0,0)}
window.onresize=()=>{if(section==='popular'){offset=0;cards()}}
$('prev').onclick=()=>{offset=Math.max(0,offset-$('grid').childElementCount);cards()}
$('next').onclick=()=>{let n=$('grid').childElementCount;offset=Math.min(data.popular.length-n,offset+n);cards()}
$('search').oninput=$('genre').onchange=$('period').onchange=()=>{limit=24;cards()}
$('more').onclick=()=>{limit+=24;cards()}

function auth(after=null, signup=false){
  show(`<h2>${signup?'Создать профиль':'Войти в профиль'}</h2>
  <form id="auth">
    <input type="hidden" name="action" value="${signup?'register':'login'}">
    <label for="login">Логин</label>
    <input id="login" name="login" autocomplete="username" autocapitalize="none" spellcheck="false" minlength="2" maxlength="32" required>
    <label for="password">Пароль</label>
    <input id="password" name="password" type="password" autocomplete="${signup?'new-password':'current-password'}" placeholder="Не менее 10 символов" minlength="10" maxlength="72" required>
    ${signup?'<p class="pwd-help">Минимум 10 символов без учета пробелов. Используйте разные символы и не повторяйте логин.</p>':''}
    <button class="red">${signup?'Зарегистрироваться':'Войти'}</button>
  </form>
  <button class="textbtn" id="toggle">${signup?'Уже есть профиль? Войти':'Создать профиль'}</button>`)
  $('toggle').onclick=()=>auth(after,!signup)
  $('login').focus()
  $('auth').onsubmit=async e=>{
    e.preventDefault()
    const button=e.target.querySelector('button')
    button.disabled=true
    try{
      await api('auth',new FormData(e.target))
      await refresh()
      if(after)after()
      else modal.close()
    }catch(err){failure(err)}
    finally{button.disabled=false}
  }
}
$('account').onclick=()=>{
  if(!data.login)return auth()
  show(`<h2>${escapeText(data.login)}</h2><p>Оценено фильмов: ${Object.keys(data.ratings).length}</p>
    <button class="red" onclick="choose()">Добавить оценки</button>
    <button class="outline" id="mine">Мои оценки</button>
    <button class="textbtn" id="logout">Выйти из профиля</button>`)
  $('mine').onclick=()=>{modal.close();location.hash='rated'}
  $('logout').onclick=async()=>{await api('logout',{});await finish()}
}
function stars(value){
  const marks=[0.5,1,1.5,2,2.5,3,3.5,4,4.5,5]
  return '<div class="stars">'+marks.map(n=>
    '<button type="button" class="'+(value===n?'on':'')+'" data-score="'+n+'">'+String(n).replace('.',',')+'</button>'
  ).join('')+'</div>'
}
function listen(fn){
  content.querySelectorAll('[data-score]').forEach(btn=>btn.onclick=()=>fn(Number(btn.dataset.score)))
}
async function finish(){
  reset();await refresh();modal.close();location.hash='home';window.scrollTo(0,0)
}
async function save(scores){
  if(!data.login)return auth(()=>save(scores))
  try{
    show('<h2>Подбираем фильмы…</h2>')
    await api('rate',scores)
    await finish()
    notice('Оценки сохранены. Подборка обновлена.')
  }catch(err){failure(err)}
}
function detail(id){
  const f=films.get(id)
  show(`<div class="quiz">${poster(f)}<h2>${escapeText(f.name)}</h2>
    <p>${escapeText(f.original)} · ${f.year||'Год неизвестен'}</p><small>${f.genres}</small>
    <p>MovieLens: ${f.stars?.toFixed(1)??'—'} из 5 · Оценок: ${f.votes||0}</p>
    ${f.score?matchLabel(f.score):''}
    <b>Ваша оценка</b>${stars(data.ratings[id])}</div>`)
  listen(score=>save({[id]:score}))
}
function quiz(i=0,answers={}){
  if(i===data.popular.length){
    if(Object.keys(answers).length)return save(answers)
    show('<h2>Все фильмы пропущены</h2><p>Для подборки нужна хотя бы одна оценка. Выберите знакомый фильм в каталоге.</p><button class="red" onclick="modal.close();location.hash=\'catalog\'">Открыть каталог</button>')
    return
  }
  const id=data.popular[i], f=films.get(id)
  show(`<div class="quiz">
    <button class="back" aria-label="Назад" ${i?'':'hidden'}>${icon('left')}</button>
    <div class="step">Фильм ${i+1} из ${data.popular.length}</div><div class="progress"><div style="width:${(i+1)*100/data.popular.length}%"></div></div>
    ${poster(f)}<h2>${escapeText(f.name)}</h2><p>${f.year||'Год неизвестен'} · ${f.genres.split(', ').slice(0,2).join(', ')}</p>
    ${stars(answers[id]||data.ratings[id])}
    <button class="outline" id="skip">Не смотрел</button></div>`)
  content.querySelector('.back').onclick=()=>quiz(i-1,answers)
  listen(score=>{answers[id]=score;quiz(i+1,answers)})
  $('skip').onclick=()=>{delete answers[id];quiz(i+1,answers)}
}
function upload(){
  if(!data.login)return auth(upload)
  show(`<h2>Импорт оценок</h2>
    <p>Вставьте ссылку на открытый профиль. Сохранятся только фильмы из MovieLens 20M. Совпадающие оценки будут обновлены.</p>
    <form id="import"><label for="url">Кинопоиск или Letterboxd</label>
    <input id="url" name="url" type="url" placeholder="https://letterboxd.com/…">
    <label><input type="checkbox" name="visible"> Открыть Chrome для проверки Letterboxd</label>
    <label for="file">Или ratings.csv из архива Letterboxd</label>
    <input type="file" id="file" accept=".csv" name="file">
    <button class="red" id="submit">Импортировать</button></form>
    <p class="small">Если список Letterboxd закрыт проверкой, доступны только последние записи публичной ленты.</p>`)
  $('import').onsubmit=async e=>{
    e.preventDefault()
    const btn=$('submit')
    btn.disabled=true;btn.textContent='Читаем оценки…'
    try{
      const r=await api('import',new FormData(e.target))
      if(!r.count)throw Error(r.source+'. Совпадений с каталогом нет. Ваши оценки не изменены.')
      await finish()
      notice(r.source+'. Сохранено оценок: '+r.count)
    }catch(err){failure(err)}
    finally{btn.disabled=false;btn.textContent='Импортировать'}
  }
}
function choose(){
  show('<h2>Добавить оценки</h2><button class="red" onclick="quiz()">Оценить 20 фильмов</button><button class="outline" onclick="upload()">Импорт оценок</button>')
}
$('start').onclick=()=>data.login ? quiz() : auth(()=>quiz())
$('upload').onclick=upload
$('add').onclick=choose
$('start').disabled=$('upload').disabled=$('account').disabled=true
refresh().then(()=>{$('start').disabled=$('upload').disabled=$('account').disabled=false}).catch(failure)
