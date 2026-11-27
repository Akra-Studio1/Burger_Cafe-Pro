import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const S = new URL('../', import.meta.url).pathname;
let pass = 0, fail = 0; const ok = (n, c, x = '') => { c ? pass++ : fail++; console.log((c ? '✅ ' : '❌ ') + n + (x ? ' — ' + x : '')); };
async function fresh() {
  const db = new PGlite();
  await db.exec(`create role anon; create role authenticated; create schema auth;
    create table auth.users (id uuid primary key default gen_random_uuid(), email text unique, raw_user_meta_data jsonb, created_at timestamptz default now());
    create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.uid', true), '')::uuid $$;`);
  await db.exec(fs.readFileSync(S + 'schema.sql', 'utf8')); await db.exec(fs.readFileSync(S + 'seed.sql', 'utf8'));
  const one = async (q, p) => (await db.query(q, p)).rows[0];
  const as = (u) => db.exec(`select set_config('test.uid', '${u || ''}', false)`);
  const reg = async (e, ph) => (await one(`insert into auth.users(email, raw_user_meta_data) values ($1,$2) returning id`, [e, JSON.stringify(ph ? { phone: ph } : {})])).id;
  const cafe = (await one(`select id from cafes`)).id; const prod = (await one(`select id from products where name_ru='Чизбургер'`)).id;
  const ord = async (u, phone, extra = {}) => { await as(u); return (await one(`select place_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Тест', phone, items: [{ id: prod, qty: 2 }], ...extra })])).r; };
  // воспроизводим состояние вашей базы
  const founder = await reg('real-founder@mail.kz', null); await as(null); await db.query(`select bootstrap_founder('real-founder@mail.kz')`);
  const ids = {};
  for (const [k, ph] of [['client1', '+7 700 000 00 01'], ['client2', '+7 700 000 00 05'], ['owner', '+7 700 000 00 02'], ['admin', '+7 700 000 00 03'], ['kitchen', '+7 700 000 00 04']]) ids[k] = await reg(`bc-test-${k}@example.com`, ph);
  await db.exec(`insert into staff(user_id,cafe_id,role,permissions) values ('${ids.owner}','${cafe}','owner',all_perms()||'bonus_full_payment'::text),('${ids.admin}','${cafe}','admin','{orders,payments,menu}'),('${ids.kitchen}','${cafe}','kitchen','{kitchen}')`);
  await as(founder); await db.query(`select owner_request('bc-test-owner@example.com',$1)`, [cafe]);   // запрос на Owner к тестовому аккаунту
  const realUser = await reg('real-client@mail.kz', '+7 700 000 00 99');                             // реальный клиент с «похожим» номером
  await ord(null, '+7 700 000 00 91'); await ord(null, '+7 700 000 00 90'); await ord(null, '+7 700 000 00 92');
  const o1 = await ord(ids.client1, '+7 700 000 00 01', { payment_method: 'kaspi_transfer' }); await as(null); await db.query(`select claim_paid($1)`, [o1.token]);
  await as(ids.admin); await db.query(`select confirm_payment($1)`, [o1.id]);
  await ord(ids.client1, '+7 700 000 00 01', { bonus: 300 });                                        // заказ с резервом бонусов
  await as(ids.owner); await db.exec(`insert into promocodes(cafe_id,code,kind,value) values ('${cafe}','TEST-10','percent',10),('${cafe}','REAL5','percent',5)`);
  await db.query(`select bonus_adjust($1,$2,10,'тест')`, [ids.admin, cafe]);
  await ord(realUser, '+7 700 000 00 99');                                                           // реальный заказ — должен остаться
  await db.exec(`insert into rate_limits values ('order:phone:+77070000000', now(), 2)`);
  return { db, one, as, ids, founder, realUser };
}
const rows = async (db, q) => (await db.query(q)).rows;
// ---------- основной сценарий ----------
let { db, one, ids, founder, realUser } = await fresh();
const before = { products: (await one(`select md5(string_agg(p::text,'' order by id)) h from products p`)).h, settings: (await one(`select md5(string_agg(s::text,'')) h from settings s`)).h, audit: (await one(`select count(*)::int n from audit_log`)).n, rl: (await one(`select count(*)::int n from rate_limits`)).n };
const prev = await rows(db, fs.readFileSync(S + 'test/5a-cleanup-preview.sql', 'utf8'));
console.log(prev.map((r) => `   ${r['что']}: ${r['записей']}`).join('\n'));
const P = Object.fromEntries(prev.map((r) => [r['что'].trim(), Number(r['записей'])]));
ok('предпросмотр: 5 аккаунтов, 5 тестовых заказов, Founder не в списке', P['УДАЛИТСЯ: тестовые аккаунты'] === 5 && P['УДАЛИТСЯ: тестовые заказы'] === 5 && P['ОСТАНЕТСЯ: Founder среди удаляемых (должно быть 0)'] === 0);
await db.exec(`select set_config('test.uid','',false)`);
await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8'));
const cnt = async (q) => (await one(q)).n;
ok('тестовые аккаунты удалены', await cnt(`select count(*)::int n from auth.users where email like 'bc-test-%'`) === 0);
ok('нет профилей, бонусных счетов (вкл. резервы), операций, ролей тестовых аккаунтов', await cnt(`select (select count(*) from profiles where email like 'bc-test-%') + (select count(*) from bonus_accounts where user_id not in (select id from auth.users)) + (select count(*) from bonus_transactions where user_id not in (select id from auth.users)) + (select count(*) from staff where user_id not in (select id from auth.users)) as n`) === 0);
ok('нет тестовых заказов, позиций, событий, уведомлений', await cnt(`select (select count(*) from orders where phone like '+7700000009_' and phone <> '+77000000099') + (select count(*) from orders where phone in ('+77000000001')) + (select count(*) from order_items where order_id not in (select id from orders)) + (select count(*) from notifications where order_id not in (select id from orders)) as n`) === 0);
ok('нет запросов на Owner к тестовым аккаунтам', await cnt(`select count(*)::int n from owner_requests`) === 0);
ok('Owner и право 100% бонусами убраны (осталось только у Founder)', await cnt(`select count(*)::int n from staff where role='owner'`) === 0 && await cnt(`select count(*)::int n from staff where 'bonus_full_payment' = any(permissions) and role <> 'founder'`) === 0);
ok('Founder и его права не тронуты', (await one(`select role, user_id from staff where role='founder'`)).user_id === founder);
ok('реальный клиент с похожим номером и его заказ остались', await cnt(`select count(*)::int n from auth.users where id='${realUser}'`) === 1 && await cnt(`select count(*)::int n from orders where user_id='${realUser}'`) === 1);
ok('промокод TEST-10 удалён, другой промокод остался', await cnt(`select count(*)::int n from promocodes where code='TEST-10'`) === 0 && await cnt(`select count(*)::int n from promocodes where code='REAL5'`) === 1);
ok('меню и настройки не изменились', (await one(`select md5(string_agg(p::text,'' order by id)) h from products p`)).h === before.products && (await one(`select md5(string_agg(s::text,'')) h from settings s`)).h === before.settings);
ok('журнал действий сохранён и дополнен записью об очистке', await cnt(`select count(*)::int n from audit_log`) > before.audit && await cnt(`select count(*)::int n from audit_log where action='test_data_cleanup'`) === 1);
ok('rate_limits не очищается', await cnt(`select count(*)::int n from rate_limits`) === before.rl);
await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8'));
// настоящий Owner, назначенный до очистки, не мешает и не затрагивается
({ db, one, ids, founder } = await fresh());
const realOwner = (await one(`insert into auth.users(email, raw_user_meta_data) values ('real-owner@mail.kz','{}') returning id`)).id;
await db.exec(`update staff set user_id='${realOwner}' where role='owner'`);  // имитация: Owner уже настоящий
await db.exec(`select set_config('test.uid','',false)`); await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8'));
ok('настоящий Owner с правом 100% остаётся нетронутым', (await one(`select count(*)::int n from staff where user_id='${realOwner}' and role='owner' and 'bonus_full_payment' = any(permissions)`)).n === 1);
await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8'));
ok('повторный запуск безопасен (удалять уже нечего)', (await one(`select count(*)::int n from auth.users`)).n === 3);
// ---------- откат при ошибке ----------
({ db, one, ids, founder } = await fresh());
const snap = async () => (await one(`select (select count(*) from auth.users)||'/'||(select count(*) from orders)||'/'||(select count(*) from staff)||'/'||(select count(*) from bonus_transactions)||'/'||(select count(*) from promocodes) as s`)).s;
const s0 = await snap();
await db.exec(`update staff set role='admin', cafe_id=(select id from cafes), permissions='{}' where role='founder'; insert into staff(user_id,role,permissions) select id,'founder','{}' from auth.users where email='bc-test-kitchen@example.com' on conflict (user_id) do update set role='founder', cafe_id=null;`);
const s1 = await snap();
let e = null; try { await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8')); } catch (x) { e = x.message; }
ok('если Founder попал в список — скрипт останавливается, ничего не удалено', /Founder/.test(e || '') && (await snap()) === s1, e);
({ db, one } = await fresh());
const s2 = await snap();
await db.exec(`create function boom() returns trigger language plpgsql as $$ begin raise exception 'искусственная ошибка'; end $$; create trigger t_boom before delete on promocodes for each row execute function boom();`);
e = null; try { await db.exec(fs.readFileSync(S + 'test/5-cleanup-test.sql', 'utf8')); } catch (x) { e = x.message; }
ok('ошибка посередине удаления → полный откат (заказы, бонусы, уведомления на месте)', /искусственная/.test(e || '') && (await snap()) === s2, e);
console.log(`\nИтого: ${pass} пройдено, ${fail} провалено`);
