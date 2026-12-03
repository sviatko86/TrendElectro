-- v46: захист форм заявок від спаму (leads, list_requests).
-- Відкат: drop trigger trg_leads_guard on public.leads;
--         drop trigger trg_list_requests_guard on public.list_requests;
-- Перед відновленням рядків із резервної копії тимчасово вимкнути ці тригери (disable trigger).

create table if not exists public.form_guard_log (
  at timestamptz not null default now(),
  form text not null,
  ip_hash text
);
create index if not exists form_guard_log_form_at on public.form_guard_log (form, at);
alter table public.form_guard_log enable row level security;
revoke all on table public.form_guard_log from public, anon, authenticated;

create or replace function public.forms_guard() returns trigger
language plpgsql security definer set search_path to 'public' as $f$
declare h json; ip text; iph text; tel text; per_ip int; per_all int;
        msg text := 'Забагато заявок поспіль. Спробуйте пізніше.';
begin
  if coalesce(public.is_admin(), false) then return new; end if;

  -- дату ставить сервер: інакше її можна підробити й обійти добовий ліміт
  new.created_at := now();

  begin
    h := nullif(current_setting('request.headers', true), '')::json;
    ip := coalesce(nullif(h->>'cf-connecting-ip', ''), nullif(trim(split_part(h->>'x-forwarded-for', ',', 1)), ''));
  exception when others then ip := null;
  end;
  if ip is not null then
    iph := md5(ip || coalesce((select value from public.app_secrets where name = 'ordguard_salt'), ''));
  end if;

  perform pg_advisory_xact_lock(hashtext('forms_guard_' || tg_table_name));

  if tg_table_name = 'list_requests' then
    per_ip := 3; per_all := 20;
    tel := right(regexp_replace(coalesce(to_jsonb(new)->>'phone', ''), '\D', '', 'g'), 9);
    if (select count(*) from public.list_requests where created_at > now() - interval '24 hours'
          and right(regexp_replace(coalesce(phone, ''), '\D', '', 'g'), 9) = tel) >= 3 then
      raise exception '%', msg;
    end if;
  else
    per_ip := 5; per_all := 60;
  end if;

  if (iph is not null and (select count(*) from public.form_guard_log
        where form = tg_table_name and at > now() - interval '1 hour' and ip_hash = iph) >= per_ip)
     or (select count(*) from public.form_guard_log
        where form = tg_table_name and at > now() - interval '1 hour') >= per_all
  then
    raise exception '%', msg;
  end if;

  delete from public.form_guard_log where at < now() - interval '2 days';
  insert into public.form_guard_log (form, ip_hash) values (tg_table_name, iph);
  return new;
end $f$;
revoke all on function public.forms_guard() from public, anon, authenticated;

drop trigger if exists trg_leads_guard on public.leads;
create trigger trg_leads_guard before insert on public.leads
  for each row execute function public.forms_guard();
drop trigger if exists trg_list_requests_guard on public.list_requests;
create trigger trg_list_requests_guard before insert on public.list_requests
  for each row execute function public.forms_guard();
