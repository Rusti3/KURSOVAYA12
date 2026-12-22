analyze fit.p;
analyze fit.q;
select case when b<=:batches then format('call fit.step(%s)',b)
            else format('call fit.measure(%s)',e) end
from generate_series(1,:epochs) e cross join generate_series(1,:batches+1) b
order by e,b
\gexec
