\set ON_ERROR_STOP on
create extension if not exists moddatetime with schema crypto;
set role kino_data;
set search_path=public,pg_temp;
alter default privileges revoke execute on routines from public;
create index if not exists ratings_movie_idx on ratings(movie_id);
create index if not exists sessions_user_idx on sessions(user_id);
create index if not exists sessions_expiry_idx on sessions(expires_at);
create or replace trigger rating_time before update of rating on ratings
for each row execute function crypto.moddatetime(timestamp);
alter table ratings add constraint half_stars check (rating*2=trunc(rating*2));
update users set login=lower(trim(login) collate "unicode")
where login<>lower(trim(login) collate "unicode");
alter table users add constraint normalized_login check (login=lower(trim(login) collate "unicode"));

create or replace function valid_password(nick text,pwd text)
returns boolean language sql immutable strict as $$
    select length(compact)>=10 and octet_length(pwd)<=72
       and compact<>repeat(left(compact,1),length(compact))
       and lower(trim(pwd) collate "unicode")<>lower(trim(nick) collate "unicode")
    from (select regexp_replace(pwd collate "unicode",'[[:space:]]','','g') as compact) s
$$;

create or replace function sign_in(nick text, pwd text, signup boolean)
returns text language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
    delete from sessions where expires_at<=now();
    with input as (
        select lower(trim(nick) collate "unicode") as name
        where length(trim(nick)) between 2 and 32
          and valid_password(nick,pwd)
    ), created as (
        insert into users(login,password_hash)
        select name,crypto.crypt(pwd,crypto.gen_salt('bf',12))
        from input where signup
        on conflict (login) do nothing returning user_id
    ), existing as (
        select u.user_id from users u join input i on u.login=i.name
        where not signup and u.password_hash=crypto.crypt(pwd,u.password_hash)
        for share of u
    ), ticket as (
        select user_id,encode(crypto.gen_random_bytes(32),'hex') as token
        from (select user_id from created union all select user_id from existing) ok
    ), saved as (
        insert into sessions(token_hash,user_id,expires_at)
        select crypto.digest(token,'sha256'),user_id,now()+interval '7 days' from ticket
        returning user_id
    )
    select token from ticket join saved using(user_id)
$$;

create or replace function viewer() returns int language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
    select user_id from sessions
    where token_hash=crypto.digest(current_setting('kino.token',true),'sha256')
      and expires_at>now()
$$;

create or replace function sign_out() returns void language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
    delete from sessions where token_hash=crypto.digest(current_setting('kino.token',true),'sha256')
$$;

create or replace view film_parameters as
select movie_id, bias*train_votes/(train_votes+25.0) as bias
from movie_bias where train_votes>0;

create or replace function refine(uid int, rate float) returns void
language sql as $$
    with errors as (
        select r.movie_id,r.rating-m.mu-b.bias-u.bias-sum(p.factor_value*q.factor_value) as err
        from ratings r
        join film_parameters b using(movie_id)
        join user_bias u using(user_id)
        join user_factors p using(user_id)
        join movie_factors q on q.movie_id=r.movie_id and q.factor_id=p.factor_id
        cross join (select mu from model_runs order by model_id desc limit 1) m
        where r.user_id=uid
        group by r.movie_id,r.rating,m.mu,b.bias,u.bias
    ), gradients as (
        select q.factor_id,sum(e.err*q.factor_value) as grad
        from errors e join movie_factors q using(movie_id)
        group by q.factor_id
    )
    update user_factors p
    set factor_value=p.factor_value + rate*(g.grad-1.5*p.factor_value)
    from gradients g
    where p.user_id=uid and p.factor_id=g.factor_id
$$;

create or replace function rebuild(uid int) returns void
language sql strict as $$
    insert into user_bias(user_id,bias)
    select uid,sum(r.rating-m.mu-b.bias)/(count(*)+2)
    from ratings r join film_parameters b using(movie_id)
    cross join (select mu from model_runs order by model_id desc limit 1) m
    where r.user_id=uid
    having count(*)>0
    on conflict (user_id) do update set bias=excluded.bias;

    delete from user_factors where user_id=uid;
    insert into user_factors
    select uid,k,0 from generate_series(1,32) k;

    select refine(uid,s.rate)
    from generate_series(1,32) i cross join (
        select 1.0/(1.5+sum(q.factor_value*q.factor_value)) as rate
        from ratings r join film_parameters b using(movie_id) join movie_factors q using(movie_id)
        where r.user_id=uid
    ) s where s.rate is not null;

    delete from predictions where user_id=uid;
    insert into predictions(user_id,movie_id,predicted_rating)
    select uid,q.movie_id,
           least(5,greatest(0.5,m.mu+u.bias+b.bias+sum(p.factor_value*q.factor_value)))
    from user_factors p join user_bias u using(user_id)
    join movie_factors q using(factor_id)
    join film_parameters b using(movie_id)
    join catalog c using(movie_id)
    cross join (select mu from model_runs order by model_id desc limit 1) m
    where p.user_id=uid and not exists (
        select 1 from ratings r where r.user_id=uid and r.movie_id=q.movie_id
    )
    group by q.movie_id,m.mu,u.bias,b.bias
$$;

create or replace procedure recommend()
language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
    select rebuild(viewer())
$$;

create view recommendations with (security_invoker=true) as
select p.user_id,p.movie_id,coalesce(c.title_ru,c.title_en,c.title) as title,
       c.release_year,p.predicted_rating,a.imdb_votes
from predictions p join catalog c using(movie_id)
left join audience a using(movie_id);

revoke execute on all routines in schema public from public,kino_web;
grant execute on function valid_password(text,text),sign_in(text,text,boolean),viewer(),sign_out() to kino_web;
grant execute on procedure recommend() to kino_web;
grant select on catalog,popular,ratings,predictions,recommendations,audience to kino_web;
grant select (user_id,login) on users to kino_web;
grant select (model_id) on model_runs to kino_web;
grant insert (user_id,movie_id,rating),update (rating) on ratings to kino_web;
reset role;
