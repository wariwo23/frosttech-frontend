-- Stage 4 Item 5: Operations & Customer Matters scoped case-management foundation.
-- Adds customer-support-specific permissions only to Operations.
-- Keeps identity due diligence and other customer.* policy domains separate.

insert into public.admin_role_permissions(role, permission)
values
 ('operations_admin','customer_support.read'),
 ('operations_admin','customer_support.manage')
on conflict (role, permission) do nothing;

do $policy_migration$
declare
  r record;
  v_roles text;
  v_using text;
  v_check text;
  v_sql text;
begin
  for r in
    select *
    from pg_catalog.pg_policies
    where schemaname = 'public'
      and (
        tablename like 'ft_crm_%'
        or tablename like 'ft_customer_support_%'
      )
      and (
        coalesce(qual,'') like '%customers.read%'
        or coalesce(qual,'') like '%customers.manage%'
        or coalesce(with_check,'') like '%customers.read%'
        or coalesce(with_check,'') like '%customers.manage%'
      )
      -- Case event history is append-only for departmental operators.
      and not (tablename = 'ft_customer_support_case_events' and cmd in ('UPDATE','DELETE'))
  loop
    select string_agg(quote_ident(role_name), ', ' order by role_name)
      into v_roles
    from unnest(r.roles) as role_name;

    v_using := case when r.qual is null then '' else
      ' USING (' || replace(replace(r.qual,
        'customers.read','customer_support.read'),
        'customers.manage','customer_support.manage') || ')'
    end;

    v_check := case when r.with_check is null then '' else
      ' WITH CHECK (' || replace(replace(r.with_check,
        'customers.read','customer_support.read'),
        'customers.manage','customer_support.manage') || ')'
    end;

    execute format('DROP POLICY %I ON %I.%I',
      r.policyname, r.schemaname, r.tablename);

    v_sql := format(
      'CREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s',
      r.policyname, r.schemaname, r.tablename,
      upper(r.permissive), r.cmd, v_roles, v_using, v_check
    );
    execute v_sql;
  end loop;
end;
$policy_migration$;

create or replace function public.ft_ops_create_customer_support_case(
  p_case_type text,
  p_subject text,
  p_description text,
  p_customer_name text,
  p_customer_email text default null,
  p_customer_phone text default null,
  p_priority text default 'normal',
  p_related_order_reference text default null,
  p_related_quotation_reference text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_id uuid := gen_random_uuid();
  v_reference text;
begin
  if auth.uid() is null
     or not public.admin_has_permission('customer_support.manage') then
    raise exception 'Operations customer-support permission required';
  end if;

  if nullif(trim(p_subject),'') is null
     or nullif(trim(p_description),'') is null
     or nullif(trim(p_customer_name),'') is null then
    raise exception 'Customer name, case subject and description are required';
  end if;

  if p_case_type not in (
    'general_enquiry','complaint','service_request','technical_support',
    'delivery_issue','billing_issue','refund_request','product_issue',
    'account_issue','other'
  ) then
    raise exception 'Invalid customer-support case type';
  end if;

  if coalesce(p_priority,'normal') not in ('low','normal','high','urgent','critical') then
    raise exception 'Invalid case priority';
  end if;

  v_reference := 'FT-CS-' || to_char(now() at time zone 'UTC','YYYYMMDD') ||
    '-' || upper(substr(replace(v_id::text,'-',''),1,8));

  insert into public.ft_customer_support_cases(
    id, case_reference, case_type, subject, description,
    customer_name, customer_email, customer_phone, source_channel,
    priority, status, assigned_department, created_by
  ) values (
    v_id, v_reference, p_case_type, trim(p_subject), trim(p_description),
    trim(p_customer_name), nullif(trim(p_customer_email),''),
    nullif(trim(p_customer_phone),''), 'admin',
    coalesce(p_priority,'normal'), 'open', 'operations', auth.uid()
  );

  insert into public.ft_customer_support_case_events(
    case_id,event_type,event_summary,event_details,actor_id
  ) values (
    v_id,'case_created','Customer-support case created',
    jsonb_build_object('case_reference',v_reference,'case_type',p_case_type,'priority',coalesce(p_priority,'normal')),
    auth.uid()
  );

  return v_id;
end;
$function$;

revoke all on function public.ft_ops_create_customer_support_case(text,text,text,text,text,text,text,text,text) from public, anon;
grant execute on function public.ft_ops_create_customer_support_case(text,text,text,text,text,text,text,text,text) to authenticated;

create or replace function public.ft_ops_update_customer_support_case(
  p_case_id uuid,
  p_status text,
  p_priority text,
  p_assigned_department text,
  p_resolution_summary text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_old public.ft_customer_support_cases%rowtype;
begin
  if auth.uid() is null
     or not public.admin_has_permission('customer_support.manage') then
    raise exception 'Operations customer-support permission required';
  end if;

  if p_status not in (
    'open','assigned','in_progress','awaiting_customer',
    'awaiting_third_party','resolved','closed','reopened','cancelled'
  ) then
    raise exception 'Invalid case status';
  end if;

  if p_priority not in ('low','normal','high','urgent','critical') then
    raise exception 'Invalid case priority';
  end if;

  if p_assigned_department not in (
    'operations','finance','supplier_management',
    'supplier_catalogue','advertisers_communications','super_admin'
  ) then
    raise exception 'Invalid assigned department';
  end if;

  select * into v_old
  from public.ft_customer_support_cases
  where id = p_case_id
  for update;

  if not found then
    raise exception 'Customer-support case not found';
  end if;

  update public.ft_customer_support_cases
  set status = p_status,
      priority = p_priority,
      assigned_department = p_assigned_department,
      resolution_summary = case
        when p_resolution_summary is null then resolution_summary
        else nullif(trim(p_resolution_summary),'')
      end,
      resolved_at = case
        when p_status = 'resolved' then coalesce(resolved_at,now())
        when p_status in ('reopened','open','assigned','in_progress','awaiting_customer','awaiting_third_party') then null
        else resolved_at
      end,
      closed_at = case
        when p_status = 'closed' then coalesce(closed_at,now())
        when p_status = 'reopened' then null
        else closed_at
      end,
      updated_at = now()
  where id = p_case_id;

  insert into public.ft_customer_support_case_events(
    case_id,event_type,event_summary,event_details,actor_id
  ) values (
    p_case_id,'case_updated','Customer-support case updated',
    jsonb_build_object(
      'old_status',v_old.status,'new_status',p_status,
      'old_priority',v_old.priority,'new_priority',p_priority,
      'old_department',v_old.assigned_department,'new_department',p_assigned_department
    ),auth.uid()
  );

  return true;
end;
$function$;

revoke all on function public.ft_ops_update_customer_support_case(uuid,text,text,text,text) from public, anon;
grant execute on function public.ft_ops_update_customer_support_case(uuid,text,text,text,text) to authenticated;

create or replace function public.ft_ops_add_customer_support_internal_note(
  p_case_id uuid,
  p_message_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_message_id uuid;
  v_sender_name text;
begin
  if auth.uid() is null
     or not public.admin_has_permission('customer_support.manage') then
    raise exception 'Operations customer-support permission required';
  end if;

  if nullif(trim(p_message_body),'') is null then
    raise exception 'Internal note cannot be empty';
  end if;

  if not exists (
    select 1 from public.ft_customer_support_cases where id = p_case_id
  ) then
    raise exception 'Customer-support case not found';
  end if;

  v_sender_name := coalesce(auth.jwt()->>'email','FrostTech Operations');

  insert into public.ft_customer_support_case_messages(
    case_id,sender_type,sender_user_id,sender_name,message_body,is_internal_note
  ) values (
    p_case_id,'admin',auth.uid(),v_sender_name,trim(p_message_body),true
  ) returning id into v_message_id;

  insert into public.ft_customer_support_case_events(
    case_id,event_type,event_summary,event_details,actor_id
  ) values (
    p_case_id,'internal_note_added','Internal case note added',
    jsonb_build_object('message_id',v_message_id),auth.uid()
  );

  return v_message_id;
end;
$function$;

revoke all on function public.ft_ops_add_customer_support_internal_note(uuid,text) from public, anon;
grant execute on function public.ft_ops_add_customer_support_internal_note(uuid,text) to authenticated;
