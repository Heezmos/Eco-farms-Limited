create table if not exists public.ecofarms_dvl_event_outbox (
 id bigint generated always as identity primary key,
 event_id text not null unique,
 event_type text not null,
 occurred_at timestamptz not null default now(),
 payload jsonb not null check (jsonb_typeof(payload)='object'),
 delivery_status text not null default 'pending' check (delivery_status in ('pending','sending','delivered','failed','held')),
 attempts integer not null default 0 check (attempts>=0),
 next_attempt_at timestamptz not null default now(),
 last_attempt_at timestamptz,
 delivered_at timestamptz,
 last_error text,
 http_request_id bigint,
 dispatched_at timestamptz,
 created_at timestamptz not null default now()
);
create index if not exists ecofarms_dvl_outbox_pending_idx on public.ecofarms_dvl_event_outbox(next_attempt_at,created_at) where delivery_status in ('pending','failed');
create index if not exists ecofarms_dvl_outbox_sending_idx on public.ecofarms_dvl_event_outbox(dispatched_at) where delivery_status='sending';
alter table public.ecofarms_dvl_event_outbox enable row level security;
revoke all on public.ecofarms_dvl_event_outbox from public,anon,authenticated;
grant all on public.ecofarms_dvl_event_outbox to service_role;

create or replace function public.ecofarms_queue_dvl_reporting_event()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_type text; v_payload jsonb; v_time timestamptz:=now(); v_id text;
begin
 if tg_table_name='eco_sales_orders' then
  v_type:=case when tg_op='INSERT' then 'order.created' else 'order.updated' end; v_id:=new.id::text;
  v_payload:=jsonb_build_object('order_id',new.id,'order_number',new.order_number,'buyer_id',new.buyer_id,'order_date',new.order_date,'subtotal',new.subtotal,'total_amount',new.total_amount,'status',new.status,'currency',null,'financial_scope','order_value_not_cash_received_currency_unconfirmed'); v_time:=new.updated_at;
 elsif tg_table_name='eco_invoices' then
  v_type:=case when tg_op='INSERT' then 'invoice.issued' else 'invoice.updated' end; v_id:=new.id::text;
  v_payload:=jsonb_build_object('invoice_id',new.id,'invoice_number',new.invoice_number,'order_id',new.order_id,'buyer_id',new.buyer_id,'issue_date',new.issue_date,'due_date',new.due_date,'amount',new.amount,'amount_paid',new.amount_paid,'balance',new.balance,'status',new.status,'currency',null,'financial_scope','invoice_receivable_not_verified_cash_currency_unconfirmed'); v_time:=new.updated_at;
 elsif tg_table_name='eco_payments' then
  v_type:='payment.recorded'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('payment_id',new.id,'invoice_id',new.invoice_id,'receipt_number',new.receipt_number,'amount',new.amount,'payment_date',new.payment_date,'payment_method',new.payment_method,'reference',new.reference,'currency',null,'financial_scope','recorded_payment_currency_and_settlement_unverified'); v_time:=new.created_at;
 elsif tg_table_name='eco_deliveries' then
  v_type:='delivery.updated'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('delivery_id',new.id,'order_id',new.order_id,'delivery_number',new.delivery_number,'scheduled_date',new.scheduled_date,'status',new.status,'delivered_at',new.delivered_at); v_time:=new.updated_at;
 elsif tg_table_name='eco_production_cycles' then
  v_type:='production.updated'; v_id:=new.id::text;
  v_payload:=jsonb_build_object('production_cycle_id',new.id,'cycle_code',new.cycle_code,'production_type',new.production_type,'farm_id',new.farm_id,'product_id',new.product_id,'status',new.status,'start_date',new.start_date,'expected_end_date',new.expected_end_date,'actual_end_date',new.actual_end_date,'planned_quantity',new.planned_quantity,'actual_quantity',new.actual_quantity,'output_unit',new.output_unit,'budget_amount',new.budget_amount,'actual_cost',new.actual_cost,'currency',null,'financial_scope','production_budget_and_cost_currency_unconfirmed_not_profit'); v_time:=new.updated_at;
 else return new; end if;
 insert into public.ecofarms_dvl_event_outbox(event_id,event_type,occurred_at,payload)
 values('ecofarms:'||tg_table_name||':'||v_id||':'||coalesce(v_time::text,now()::text),v_type,v_time,v_payload)
 on conflict(event_id) do nothing;
 return new;
end; $$;

drop trigger if exists ecofarms_dvl_sales_order_event on public.eco_sales_orders;
create trigger ecofarms_dvl_sales_order_event after insert or update on public.eco_sales_orders for each row execute function public.ecofarms_queue_dvl_reporting_event();
drop trigger if exists ecofarms_dvl_invoice_event on public.eco_invoices;
create trigger ecofarms_dvl_invoice_event after insert or update on public.eco_invoices for each row execute function public.ecofarms_queue_dvl_reporting_event();
drop trigger if exists ecofarms_dvl_payment_event on public.eco_payments;
create trigger ecofarms_dvl_payment_event after insert on public.eco_payments for each row execute function public.ecofarms_queue_dvl_reporting_event();
drop trigger if exists ecofarms_dvl_delivery_event on public.eco_deliveries;
create trigger ecofarms_dvl_delivery_event after insert or update on public.eco_deliveries for each row execute function public.ecofarms_queue_dvl_reporting_event();
drop trigger if exists ecofarms_dvl_production_event on public.eco_production_cycles;
create trigger ecofarms_dvl_production_event after insert or update on public.eco_production_cycles for each row execute function public.ecofarms_queue_dvl_reporting_event();

create or replace function public.dispatch_ecofarms_dvl_reporting_events()
returns void language plpgsql security definer set search_path=''
as $$
declare v_url text; v_token text; v_gateway_key text; v_event record; v_response record; v_req bigint; v_attempts integer;
begin
 select decrypted_secret into v_url from vault.decrypted_secrets where name='dvl_management_hub_events_url' limit 1;
 select decrypted_secret into v_token from vault.decrypted_secrets where name='dvl_ingest_token_ecofarms' limit 1;
 select decrypted_secret into v_gateway_key from vault.decrypted_secrets where name='dvl_management_hub_publishable_key' limit 1;
 if coalesce(v_url,'')='' or coalesce(v_token,'')='' or coalesce(v_gateway_key,'')='' then return; end if;
 for v_response in select o.id,o.attempts,r.status_code,r.error_msg,r.timed_out from public.ecofarms_dvl_event_outbox o left join net._http_response r on r.id=o.http_request_id where o.delivery_status='sending' and (r.id is not null or o.dispatched_at<now()-interval '10 minutes') for update of o skip locked loop
  if v_response.status_code between 200 and 299 then update public.ecofarms_dvl_event_outbox set delivery_status='delivered',delivered_at=now(),last_error=null where id=v_response.id;
  else v_attempts:=greatest(v_response.attempts,1); update public.ecofarms_dvl_event_outbox set delivery_status=case when v_attempts>=12 then 'held' else 'failed' end,last_error=left(coalesce(v_response.error_msg,case when v_response.timed_out then 'Management Hub request timed out' when v_response.status_code is not null then 'Management Hub returned HTTP '||v_response.status_code::text else 'No HTTP response within 10 minutes' end),500),last_attempt_at=now(),next_attempt_at=now()+make_interval(mins=>least(60,power(2,least(v_attempts,6))::integer)) where id=v_response.id; end if;
 end loop;
 for v_event in select id,event_id,event_type,occurred_at,payload,attempts from public.ecofarms_dvl_event_outbox where delivery_status in ('pending','failed') and attempts<12 and next_attempt_at<=now() order by created_at for update skip locked limit 20 loop
  begin
   v_req:=net.http_post(url:=v_url,body:=jsonb_build_object('sourceKey','ecofarms','eventId',v_event.event_id,'eventType',v_event.event_type,'schemaVersion',1,'occurredAt',v_event.occurred_at,'payload',v_event.payload),headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||v_gateway_key,'apikey',v_gateway_key,'x-dvl-source-token',v_token),timeout_milliseconds:=10000);
   update public.ecofarms_dvl_event_outbox set delivery_status='sending',http_request_id=v_req,dispatched_at=now(),attempts=attempts+1,last_attempt_at=now(),last_error=null where id=v_event.id;
  exception when others then v_attempts:=v_event.attempts+1; update public.ecofarms_dvl_event_outbox set delivery_status=case when v_attempts>=12 then 'held' else 'failed' end,attempts=v_attempts,last_attempt_at=now(),last_error=left(sqlerrm,500),next_attempt_at=now()+make_interval(mins=>least(60,power(2,least(v_attempts,6))::integer)) where id=v_event.id; end;
 end loop;
end; $$;
revoke all on function public.dispatch_ecofarms_dvl_reporting_events() from public,anon,authenticated;
grant execute on function public.dispatch_ecofarms_dvl_reporting_events() to postgres;
do $$ declare v_job bigint; begin select jobid into v_job from cron.job where jobname='ecofarms-dvl-reporting-dispatch'; if v_job is not null then perform cron.unschedule(v_job); end if; perform cron.schedule('ecofarms-dvl-reporting-dispatch','*/5 * * * *','select public.dispatch_ecofarms_dvl_reporting_events();'); end $$;