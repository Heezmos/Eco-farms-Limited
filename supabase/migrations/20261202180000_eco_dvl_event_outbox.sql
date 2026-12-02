-- Ecofarms -> DVL Management Hub transactional event outbox.
-- This exports order/invoice/payment evidence without buyer or staff PII.
-- Currency is deliberately null until Ecofarms configures a verified ledger currency.

create table if not exists public.eco_dvl_event_outbox (
  id bigint generated always as identity primary key,
  event_id text not null unique,
  event_type text not null,
  occurred_at timestamptz not null default now(),
  currency text,
  payload jsonb not null check (jsonb_typeof(payload)='object'),
  delivery_status text not null default 'pending'
    check (delivery_status in ('pending','delivered','failed','held')),
  attempts integer not null default 0 check (attempts>=0),
  last_attempt_at timestamptz,
  delivered_at timestamptz,
  last_error text,
  created_at timestamptz not null default now()
);
create index if not exists eco_dvl_outbox_pending_idx
  on public.eco_dvl_event_outbox(created_at)
  where delivery_status in ('pending','failed');
alter table public.eco_dvl_event_outbox enable row level security;
revoke all on public.eco_dvl_event_outbox from anon,authenticated;
grant all on public.eco_dvl_event_outbox to service_role;

create or replace function public.eco_queue_dvl_event()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare
  d jsonb := to_jsonb(new);
  event_kind text;
  payload jsonb;
  key text;
  occurred timestamptz := now();
begin
  if tg_table_name='eco_sales_orders' then
    event_kind := case when tg_op='INSERT' then 'order.created' else 'order.updated' end;
    payload := jsonb_strip_nulls(jsonb_build_object(
      'order_id',d->>'id','order_number',d->>'order_number',
      'order_date',d->>'order_date','requested_delivery_date',d->>'requested_delivery_date',
      'subtotal',d->>'subtotal','total_amount',d->>'total_amount','status',d->>'status',
      'currency_verified',false));
    occurred := coalesce(nullif(d->>'updated_at','')::timestamptz,nullif(d->>'created_at','')::timestamptz,now());
    key := 'ecofarms:order:'||coalesce(d->>'id','unknown')||':'||md5(payload::text);
  elsif tg_table_name='eco_invoices' then
    event_kind := case when tg_op='INSERT' then 'invoice.issued' else 'invoice.updated' end;
    payload := jsonb_strip_nulls(jsonb_build_object(
      'invoice_id',d->>'id','invoice_number',d->>'invoice_number',
      'order_id',d->>'order_id','issue_date',d->>'issue_date','due_date',d->>'due_date',
      'amount',d->>'amount','amount_paid',d->>'amount_paid','balance',d->>'balance',
      'status',d->>'status','currency_verified',false));
    occurred := coalesce(nullif(d->>'updated_at','')::timestamptz,nullif(d->>'created_at','')::timestamptz,now());
    key := 'ecofarms:invoice:'||coalesce(d->>'id','unknown')||':'||md5(payload::text);
  elsif tg_table_name='eco_payments' then
    event_kind := 'payment.recorded';
    payload := jsonb_strip_nulls(jsonb_build_object(
      'payment_id',d->>'id','invoice_id',d->>'invoice_id',
      'receipt_number',d->>'receipt_number','amount',d->>'amount',
      'payment_date',d->>'payment_date','payment_method',d->>'payment_method',
      'reference',d->>'reference','currency_verified',false));
    occurred := coalesce(nullif(d->>'created_at','')::timestamptz,now());
    key := 'ecofarms:payment:'||coalesce(d->>'id','unknown')||':'||md5(payload::text);
  else
    return new;
  end if;
  insert into public.eco_dvl_event_outbox(event_id,event_type,occurred_at,currency,payload)
  values(key,event_kind,occurred,null,payload)
  on conflict(event_id) do nothing;
  return new;
end;
$$;

drop trigger if exists eco_dvl_order_event on public.eco_sales_orders;
create trigger eco_dvl_order_event after insert or update on public.eco_sales_orders
for each row execute function public.eco_queue_dvl_event();
drop trigger if exists eco_dvl_invoice_event on public.eco_invoices;
create trigger eco_dvl_invoice_event after insert or update on public.eco_invoices
for each row execute function public.eco_queue_dvl_event();
drop trigger if exists eco_dvl_payment_event on public.eco_payments;
create trigger eco_dvl_payment_event after insert on public.eco_payments
for each row execute function public.eco_queue_dvl_event();

create or replace function public.eco_claim_dvl_events(p_limit integer default 20)
returns table(id bigint,event_id text,event_type text,occurred_at timestamptz,currency text,payload jsonb,attempts integer)
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 return query
 with candidates as (
  select o.id from public.eco_dvl_event_outbox o
  where o.delivery_status in ('pending','failed') and o.attempts<12
  order by o.created_at for update skip locked
  limit greatest(1,least(coalesce(p_limit,20),50))
 )
 update public.eco_dvl_event_outbox o
 set attempts=o.attempts+1,last_attempt_at=now(),last_error=null
 from candidates c where o.id=c.id
 returning o.id,o.event_id,o.event_type,o.occurred_at,o.currency,o.payload,o.attempts;
end;
$$;
revoke all on function public.eco_claim_dvl_events(integer) from public,anon,authenticated;
grant execute on function public.eco_claim_dvl_events(integer) to service_role;
comment on table public.eco_dvl_event_outbox is
 'Private transactional outbox for Ecofarms order, invoice and payment evidence. Currency intentionally unverified; not a finance ledger.';
