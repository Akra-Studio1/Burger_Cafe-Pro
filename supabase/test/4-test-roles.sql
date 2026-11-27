-- ТОЛЬКО ДЛЯ ПРОВЕРКИ. Выдаёт роли тестовым аккаунтам bc-test-…@example.com.
-- Можно запускать повторно. Вашу роль Founder этот файл не трогает.

do $$ declare c uuid := (select id from cafes where slug = 'burger-cafe'); begin
  insert into staff(user_id, cafe_id, role, permissions)
    select id, c, 'owner', all_perms() || 'bonus_full_payment'::text from auth.users where email = 'bc-test-owner@example.com'
  on conflict (user_id) do nothing;
  insert into staff(user_id, cafe_id, role, permissions)
    select id, c, 'admin', array['orders','payments','menu'] from auth.users where email = 'bc-test-admin@example.com'
  on conflict (user_id) do nothing;
  insert into staff(user_id, cafe_id, role, permissions)
    select id, c, 'kitchen', array['kitchen'] from auth.users where email = 'bc-test-kitchen@example.com'
  on conflict (user_id) do nothing;
  insert into audit_log(action, target) values ('test_roles_granted', 'bc-test');
end $$;
select u.email, s.role, s.permissions from staff s join auth.users u on u.id = s.user_id;
