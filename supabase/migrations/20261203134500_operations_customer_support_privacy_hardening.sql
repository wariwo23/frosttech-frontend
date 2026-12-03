-- Keep the general CRM register on its pre-existing customer permissions.
-- The new Operations permission is intended for support case handling only.
do $restore_crm$
declare r record; v_using text; v_check text; v_roles text;
begin
 for r in
  select * from pg_catalog.pg_policies
  where schemaname='public' and tablename like 'ft_crm_%'
 loop
  select string_agg(quote_ident(role_name), ', ' order by role_name)
  into v_roles from unnest(r.roles) as role_name;
  v_using:=case when r.qual is null then '' else
   ' USING ('||replace(replace(r.qual,'customer_support.read','customers.read'),'customer_support.manage','customers.manage')||')' end;
  v_check:=case when r.with_check is null then '' else
   ' WITH CHECK ('||replace(replace(r.with_check,'customer_support.read','customers.read'),'customer_support.manage','customers.manage')||')' end;
  execute format('DROP POLICY %I ON %I.%I',r.policyname,r.schemaname,r.tablename);
  execute format('CREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s',
   r.policyname,r.schemaname,r.tablename,upper(r.permissive),r.cmd,v_roles,v_using,v_check);
 end loop;
end;
$restore_crm$;

create or replace function public.ft_ops_list_customer_support_internal_notes(p_case_id uuid)
returns table(sender_name text,message_body text,sent_at timestamptz)
language plpgsql
security definer
set search_path=''
as $function$
begin
 if auth.uid() is null or not public.admin_has_permission('customer_support.read') then
  raise exception 'Operations customer-support read permission required';
 end if;
 if not exists(select 1 from public.ft_customer_support_cases where id=p_case_id) then
  raise exception 'Customer-support case not found';
 end if;
 return query
 select m.sender_name,m.message_body,m.sent_at
 from public.ft_customer_support_case_messages m
 where m.case_id=p_case_id and m.is_internal_note=true
 order by m.sent_at asc;
end;
$function$;
revoke all on function public.ft_ops_list_customer_support_internal_notes(uuid) from public,anon;
grant execute on function public.ft_ops_list_customer_support_internal_notes(uuid) to authenticated;
