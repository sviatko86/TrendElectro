-- v43: подарунок на день народження — захист від зловживань
-- Гостям код видається лише якщо settings.shop.bday_guest = true.
-- Нові акаунти (менше 7 днів, без виконаних замовлень) підтверджує адмін.
alter table public.profiles add column if not exists bday_wait date;
alter table public.profiles add column if not exists bday_ok_until date;

create or replace function public.claim_my_birthday() returns jsonb
language plpgsql security definer set search_path to 'public' as $f$
declare s jsonb; pr public.profiles; st date; pct numeric; tok text; cid text;
        today date := (now() at time zone 'Europe/Kyiv')::date;
begin
  if auth.uid() is null then raise exception 'Увійдіть в акаунт'; end if;
  select value into s from public.settings where key = 'shop';
  if coalesce((s->>'bday_on')::boolean, false) is not true then return jsonb_build_object('ok', false, 'state', 'off'); end if;
  pct := least(coalesce(nullif(s->>'bday_percent','')::numeric, 0), 90);
  select * into pr from public.profiles where id = auth.uid() for update;
  if pct > 0 and pr.bday_ok_until >= today then
    return jsonb_build_object('ok', true, 'percent', pct, 'start', today, 'until', pr.bday_ok_until);
  end if;
  st := public.bday_start(pr.birthday);
  if pct <= 0 or st is null or coalesce(pr.bday_ok_until >= st, false) then
    return jsonb_build_object('ok', false, 'state', 'not_now');
  end if;
  if pr.created_at <= ((st - 7)::timestamp at time zone 'Europe/Kyiv')
     or exists (select 1 from public.orders where user_id = pr.id and status = 'done') then
    update public.profiles set bday_claim = st where id = pr.id;
    return jsonb_build_object('ok', true, 'percent', pct, 'start', st, 'until', st + public.bday_days() - 1);
  end if;
  if pr.bday_wait is distinct from st then
    update public.profiles set bday_wait = st where id = pr.id;
    insert into public.admin_notes(kind, title, body, user_id, ref)
    values ('bday', '🎂 Підтвердіть знижку іменинника',
            coalesce(nullif(pr.full_name, ''), 'Без імені') || coalesce(' · ' || nullif(pr.phone, ''), ''),
            pr.id, 'bday:' || pr.id);
    select value into tok from public.app_secrets where name = 'telegram_bot_token';
    select value into cid from public.app_secrets where name = 'telegram_chat_id';
    if tok is not null and cid is not null then
      begin
        perform net.http_post(
          url := 'https://api.telegram.org/bot' || tok || '/sendMessage',
          headers := '{"Content-Type":"application/json"}'::jsonb,
          body := jsonb_build_object('chat_id', cid, 'text', left('🎂 Новий клієнт просить знижку іменинника: '
            || coalesce(nullif(pr.full_name, ''), 'Без імені') || coalesce(', ' || nullif(pr.phone, ''), '')
            || E'\nПідтвердити: https://trendelectro.com.ua/admin.html#gifts', 3900)));
      exception when others then null;
      end;
    end if;
  end if;
  return jsonb_build_object('ok', false, 'state', 'wait');
end $f$;

create or replace function public.admin_bday_confirm(p_id uuid) returns date
language plpgsql security definer set search_path to 'public' as $f$
declare u date;
begin
  if not coalesce(public.is_admin(), false) then raise exception 'forbidden'; end if;
  u := (now() at time zone 'Europe/Kyiv')::date + public.bday_days() - 1;
  update public.profiles set bday_ok_until = u
   where id = p_id and bday_wait >= (now() at time zone 'Europe/Kyiv')::date - 30 and (bday_ok_until is null or bday_ok_until < bday_wait);
  if not found then
    select bday_ok_until into u from public.profiles where id = p_id;
    if u is null or u < (now() at time zone 'Europe/Kyiv')::date then raise exception 'Заявка вже неактуальна'; end if;
  end if;
  update public.admin_notes set read_at = coalesce(read_at, now()) where ref = 'bday:' || p_id;
  return u;
end $f$;
revoke all on function public.admin_bday_confirm(uuid) from public, anon;
grant execute on function public.admin_bday_confirm(uuid) to authenticated;

create or replace function public.bday_percent(uid uuid) returns numeric
language plpgsql stable security definer set search_path to 'public' as $f$
declare s jsonb; b date; c date; okd date; st date; pct numeric;
begin
  if uid is null then return 0; end if;
  select value into s from public.settings where key = 'shop';
  if coalesce((s->>'bday_on')::boolean, false) is not true then return 0; end if;
  pct := coalesce(nullif(s->>'bday_percent','')::numeric, 0);
  select birthday, bday_claim, bday_ok_until into b, c, okd from public.profiles where id = uid;
  if pct > 0 and b is not null and okd >= (now() at time zone 'Europe/Kyiv')::date then return least(pct, 90); end if;
  st := public.bday_start(b);
  if pct > 0 and st is not null and c = st then return least(pct, 90); end if;
  return 0;
end $f$;

do $m$
declare d text; a text := 'select * into sub from public.bday_subs where contact = c;';
begin
  d := pg_get_functiondef('public.claim_birthday_gift(text,text,date,boolean)'::regprocedure);
  if position('bday_guest' in d) > 0 then return; end if;
  if position(a in d) = 0 then raise exception 'claim_birthday_gift: місце вставки не знайдено'; end if;
  execute replace(d, a, a || E'\n  if coalesce((s->>''bday_guest'')::boolean, false) is not true then return jsonb_build_object(''ok'', false, ''state'', ''later'', ''login'', true); end if;');
end $m$;
