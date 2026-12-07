create schema if not exists private;
revoke all on schema private from public;
revoke all on schema private from anon;
grant usage on schema private to authenticated;

create or replace function private.ft_is_active_finance_admin_appointed()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $function$
  select public.is_super_admin()
     and exists (
       select 1
       from public.admin_accounts a
       join public.profiles p on p.id = a.user_id
       where a.role = 'finance_admin'
         and a.is_active = true
         and p.is_active = true
     );
$function$;

revoke all on function private.ft_is_active_finance_admin_appointed() from public;
revoke all on function private.ft_is_active_finance_admin_appointed() from anon;
grant execute on function private.ft_is_active_finance_admin_appointed() to authenticated;

create or replace function public.ft_bookkeeping_validate_reconciliation()
returns trigger
language plpgsql
set search_path to 'pg_catalog', 'public'
as $function$
declare
  v_ledger_account_id uuid;
  v_ledger_opening_balance numeric(18,2);
  v_ledger_closing_balance numeric(18,2);
  v_opening_balance numeric(18,2);
  v_statement_closing_balance numeric(18,2);
  v_bank_is_active boolean;
  v_document_storage_path text;
  v_snapshot_at timestamptz;
  v_finance_admin_appointed boolean;
begin
  if new.period_end < new.period_start then
    raise exception 'Reconciliation period end must not be before its start.';
  end if;

  if tg_op = 'INSERT' then
    if auth.uid() is null or not (public.is_super_admin() or public.admin_has_permission('bookkeeping.prepare')) then
      raise exception 'You are not authorised to prepare a financial reconciliation.';
    end if;
    new.prepared_by := auth.uid();
    new.approved_by := null;
    new.approved_at := null;
    new.ledger_snapshot_at := null;
    new.status := 'draft';
  else
    if old.status = 'approved' then
      raise exception 'Approved reconciliation records are immutable.';
    end if;
    if new.id is distinct from old.id or new.prepared_by is distinct from old.prepared_by then
      raise exception 'Reconciliation identity and preparer cannot be changed.';
    end if;
    if new.status = 'approved' then
      if not public.is_super_admin() then
        raise exception 'Only the Super Administrator may approve a reconciliation.';
      end if;
      if old.status <> 'submitted' then
        raise exception 'Only a submitted reconciliation can be approved.';
      end if;

      select private.ft_is_active_finance_admin_appointed()
        into v_finance_admin_appointed;

      if old.prepared_by is null then
        raise exception 'A reconciliation must have a recorded preparer before approval.';
      end if;
      if old.prepared_by = auth.uid() and v_finance_admin_appointed then
        raise exception 'A separate Finance Administrator must prepare the reconciliation while that role is appointed.';
      end if;

      if new.bank_account_id is distinct from old.bank_account_id
         or new.period_start is distinct from old.period_start
         or new.period_end is distinct from old.period_end
         or new.statement_closing_balance is distinct from old.statement_closing_balance
         or new.supporting_document_id is distinct from old.supporting_document_id
         or new.ledger_snapshot_at is distinct from old.ledger_snapshot_at then
        raise exception 'Submitted reconciliation details cannot be changed during approval.';
      end if;
      new.approved_by := auth.uid();
      new.approved_at := now();
    else
      if old.status <> 'draft' then
        raise exception 'A submitted reconciliation cannot be edited.';
      end if;
      if auth.uid() is null or not (public.is_super_admin() or public.admin_has_permission('bookkeeping.prepare')) then
        raise exception 'You are not authorised to edit a financial reconciliation.';
      end if;
      if new.status not in ('draft','submitted') then
        raise exception 'Invalid reconciliation status transition.';
      end if;
      new.approved_by := null;
      new.approved_at := null;
      if new.status = 'submitted' then
        new.ledger_snapshot_at := now();
      else
        new.ledger_snapshot_at := null;
      end if;
    end if;
  end if;

  select ba.ledger_account_id, ba.is_active
    into v_ledger_account_id, v_bank_is_active
  from public.ft_bookkeeping_bank_accounts ba
  where ba.id = new.bank_account_id;

  if v_ledger_account_id is null or v_bank_is_active is distinct from true then
    raise exception 'Select an active bank account linked to a bookkeeping ledger account.';
  end if;

  if new.supporting_document_id is null then
    raise exception 'A stored bank statement must be linked before a reconciliation can be saved.';
  end if;

  select d.statement_opening_balance, d.statement_closing_balance, d.storage_path
    into v_opening_balance, v_statement_closing_balance, v_document_storage_path
  from public.ft_bookkeeping_documents d
  where d.id = new.supporting_document_id
    and d.document_type = 'bank_statement'
    and d.related_record_id = new.bank_account_id;

  if not found then
    raise exception 'The supporting document must be a bank statement recorded for the selected bank account.';
  end if;

  if v_document_storage_path is null or btrim(v_document_storage_path) = '' then
    raise exception 'The bank statement file must first be uploaded to the protected document storage.';
  end if;

  if v_opening_balance is null or v_statement_closing_balance is null then
    raise exception 'The linked bank statement must have recorded opening and closing balances.';
  end if;

  if v_opening_balance < 0 or v_statement_closing_balance < 0 then
    raise exception 'Bank statement balances cannot be negative.';
  end if;

  new.statement_opening_balance := v_opening_balance;
  new.statement_closing_balance := v_statement_closing_balance;

  v_snapshot_at := coalesce(new.ledger_snapshot_at, new.created_at, now());

  select coalesce((
    select gl.running_balance
    from public.ft_bookkeeping_general_ledger gl
    where gl.account_id = v_ledger_account_id
      and gl.entry_date < new.period_start
      and gl.posted_at <= v_snapshot_at
    order by gl.entry_date desc, gl.entry_number desc, gl.journal_line_id desc
    limit 1
  ), 0)
  into v_ledger_opening_balance;

  select coalesce((
    select gl.running_balance
    from public.ft_bookkeeping_general_ledger gl
    where gl.account_id = v_ledger_account_id
      and gl.entry_date <= new.period_end
      and gl.posted_at <= v_snapshot_at
    order by gl.entry_date desc, gl.entry_number desc, gl.journal_line_id desc
    limit 1
  ), 0)
  into v_ledger_closing_balance;

  new.ledger_opening_balance := round(coalesce(v_ledger_opening_balance,0),2);
  new.opening_difference := round(new.statement_opening_balance - new.ledger_opening_balance,2);
  new.ledger_closing_balance := round(coalesce(v_ledger_closing_balance,0),2);
  new.difference := round(new.statement_closing_balance - new.ledger_closing_balance,2);

  return new;
end;
$function$;
