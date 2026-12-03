begin;

create unique index if not exists frosttech_supplier_settlement_items_order_item_uidx
  on public.frosttech_supplier_settlement_items(order_item_id);

create or replace function public.frosttech_finance_prepare_supplier_settlement(
  p_supplier_id uuid,
  p_order_item_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_profile public.frosttech_supplier_tax_profiles%rowtype;
  v_rule public.frosttech_tax_rules%rowtype;
  v_settlement_id uuid;
  v_gross numeric(14,2);
  v_base numeric(14,2);
  v_wht numeric(14,2);
  v_net numeric(14,2);
  v_count integer;
  v_now timestamptz := now();
begin
  if auth.uid() is null or not (public.is_super_admin() or public.admin_has_permission('supplier_settlements.prepare')) then
    raise exception 'Finance Administrator or Super Administrator access is required';
  end if;
  if p_supplier_id is null or coalesce(array_length(p_order_item_ids,1),0)=0 or array_length(p_order_item_ids,1)>500 then
    raise exception 'Select between 1 and 500 order items';
  end if;
  if (select count(distinct x) from unnest(p_order_item_ids) x) <> array_length(p_order_item_ids,1) then
    raise exception 'Duplicate order items are not allowed';
  end if;
  select * into v_profile from public.frosttech_supplier_tax_profiles
  where supplier_id=p_supplier_id and verification_status='verified' for share;
  if not found then raise exception 'Supplier tax profile must be verified before settlement'; end if;
  if not exists(select 1 from public.suppliers s where s.id=p_supplier_id and s.is_active and s.is_verified and s.review_status='approved') then
    raise exception 'Supplier must be active, verified and approved';
  end if;
  if exists(
    select 1 from unnest(p_order_item_ids) x
    left join public.order_items oi on oi.id=x
    left join public.orders o on o.id=oi.order_id
    where oi.id is null or o.status not in ('delivered','completed')
  ) then raise exception 'Every selected item must belong to a delivered or completed order'; end if;
  if exists(
    select 1 from unnest(p_order_item_ids) x
    join public.order_items oi on oi.id=x
    join public.orders o on o.id=oi.order_id
    left join public.frosttech_direct_order_item_sourcing ds on ds.order_item_id=oi.id
    where coalesce(ds.supplier_id,o.supplier_id) is distinct from p_supplier_id
      or coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost) is null
      or coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost)<=0
  ) then raise exception 'Selected items do not have complete supplier assignment and positive cost records for this supplier'; end if;
  if exists(select 1 from public.frosttech_supplier_settlement_items si where si.order_item_id=any(p_order_item_ids)) then
    raise exception 'One or more order items have already been included in a settlement';
  end if;
  select round(coalesce(sum(oi.quantity*coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost)),0),2),count(*)
  into v_gross,v_count
  from unnest(p_order_item_ids) x
  join public.order_items oi on oi.id=x
  left join public.frosttech_direct_order_item_sourcing ds on ds.order_item_id=oi.id;
  if v_count<>array_length(p_order_item_ids,1) or v_gross<=0 then raise exception 'Settlement source records are incomplete'; end if;
  select * into v_rule from public.frosttech_tax_rules
  where is_active and tax_type='WHT' and direction in ('outbound','both')
    and transaction_category='supplier_settlement'
    and tax_classification=v_profile.tax_classification
    and entity_type in ('any',v_profile.entity_type)
    and residency_status in ('any',v_profile.residency_status)
    and effective_from<=v_now and (effective_until is null or effective_until>v_now)
  order by (entity_type<>'any') desc,(residency_status<>'any') desc,effective_from desc limit 1;
  if not found then raise exception 'No effective WHT rule matches this verified supplier profile; Super Admin must configure one'; end if;
  v_base:=case v_rule.calculation_basis when 'taxable_base' then v_gross when 'gross_amount' then v_gross when 'net_amount' then v_gross end;
  v_wht:=round(v_base*v_rule.rate/100,2); v_net:=v_gross-v_wht;
  insert into public.frosttech_supplier_settlements(
    supplier_id,gross_entitlement,wht_base,wht_rate,wht_amount,net_payable,tax_rule_snapshot,prepared_by,status
  ) values(
    p_supplier_id,v_gross,v_base,v_rule.rate,v_wht,v_net,
    jsonb_build_object('tax_rule_id',v_rule.id,'tax_type',v_rule.tax_type,'tax_classification',v_rule.tax_classification,
      'rate',v_rule.rate,'calculation_basis',v_rule.calculation_basis,'vat_mode',v_rule.vat_mode,
      'legal_reference',v_rule.legal_reference,'effective_from',v_rule.effective_from,'effective_until',v_rule.effective_until,
      'entity_type',v_rule.entity_type,'residency_status',v_rule.residency_status),auth.uid(),'draft'
  ) returning id into v_settlement_id;
  insert into public.frosttech_supplier_settlement_items(
    settlement_id,source_type,order_item_id,description,quantity,unit_cost,line_total,supplier_assignment_snapshot
  )
  select v_settlement_id,'order_item',oi.id,oi.product_name,oi.quantity,
    coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost),
    round(oi.quantity*coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost),2),
    jsonb_build_object('supplier_id',p_supplier_id,'order_id',o.id,'order_number',o.order_number,
      'assignment_source',case when ds.order_item_id is not null then 'direct_order_sourcing' else 'order_supplier' end,
      'supplier_unit_cost',coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost),
      'assigned_by',ds.assigned_by,'assigned_at',ds.assigned_at,'costed_by',ds.costed_by,'costed_at',ds.costed_at)
  from unnest(p_order_item_ids) x
  join public.order_items oi on oi.id=x
  join public.orders o on o.id=oi.order_id
  left join public.frosttech_direct_order_item_sourcing ds on ds.order_item_id=oi.id;
  insert into public.frosttech_tax_assessments(
    transaction_type,transaction_id,direction,tax_type,tax_rule_id,taxable_base,applied_rate,tax_amount,
    gross_amount,net_amount,rule_snapshot,assessed_by
  ) values('supplier_settlement',v_settlement_id,'outbound','WHT',v_rule.id,v_base,v_rule.rate,v_wht,v_gross,v_net,
    jsonb_build_object('tax_rule_id',v_rule.id,'tax_classification',v_rule.tax_classification,
      'calculation_basis',v_rule.calculation_basis,'legal_reference',v_rule.legal_reference),auth.uid());
  insert into public.frosttech_supplier_settlement_audit(settlement_id,actor_id,action,new_data)
  values(v_settlement_id,auth.uid(),'prepared',jsonb_build_object(
    'gross_entitlement',v_gross,'wht_rate',v_rule.rate,'wht_amount',v_wht,'net_payable',v_net,
    'item_count',v_count,'source_type','order_item'));
  return jsonb_build_object('success',true,'settlement_id',v_settlement_id,'gross_entitlement',v_gross,
    'wht_rate',v_rule.rate,'wht_amount',v_wht,'net_payable',v_net,'item_count',v_count,'status','draft');
end;
$function$;

create or replace function public.frosttech_super_admin_approve_supplier_settlement(
  p_settlement_id uuid,p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_row public.frosttech_supplier_settlements%rowtype;
  v_profile public.frosttech_supplier_tax_profiles%rowtype;
  v_rule public.frosttech_tax_rules%rowtype;
  v_item_count integer;
  v_item_total numeric(14,2);
  v_rule_id uuid;
begin
  if auth.uid() is null or not public.is_super_admin() then raise exception 'Super Administrator approval is required'; end if;
  if p_settlement_id is null or length(coalesce(p_reason,''))>1000 then raise exception 'A valid settlement is required'; end if;
  select * into v_row from public.frosttech_supplier_settlements where id=p_settlement_id for update;
  if not found then raise exception 'Settlement not found'; end if;
  if v_row.status<>'submitted' then raise exception 'Only submitted settlements can be approved'; end if;
  if v_row.prepared_by=auth.uid() then raise exception 'The preparer cannot approve their own settlement'; end if;
  select * into v_profile from public.frosttech_supplier_tax_profiles where supplier_id=v_row.supplier_id for share;
  if not found or v_profile.verification_status<>'verified' or v_profile.verified_by is null or v_profile.verified_at is null then
    raise exception 'Supplier tax profile must remain verified at approval';
  end if;
  if not exists(select 1 from public.suppliers s where s.id=v_row.supplier_id and s.is_active and s.is_verified and s.review_status='approved') then
    raise exception 'Supplier must remain active, verified and approved at settlement approval';
  end if;
  if v_row.tax_rule_snapshot->>'tax_rule_id' is null then raise exception 'Settlement is missing its effective tax-rule snapshot'; end if;
  v_rule_id:=(v_row.tax_rule_snapshot->>'tax_rule_id')::uuid;
  select * into v_rule from public.frosttech_tax_rules where id=v_rule_id;
  if not found or not v_rule.is_active or v_rule.tax_type<>'WHT' or v_rule.direction not in ('outbound','both')
    or v_rule.transaction_category<>'supplier_settlement' or v_rule.tax_classification<>v_profile.tax_classification
    or v_rule.entity_type not in ('any',v_profile.entity_type) or v_rule.residency_status not in ('any',v_profile.residency_status)
    or v_rule.effective_from>v_row.prepared_at or (v_rule.effective_until is not null and v_rule.effective_until<=v_row.prepared_at)
    or v_rule.rate<>v_row.wht_rate or (v_row.tax_rule_snapshot->>'rate')::numeric<>v_row.wht_rate
    or v_row.tax_rule_snapshot->>'calculation_basis'<>v_rule.calculation_basis then
    raise exception 'The settlement tax-rule snapshot no longer reconciles to the verified supplier profile and preparation date';
  end if;
  select count(*),coalesce(round(sum(si.line_total),2),0) into v_item_count,v_item_total
  from public.frosttech_supplier_settlement_items si where si.settlement_id=p_settlement_id and si.source_type='order_item';
  if v_item_count=0 or v_item_total<>v_row.gross_entitlement then raise exception 'Settlement items do not reconcile to the gross entitlement'; end if;
  if exists(
    select 1 from public.frosttech_supplier_settlement_items si
    left join public.order_items oi on oi.id=si.order_item_id
    left join public.orders o on o.id=oi.order_id
    left join public.frosttech_direct_order_item_sourcing ds on ds.order_item_id=oi.id
    where si.settlement_id=p_settlement_id and (
      si.source_type<>'order_item' or oi.id is null or o.status not in ('delivered','completed')
      or coalesce(ds.supplier_id,o.supplier_id) is distinct from v_row.supplier_id
      or coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost) is null
      or coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost)<=0
      or si.quantity is distinct from oi.quantity or si.description is distinct from oi.product_name
      or si.unit_cost is distinct from coalesce(ds.supplier_unit_cost,oi.supplier_unit_cost)
      or si.line_total is distinct from round(si.quantity*si.unit_cost,2)
    )
  ) then raise exception 'One or more settlement source order items, supplier assignments, costs or completion statuses have changed'; end if;
  if v_row.wht_base<>v_row.gross_entitlement or v_row.wht_amount<>round(v_row.wht_base*v_row.wht_rate/100,2)
    or v_row.net_payable<>v_row.gross_entitlement-v_row.wht_amount then
    raise exception 'Settlement tax and net payable calculations do not reconcile';
  end if;
  update public.frosttech_supplier_settlements set status='approved',approved_by=auth.uid(),approved_at=now(),updated_at=now()
  where id=p_settlement_id;
  insert into public.frosttech_supplier_settlement_audit(settlement_id,actor_id,action,old_data,new_data,reason)
  values(p_settlement_id,auth.uid(),'approved',jsonb_build_object('status',v_row.status),
    jsonb_build_object('status','approved','approved_by',auth.uid(),'approved_at',now(),
      'verified_tax_profile',true,'validated_order_items',v_item_count,'gross_entitlement',v_item_total,'tax_rule_id',v_rule_id),
    nullif(trim(coalesce(p_reason,'')),''));
  return jsonb_build_object('success',true,'settlement_id',p_settlement_id,'status','approved',
    'validated_order_items',v_item_count,'gross_entitlement',v_item_total);
end;
$function$;

revoke all on function public.frosttech_finance_prepare_supplier_settlement(uuid,uuid[]) from public,anon;
grant execute on function public.frosttech_finance_prepare_supplier_settlement(uuid,uuid[]) to authenticated;
revoke all on function public.frosttech_super_admin_approve_supplier_settlement(uuid,text) from public,anon;
grant execute on function public.frosttech_super_admin_approve_supplier_settlement(uuid,text) to authenticated;
commit;
