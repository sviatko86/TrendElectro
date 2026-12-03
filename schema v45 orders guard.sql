-- v45: захист від фальшивих замовлень (без перемикача).
-- Відкат: drop trigger trg_orders_guard on public.orders;

-- окрема закрита таблиця: хеші мереж не видно ні клієнтам, ні гостям
create table if not exists public.order_guard_log (
  at timestamptz not null default now(),
  ip_hash text not null
);
create index if not exists order_guard_log_ip_at on public.order_guard_log (ip_hash, at);
alter table public.order_guard_log enable row level security;
revoke all on table public.order_guard_log from public, anon, authenticated;

insert into public.app_secrets (name, value)
select 'ordguard_salt', gen_random_uuid()::text
where not exists (select 1 from public.app_secrets where name = 'ordguard_salt');

create or replace function public.orders_guard() returns trigger
language plpgsql security definer set search_path to 'public' as $f$
declare h json; ip text; iph text; tel text;
        msg text := 'Забагато замовлень поспіль. Зачекайте трохи або зателефонуйте нам.';
begin
  if coalesce(public.is_admin(), false) then return new; end if;

  begin
    h := nullif(current_setting('request.headers', true), '')::json;
    ip := coalesce(nullif(h->>'cf-connecting-ip', ''), nullif(trim(split_part(h->>'x-forwarded-for', ',', 1)), ''));
  exception when others then ip := null;
  end;
  if ip is not null then
    iph := md5(ip || coalesce((select value from public.app_secrets where name = 'ordguard_salt'), ''));
  end if;

  -- паралельні запити перевіряються по черзі, щоб не обійти ліміт
  perform pg_advisory_xact_lock(hashtext('orders_guard'));

  tel := right(regexp_replace(coalesce(new.phone, ''), '\D', '', 'g'), 9);
  if (select count(*) from public.orders where created_at > now() - interval '10 minutes'
        and right(regexp_replace(coalesce(phone, ''), '\D', '', 'g'), 9) = tel) >= 3
     or (select count(*) from public.orders where created_at > now() - interval '24 hours'
        and right(regexp_replace(coalesce(phone, ''), '\D', '', 'g'), 9) = tel) >= 10
     or (iph is not null and (select count(*) from public.order_guard_log
        where ip_hash = iph and at > now() - interval '1 hour') >= 8)
     or (select count(*) from public.orders where created_at > now() - interval '1 hour') >= 40
  then
    raise exception '%', msg;
  end if;

  if iph is not null then
    delete from public.order_guard_log where at < now() - interval '2 days';
    insert into public.order_guard_log (ip_hash) values (iph);
  end if;
  return new;
end $f$;
revoke all on function public.orders_guard() from public, anon, authenticated;

drop trigger if exists trg_orders_guard on public.orders;
create trigger trg_orders_guard before insert on public.orders
  for each row execute function public.orders_guard();
