-- Stage 5: Super Administrator read-only administrative and print audit feed.
-- Exposes only event metadata; record snapshots and snapshot hashes remain private.
create or replace function public.admin_security_audit_list(
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_limit integer default 100
)
returns table (
  record_group text,
  reference_id text,
  event_name text,
  workspace_key text,
  status text,
  actor_user_id uuid,
  target_user_id uuid,
  occurred_at timestamptz,
  print_sequence integer
)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not public.is_super_admin() then
    raise exception 'Super Administrator access required'
      using errcode = '42501';
  end if;

  if p_from is not null and p_to is not null and p_from >= p_to then
    raise exception 'The start date must be earlier than the end date';
  end if;

  return query
  select x.record_group, x.reference_id, x.event_name, x.workspace_key,
         x.status, x.actor_user_id, x.target_user_id, x.occurred_at,
         x.print_sequence
  from (
    select
      'admin_activity'::text as record_group,
      l.id::text as reference_id,
      l.action as event_name,
      null::text as workspace_key,
      null::text as status,
      l.actor_user_id,
      l.target_user_id,
      l.created_at as occurred_at,
      null::integer as print_sequence
    from public.admin_activity_log l
    where (p_from is null or l.created_at >= p_from)
      and (p_to is null or l.created_at < p_to)

    union all

    select
      'print_review'::text,
      r.id::text,
      r.record_type,
      r.workspace_key,
      r.status,
      coalesce(r.decided_by, r.viewed_by),
      null::uuid,
      coalesce(r.decided_at, r.viewed_at, r.created_at),
      r.print_count
    from public.admin_print_reviews r
    where (p_from is null or r.created_at >= p_from)
      and (p_to is null or r.created_at < p_to)

    union all

    select
      'print_event'::text,
      e.id::text,
      'print_authorized'::text,
      r.workspace_key,
      'printed'::text,
      e.printed_by,
      null::uuid,
      e.printed_at,
      e.print_sequence
    from public.admin_print_events e
    join public.admin_print_reviews r on r.id = e.review_id
    where (p_from is null or e.printed_at >= p_from)
      and (p_to is null or e.printed_at < p_to)
  ) as x
  order by x.occurred_at desc nulls last
  limit greatest(1, least(coalesce(p_limit, 100), 200));
end;
$function$;

revoke all on function public.admin_security_audit_list(timestamptz, timestamptz, integer)
  from public, anon;
grant execute on function public.admin_security_audit_list(timestamptz, timestamptz, integer)
  to authenticated;

comment on function public.admin_security_audit_list(timestamptz, timestamptz, integer)
  is 'Read-only Super Administrator audit feed for administrative activity and print review/authorization metadata. Excludes record snapshots and hashes.';
