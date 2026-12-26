-- Actorly daily leaderboard. Safe to run more than once.
-- Players never touch the table directly: everything goes through the three functions below.
create table if not exists public.sc_scores (
  puzzle_date  date        not null,
  user_token   uuid        not null,
  name         text        not null check (char_length(name) between 2 and 16),
  points       int         not null check (points between 0 and 900),
  seconds      int         not null check (seconds between 10 and 86400),
  wrong_count  int         not null default 0 check (wrong_count between 0 and 9999),
  movies       jsonb       not null,
  submitted_at timestamptz not null default now(),
  primary key (puzzle_date, user_token)
);
alter table public.sc_scores enable row level security;
revoke all on public.sc_scores from anon, authenticated;
create index if not exists sc_scores_points on public.sc_scores (puzzle_date, points desc, seconds);
create index if not exists sc_scores_speed  on public.sc_scores (puzzle_date, seconds, points desc);

-- One score per player per day. The first one stands; posting again only changes the name.
create or replace function public.sc_submit_score(p_date date, p_token uuid, p_name text, p_points int, p_seconds int, p_wrong int, p_movies jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_today date := ((now() at time zone 'America/New_York') - interval '1 minute')::date;
  v_name  text := btrim(regexp_replace(p_name, '\s+', ' ', 'g'));
begin
  if p_date is null or p_date not in (v_today, v_today - 1) then raise exception 'closed'; end if;
  if v_name is null or v_name !~ '^[[:alnum:] ._''-]{2,16}$'
     or regexp_replace(lower(v_name), '[^a-z]', '', 'g') ~ '(fuck|shit|cunt|nigg|fagg|rapist|hitler|nazi)' then raise exception 'bad_name'; end if;
  if jsonb_typeof(p_movies) is distinct from 'array' or jsonb_array_length(p_movies) <> 5 or length(p_movies::text) > 2000
    then raise exception 'bad_chain'; end if;
  insert into public.sc_scores (puzzle_date, user_token, name, points, seconds, wrong_count, movies)
  values (p_date, p_token, v_name, p_points, p_seconds, coalesce(p_wrong, 0), p_movies)
  on conflict (puzzle_date, user_token) do update set name = excluded.name;
end $$;

-- Top 20 by points and by speed, plus the caller's own ranks. Never returns anyone's token.
create or replace function public.sc_leaderboard(p_date date, p_token uuid)
returns json language sql stable security definer set search_path = '' as $$
  with r as (
    select name, points, seconds, user_token = p_token as me,
      row_number() over (order by points desc, seconds, submitted_at) as pr,
      row_number() over (order by seconds, points desc, submitted_at) as sr
    from public.sc_scores where puzzle_date = p_date
  )
  select json_build_object(
    'players', (select count(*) from r),
    'points', coalesce((select json_agg(json_build_object('rank', pr, 'name', name, 'points', points, 'seconds', seconds, 'me', me) order by pr) from r where pr <= 20 or me), '[]'),
    'speed',  coalesce((select json_agg(json_build_object('rank', sr, 'name', name, 'points', points, 'seconds', seconds, 'me', me) order by sr) from r where sr <= 20 or me), '[]'))
$$;

-- How often each movie was used in each spot
create or replace function public.sc_movie_picks(p_date date)
returns json language sql stable security definer set search_path = '' as $$
  select coalesce(json_agg(t), '[]') from (
    select (m.ord - 1)::int as pos, m.v->>'id' as id, min(m.v->>'title') as title, count(*)::int as n
    from public.sc_scores s, jsonb_array_elements(s.movies) with ordinality m(v, ord)
    where s.puzzle_date = p_date group by 1, 2
  ) t
$$;

revoke all on function public.sc_submit_score(date, uuid, text, int, int, int, jsonb), public.sc_leaderboard(date, uuid), public.sc_movie_picks(date) from public;
grant execute on function public.sc_submit_score(date, uuid, text, int, int, int, jsonb), public.sc_leaderboard(date, uuid), public.sc_movie_picks(date) to anon, authenticated;
