-- Treasury payment register security hardening v1
-- Restrict direct table API access; all user operations remain through guarded RPCs.
-- Explicitly preserve the historical workflow-test request but make it non-payable.
begin;

revoke all privileges on table
  public.ft_treasury_payment_requests,
  public.ft_treasury_payment_approvals,
  public.ft_treasury_payment_executions
from public, anon, authenticated;

create or replace function public.ft_record_general_payment_execution(
  p_request_id uuid,
  p_executed_amount numeric,
  p_execution_date date,
  p_payment_channel text,
  p_bank_reference text,
  p_evidence_reference text default null,
  p_evidence_document_id uuid default null,
  p_journal_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_request public.ft_treasury_payment_requests%rowtype;
  v_execution_id uuid;
  v_confirmed_total numeric;
begin
  v_role := public.admin_get_my_role();
  if v_user is null or v_role not in ('finance_admin','super_admin') then
    raise exception 'Finance Administrator or Super Administrator access is required';
  end if;

  if p_executed_amount is null or p_executed_amount <= 0
     or p_execution_date is null
     or nullif(trim(coalesce(p_payment_channel,'')),'') is null
     or nullif(trim(coalesce(p_bank_reference,'')),'') is null
     or (p_evidence_document_id is null and nullif(trim(coalesce(p_evidence_reference,'')),'') is null) then
    raise exception 'Execution requires a positive amount, date, channel, bank reference and evidence';
  end if;

  if length(p_bank_reference) > 160
     or length(coalesce(p_payment_channel,'')) > 80
     or length(coalesce(p_evidence_reference,'')) > 500 then
    raise exception 'Execution reference fields exceed the permitted length';
  end if;

  select * into v_request
  from public.ft_treasury_payment_requests
  where id = p_request_id
    and statutory_filing_id is null
    and payment_category in ('operating','payroll','capital','other')
  for update;

  if not found then
    raise exception 'General payment request not found';
  end if;

  if v_request.payment_request_ref = 'FT-PAY-20261130-132EBE86'
     or v_request.source_reference = 'STAGE2-ITEM2-TEST-001'
     or upper(v_request.payee_name) like '%DO NOT PAY%' then
    raise exception 'This workflow-test payment is permanently non-payable. No execution may be recorded.';
  end if;

  if v_request.request_status <> 'approved' then
    raise exception 'Only an approved and not-yet-fully-paid payment request can have an execution recorded';
  end if;

  if p_journal_id is not null and not exists (
    select 1 from public.ft_bookkeeping_journals j
    where j.id = p_journal_id and j.status = 'posted'
  ) then
    raise exception 'A linked bookkeeping journal must already be posted';
  end if;

  select coalesce(sum(executed_amount),0) into v_confirmed_total
  from public.ft_treasury_payment_executions
  where payment_request_id = p_request_id
    and execution_status = 'confirmed';

  if v_confirmed_total + p_executed_amount > v_request.amount then
    raise exception 'Confirmed executions cannot exceed the approved payment amount';
  end if;

  insert into public.ft_treasury_payment_executions(
    payment_request_id,execution_reference,executed_amount,execution_date,
    payment_channel,bank_reference,execution_status,journal_id,
    evidence_document_id,evidence_reference,recorded_by
  ) values (
    p_request_id,
    'FT-EXEC-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),
    p_executed_amount,p_execution_date,trim(p_payment_channel),
    trim(p_bank_reference),'confirmed',p_journal_id,
    p_evidence_document_id,nullif(trim(coalesce(p_evidence_reference,'')),''),v_user
  ) returning id into v_execution_id;

  v_confirmed_total := v_confirmed_total + p_executed_amount;
  if v_confirmed_total >= v_request.amount then
    update public.ft_treasury_payment_requests
    set request_status = 'paid', updated_at = now()
    where id = p_request_id;
  end if;

  insert into public.ft_treasury_events(
    event_type,entity_type,entity_id,event_details,actor_user_id
  ) values (
    'general_payment_execution_confirmed',
    'payment_execution',
    v_execution_id,
    jsonb_build_object(
      'request_id',p_request_id,
      'amount',p_executed_amount,
      'bank_reference',p_bank_reference,
      'journal_id',p_journal_id
    ),
    v_user
  );

  return v_execution_id;
end;
$function$;

revoke all on function public.ft_record_general_payment_execution(
  uuid,numeric,date,text,text,text,uuid,uuid
) from public, anon;

grant execute on function public.ft_record_general_payment_execution(
  uuid,numeric,date,text,text,text,uuid,uuid
) to authenticated;

commit;
