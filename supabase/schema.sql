-- =====================================================================
-- BURGER CAFE PRO — схема базы данных Supabase (PostgreSQL)
-- Запуск: Supabase → SQL Editor → вставить файл целиком → Run.
-- Вся важная логика (цены, суммы, бонусы, роли) — только здесь, на сервере.
-- =====================================================================

-- ---------- ТИПЫ ----------
do $$ begin
  create type staff_role as enum ('founder','owner','admin','kitchen');
  create type order_status as enum ('new','accepted','cooking','ready','courier','done','cancelled');
  create type payment_status as enum ('unpaid','claimed','paid','refunded');
  create type bonus_kind as enum ('welcome','earn','reserve','release','spend','revoke','refund_return','adjust');
exception when duplicate_object then null; end $$;

-- ---------- КАФЕ И НАСТРОЙКИ ----------
create table if not exists cafes (
  id uuid primary key default gen_random_uuid(),
  slug text unique not null,
  name text not null,
  plan text not null default 'pro' check (plan in ('start','pro')),
  created_at timestamptz default now()
);

create table if not exists settings (
  cafe_id uuid primary key references cafes on delete cascade,
  phone text, whatsapp text, kaspi_phone text,
  address_ru text, address_kz text, hours_ru text, hours_kz text, coords text, instagram text,
  bonus_earn_pct int not null default 5 check (bonus_earn_pct between 0 and 50),
  bonus_min_spend int not null default 100 check (bonus_min_spend >= 0),
  bonus_max_pct int not null default 20 check (bonus_max_pct between 0 and 100),
  welcome_bonus int not null default 1000 check (welcome_bonus between 0 and 100000),
  delivery_enabled boolean not null default true,
  delivery_fee int not null default 500 check (delivery_fee >= 0),
  free_delivery_from int not null default 10000 check (free_delivery_from >= 0),
  min_order int not null default 0 check (min_order >= 0),
  -- способ: {enabled, delivery, pickup}
  pay_methods jsonb not null default '{
    "cash":{"enabled":true,"delivery":true,"pickup":true},
    "card":{"enabled":true,"delivery":true,"pickup":true},
    "kaspi_transfer":{"enabled":true,"delivery":true,"pickup":true},
    "kaspi_qr":{"enabled":true,"delivery":false,"pickup":true}}'::jsonb,
  updated_at timestamptz default now()
);

-- ---------- ПОЛЬЗОВАТЕЛИ ----------
create table if not exists profiles (
  id uuid primary key references auth.users on delete cascade,
  full_name text not null default '' check (length(full_name) <= 60),
  phone text unique,                      -- один аккаунт = один номер
  email text,
  created_at timestamptz default now()
);

-- номера, уже получившие приветственный бонус (не удаляется при удалении аккаунта)
create table if not exists welcome_claims (
  phone text primary key,
  user_id uuid,
  created_at timestamptz default now()
);

create table if not exists staff (
  user_id uuid primary key references auth.users on delete cascade,
  cafe_id uuid references cafes on delete cascade,   -- null только у founder
  role staff_role not null,
  permissions text[] not null default '{}',
  created_by uuid,
  created_at timestamptz default now(),
  check ((role = 'founder') = (cafe_id is null))
);
create unique index if not exists one_founder on staff ((true)) where role = 'founder';
create unique index if not exists one_owner_per_cafe on staff (cafe_id) where role = 'owner';

create table if not exists owner_requests (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes, target uuid not null references auth.users,
  code_hash text not null, expires_at timestamptz not null, used boolean default false,
  created_by uuid, created_at timestamptz default now()
);

create table if not exists audit_log (
  id bigserial primary key,
  actor uuid, action text not null, target text, details jsonb,
  created_at timestamptz default now()
);

-- ---------- МЕНЮ ----------
create table if not exists categories (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes on delete cascade,
  slug text not null, name_ru text not null, name_kz text not null,
  icon text default '', sort int default 0, active boolean default true,
  unique (cafe_id, slug)
);

create table if not exists products (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes on delete cascade,
  category_id uuid references categories on delete set null,
  name_ru text not null check (length(name_ru) between 1 and 80),
  name_kz text not null check (length(name_kz) between 1 and 80),
  desc_ru text default '' check (length(desc_ru) <= 400),
  desc_kz text default '' check (length(desc_kz) <= 400),
  price int not null check (price between 0 and 1000000),
  image_url text default '', image_temp boolean default true,
  popular boolean default false, available boolean default true, active boolean default true,
  sort int default 0, created_at timestamptz default now()
);

-- ---------- ПРОМОКОДЫ ----------
create table if not exists promocodes (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes on delete cascade,
  code text not null check (code ~ '^[A-Z0-9_-]{3,20}$'),
  kind text not null check (kind in ('percent','fixed')),
  value int not null check (value > 0),
  min_order int not null default 0,
  starts_at timestamptz, expires_at timestamptz,
  max_uses int, used_count int not null default 0,
  active boolean not null default true,
  created_at timestamptz default now(),
  unique (cafe_id, code),
  check (kind <> 'percent' or value <= 100)
);

-- ---------- ЗАКАЗЫ ----------
create table if not exists orders (
  id bigserial primary key,
  token uuid unique not null default gen_random_uuid(),   -- для гостевого отслеживания
  client_key uuid unique,                                  -- защита от двойной отправки
  cafe_id uuid not null references cafes,
  user_id uuid references auth.users on delete set null,
  source text not null default 'site' check (source in ('site','whatsapp_manual')),
  customer_name text not null, phone text not null,
  fulfillment text not null check (fulfillment in ('delivery','pickup')),
  address text, comment text,
  payment_method text not null check (payment_method in ('cash','card','kaspi_transfer','kaspi_qr','bonus')),
  status order_status not null default 'new',
  payment_status payment_status not null default 'unpaid',
  subtotal int not null, promo_id uuid references promocodes, promo_discount int not null default 0,
  bonus_used int not null default 0, bonus_used_welcome int not null default 0,
  delivery_fee int not null default 0, total int not null check (total >= 0),
  bonus_earned int not null default 0,
  is_test boolean not null default false,       -- оплата 100% бонусами Founder/Owner
  claimed_paid_at timestamptz,
  paid_at timestamptz, paid_by uuid,
  refunded_at timestamptz, refunded_by uuid,
  created_at timestamptz default now(), updated_at timestamptz default now()
);
create index if not exists orders_cafe_created on orders (cafe_id, created_at);

create table if not exists order_items (
  id bigserial primary key,
  order_id bigint not null references orders on delete cascade,
  product_id uuid references products on delete set null,
  name_ru text not null, name_kz text not null,
  price int not null, qty int not null check (qty between 1 and 50)
);

create table if not exists order_events (
  id bigserial primary key,
  order_id bigint not null references orders on delete cascade,
  kind text not null, value text, actor uuid, created_at timestamptz default now()
);

-- уведомления (outbox) — готово для Telegram
create table if not exists notifications (
  id bigserial primary key, cafe_id uuid, order_id bigint, event text not null,
  payload jsonb, created_at timestamptz default now(), sent_at timestamptz
);

-- ---------- БОНУСЫ ----------
create table if not exists bonus_accounts (
  user_id uuid primary key references auth.users on delete cascade,
  balance int not null default 0 check (balance >= 0),            -- бонусы за покупки
  reserved int not null default 0 check (reserved >= 0),
  welcome_balance int not null default 0 check (welcome_balance >= 0),
  welcome_reserved int not null default 0 check (welcome_reserved >= 0),
  welcome_unlocked boolean not null default false,                 -- после первого оплаченного заказа
  check (reserved <= balance), check (welcome_reserved <= welcome_balance)
);

create table if not exists bonus_transactions (
  id bigserial primary key,
  user_id uuid not null references auth.users on delete cascade,
  order_id bigint references orders on delete set null,
  kind bonus_kind not null,
  pool text not null check (pool in ('purchase','welcome')),
  amount int not null,          -- изменение (+/-); для reserve/release — объём резерва
  reason text, actor uuid, is_test boolean default false,
  created_at timestamptz default now()
);
-- защита от повторов
create unique index if not exists bt_once_per_order on bonus_transactions (order_id, kind, pool)
  where kind in ('earn','spend','revoke','refund_return','reserve','release');
create unique index if not exists bt_welcome_once on bonus_transactions (user_id) where kind = 'welcome';

-- ---------- ОГРАНИЧЕНИЕ ЧАСТОТЫ ----------
create table if not exists rate_limits (
  key text primary key, window_start timestamptz not null, hits int not null
);

-- =====================================================================
-- ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
-- =====================================================================
create or replace function norm_phone(p text) returns text language sql immutable as $$
  select case when d ~ '^[78]7\d{9}$' then '+7' || substr(d, 2) end
  from (select regexp_replace(coalesce(p,''), '\D', '', 'g') d) x
$$;

create or replace function audit(a text, t text, d jsonb) returns void
language sql security definer set search_path = public as $$
  insert into audit_log(actor, action, target, details) values (auth.uid(), a, t, d)
$$;

create or replace function rate_hit(k text, max_hits int, win interval) returns void
language plpgsql security definer set search_path = public as $$
declare r rate_limits;
begin
  insert into rate_limits values (k, now(), 1)
  on conflict (key) do update set
    hits = case when rate_limits.window_start < now() - win then 1 else rate_limits.hits + 1 end,
    window_start = case when rate_limits.window_start < now() - win then now() else rate_limits.window_start end
  returning * into r;
  if r.hits > max_hits then raise exception 'RATE_LIMIT' using errcode = 'P0001'; end if;
end $$;

create or replace function my_role() returns staff
language sql stable security definer set search_path = public as $$
  select * from staff where user_id = auth.uid()
$$;

create or replace function is_founder() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from staff where user_id = auth.uid() and role = 'founder')
$$;

-- Все права кафе. bonus_full_payment выдаёт только Founder.
create or replace function all_perms() returns text[] language sql immutable as $$
  select array['menu','orders','payments','refunds','customers','bonuses','promocodes','analytics','staff','settings','kitchen']
$$;

create or replace function has_perm(c uuid, perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case s.role
      when 'founder' then true
      when 'owner' then s.cafe_id = c and (perm <> 'bonus_full_payment' or perm = any(s.permissions))
      when 'admin' then s.cafe_id = c and perm = any(s.permissions) and perm <> 'bonus_full_payment'
      when 'kitchen' then s.cafe_id = c and perm = 'kitchen'
    end
    from staff s where s.user_id = auth.uid()), false)
$$;

create or replace function need(c uuid, perm text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not has_perm(c, perm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
end $$;

create or replace function is_pro(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select plan = 'pro' from cafes where id = c
$$;

create or replace function bonus_tx(u uuid, o bigint, k bonus_kind, pl text, amt int, why text, test boolean default false)
returns void language sql security definer set search_path = public as $$
  insert into bonus_transactions(user_id, order_id, kind, pool, amount, reason, actor, is_test)
  values (u, o, k, pl, amt, why, auth.uid(), test)
$$;

-- =====================================================================
-- РЕГИСТРАЦИЯ: профиль + приветственный бонус (на сервере, один раз)
-- =====================================================================
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare ph text := norm_phone(new.raw_user_meta_data->>'phone');
        c uuid := (select id from cafes order by created_at limit 1);
        amt int;
begin
  -- аккаунт без телефона (например, сотрудник, созданный в панели Supabase) — без приветственного бонуса
  if coalesce(new.raw_user_meta_data->>'phone', '') <> '' and ph is null then raise exception 'PHONE_INVALID'; end if;
  if ph is not null and exists(select 1 from profiles where phone = ph) then raise exception 'PHONE_TAKEN'; end if;
  insert into profiles(id, full_name, phone, email)
  values (new.id, left(coalesce(new.raw_user_meta_data->>'full_name',''), 60), ph, new.email);
  insert into bonus_accounts(user_id) values (new.id);
  select welcome_bonus into amt from settings where cafe_id = c;
  if ph is not null and coalesce(amt,0) > 0 and coalesce(is_pro(c), false) then
    insert into welcome_claims(phone, user_id) values (ph, new.id) on conflict do nothing;
    if found then
      update bonus_accounts set welcome_balance = amt where user_id = new.id;
      insert into bonus_transactions(user_id, kind, pool, amount, reason)
      values (new.id, 'welcome', 'welcome', amt, 'Приветственный бонус за регистрацию');
    end if;
  end if;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function handle_new_user();

-- проверка номера перед регистрацией (с ограничением частоты против перебора)
create or replace function phone_free(p text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform rate_hit('phone_free:' || coalesce(current_setting('request.headers', true)::jsonb->>'x-forwarded-for', 'anon'), 20, interval '10 minutes');
  if norm_phone(p) is null then raise exception 'PHONE_INVALID'; end if;
  return not exists(select 1 from profiles where phone = norm_phone(p));
end $$;

-- удаление аккаунта самим клиентом (заказы остаются у кафе без привязки к аккаунту;
-- номер остаётся в welcome_claims только для защиты от повторного приветственного бонуса)
create or replace function delete_my_account() returns void
language plpgsql security definer set search_path = public, auth as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'AUTH'; end if;
  if exists(select 1 from staff where user_id = u) then raise exception 'STAFF_CANNOT_DELETE'; end if;
  if exists(select 1 from orders where user_id = u and status not in ('done','cancelled')) then raise exception 'ACTIVE_ORDERS'; end if;
  insert into audit_log(actor, action, target) values (u, 'account_deleted', u::text);
  delete from auth.users where id = u;
end $$;

create or replace function update_my_name(n text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'AUTH'; end if;
  update profiles set full_name = left(trim(n), 60) where id = auth.uid();
end $$;

-- =====================================================================
-- РАСЧЁТ ЗАКАЗА (единая серверная функция для предпросмотра и оформления)
-- p = {cafe, items:[{id,qty}], fulfillment, payment_method, promo, bonus, full_bonus}
-- =====================================================================
create or replace function calc_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c uuid := (p->>'cafe')::uuid; s settings; u uuid := auth.uid();
  it jsonb; pr products; q int; sub int := 0; lines jsonb := '[]';
  promo promocodes; pdisc int := 0; base int; fee int := 0;
  want int := greatest(coalesce((p->>'bonus')::int, 0), 0);
  fullb boolean := coalesce((p->>'full_bonus')::boolean, false);
  acc bonus_accounts; avail int := 0; cap int := 0; used int := 0; maxpct int;
  pm text := p->>'payment_method'; f text := p->>'fulfillment'; m jsonb;
begin
  select * into s from settings where cafe_id = c;
  if s is null then raise exception 'CAFE_NOT_FOUND'; end if;
  if f not in ('delivery','pickup') then raise exception 'BAD_FULFILLMENT'; end if;
  if f = 'delivery' and not s.delivery_enabled then raise exception 'DELIVERY_OFF'; end if;
  if jsonb_array_length(coalesce(p->'items','[]')) not between 1 and 40 then raise exception 'EMPTY_CART'; end if;

  for it in select * from jsonb_array_elements(p->'items') loop
    q := (it->>'qty')::int;
    if q is null or q not between 1 and 50 then raise exception 'BAD_QTY'; end if;
    select * into pr from products where id = (it->>'id')::uuid and cafe_id = c and active;
    if pr is null then raise exception 'PRODUCT_GONE'; end if;
    if not pr.available then raise exception 'PRODUCT_UNAVAILABLE:%', pr.name_ru; end if;
    sub := sub + pr.price * q;
    lines := lines || jsonb_build_object('id', pr.id, 'name_ru', pr.name_ru, 'name_kz', pr.name_kz, 'price', pr.price, 'qty', q);
  end loop;
  if sub < s.min_order then raise exception 'MIN_ORDER:%', s.min_order; end if;

  -- промокод (только PRO)
  if coalesce(p->>'promo','') <> '' then
    if not is_pro(c) then raise exception 'PRO_ONLY'; end if;
    select * into promo from promocodes where cafe_id = c and code = upper(trim(p->>'promo'));
    if promo is null or not promo.active
       or (promo.starts_at is not null and now() < promo.starts_at)
       or (promo.expires_at is not null and now() > promo.expires_at)
       or (promo.max_uses is not null and promo.used_count >= promo.max_uses) then
      raise exception 'PROMO_INVALID'; end if;
    if sub < promo.min_order then raise exception 'PROMO_MIN:%', promo.min_order; end if;
    pdisc := least(sub, case promo.kind when 'percent' then sub * promo.value / 100 else promo.value end);
  end if;
  base := sub - pdisc;

  -- бонусы (только PRO и только для вошедших)
  if (want > 0 or fullb) then
    if u is null then raise exception 'LOGIN_FOR_BONUS'; end if;
    if not is_pro(c) then raise exception 'PRO_ONLY'; end if;
    if fullb and not (has_perm(c, 'bonus_full_payment')
                     and exists(select 1 from staff where user_id = u and role in ('founder','owner'))) then
      -- без исключения, чтобы запись в журнале сохранилась
      perform audit('full_bonus_denied', c::text, jsonb_build_object('user', u));
      return jsonb_build_object('error', 'FORBIDDEN_FULL_BONUS');
    end if;
    select * into acc from bonus_accounts where user_id = u;
    avail := (acc.balance - acc.reserved) + case when acc.welcome_unlocked then acc.welcome_balance - acc.welcome_reserved else 0 end;
    maxpct := case when fullb then 100 else s.bonus_max_pct end;
    cap := base * maxpct / 100;
    used := least(case when fullb and want = 0 then cap else want end, cap, avail);
    if want > 0 and used = 0 then raise exception 'BONUS_NOT_ENOUGH'; end if;
    if used > 0 and used < s.bonus_min_spend then raise exception 'BONUS_MIN:%', s.bonus_min_spend; end if;
  end if;

  if f = 'delivery' and not (s.free_delivery_from > 0 and base >= s.free_delivery_from) then fee := s.delivery_fee; end if;
  -- при полной оплате бонусами доставка тоже должна быть покрыта — тестовый заказ: доставка 0
  if fullb and used >= base then fee := 0; end if;

  -- способ оплаты
  if fullb and base - used + fee = 0 then pm := 'bonus';
  else
    m := s.pay_methods -> pm;
    if m is null or not (m->>'enabled')::boolean or not (m->>f)::boolean then raise exception 'PAY_METHOD_INVALID'; end if;
  end if;

  return jsonb_build_object(
    'items', lines, 'subtotal', sub, 'promo_id', promo.id, 'promo_discount', pdisc,
    'bonus_available', avail, 'bonus_cap', cap, 'bonus_used', used, 'bonus_min', s.bonus_min_spend,
    'delivery_fee', fee, 'total', base - used + fee, 'payment_method', pm,
    'is_test', fullb, 'kaspi_phone', s.kaspi_phone,
    'bonus_earn_preview', case when fullb then 0 else (base - used) * s.bonus_earn_pct / 100 end);
end $$;

create or replace function quote_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform rate_hit('quote:' || coalesce(auth.uid()::text, coalesce(current_setting('request.headers', true)::jsonb->>'x-forwarded-for','anon')), 120, interval '1 minute');
  return calc_order(p);
end $$;

-- =====================================================================
-- ОФОРМЛЕНИЕ ЗАКАЗА
-- =====================================================================
create or replace function place_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  r jsonb; o orders; u uuid := auth.uid(); c uuid := (p->>'cafe')::uuid;
  ph text := norm_phone(p->>'phone'); nm text := trim(coalesce(p->>'name',''));
  ck uuid := nullif(p->>'client_key','')::uuid; it jsonb;
  use_p int; use_w int; acc bonus_accounts; ip text;
begin
  -- повторная отправка той же формы → тот же заказ
  if ck is not null then
    select * into o from orders where client_key = ck;
    if found then return jsonb_build_object('id', o.id, 'token', o.token, 'total', o.total, 'repeat', true); end if;
  end if;
  if length(nm) not between 2 and 40 then raise exception 'BAD_NAME'; end if;
  if ph is null then raise exception 'PHONE_INVALID'; end if;
  if p->>'fulfillment' = 'delivery' and length(trim(coalesce(p->>'address',''))) < 5 then raise exception 'ADDRESS_REQUIRED'; end if;
  ip := coalesce(current_setting('request.headers', true)::jsonb->>'x-forwarded-for', '');
  perform rate_hit('order:phone:' || ph, 5, interval '10 minutes');
  perform rate_hit('order:ip:' || ip, 15, interval '10 minutes');
  -- сотрудники, вносящие заказы из WhatsApp, не упираются в лимит клиента
  if u is not null and not has_perm(c, 'orders') then perform rate_hit('order:user:' || u, 5, interval '10 minutes'); end if;

  r := calc_order(p);
  if r ? 'error' then return r; end if;

  -- промокод: атомарно занимаем использование
  if r->>'promo_id' is not null then
    update promocodes set used_count = used_count + 1
     where id = (r->>'promo_id')::uuid and (max_uses is null or used_count < max_uses);
    if not found then raise exception 'PROMO_INVALID'; end if;
  end if;

  -- резерв бонусов (сначала бонусы за покупки, затем приветственные)
  use_p := 0; use_w := 0;
  if (r->>'bonus_used')::int > 0 then
    select * into acc from bonus_accounts where user_id = u for update;
    use_p := least((r->>'bonus_used')::int, acc.balance - acc.reserved);
    use_w := (r->>'bonus_used')::int - use_p;
    if use_w > 0 and (not acc.welcome_unlocked or use_w > acc.welcome_balance - acc.welcome_reserved) then
      raise exception 'BONUS_NOT_ENOUGH'; end if;
    update bonus_accounts set reserved = reserved + use_p, welcome_reserved = welcome_reserved + use_w where user_id = u;
  end if;

  insert into orders(client_key, cafe_id, user_id, customer_name, phone, fulfillment, address, comment,
    payment_method, subtotal, promo_id, promo_discount, bonus_used, bonus_used_welcome, delivery_fee, total, is_test)
  values (ck, c, u, nm, ph, p->>'fulfillment',
    case when p->>'fulfillment' = 'delivery' then left(trim(p->>'address'), 160) end,
    left(trim(coalesce(p->>'comment','')), 300),
    r->>'payment_method', (r->>'subtotal')::int, (r->>'promo_id')::uuid, (r->>'promo_discount')::int,
    (r->>'bonus_used')::int, use_w, (r->>'delivery_fee')::int, (r->>'total')::int, (r->>'is_test')::boolean)
  returning * into o;

  for it in select * from jsonb_array_elements(r->'items') loop
    insert into order_items(order_id, product_id, name_ru, name_kz, price, qty)
    values (o.id, (it->>'id')::uuid, it->>'name_ru', it->>'name_kz', (it->>'price')::int, (it->>'qty')::int);
  end loop;

  if use_p > 0 then perform bonus_tx(u, o.id, 'reserve', 'purchase', use_p, 'Резерв под заказ', o.is_test); end if;
  if use_w > 0 then perform bonus_tx(u, o.id, 'reserve', 'welcome', use_w, 'Резерв под заказ', o.is_test); end if;
  insert into order_events(order_id, kind, value, actor) values (o.id, 'status', 'new', u);
  insert into notifications(cafe_id, order_id, event, payload) values (c, o.id, 'order_new', jsonb_build_object('total', o.total));

  if o.is_test then
    perform audit('full_bonus_order', o.id::text, jsonb_build_object('bonus', o.bonus_used, 'subtotal', o.subtotal));
  end if;
  -- оплачено полностью бонусами (только Founder/разрешённый Owner) — подтверждаем сразу
  if o.total = 0 and o.is_test then perform confirm_payment_internal(o.id, 'Оплата бонусами 100%'); end if;

  return jsonb_build_object('id', o.id, 'token', o.token, 'total', o.total,
    'payment_method', o.payment_method, 'kaspi_phone', r->>'kaspi_phone');
end $$;

-- =====================================================================
-- ОПЛАТА
-- =====================================================================
-- клиент сообщает «Я оплатил» — это НЕ подтверждение
create or replace function claim_paid(t uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  perform rate_hit('claim:' || t, 5, interval '10 minutes');
  update orders set payment_status = 'claimed', claimed_paid_at = now(), updated_at = now()
   where token = t and payment_status = 'unpaid' and status <> 'cancelled' returning * into o;
  if found then
    insert into order_events(order_id, kind, value) values (o.id, 'payment', 'claimed');
    insert into notifications(cafe_id, order_id, event) values (o.cafe_id, o.id, 'payment_claimed');
  end if;
end $$;

create or replace function confirm_payment_internal(oid bigint, why text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o orders; s settings; earn int := 0;
begin
  select * into o from orders where id = oid for update;
  if o is null then raise exception 'NOT_FOUND'; end if;
  if o.payment_status = 'paid' then return jsonb_build_object('already', true); end if;  -- повторное нажатие
  if o.payment_status = 'refunded' or o.status = 'cancelled' then raise exception 'ORDER_CLOSED'; end if;
  select * into s from settings where cafe_id = o.cafe_id;

  update orders set payment_status = 'paid', paid_at = now(), paid_by = auth.uid(), updated_at = now() where id = oid;

  if o.user_id is not null then
    -- окончательное списание резерва
    if o.bonus_used - o.bonus_used_welcome > 0 then
      update bonus_accounts set balance = balance - (o.bonus_used - o.bonus_used_welcome),
             reserved = reserved - (o.bonus_used - o.bonus_used_welcome) where user_id = o.user_id;
      perform bonus_tx(o.user_id, oid, 'spend', 'purchase', -(o.bonus_used - o.bonus_used_welcome), why, o.is_test);
    end if;
    if o.bonus_used_welcome > 0 then
      update bonus_accounts set welcome_balance = welcome_balance - o.bonus_used_welcome,
             welcome_reserved = welcome_reserved - o.bonus_used_welcome where user_id = o.user_id;
      perform bonus_tx(o.user_id, oid, 'spend', 'welcome', -o.bonus_used_welcome, why, o.is_test);
    end if;
    -- начисление: % от суммы без бонусов и доставки; тестовые заказы не начисляют
    if not o.is_test and is_pro(o.cafe_id) then
      earn := (o.subtotal - o.promo_discount - o.bonus_used) * s.bonus_earn_pct / 100;
      if earn > 0 then
        update bonus_accounts set balance = balance + earn where user_id = o.user_id;
        perform bonus_tx(o.user_id, oid, 'earn', 'purchase', earn, 'Начисление за оплаченный заказ', false);
        update orders set bonus_earned = earn where id = oid;
      end if;
      update bonus_accounts set welcome_unlocked = true where user_id = o.user_id;   -- после первой оплаты
    end if;
  end if;
  insert into order_events(order_id, kind, value, actor) values (oid, 'payment', 'paid', auth.uid());
  perform audit('payment_confirmed', oid::text, jsonb_build_object('total', o.total, 'earn', earn, 'test', o.is_test));
  return jsonb_build_object('earned', earn);
end $$;

create or replace function confirm_payment(oid bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform need((select cafe_id from orders where id = oid), 'payments');
  return confirm_payment_internal(oid, 'Списание при подтверждении оплаты');
end $$;

-- освобождение резерва (отмена до оплаты)
create or replace function release_reserve(o orders) returns void
language plpgsql security definer set search_path = public as $$
begin
  if o.user_id is null or o.bonus_used = 0 then return; end if;
  update bonus_accounts set reserved = reserved - (o.bonus_used - o.bonus_used_welcome),
         welcome_reserved = welcome_reserved - o.bonus_used_welcome where user_id = o.user_id;
  if o.bonus_used - o.bonus_used_welcome > 0 then
    perform bonus_tx(o.user_id, o.id, 'release', 'purchase', o.bonus_used - o.bonus_used_welcome, 'Отмена заказа — резерв возвращён', o.is_test); end if;
  if o.bonus_used_welcome > 0 then
    perform bonus_tx(o.user_id, o.id, 'release', 'welcome', o.bonus_used_welcome, 'Отмена заказа — резерв возвращён', o.is_test); end if;
end $$;

create or replace function refund_order(oid bigint, why text default '') returns void
language plpgsql security definer set search_path = public as $$
declare o orders; acc bonus_accounts; take int; sp int;
begin
  select * into o from orders where id = oid for update;
  perform need(o.cafe_id, 'refunds');
  if o.payment_status = 'refunded' then return; end if;
  if o.payment_status <> 'paid' then raise exception 'NOT_PAID'; end if;
  update orders set payment_status = 'refunded', refunded_at = now(), refunded_by = auth.uid(),
         status = 'cancelled', updated_at = now() where id = oid;
  if o.user_id is not null then
    select * into acc from bonus_accounts where user_id = o.user_id for update;
    -- забираем начисленное, но баланс не уходит в минус: недостающее фиксируем в причине
    if o.bonus_earned > 0 then
      take := least(o.bonus_earned, acc.balance - acc.reserved);
      update bonus_accounts set balance = balance - take where user_id = o.user_id;
      perform bonus_tx(o.user_id, oid, 'revoke', 'purchase', -take,
        'Возврат заказа — отмена начисления' || case when take < o.bonus_earned
          then ' (не списано ' || (o.bonus_earned - take) || ': бонусы уже потрачены)' else '' end, o.is_test);
    end if;
    -- потраченные на заказ бонусы возвращаем клиенту
    sp := o.bonus_used - o.bonus_used_welcome;
    if sp > 0 then
      update bonus_accounts set balance = balance + sp where user_id = o.user_id;
      perform bonus_tx(o.user_id, oid, 'refund_return', 'purchase', sp, 'Возврат заказа — бонусы возвращены', o.is_test); end if;
    if o.bonus_used_welcome > 0 then
      update bonus_accounts set welcome_balance = welcome_balance + o.bonus_used_welcome where user_id = o.user_id;
      perform bonus_tx(o.user_id, oid, 'refund_return', 'welcome', o.bonus_used_welcome, 'Возврат заказа — бонусы возвращены', o.is_test); end if;
  end if;
  if o.promo_id is not null then update promocodes set used_count = greatest(used_count - 1, 0) where id = o.promo_id; end if;
  insert into order_events(order_id, kind, value, actor) values (oid, 'payment', 'refunded', auth.uid());
  perform audit('order_refunded', oid::text, jsonb_build_object('reason', why, 'total', o.total));
end $$;

-- =====================================================================
-- СТАТУСЫ ЗАКАЗА
-- =====================================================================
create or replace function set_order_status(oid bigint, st order_status) returns void
language plpgsql security definer set search_path = public as $$
declare o orders; kitchen_ok boolean;
begin
  select * into o from orders where id = oid for update;
  if o is null then raise exception 'NOT_FOUND'; end if;
  kitchen_ok := st in ('accepted','cooking','ready') and has_perm(o.cafe_id, 'kitchen');
  if not (has_perm(o.cafe_id, 'orders') or kitchen_ok) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if o.status = st then return; end if;
  if o.status in ('done','cancelled') then raise exception 'ORDER_CLOSED'; end if;
  if st = 'courier' and o.fulfillment <> 'delivery' then raise exception 'NOT_DELIVERY'; end if;
  if st = 'cancelled' then
    if o.payment_status = 'paid' then raise exception 'REFUND_FIRST'; end if;
    perform release_reserve(o);
    if o.promo_id is not null then update promocodes set used_count = greatest(used_count - 1, 0) where id = o.promo_id; end if;
  end if;
  update orders set status = st, updated_at = now() where id = oid;
  insert into order_events(order_id, kind, value, actor) values (oid, 'status', st::text, auth.uid());
  insert into notifications(cafe_id, order_id, event, payload) values (o.cafe_id, oid, 'status_' || st, null);
end $$;

-- заказ, принятый вручную из WhatsApp
create or replace function add_manual_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; oid bigint;
begin
  perform need((p->>'cafe')::uuid, 'orders');
  r := place_order((p - 'bonus' - 'full_bonus' - 'promo'));
  update orders set source = 'whatsapp_manual', user_id = null where id = (r->>'id')::bigint;
  perform audit('manual_order', r->>'id', null);
  return r;
end $$;

-- =====================================================================
-- ЧТЕНИЕ ДЛЯ КЛИЕНТА
-- =====================================================================
create or replace function order_by_token(t uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', o.id, 'status', o.status, 'payment_status', o.payment_status,
    'payment_method', o.payment_method, 'fulfillment', o.fulfillment, 'total', o.total,
    'subtotal', o.subtotal, 'promo_discount', o.promo_discount, 'bonus_used', o.bonus_used,
    'delivery_fee', o.delivery_fee, 'created_at', o.created_at, 'kaspi_phone', s.kaspi_phone,
    'items', (select jsonb_agg(jsonb_build_object('name_ru', name_ru, 'name_kz', name_kz, 'qty', qty, 'price', price, 'product_id', product_id)) from order_items where order_id = o.id))
  from orders o join settings s on s.cafe_id = o.cafe_id where o.token = t
$$;

create or replace function my_bonus() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('balance', a.balance, 'reserved', a.reserved,
    'welcome_balance', a.welcome_balance, 'welcome_reserved', a.welcome_reserved, 'welcome_unlocked', a.welcome_unlocked,
    'available', (a.balance - a.reserved) + case when a.welcome_unlocked then a.welcome_balance - a.welcome_reserved else 0 end)
  from bonus_accounts a where a.user_id = auth.uid()
$$;

-- =====================================================================
-- РОЛИ И СОТРУДНИКИ
-- =====================================================================
-- Первый Founder: выполняется ТОЛЬКО из SQL Editor (у сайта нет прав на эту функцию)
create or replace function bootstrap_founder(mail text) returns text
language plpgsql security definer set search_path = public as $$
declare uid uuid := (select id from auth.users where lower(email) = lower(mail));
begin
  if uid is null then raise exception 'Пользователь с таким email не найден — сначала зарегистрируйтесь на сайте'; end if;
  if exists(select 1 from staff where role = 'founder') then raise exception 'Founder уже назначен'; end if;
  insert into staff(user_id, role, permissions) values (uid, 'founder', all_perms() || 'bonus_full_payment'::text);
  insert into audit_log(actor, action, target) values (uid, 'founder_bootstrap', uid::text);
  return 'OK: Founder назначен';
end $$;

create or replace function staff_assign(mail text, r staff_role, perms text[], c uuid) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := (select id from auth.users where lower(email) = lower(trim(mail)));
        me staff := my_role(); cur staff;
begin
  if uid is null then raise exception 'USER_NOT_FOUND'; end if;
  if r in ('founder','owner') then raise exception 'USE_OWNER_FLOW'; end if;
  if not perms <@ all_perms() then raise exception 'BAD_PERMS'; end if;
  select * into cur from staff where user_id = uid;
  if cur.role in ('founder','owner') then raise exception 'PROTECTED_ROLE'; end if;
  if me.role = 'founder' then null;
  elsif me.role = 'owner' and me.cafe_id = c and has_perm(c, 'staff') then
    if 'staff' = any(perms) then raise exception 'FORBIDDEN'; end if;
  else raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if r = 'kitchen' then perms := array['kitchen']; end if;
  insert into staff(user_id, cafe_id, role, permissions, created_by) values (uid, c, r, perms, auth.uid())
  on conflict (user_id) do update set cafe_id = c, role = r, permissions = perms;
  perform audit('role_assign', uid::text, jsonb_build_object('role', r, 'perms', perms, 'cafe', c, 'prev', cur.role));
end $$;

create or replace function staff_revoke(uid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare me staff := my_role(); cur staff;
begin
  select * into cur from staff where user_id = uid;
  if cur is null then return; end if;
  if cur.role = 'founder' then raise exception 'PROTECTED_ROLE'; end if;
  if cur.role = 'owner' and me.role <> 'founder' then raise exception 'FORBIDDEN'; end if;
  if not (me.role = 'founder' or (me.role = 'owner' and me.cafe_id = cur.cafe_id and has_perm(cur.cafe_id, 'staff'))) then
    raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  delete from staff where user_id = uid;
  perform audit('role_revoke', uid::text, jsonb_build_object('role', cur.role, 'cafe', cur.cafe_id));
end $$;

-- Назначение Owner: шаг 1 — Founder создаёт запрос и получает одноразовый код
create or replace function owner_request(mail text, c uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := (select id from auth.users where lower(email) = lower(trim(mail)));
        code text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6)); rid uuid := gen_random_uuid();
begin
  if not is_founder() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if uid is null then raise exception 'USER_NOT_FOUND'; end if;
  if exists(select 1 from staff where user_id = uid and role = 'founder') then raise exception 'PROTECTED_ROLE'; end if;
  insert into owner_requests(id, cafe_id, target, code_hash, expires_at, created_by)
  values (rid, c, uid, encode(sha256(convert_to(code || rid::text, 'UTF8')), 'hex'), now() + interval '10 minutes', auth.uid());
  perform audit('owner_request', uid::text, jsonb_build_object('cafe', c));
  return jsonb_build_object('request_id', rid, 'code', code);
end $$;

-- шаг 2 — подтверждение: код + повторный ввод email нового владельца
create or replace function owner_confirm(rid uuid, code text, mail text) returns void
language plpgsql security definer set search_path = public as $$
declare q owner_requests; prev uuid;
begin
  if not is_founder() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  perform rate_hit('owner_confirm:' || auth.uid(), 5, interval '10 minutes');
  select * into q from owner_requests where id = rid for update;
  if q is null or q.used or q.expires_at < now() or q.code_hash <> encode(sha256(convert_to(upper(code) || rid::text, 'UTF8')), 'hex')
     or (select lower(email) from auth.users where id = q.target) <> lower(trim(mail)) then
    perform audit('owner_confirm_failed', rid::text, null);
    raise exception 'CONFIRM_FAILED';
  end if;
  update owner_requests set used = true where id = rid;
  select user_id into prev from staff where cafe_id = q.cafe_id and role = 'owner';
  delete from staff where cafe_id = q.cafe_id and role = 'owner';
  insert into staff(user_id, cafe_id, role, permissions, created_by) values (q.target, q.cafe_id, 'owner', all_perms(), auth.uid())
  on conflict (user_id) do update set cafe_id = q.cafe_id, role = 'owner', permissions = all_perms();
  perform audit('owner_assigned', q.target::text, jsonb_build_object('cafe', q.cafe_id, 'previous_owner', prev));
end $$;

create or replace function set_full_bonus_permission(owner_id uuid, allow boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_founder() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  update staff set permissions = case when allow
      then array(select distinct unnest(permissions || 'bonus_full_payment'::text))
      else array_remove(permissions, 'bonus_full_payment') end
   where user_id = owner_id and role = 'owner';
  if not found then raise exception 'NOT_OWNER'; end if;
  perform audit('full_bonus_permission', owner_id::text, jsonb_build_object('allow', allow));
end $$;

create or replace function set_plan(c uuid, pl text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_founder() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  update cafes set plan = pl where id = c;
  perform audit('plan_change', c::text, jsonb_build_object('plan', pl));
end $$;

create or replace function staff_list(c uuid) returns table(user_id uuid, email text, full_name text, role staff_role, permissions text[], cafe_id uuid)
language plpgsql stable security definer set search_path = public as $$
begin
  if not (is_founder() or has_perm(c, 'staff')) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  return query select s.user_id, u.email::text, p.full_name, s.role, s.permissions, s.cafe_id
    from staff s join auth.users u on u.id = s.user_id left join profiles p on p.id = s.user_id
   where s.cafe_id = c or (is_founder() and s.role = 'founder') order by s.role;
end $$;

-- ручная корректировка бонусов персоналом (с журналом)
create or replace function bonus_adjust(uid uuid, c uuid, amt int, why text) returns void
language plpgsql security definer set search_path = public as $$
declare acc bonus_accounts;
begin
  perform need(c, 'bonuses');
  if length(trim(coalesce(why,''))) < 3 then raise exception 'REASON_REQUIRED'; end if;
  if uid = auth.uid() and not is_founder() then raise exception 'SELF_ADJUST_FORBIDDEN'; end if;
  select * into acc from bonus_accounts where user_id = uid for update;
  if acc.balance - acc.reserved + amt < 0 then raise exception 'NEGATIVE_BALANCE'; end if;
  update bonus_accounts set balance = balance + amt where user_id = uid;
  perform bonus_tx(uid, null, 'adjust', 'purchase', amt, why);
  perform audit('bonus_adjust', uid::text, jsonb_build_object('amount', amt, 'reason', why));
end $$;

-- =====================================================================
-- АДМИНКА: клиенты, аналитика
-- =====================================================================
create or replace function customers_list(c uuid) returns table(id uuid, full_name text, phone text, email text, created_at timestamptz,
  orders_count bigint, total_spent bigint, balance int, welcome_balance int, welcome_unlocked boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  perform need(c, 'customers');
  return query select p.id, p.full_name, p.phone, p.email, p.created_at,
    (select count(*) from orders o where o.user_id = p.id and o.cafe_id = c),
    (select coalesce(sum(o.total),0) from orders o where o.user_id = p.id and o.cafe_id = c and o.payment_status = 'paid' and not o.is_test),
    a.balance, a.welcome_balance, a.welcome_unlocked
  from profiles p left join bonus_accounts a on a.user_id = p.id order by p.created_at desc;
end $$;

-- Выручка и средний чек — только реальные оплаты (без тестовых и возвратов).
-- Количество заказов и популярные блюда — все неотменённые, включая тестовые.
create or replace function analytics(c uuid, d1 date, d2 date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare len int := d2 - d1 + 1; res jsonb;
begin
  perform need(c, 'analytics');
  if len not between 1 and 400 then raise exception 'BAD_RANGE'; end if;
  with o as (select * from orders where cafe_id = c and created_at >= d1 and created_at < d2 + 1),
       prev as (select * from orders where cafe_id = c and created_at >= d1 - len and created_at < d1),
       k as (select
         (select coalesce(sum(total),0) from o where payment_status = 'paid' and not is_test) revenue,
         (select count(*) from o where status <> 'cancelled') orders,
         (select count(*) from o where payment_status = 'paid' and not is_test) paid_orders,
         (select coalesce(sum(total),0) from prev where payment_status = 'paid' and not is_test) prev_revenue,
         (select count(*) from prev where status <> 'cancelled') prev_orders,
         (select count(*) from prev where payment_status = 'paid' and not is_test) prev_paid,
         (select count(*) from profiles where created_at >= d1 and created_at < d2 + 1) new_clients,
         (select count(*) from orders where cafe_id = c and status not in ('done','cancelled')) active)
  select jsonb_build_object(
    'revenue', revenue, 'orders', orders, 'avg_check', case when paid_orders > 0 then revenue / paid_orders else 0 end,
    'prev_revenue', prev_revenue, 'prev_orders', prev_orders,
    'prev_avg_check', case when prev_paid > 0 then prev_revenue / prev_paid else 0 end,
    'new_clients', new_clients, 'active_orders', active,
    'daily', (select coalesce(jsonb_agg(x order by x.day), '[]') from (
        select g::date as day,
          coalesce((select sum(total) from o where o.created_at::date = g::date and payment_status = 'paid' and not is_test), 0) revenue,
          (select count(*) from o where o.created_at::date = g::date and status <> 'cancelled') orders
        from generate_series(d1, d2, interval '1 day') g) x),
    'monthly', (select coalesce(jsonb_agg(x order by x.month), '[]') from (
        select to_char(date_trunc('month', created_at), 'YYYY-MM') as month,
          sum(total) filter (where payment_status = 'paid' and not is_test) revenue,
          count(*) filter (where status <> 'cancelled') orders
        from orders where cafe_id = c and created_at >= date_trunc('month', d2::timestamp) - interval '11 months'
        group by 1) x),
    'top', (select coalesce(jsonb_agg(x), '[]') from (
        select i.name_ru, i.name_kz, sum(i.qty) qty from order_items i join o on o.id = i.order_id
        where o.status <> 'cancelled' group by 1, 2 order by 3 desc limit 8) x))
  into res from k;
  return res;
end $$;

-- CSV: только реальные оплаченные заказы (тестовые не входят в финансовые отчёты)
create or replace function report_orders(c uuid, d1 date, d2 date) returns table(id bigint, created_at timestamptz, customer_name text, phone text,
  fulfillment text, payment_method text, status order_status, subtotal int, promo_discount int, bonus_used int, delivery_fee int, total int)
language plpgsql stable security definer set search_path = public as $$
begin
  perform need(c, 'analytics');
  return query select o.id, o.created_at, o.customer_name, o.phone, o.fulfillment, o.payment_method, o.status,
    o.subtotal, o.promo_discount, o.bonus_used, o.delivery_fee, o.total
  from orders o where o.cafe_id = c and o.payment_status = 'paid' and not o.is_test
   and o.created_at >= d1 and o.created_at < d2 + 1 order by o.created_at;
end $$;

-- =====================================================================
-- RLS: по умолчанию всё закрыто; открыто только нужное
-- =====================================================================
alter table cafes enable row level security;
alter table settings enable row level security;
alter table profiles enable row level security;
alter table welcome_claims enable row level security;
alter table staff enable row level security;
alter table owner_requests enable row level security;
alter table audit_log enable row level security;
alter table categories enable row level security;
alter table products enable row level security;
alter table promocodes enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;
alter table order_events enable row level security;
alter table notifications enable row level security;
alter table bonus_accounts enable row level security;
alter table bonus_transactions enable row level security;
alter table rate_limits enable row level security;

drop policy if exists p_cafes_read on cafes;           create policy p_cafes_read on cafes for select using (true);
drop policy if exists p_settings_read on settings;     create policy p_settings_read on settings for select using (true);
drop policy if exists p_settings_write on settings;    create policy p_settings_write on settings for update using (has_perm(cafe_id, 'settings')) with check (has_perm(cafe_id, 'settings'));
drop policy if exists p_cat_read on categories;        create policy p_cat_read on categories for select using (active or has_perm(cafe_id, 'menu'));
drop policy if exists p_cat_write on categories;       create policy p_cat_write on categories for all using (has_perm(cafe_id, 'menu')) with check (has_perm(cafe_id, 'menu'));
drop policy if exists p_prod_read on products;         create policy p_prod_read on products for select using (active or has_perm(cafe_id, 'menu'));
drop policy if exists p_prod_write on products;        create policy p_prod_write on products for all using (has_perm(cafe_id, 'menu')) with check (has_perm(cafe_id, 'menu'));
drop policy if exists p_promo on promocodes;           create policy p_promo on promocodes for all using (has_perm(cafe_id, 'promocodes')) with check (has_perm(cafe_id, 'promocodes'));
drop policy if exists p_prof_own on profiles;          create policy p_prof_own on profiles for select using (id = auth.uid());
drop policy if exists p_staff_own on staff;            create policy p_staff_own on staff for select using (user_id = auth.uid());
drop policy if exists p_audit on audit_log;            create policy p_audit on audit_log for select using (is_founder());
drop policy if exists p_orders_read on orders;         create policy p_orders_read on orders for select using (user_id = auth.uid() or has_perm(cafe_id, 'orders') or has_perm(cafe_id, 'kitchen'));
drop policy if exists p_items_read on order_items;     create policy p_items_read on order_items for select using (exists(select 1 from orders o where o.id = order_id));
drop policy if exists p_events_read on order_events;   create policy p_events_read on order_events for select using (exists(select 1 from orders o where o.id = order_id));
drop policy if exists p_notif on notifications;        create policy p_notif on notifications for select using (has_perm(cafe_id, 'orders'));
drop policy if exists p_bacc on bonus_accounts;        create policy p_bacc on bonus_accounts for select using (user_id = auth.uid() or exists(select 1 from staff where user_id = auth.uid() and 'bonuses' = any(permissions)) or is_founder());
drop policy if exists p_btx on bonus_transactions;     create policy p_btx on bonus_transactions for select using (user_id = auth.uid() or exists(select 1 from staff where user_id = auth.uid() and ('bonuses' = any(permissions) or role in ('founder','owner'))));
-- Никаких insert/update/delete политик для заказов, бонусов, ролей: только через функции выше.

-- права на функции: внутренние закрыты от сайта
revoke all on function bootstrap_founder(text), confirm_payment_internal(bigint, text), release_reserve(orders),
  bonus_tx(uuid, bigint, bonus_kind, text, int, text, boolean), rate_hit(text, int, interval), audit(text, text, jsonb),
  handle_new_user(), calc_order(jsonb) from public, anon, authenticated;

-- аудит изменений меню, промокодов и настроек
create or replace function audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_log(actor, action, target, details)
  values (auth.uid(), tg_table_name || '_' || lower(tg_op), coalesce(new.cafe_id, old.cafe_id)::text,
          case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end);
  return coalesce(new, old);
end $$;
drop trigger if exists a_products on products;     create trigger a_products after insert or update or delete on products for each row execute function audit_row();
drop trigger if exists a_promocodes on promocodes; create trigger a_promocodes after insert or update or delete on promocodes for each row execute function audit_row();
drop trigger if exists a_settings on settings;     create trigger a_settings after update on settings for each row execute function audit_row();

-- Права доступа для сайта (новые проекты Supabase не открывают таблицы автоматически).
-- Что видно и что можно менять, по-прежнему решают правила RLS и проверки внутри функций.
-- Каждая команда выполняется отдельно: одна ошибка не отменяет остальные.
do $$
declare s text; errs text := '';
begin
  foreach s in array array[
    'grant usage on schema public to anon, authenticated',
    'grant select on public.cafes, public.settings, public.categories, public.products to anon, authenticated',
    'grant select on public.profiles, public.staff, public.audit_log, public.promocodes, public.orders, public.order_items, public.order_events, public.notifications, public.bonus_accounts, public.bonus_transactions to authenticated',
    'grant insert, update, delete on public.categories, public.products, public.promocodes to authenticated',
    'grant update on public.settings to authenticated',
    'grant execute on function public.quote_order(jsonb), public.place_order(jsonb), public.claim_paid(uuid), public.order_by_token(uuid), public.phone_free(text), public.has_perm(uuid, text), public.is_founder(), public.norm_phone(text), public.is_pro(uuid) to anon, authenticated',
    'grant execute on function public.my_bonus(), public.update_my_name(text), public.delete_my_account(), public.my_role(), public.all_perms(), public.need(uuid, text) to authenticated',
    'grant execute on function public.confirm_payment(bigint), public.refund_order(bigint, text), public.set_order_status(bigint, public.order_status), public.add_manual_order(jsonb) to authenticated',
    'grant execute on function public.staff_assign(text, public.staff_role, text[], uuid), public.staff_revoke(uuid), public.owner_request(text, uuid), public.owner_confirm(uuid, text, text) to authenticated',
    'grant execute on function public.set_full_bonus_permission(uuid, boolean), public.set_plan(uuid, text), public.staff_list(uuid), public.bonus_adjust(uuid, uuid, int, text) to authenticated',
    'grant execute on function public.customers_list(uuid), public.analytics(uuid, date, date), public.report_orders(uuid, date, date) to authenticated',
    'revoke all on function public.bootstrap_founder(text), public.confirm_payment_internal(bigint, text), public.release_reserve(public.orders), public.bonus_tx(uuid, bigint, public.bonus_kind, text, int, text, boolean), public.rate_hit(text, int, interval), public.audit(text, text, jsonb), public.handle_new_user(), public.calc_order(jsonb) from public, anon, authenticated'
  ] loop
    begin execute s; exception when others then errs := errs || E'\n' || sqlerrm; end;
  end loop;
  if errs <> '' then raise notice 'Ошибки: %', errs; end if;
end $$;

