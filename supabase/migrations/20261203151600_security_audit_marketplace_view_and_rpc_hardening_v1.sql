-- Stage 4 Item 10: tighten public inventory view and helper function exposure.
-- Preserve the public active-advertisement feed; all referenced relations are schema-qualified.

ALTER VIEW public.ft_inventory_stock_balances
  SET (security_invoker = true);

REVOKE ALL ON TABLE public.ft_inventory_stock_balances FROM anon;
GRANT SELECT ON TABLE public.ft_inventory_stock_balances TO authenticated;

REVOKE EXECUTE ON FUNCTION public.frosttech_can_manage_customer_requests_v1() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frosttech_can_manage_customer_requests_v1() TO authenticated;

-- This function is intentionally public because the storefront displays only
-- paid, approved, production advertisements within their active dates.
-- Keep the endpoint, but remove mutable schemas from its resolution path.
ALTER FUNCTION public.get_frosttech_active_advertisements()
  SET search_path = '';
