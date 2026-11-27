-- ШАГ 2. УДАЛЕНИЕ ТЕСТОВЫХ ДАННЫХ. Запускать только после 5a-cleanup-preview.sql.
-- Весь блок DO — одна транзакция: при ЛЮБОЙ ошибке или несработавшей проверке
-- откатывается всё, и в базе ничего не меняется.
-- Тестовые аккаунты выбираются по точному списку email, заказы — по их аккаунтам
-- или по точному списку тестовых номеров (только гостевые и только созданные до 27.11.2026 02:00).
-- Меню, категории, цены, настройки, Founder и журнал действий не трогаются.
do $$
declare
  tu uuid[];                                 -- id тестовых аккаунтов
  tord bigint[];                             -- id тестовых заказов
  tphones text[] := array['+77000000001','+77000000002','+77000000003','+77000000004',
                          '+77000000005','+77000000090','+77000000091','+77000000092'];
  founder_before text; menu_before text; settings_before text; other_users int; other_orders int; n int;
begin
  select coalesce(array_agg(id), '{}') into tu from auth.users where email in (
    'bc-test-client1@example.com','bc-test-client2@example.com','bc-test-owner@example.com',
    'bc-test-admin@example.com','bc-test-kitchen@example.com');
  select coalesce(array_agg(id), '{}') into tord from orders where created_at < '2026-11-27 02:00:00+05'
    and (user_id = any(tu) or (user_id is null and phone = any(tphones)));

  -- предохранители: неожиданный объём или Founder среди удаляемых → отмена
  if cardinality(tu) > 5 then raise exception 'Стоп: найдено % тестовых аккаунтов, ожидалось не больше 5', cardinality(tu); end if;
  if cardinality(tord) > 30 then raise exception 'Стоп: найдено % тестовых заказов, ожидалось не больше 30', cardinality(tord); end if;
  if exists(select 1 from staff where role = 'founder' and user_id = any(tu)) then raise exception 'Стоп: Founder попал в список удаления'; end if;
  if exists(select 1 from promocodes p where p.code = 'TEST-10' and exists(select 1 from orders o where o.promo_id = p.id and not o.id = any(tord)))
    then raise exception 'Стоп: TEST-10 использован в нетестовом заказе'; end if;

  -- снимок того, что должно остаться без изменений
  select string_agg(user_id || ':' || role || ':' || array_to_string(permissions, ','), ';') into founder_before from staff where role = 'founder';
  select md5(string_agg(p::text, '' order by id)) into menu_before from (select id, name_ru, name_kz, price, available, active, category_id, image_url from products union all select id, name_ru, name_kz, sort, active, null::boolean, null::uuid, icon from categories) p;
  select md5(string_agg(s::text, '' order by cafe_id)) into settings_before from settings s;
  select count(*) into other_users from auth.users where not id = any(tu);
  select count(*) into other_orders from orders where not id = any(tord);

  -- удаление (порядок учитывает внешние ключи)
  delete from notifications where order_id = any(tord);                       -- без внешнего ключа, удаляем явно
  delete from bonus_transactions where order_id = any(tord) or user_id = any(tu);
  delete from orders where id = any(tord);                                    -- order_items и order_events удаляются каскадом
  delete from promocodes where code = 'TEST-10';
  delete from welcome_claims where user_id = any(tu) or phone = any(tphones);
  delete from owner_requests where target = any(tu);                          -- ссылка без каскада, иначе удаление аккаунта упадёт
  delete from staff where user_id = any(tu);                                  -- роли, в т.ч. Owner и его право bonus_full_payment
  delete from auth.users where id = any(tu);                                  -- каскадом: profiles, bonus_accounts (вкл. резервы), сессии Supabase

  -- проверки после удаления: при любом несовпадении всё откатывается
  if exists(select 1 from auth.users where id = any(tu)) then raise exception 'Откат: тестовые аккаунты остались'; end if;
  if exists(select 1 from profiles where id = any(tu)) or exists(select 1 from bonus_accounts where user_id = any(tu))
     or exists(select 1 from bonus_transactions where user_id = any(tu)) or exists(select 1 from staff where user_id = any(tu))
     then raise exception 'Откат: остались связанные записи тестовых аккаунтов'; end if;
  if exists(select 1 from orders where id = any(tord)) or exists(select 1 from order_items where order_id = any(tord))
     or exists(select 1 from order_events where order_id = any(tord)) or exists(select 1 from notifications where order_id = any(tord))
     then raise exception 'Откат: остались данные тестовых заказов'; end if;
  if exists(select 1 from staff where user_id = any(tu) and (role = 'owner' or 'bonus_full_payment' = any(permissions)))
     then raise exception 'Откат: у тестового аккаунта осталась роль Owner или право 100%% бонусами'; end if;
  if coalesce((select string_agg(user_id || ':' || role || ':' || array_to_string(permissions, ','), ';') from staff where role = 'founder'), '') <> coalesce(founder_before, '')
     then raise exception 'Откат: изменилась роль Founder'; end if;
  if (select md5(string_agg(p::text, '' order by id)) from (select id, name_ru, name_kz, price, available, active, category_id, image_url from products union all select id, name_ru, name_kz, sort, active, null::boolean, null::uuid, icon from categories) p) <> menu_before
     then raise exception 'Откат: изменилось меню'; end if;
  if (select md5(string_agg(s::text, '' order by cafe_id)) from settings s) <> settings_before then raise exception 'Откат: изменились настройки'; end if;
  select count(*) into n from auth.users; if n <> other_users then raise exception 'Откат: затронуты другие аккаунты'; end if;
  select count(*) into n from orders; if n <> other_orders then raise exception 'Откат: затронуты другие заказы'; end if;

  insert into audit_log(action, target, details) values ('test_data_cleanup', 'bc-test',
    jsonb_build_object('users', cardinality(tu), 'orders', cardinality(tord)));
  raise notice 'Готово: удалено тестовых аккаунтов %, тестовых заказов %', cardinality(tu), cardinality(tord);
end $$;

-- итог (только чтение)
select (select count(*) from auth.users where email like 'bc-test-%@example.com') as test_users_left,
       (select count(*) from staff where role = 'owner') as owners_left,
       (select count(*) from staff where role = 'founder') as founder_count;
