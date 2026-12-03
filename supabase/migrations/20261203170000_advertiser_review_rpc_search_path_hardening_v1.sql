-- Harden advertiser review RPC execution context.
-- Authorization remains permission-based; direct browser table writes remain unavailable.

begin;
alter function public.admin_review_advertiser(uuid,text,text) set search_path = '';
alter function public.admin_review_advertiser_document(uuid,text,text) set search_path = '';
revoke all on function public.admin_review_advertiser(uuid,text,text) from public, anon;
grant execute on function public.admin_review_advertiser(uuid,text,text) to authenticated;
revoke all on function public.admin_review_advertiser_document(uuid,text,text) from public, anon;
grant execute on function public.admin_review_advertiser_document(uuid,text,text) to authenticated;
commit;
