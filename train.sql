create unlogged table fit.p (
    user_id int, factor_id int, value float not null,
    primary key(user_id,factor_id)
);
create unlogged table fit.q (
    movie_id int, factor_id int, value float not null,
    primary key(movie_id,factor_id)
);
create unlogged table fit.bu (user_id int primary key, bias float not null);
create unlogged table fit.bi (movie_id int primary key, bias float not null);
create unlogged table fit.errors (user_id int, movie_id int, err float);
create unlogged table fit.movie_grad (movie_id int, factor_id int, grad float);
create table fit.config (dims int, with_bias boolean, mu float, rate float, reg float);

create procedure fit.initialize(d int, use_bias boolean)
language sql as $$
    truncate fit.p, fit.q, fit.bu, fit.bi, fit.config;
    insert into fit.config
    select d, use_bias, case when use_bias then avg(rating) else 0 end, 0.1, 0.035
    from fit.ratings where not test;

    insert into fit.bu select distinct user_id,0 from fit.ratings;
    insert into fit.bi select distinct movie_id,0 from fit.ratings;
    select setseed(0.42);
    insert into fit.p
    select user_id,k, (random()-0.5)*0.2
        + case when use_bias then 0 else sqrt(3.5/d) end
    from fit.bu cross join generate_series(1,d) k order by user_id,k;
    insert into fit.q
    select movie_id,k, (random()-0.5)*0.2
        + case when use_bias then 0 else sqrt(3.5/d) end
    from fit.bi cross join generate_series(1,d) k order by movie_id,k;
$$;

create view fit.scores as
select r.batch_id,r.user_id,r.movie_id,r.rating,r.test,
       c.mu + u.bias + m.bias + sum(p.value*q.value) as prediction
from fit.ratings r
join fit.bu u using(user_id)
join fit.bi m using(movie_id)
join fit.p p using(user_id)
join fit.q q on q.movie_id=r.movie_id and q.factor_id=p.factor_id
cross join fit.config c
group by r.batch_id,r.user_id,r.movie_id,r.rating,r.test,c.mu,u.bias,m.bias;

create procedure fit.step(b int)
language sql as $$
    truncate fit.errors, fit.movie_grad;
    insert into fit.errors
    select user_id,movie_id,rating-prediction
    from fit.scores where not test and batch_id=b;

    insert into fit.movie_grad
    select e.movie_id,p.factor_id,avg(e.err*p.value)
    from fit.errors e join fit.p p using(user_id)
    group by e.movie_id,p.factor_id;

    update fit.p p
    set value=p.value + c.rate*(g.grad-c.reg*p.value)
    from fit.config c, (
        select e.user_id,q.factor_id,avg(e.err*q.value) as grad
        from fit.errors e join fit.q q using(movie_id)
        group by e.user_id,q.factor_id
    ) g
    where p.user_id=g.user_id and p.factor_id=g.factor_id;

    update fit.q q
    set value=q.value + c.rate*(g.grad-c.reg*q.value)
    from fit.config c, fit.movie_grad g
    where q.movie_id=g.movie_id and q.factor_id=g.factor_id;

    update fit.bu u
    set bias=u.bias + c.rate*(g.grad-c.reg*u.bias)
    from fit.config c, (select user_id,avg(err) as grad from fit.errors group by user_id) g
    where c.with_bias and u.user_id=g.user_id;

    update fit.bi m
    set bias=m.bias + c.rate*(g.grad-c.reg*m.bias)
    from fit.config c, (select movie_id,avg(err) as grad from fit.errors group by movie_id) g
    where c.with_bias and m.movie_id=g.movie_id;
$$;
