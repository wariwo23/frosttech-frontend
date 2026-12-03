-- Stage 4 Item 4: protected read-only role and permission governance
-- Exposes the existing permission matrix to the verified Super Administrator only.
-- No permission grants, accounts, or appointment state are modified.

create or replace function public.admin_list_role_permission_matrix()
returns table(role text, permission text)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not public.is_super_admin() then
    raise exception 'Super Administrator access required';
  end if;

  return query
  select rp.role, rp.permission
  from public.admin_role_permissions rp
  order by rp.role, rp.permission;
end;
$function$;

revoke all on function public.admin_list_role_permission_matrix() from public, anon;
grant execute on function public.admin_list_role_permission_matrix() to authenticated;

create or replace function public.admin_list_permission_policy_coverage()
returns table(permission text, assigned_roles text, policy_count bigint)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not public.is_super_admin() then
    raise exception 'Super Administrator access required';
  end if;

  return query
  with used_permissions as (
    select
      m[1] as permission,
      count(*)::bigint as policy_count
    from pg_catalog.pg_policies p
    cross join lateral regexp_matches(
      coalesce(p.qual, '') || ' ' || coalesce(p.with_check, ''),
      $$admin_has_permission\('([^']+)'$$,
      'g'
    ) as m
    where p.schemaname = 'public'
    group by m[1]
  )
  select
    u.permission,
    coalesce(string_agg(distinct rp.role, ', ' order by rp.role), 'None') as assigned_roles,
    u.policy_count
  from used_permissions u
  left join public.admin_role_permissions rp
    on rp.permission = u.permission
  group by u.permission, u.policy_count
  order by u.permission;
end;
$function$;

revoke all on function public.admin_list_permission_policy_coverage() from public, anon;
grant execute on function public.admin_list_permission_policy_coverage() to authenticated;
