-- Enforce positive catalogue selling prices and retain an audit record for every change.
-- Selling-price updates remain permission-gated and do not alter supplier costs.
CREATE OR REPLACE FUNCTION public.catalogue_update_selling_price(
  p_product_id uuid,
  p_selling_price numeric
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_old_price numeric;
BEGIN
  IF auth.uid() IS NULL
     OR NOT public.admin_has_permission('selling_prices.manage') THEN
    RAISE EXCEPTION 'Selling-price management permission required';
  END IF;

  IF p_product_id IS NULL
     OR p_selling_price IS NULL
     OR p_selling_price <= 0 THEN
    RAISE EXCEPTION 'A valid product and positive selling price are required';
  END IF;

  SELECT p.selling_price INTO v_old_price
  FROM public.products p
  WHERE p.id = p_product_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  UPDATE public.products
  SET selling_price = p_selling_price,
      updated_at = pg_catalog.now()
  WHERE id = p_product_id;

  INSERT INTO public.admin_activity_log(actor_user_id, action, details)
  VALUES (
    auth.uid(),
    'catalogue_selling_price_updated',
    pg_catalog.jsonb_build_object(
      'product_id', p_product_id,
      'previous_selling_price', v_old_price,
      'new_selling_price', p_selling_price
    )
  );

  RETURN true;
END;
$function$;