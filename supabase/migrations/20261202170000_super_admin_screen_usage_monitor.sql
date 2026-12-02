-- Super Administrator screen usage monitor.
-- The equivalent schema was applied directly to production and verified before this migration file was committed.
create table if not exists public.admin_screen_usage (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  session_id uuid not null,
  screen_key text not null,
  opened_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  closed_at timestamptz,
  duration_seconds integer,
  created_at timestamptz not null default now(),
  constraint admin_screen_usage_key_check check (screen_key ~ '^[a-z0-9][a-z0-9._-]{0,79}$'),
  constraint admin_screen_usage_duration_check check (duration_seconds is null or duration_seconds >= 0),
  constraint admin_screen_usage_close_check check ((closed_at is null and duration_seconds is null) or (closed_at is not null and duration_seconds is not null)),
  constraint admin_screen_usage_actor_session_screen_unique unique(actor_user_id, session_id, screen_key)
);
alter table public.admin_screen_usage enable row level security;
revoke all on public.admin_screen_usage from anon, authenticated;
create index if not exists admin_screen_usage_opened_at_idx on public.admin_screen_usage(opened_at desc);
create index if not exists admin_screen_usage_screen_key_idx on public.admin_screen_usage(screen_key, opened_at desc);
create or replace function public.admin_screen_usage_open(p_screen_key text,p_session_id uuid)
returns uuid language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.is_super_admin() then raise exception 'Super Administrator access required' using errcode='42501'; end if;
 if p_screen_key is null or p_screen_key !~ '^[a-z0-9][a-z0-9._-]{0,79}$' or p_session_id is null then raise exception 'Invalid screen usage details' using errcode='22023'; end if;
 insert into public.admin_screen_usage(actor_user_id,session_id,screen_key) values(auth.uid(),p_session_id,p_screen_key)
 on conflict(actor_user_id,session_id,screen_key) do update set last_seen_at=now() returning id into v_id;
 return v_id;
end; $$;
create or replace function public.admin_screen_usage_close(p_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $$
declare v_closed timestamptz:=now();
begin
 if auth.uid() is null or not public.is_super_admin() then raise exception 'Super Administrator access required' using errcode='42501'; end if;
 update public.admin_screen_usage set last_seen_at=v_closed,closed_at=v_closed,
 duration_seconds=greatest(0,floor(extract(epoch from(v_closed-opened_at)))::integer)
 where id=p_id and actor_user_id=auth.uid() and closed_at is null;
 return found;
end; $$;
create or replace function public.admin_screen_usage_list(p_from timestamptz default null,p_to timestamptz default null,p_limit integer default 500)
returns table(id uuid,actor_user_id uuid,screen_key text,opened_at timestamptz,last_seen_at timestamptz,closed_at timestamptz,duration_seconds integer)
language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null or not public.is_super_admin() then raise exception 'Super Administrator access required' using errcode='42501'; end if;
 return query select u.id,u.actor_user_id,u.screen_key,u.opened_at,u.last_seen_at,u.closed_at,u.duration_seconds
 from public.admin_screen_usage u where (p_from is null or u.opened_at>=p_from) and (p_to is null or u.opened_at<p_to)
 order by u.opened_at desc limit greatest(1,least(coalesce(p_limit,500),1000));
end; $$;
revoke all on function public.admin_screen_usage_open(text,uuid) from public,anon;
revoke all on function public.admin_screen_usage_close(uuid) from public,anon;
revoke all on function public.admin_screen_usage_list(timestamptz,timestamptz,integer) from public,anon;
grant execute on function public.admin_screen_usage_open(text,uuid) to authenticated;
grant execute on function public.admin_screen_usage_close(uuid) to authenticated;
grant execute on function public.admin_screen_usage_list(timestamptz,timestamptz,integer) to authenticated;
