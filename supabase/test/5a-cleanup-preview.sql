-- ШАГ 1. ПРЕДПРОСМОТР — только чтение, ничего не меняет.
-- Показывает, сколько записей удалит 5-cleanup-test.sql и что останется.
with
  tu as (select id from auth.users where email in (
    'bc-test-client1@example.com','bc-test-client2@example.com','bc-test-owner@example.com',
    'bc-test-admin@example.com','bc-test-kitchen@example.com')),
  tphones as (select unnest(array['+77000000001','+77000000002','+77000000003','+77000000004',
    '+77000000005','+77000000090','+77000000091','+77000000092']) p),
  tord as (select id from orders where created_at < '2026-11-27 02:00:00+05' and
    (user_id in (select id from tu) or (user_id is null and phone in (select p from tphones))))
select 'УДАЛИТСЯ: тестовые аккаунты' as что, count(*) as записей from tu
union all select 'УДАЛИТСЯ: роли тестовых сотрудников', count(*) from staff where user_id in (select id from tu)
union all select '   из них Owner с правом 100% бонусами', count(*) from staff where user_id in (select id from tu) and role = 'owner' and 'bonus_full_payment' = any(permissions)
union all select 'УДАЛИТСЯ: профили', count(*) from profiles where id in (select id from tu)
union all select 'УДАЛИТСЯ: бонусные счета (вкл. резервы)', count(*) from bonus_accounts where user_id in (select id from tu)
union all select '   сумма резервов на этих счетах', coalesce(sum(reserved + welcome_reserved), 0) from bonus_accounts where user_id in (select id from tu)
union all select 'УДАЛИТСЯ: операции с бонусами', count(*) from bonus_transactions where user_id in (select id from tu) or order_id in (select id from tord)
union all select 'УДАЛИТСЯ: тестовые заказы', count(*) from tord
union all select 'УДАЛИТСЯ: позиции заказов', count(*) from order_items where order_id in (select id from tord)
union all select 'УДАЛИТСЯ: события заказов', count(*) from order_events where order_id in (select id from tord)
union all select 'УДАЛИТСЯ: уведомления о заказах', count(*) from notifications where order_id in (select id from tord)
union all select 'УДАЛИТСЯ: отметки приветственного бонуса', count(*) from welcome_claims where user_id in (select id from tu) or phone in (select p from tphones)
union all select 'УДАЛИТСЯ: запросы на роль Owner', count(*) from owner_requests where target in (select id from tu)
union all select 'УДАЛИТСЯ: промокод TEST-10', count(*) from promocodes where code = 'TEST-10'
union all select 'ОСТАНЕТСЯ: Founder', count(*) from staff where role = 'founder'
union all select 'ОСТАНЕТСЯ: Founder среди удаляемых (должно быть 0)', count(*) from staff where role = 'founder' and user_id in (select id from tu)
union all select 'ОСТАНЕТСЯ: другие аккаунты', count(*) from auth.users where id not in (select id from tu)
union all select 'ОСТАНЕТСЯ: другие заказы', count(*) from orders where id not in (select id from tord)
union all select 'ОСТАНЕТСЯ: блюда', count(*) from products
union all select 'ОСТАНЕТСЯ: категории', count(*) from categories
union all select 'ОСТАНЕТСЯ: настройки кафе', count(*) from settings
union all select 'ОСТАНЕТСЯ: журнал действий', count(*) from audit_log;
