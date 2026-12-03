-- Keep year-end closure unavailable until the accounting period has ended.
-- Preserve the original gate checks and add an explicit period-end eligibility flag.
begin;

alter function public.ft_get_year_end_close_gate()
  rename to ft_get_year_end_close_gate_pre_period_guard;

create or replace function public.ft_get_year_end_close_gate()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_original jsonb;
  v_result jsonb;
begin
  if auth.uid() is null or not public.is_super_admin() then
    raise exception 'Super Administrator access required' using errcode='42501';
  end if;

  v_original := public.ft_get_year_end_close_gate_pre_period_guard();

  select coalesce(
    jsonb_agg(
      (
        jsonb_set(
          jsonb_set(
            x.item,
            '{period_end_passed}',
            to_jsonb((x.item->>'end_date')::date < current_date),
            true
          ),
          '{period_close_eligible}',
          to_jsonb((x.item->>'end_date')::date < current_date),
          true
        )
      ) || jsonb_build_object(
        'close_gate_passed',
        coalesce((x.item->>'close_gate_passed')::boolean, false)
          and (x.item->>'end_date')::date < current_date
      )
      order by x.ordinality
    ),
    '[]'::jsonb
  )
  into v_result
  from jsonb_array_elements(coalesce(v_original, '[]'::jsonb))
       with ordinality as x(item, ordinality);

  return coalesce(v_result, '[]'::jsonb);
end;
$function$;

revoke all on function public.ft_get_year_end_close_gate() from public, anon;
grant execute on function public.ft_get_year_end_close_gate() to authenticated;

commit;
