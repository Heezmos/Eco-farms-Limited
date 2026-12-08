alter table public.eco_sales_orders add column if not exists currency text not null default 'SLE';
alter table public.eco_invoices add column if not exists currency text not null default 'SLE';
alter table public.eco_payments add column if not exists currency text not null default 'SLE';
alter table public.eco_production_cycles add column if not exists currency text not null default 'SLE';
do $$
begin
 if not exists(select 1 from pg_constraint where conrelid='public.eco_sales_orders'::regclass and conname='eco_sales_orders_currency_check') then alter table public.eco_sales_orders add constraint eco_sales_orders_currency_check check(currency in ('SLE','USD')); end if;
 if not exists(select 1 from pg_constraint where conrelid='public.eco_invoices'::regclass and conname='eco_invoices_currency_check') then alter table public.eco_invoices add constraint eco_invoices_currency_check check(currency in ('SLE','USD')); end if;
 if not exists(select 1 from pg_constraint where conrelid='public.eco_payments'::regclass and conname='eco_payments_currency_check') then alter table public.eco_payments add constraint eco_payments_currency_check check(currency in ('SLE','USD')); end if;
 if not exists(select 1 from pg_constraint where conrelid='public.eco_production_cycles'::regclass and conname='eco_production_cycles_currency_check') then alter table public.eco_production_cycles add constraint eco_production_cycles_currency_check check(currency in ('SLE','USD')); end if;
end $$;
CREATE OR REPLACE FUNCTION public.ecofarms_queue_dvl_reporting_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_type text; v_payload jsonb; v_time timestamptz:=now(); v_id text;
begin
 if tg_table_name='eco_sales_orders' then
  v_type:=case when tg_op='INSERT' then 'order.created' else 'order.updated' end;
  v_id:=new.id::text;
  v_payload:=jsonb_build_object('order_id',new.id,'order_number',new.order_number,'buyer_id',new.buyer_id,'order_date',new.order_date,'subtotal',new.subtotal,'total_amount',new.total_amount,'status',new.status,'currency',new.currency,'financial_scope','order_value_not_cash_received');
  v_time:=new.updated_at;
 elsif tg_table_name='eco_invoices' then
  v_type:=case when tg_op='INSERT' then 'invoice.issued' else 'invoice.updated' end;
  v_id:=new.id::text;
  v_payload:=jsonb_build_object('invoice_id',new.id,'invoice_number',new.invoice_number,'order_id',new.order_id,'buyer_id',new.buyer_id,'issue_date',new.issue_date,'due_date',new.due_date,'amount',new.amount,'amount_paid',new.amount_paid,'balance',new.balance,'status',new.status,'currency',new.currency,'financial_scope','invoice_receivable_not_cash_received');
  v_time:=new.updated_at;
 elsif tg_table_name='eco_payments' then
  v_type:='payment.recorded'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('payment_id',new.id,'invoice_id',new.invoice_id,'receipt_number',new.receipt_number,'amount',new.amount,'payment_date',new.payment_date,'payment_method',new.payment_method,'reference',new.reference,'currency',new.currency,'financial_scope','manual_receipt_pending_settlement_reconciliation');
  v_time:=new.created_at;
 elsif tg_table_name='eco_deliveries' then
  v_type:='delivery.updated'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('delivery_id',new.id,'order_id',new.order_id,'delivery_number',new.delivery_number,'scheduled_date',new.scheduled_date,'status',new.status,'delivered_at',new.delivered_at);
  v_time:=new.updated_at;
 elsif tg_table_name='eco_production_cycles' then
  v_type:='production.updated'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('production_cycle_id',new.id,'cycle_code',new.cycle_code,'production_type',new.production_type,'farm_id',new.farm_id,'product_id',new.product_id,'status',new.status,'start_date',new.start_date,'expected_end_date',new.expected_end_date,'actual_end_date',new.actual_end_date,'planned_quantity',new.planned_quantity,'actual_quantity',new.actual_quantity,'output_unit',new.output_unit,'budget_amount',new.budget_amount,'actual_cost',new.actual_cost,'currency',new.currency,'financial_scope','production_budget_and_cost_estimates_not_profit');
  v_time:=new.updated_at;
 else return new;
 end if;
 insert into public.ecofarms_dvl_event_outbox(event_id,event_type,occurred_at,payload)
 values('ecofarms:'||tg_table_name||':'||v_id||':'||coalesce(v_time::text,now()::text),v_type,v_time,v_payload)
 on conflict(event_id) do nothing;
 return new;
end;
$function$
