-- Stage 4 Item 7: ensure bookkeeping reporting views enforce caller privileges and RLS.
-- PostgreSQL 17 supports security_invoker views. Base tables already have RLS policies
-- granting SELECT only to authenticated Super Admins and Finance Admins with bookkeeping.read.

begin;

alter view public.ft_bookkeeping_general_ledger
  set (security_invoker = true);
alter view public.ft_bookkeeping_trial_balance
  set (security_invoker = true);
alter view public.ft_bookkeeping_income_statement
  set (security_invoker = true);
alter view public.ft_bookkeeping_financial_position
  set (security_invoker = true);

-- Remove broad default/view-owner grants. These report views are read-only.
revoke all privileges on table
  public.ft_bookkeeping_general_ledger,
  public.ft_bookkeeping_trial_balance,
  public.ft_bookkeeping_income_statement,
  public.ft_bookkeeping_financial_position
from public, anon, authenticated;

grant select on table
  public.ft_bookkeeping_general_ledger,
  public.ft_bookkeeping_trial_balance,
  public.ft_bookkeeping_income_statement,
  public.ft_bookkeeping_financial_position
to authenticated;

commit;
