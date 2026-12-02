-- FrostTech Stage 3 Item 14: Statutory Expense Management
-- Adds classification metadata and immutable audit history around existing bookkeeping expenses.
-- Does not create, amend, approve, pay, or re-post any bookkeeping expense.

create table if not exists public.ft_statutory_expense_classifications (
  id uuid primary key default gen_random_uuid(),
  expense_id uuid not null unique
    references public.ft_bookkeeping_expenses(id) on delete restrict,
  classification_category text not null
    check (classification_category in (
      'cac_and_company_filings',
      'legal_search_and_due_diligence',
      'professional_compliance_services',
      'regulatory_licences_and_permits',
      'corporate_governance_and_secretarial',
      'statutory_penalties_and_interest',
      'other_corporate_regulatory'
    )),
  purpose text not null check (length(btrim(purpose)) between 3 and 1000),
  obligation_id uuid references public.ft_compliance_obligations(id) on delete restrict,
  filing_id uuid references public.ft_corporate_statutory_filings(id) on delete restrict,
  classification_notes text check (classification_notes is null or length(classification_notes) <= 2000),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_by uuid not null default auth.uid(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ft_statutory_expense_classification_events (
  id uuid primary key default gen_random_uuid(),
  classification_id uuid not null
    references public.ft_statutory_expense_classifications(id) on delete restrict,
  event_type text not null
    check (event_type in ('classification_created','classification_updated')),
  actor_user_id uuid,
  event_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists ft_stat_exp_class_events_idx
  on public.ft_statutory_expense_classification_events(classification_id, created_at desc);

alter table public.ft_statutory_expense_classifications enable row level security;
alter table public.ft_statutory_expense_classification_events enable row level security;

drop policy if exists ft_stat_exp_class_super_read on public.ft_statutory_expense_classifications;
create policy ft_stat_exp_class_super_read
  on public.ft_statutory_expense_classifications for select to authenticated
  using (public.is_super_admin());

drop policy if exists ft_stat_exp_class_super_insert on public.ft_statutory_expense_classifications;
create policy ft_stat_exp_class_super_insert
  on public.ft_statutory_expense_classifications for insert to authenticated
  with check (
    public.is_super_admin()
    and created_by = (select auth.uid())
    and updated_by = (select auth.uid())
  );

drop policy if exists ft_stat_exp_class_super_update on public.ft_statutory_expense_classifications;
create policy ft_stat_exp_class_super_update
  on public.ft_statutory_expense_classifications for update to authenticated
  using (public.is_super_admin())
  with check (
    public.is_super_admin()
    and created_by is not null
    and updated_by = (select auth.uid())
  );

drop policy if exists ft_stat_exp_class_events_super_read on public.ft_statutory_expense_classification_events;
create policy ft_stat_exp_class_events_super_read
  on public.ft_statutory_expense_classification_events for select to authenticated
  using (public.is_super_admin());

grant select, insert, update on public.ft_statutory_expense_classifications to authenticated;
grant select on public.ft_statutory_expense_classification_events to authenticated;
revoke all on public.ft_statutory_expense_classifications from anon;
revoke all on public.ft_statutory_expense_classification_events from anon;

create or replace function public.ft_touch_statutory_expense_classification()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end;
$function$;

revoke all on function public.ft_touch_statutory_expense_classification() from public, anon, authenticated;

drop trigger if exists ft_stat_exp_class_touch on public.ft_statutory_expense_classifications;
create trigger ft_stat_exp_class_touch
before update on public.ft_statutory_expense_classifications
for each row execute function public.ft_touch_statutory_expense_classification();

create or replace function public.ft_audit_statutory_expense_classification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_type text;
  v_snapshot jsonb;
  v_id uuid;
begin
  if tg_op = 'INSERT' then
    v_id := new.id;
    v_event_type := 'classification_created';
    v_snapshot := jsonb_build_object('new', to_jsonb(new));
  elsif tg_op = 'UPDATE' then
    v_id := new.id;
    v_event_type := 'classification_updated';
    v_snapshot := jsonb_build_object('old', to_jsonb(old), 'new', to_jsonb(new));
  else
    raise exception 'Unsupported statutory expense classification audit operation';
  end if;

  insert into public.ft_statutory_expense_classification_events
    (classification_id, event_type, actor_user_id, event_snapshot, created_at)
  values
    (v_id, v_event_type, auth.uid(), v_snapshot, now());

  return new;
end;
$function$;

revoke all on function public.ft_audit_statutory_expense_classification() from public, anon, authenticated;

drop trigger if exists ft_stat_exp_class_audit on public.ft_statutory_expense_classifications;
create trigger ft_stat_exp_class_audit
after insert or update on public.ft_statutory_expense_classifications
for each row execute function public.ft_audit_statutory_expense_classification();

create or replace view public.ft_statutory_expense_management_v
with (security_invoker = true)
as
select
  e.id as expense_id,
  e.expense_date,
  e.payee,
  e.description,
  e.amount,
  e.status as expense_status,
  e.payment_status,
  e.payment_date,
  e.payment_reference,
  e.payment_evidence_reference,
  e.payment_recorded_at,
  a.code as account_code,
  a.name as account_name,
  j.entry_number as journal_entry_number,
  j.status as journal_status,
  bt.transaction_date as bank_transaction_date,
  bt.reference as bank_transaction_reference,
  c.id as classification_id,
  c.classification_category,
  c.purpose as classification_purpose,
  c.obligation_id,
  o.obligation_ref,
  o.obligation_name,
  o.compliance_area,
  c.filing_id,
  f.filing_type,
  f.authority_name,
  f.filing_reference,
  f.status as filing_status,
  c.classification_notes,
  c.created_at as classified_at,
  coalesce(pr.reconciliation_count, 0) as statutory_reconciliation_count,
  coalesce(pr.reconciliations, '[]'::jsonb) as statutory_reconciliations
from public.ft_bookkeeping_expenses e
left join public.ft_bookkeeping_accounts a on a.id = e.account_id
left join public.ft_bookkeeping_journals j on j.id = e.journal_id
left join public.ft_bookkeeping_bank_transactions bt on bt.id = e.bank_transaction_id
left join public.ft_statutory_expense_classifications c on c.expense_id = e.id
left join public.ft_compliance_obligations o on o.id = c.obligation_id
left join public.ft_corporate_statutory_filings f on f.id = c.filing_id
left join lateral (
  select
    count(*)::integer as reconciliation_count,
    jsonb_agg(
      jsonb_build_object(
        'filing_id', r.filing_id,
        'filing_fee_amount', r.filing_fee_amount,
        'expense_amount', r.expense_amount,
        'bank_debit_amount', r.bank_debit_amount,
        'reconciliation_status', r.reconciliation_status,
        'payment_reference', r.payment_reference,
        'reconciled_at', r.reconciled_at
      ) order by r.created_at desc
    ) as reconciliations
  from public.ft_statutory_payment_reconciliations r
  where r.expense_id = e.id
) pr on true;

grant select on public.ft_statutory_expense_management_v to authenticated;
