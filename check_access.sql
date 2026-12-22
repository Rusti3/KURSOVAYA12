\set ON_ERROR_STOP on
begin;
set local role kino_web;
select replace(gen_random_uuid()::text,'-','') as nick,gen_random_uuid()::text as pwd \gset
select (not valid_password(:'nick',repeat('a',10))
        and not valid_password(:'nick',repeat(' ',10))
        and not valid_password(:'nick',upper(:'nick'))) as passwords_ok;

select sign_in(upper(:'nick'),:'pwd',true) as first_token,
       sign_in(left(:'nick',31),:'pwd',true) as other_token \gset
select (sign_in(:'nick',:'pwd',false) is not null
    and sign_in(:'nick',:'pwd'||'x',false) is null) as login_ok;
select set_config('kino.token',:'first_token',true) as session_key \gset
select viewer() as uid \gset

insert into ratings(user_id,movie_id,rating)
select :uid,movie_id,(array[5,4,5,5,4,4,5,4,4,3,5,4,5,3,4,5,3,4,5,4])[pos] from popular;
call recommend();
select (count(*)>0) as predictions_ok from recommendations where user_id=:uid;
select title,round(predicted_rating::numeric,4) as prediction
from recommendations order by predicted_rating desc,imdb_votes desc nulls last,movie_id limit 10;
select round(predicted_rating::numeric,5) as fight_club from recommendations where movie_id=2959;
update ratings set rating=4.5 where movie_id=356;
select (rating=4.5) as half_star_ok from ratings where movie_id=356;

select set_config('kino.token',:'other_token',true) as session_key \gset
with changed as (update ratings set rating=1 where user_id=:uid returning movie_id)
select (viewer()<>:uid and not exists(select from changed)
       and not exists(select from ratings)
       and not exists(select from predictions)
       and not exists(select from recommendations)
       and not exists(select from users where user_id=:uid)) as isolation_ok;
select (not has_table_privilege('predictions','INSERT,UPDATE,DELETE')
       and not has_column_privilege('users','password_hash','SELECT')
       and not has_table_privilege('sessions','SELECT')
       and not has_function_privilege('rebuild(integer)','EXECUTE')
       and not has_function_privilege('refine(integer,double precision)','EXECUTE')) as grants_ok;
select sign_out();
select (viewer() is null) as logout_ok;
rollback;
