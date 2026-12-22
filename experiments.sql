\set ON_ERROR_STOP on
\if :{?quick}
\else
\set quick false
\endif
create schema fit;
create schema mf_compare;
create schema mf_bias;
revoke all on schema fit,mf_compare,mf_bias from public;


create table fit.ratings(
    user_id int, movie_id int, rating real, stamp timestamp,
    test boolean not null default (random()<0.05)
);
select setseed(0.42);
\if :quick
\set batches 5
insert into fit.ratings(user_id,movie_id,rating)
select u,m,1+(u*m+u+2*m)%5
from generate_series(1,80) u cross join generate_series(1,60) m;
\else
\set batches 50
\copy fit.ratings(user_id,movie_id,rating,stamp) from 'ratings.csv' csv header
\endif
alter table fit.ratings add column batch_id int;
update fit.ratings set batch_id=1+mod(user_id*31+movie_id*17,:batches) where not test;
create index on fit.ratings(batch_id) where not test;
analyze fit.ratings;

create table mf_compare.baselines as
with means as (
    select movie_id,avg(rating) as score from fit.ratings where not test group by movie_id
), overall as (
    select avg(rating) as mu from fit.ratings where not test
)
select count(*) as n,count(*) filter(where score is null) as no_movie,mu,
       sqrt(avg((rating-mu)^2)) as global_rmse,avg(abs(rating-mu)) as global_mae,
       sqrt(avg((rating-coalesce(score,mu))^2)) as movie_rmse,
       avg(abs(rating-coalesce(score,mu))) as movie_mae
from fit.ratings left join means using(movie_id) cross join overall
where test group by mu;
table mf_compare.baselines;

\ir train.sql

create table fit.metrics(
    dims int, with_bias boolean, epoch int, test boolean, n bigint,
    rmse float, mae float, r2 float, within_half_pct float, within_one_pct float,
    primary key(dims,with_bias,epoch,test)
);
create table fit.ranking(
    dims int, with_bias boolean, epoch int, viewers int, pairs bigint, correct_pct float,
    primary key(dims,with_bias,epoch)
);

create unlogged table fit.evaluated(user_id int,rating real,test boolean,prediction float,error float);
create unlogged table fit.held(user_id int,rating real,prediction float);
create procedure fit.measure(pass int)
language sql as $$
    truncate fit.evaluated, fit.held;
    insert into fit.evaluated
    select user_id,rating,test,prediction,rating-prediction as error from fit.scores;

    insert into fit.metrics
    select dims,with_bias,pass,test,count(*),sqrt(avg(error*error)),avg(abs(error)),
           1-avg(error*error)/nullif(var_pop(rating::float),0),
           avg((abs(error)<=0.5)::int)*100,avg((abs(error)<=1)::int)*100
    from fit.evaluated cross join fit.config group by dims,with_bias,test;

    insert into fit.held
    select user_id,rating,prediction from fit.evaluated where test;
    analyze fit.held;
    insert into fit.ranking
    select c.dims,c.with_bias,pass,count(*),sum(pairs),100*avg(correct)
    from fit.config c cross join (
        select a.user_id,count(*) as pairs,
               avg(0.5+0.5*sign(a.prediction-b.prediction)) as correct
        from fit.held a join fit.held b using(user_id)
        where a.rating>b.rating group by a.user_id
    ) per_user group by c.dims,c.with_bias;
$$;

create view mf_compare.results as
select * from fit.metrics where not with_bias order by dims,epoch,test;
create view mf_compare.ranking as
select * from fit.ranking where not with_bias order by dims,epoch;
create view mf_bias.results as
select t.epoch,a.rmse as train_rmse,t.rmse as test_rmse,t.mae as test_mae,t.r2,
       t.within_half_pct,t.within_one_pct,r.viewers,r.pairs,r.correct_pct
from fit.metrics t join fit.metrics a using(dims,with_bias,epoch)
join fit.ranking r using(dims,with_bias,epoch)
where t.with_bias and t.test and not a.test order by t.epoch;

call fit.initialize(4,false);
\set epochs 4
\ir epochs.sql
call fit.initialize(32,false);
\ir epochs.sql
call fit.initialize(32,true);
\set epochs 15
\ir epochs.sql
table mf_compare.results;
table mf_compare.ranking;
table mf_bias.results;
