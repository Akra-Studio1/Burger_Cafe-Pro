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

-- ПРОВЕРКА (результат появится внизу): все строки должны быть true
select 'сайт видит меню' as проверка, has_table_privilege('anon', 'public.products', 'select') as ok
union all select 'есть кафе', exists(select 1 from public.cafes where slug = 'burger-cafe')
union all select 'есть меню (34 блюда)', (select count(*) = 34 from public.products)
union all select 'есть хранилище фото', exists(select 1 from storage.buckets where id = 'menu');
