-- Enforce supplier and pricing readiness when an inactive physical catalogue product is activated.
-- Existing active catalogue products are not retroactively changed.
-- HVAC Services entries follow the service workflow and are exempt.
CREATE OR REPLACE FUNCTION public.catalogue_set_product_active(
  p_product_id uuid,
  p_is_active boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_old_active boolean;
  v_supplier_id uuid;
  v_selling_price numeric;
  v_category text;
BEGIN
  IF auth.uid() IS NULL
     OR NOT public.admin_has_permission('products.manage') THEN
    RAISE EXCEPTION 'Catalogue product-management permission required';
  END IF;

  IF p_product_id IS NULL OR p_is_active IS NULL THEN
    RAISE EXCEPTION 'A product and active status are required';
  END IF;

  SELECT p.is_active, p.supplier_id, p.selling_price, p.category
    INTO v_old_active, v_supplier_id, v_selling_price, v_category
  FROM public.products p
  WHERE p.id = p_product_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  IF v_old_active IS FALSE AND p_is_active IS TRUE
     AND v_category IS DISTINCT FROM 'HVAC Services' THEN
    IF v_selling_price IS NULL OR v_selling_price <= 0 THEN
      RAISE EXCEPTION 'Activation blocked: set a positive customer selling price first';
    END IF;

    IF v_supplier_id IS NULL THEN
      RAISE EXCEPTION 'Activation blocked: assign an approved supplier first';
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM public.suppliers s
      WHERE s.id = v_supplier_id
        AND s.is_active IS TRUE
        AND s.is_verified IS TRUE
        AND s.review_status = 'approved'
    ) THEN
      RAISE EXCEPTION 'Activation blocked: the assigned supplier must be active, verified and approved';
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM public.product_supplier_costs c
      WHERE c.product_id = p_product_id
        AND c.supplier_id = v_supplier_id
        AND c.is_selected IS TRUE
        AND c.supplier_cost > 0
    ) THEN
      RAISE EXCEPTION 'Activation blocked: save and select a positive supplier cost for the assigned supplier';
    END IF;
  END IF;

  UPDATE public.products
  SET is_active = p_is_active,
      updated_at = pg_catalog.now()
  WHERE id = p_product_id;

  INSERT INTO public.admin_activity_log(actor_user_id, action, details)
  VALUES (
    auth.uid(),
    'catalogue_product_status_updated',
    pg_catalog.jsonb_build_object(
      'product_id', p_product_id,
      'previous_is_active', v_old_active,
      'new_is_active', p_is_active,
      'activation_readiness_enforced',
        (v_old_active IS FALSE AND p_is_active IS TRUE
         AND v_category IS DISTINCT FROM 'HVAC Services')
    )
  );

  RETURN true;
END;
$function$;
