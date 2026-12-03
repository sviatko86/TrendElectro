-- v44: дата народження, додана пізніше, ніж за 7 днів до свята, потребує підтвердження
alter table public.profiles add column if not exists bday_set_at timestamptz;

create or replace function public.set_birthday(p_date date) returns boolean
language plpgsql security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'Увійдіть в акаунт'; end if;
  if p_date is null or p_date > current_date or p_date < date '1900-01-01' then raise exception 'Невірна дата'; end if;
  update public.profiles set birthday = p_date, bday_set_at = now() where id = auth.uid() and birthday is null;
  return found;
end $f$;

-- у claim_my_birthday: вік рахуємо від моменту, коли вказано дату (при реєстрації = створення акаунта)
do $m$
declare d text; a text := 'if pr.created_at <= ';
begin
  d := pg_get_functiondef('public.claim_my_birthday()'::regprocedure);
  if position('bday_set_at' in d) > 0 then return; end if;
  if position(a in d) = 0 then raise exception 'claim_my_birthday: місце не знайдено'; end if;
  execute replace(replace(d, a, 'if coalesce(pr.bday_set_at, pr.created_at) <= '), 'Новий клієнт просить', 'Клієнт просить');
end $m$;
