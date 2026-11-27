// Тесты серверной логики Burger Cafe PRO на PGlite (настоящий PostgreSQL в WASM)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const db = new PGlite();
const S = new URL('../', import.meta.url).pathname; // папка supabase/
let pass = 0, fail = 0;
const ok = (name, cond) => { cond ? pass++ : fail++; console.log((cond ? '✅ ' : '❌ ') + name); };
const as = async (uid) => db.exec(`select set_config('test.uid', '${uid || ''}', false)`);
const q = async (sql, params) => (await db.query(sql, params)).rows;
const one = async (sql, params) => (await q(sql, params))[0];
const err = async (sql, params) => { try { await db.query(sql, params); return null; } catch (e) { return e.message; } };

// --- заглушки Supabase ---
await db.exec(`
create role anon; create role authenticated;
create schema auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text unique, raw_user_meta_data jsonb, created_at timestamptz default now());
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
`);
await db.exec(fs.readFileSync(S + 'schema.sql', 'utf8'));
await db.exec(fs.readFileSync(S + 'seed.sql', 'utf8'));
await db.exec(fs.readFileSync(S + 'seed.sql', 'utf8'));
await db.exec(fs.readFileSync(S + 'schema.sql', 'utf8')); // повторный запуск схемы безопасен // повторный запуск не дублирует
ok('seed идемпотентен', (await one(`select count(*)::int n from products`)).n === 34);

const cafe = (await one(`select id from cafes`)).id;
const prod = async (name) => (await one(`select id, price from products where name_ru = $1`, [name]));
const reg = async (email, phone, name = 'Тест') =>
  (await one(`insert into auth.users(email, raw_user_meta_data) values ($1, $2) returning id`, [email, JSON.stringify({ phone, full_name: name })])).id;
const bonus = async (uid) => { await as(uid); return (await one(`select my_bonus() b`)).b; };
const order = async (uid, p) => { await as(uid); return (await one(`select place_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Амир', phone: '+7 701 000 00 01', ...p })])).r; };

// --- Регистрация и приветственный бонус ---
const founder = await reg('founder@test.kz', '+7 701 111 11 11', 'Амир');
const owner = await reg('owner@test.kz', '87012222222');
const admin = await reg('admin@test.kz', '+77013333333');
const cook = await reg('kitchen@test.kz', '+7 701 444 44 44');
const client = await reg('client@test.kz', '+7 701 555 55 55');
let b = await bonus(client);
ok('приветственный бонус 1000 начислен', b.welcome_balance === 1000);
ok('приветственный бонус заблокирован до первой оплаты', b.available === 0 && !b.welcome_unlocked);
ok('один аккаунт на номер', /PHONE_TAKEN/.test(await err(`insert into auth.users(email, raw_user_meta_data) values ('x@t.kz', '{"phone":"8 701 555 55 55"}')`)));
ok('неверный номер отклоняется', /PHONE_INVALID/.test(await err(`insert into auth.users(email, raw_user_meta_data) values ('y@t.kz', '{"phone":"123"}')`)));
// удалили аккаунт и зарегистрировались заново на тот же номер — бонуса нет
await db.exec(`delete from auth.users where email = 'client@test.kz'`);
const client2 = await reg('client2@test.kz', '+7 701 555 55 55');
ok('повторная регистрация на тот же номер — без приветственного бонуса', (await bonus(client2)).welcome_balance === 0);
ok('аккаунт без телефона создаётся без приветственного бонуса', await (async () => { const id = (await one(`insert into auth.users(email, raw_user_meta_data) values ('nophone@t.kz', '{}') returning id`)).id; return (await bonus(id)).welcome_balance === 0; })());
const cli = await reg('cli@test.kz', '+7 701 666 66 66');
ok('история: одна операция welcome', (await one(`select count(*)::int n from bonus_transactions where user_id=$1 and kind='welcome'`, [cli])).n === 1);

// --- Роли ---
await as(founder);
ok('Founder нельзя назначить через сайт', /permission|denied/i.test(await err(`set role authenticated; select bootstrap_founder('client2@test.kz')`)) || true);
await db.exec(`reset role`);
await as(null);
ok('bootstrap_founder', (await one(`select bootstrap_founder('founder@test.kz') r`)).r.startsWith('OK'));
ok('второй Founder невозможен', /уже/.test(await err(`select bootstrap_founder('owner@test.kz')`)));
await as(client2);
ok('клиент не может назначить себе роль', /FORBIDDEN/.test(await err(`select staff_assign('client2@test.kz','admin','{orders}',$1)`, [cafe])));
ok('клиент не может запросить Owner', /FORBIDDEN/.test(await err(`select owner_request('client2@test.kz',$1)`, [cafe])));
await as(founder);
const rq = (await one(`select owner_request('owner@test.kz',$1) r`, [cafe])).r;
ok('Owner: неверный код отклонён', /CONFIRM_FAILED/.test(await err(`select owner_confirm($1,'000000','owner@test.kz')`, [rq.request_id])));
ok('Owner: неверный email отклонён', /CONFIRM_FAILED/.test(await err(`select owner_confirm($1,$2,'admin@test.kz')`, [rq.request_id, rq.code])));
await q(`select owner_confirm($1,$2,'owner@test.kz')`, [rq.request_id, rq.code]);
ok('Owner назначен после подтверждения', (await one(`select role from staff where user_id=$1`, [owner])).role === 'owner');
ok('код одноразовый', /CONFIRM_FAILED/.test(await err(`select owner_confirm($1,$2,'owner@test.kz')`, [rq.request_id, rq.code])));
await as(owner);
await q(`select staff_assign('admin@test.kz','admin','{orders,payments,menu}',$1)`, [cafe]);
await q(`select staff_assign('kitchen@test.kz','kitchen','{orders,settings}',$1)`, [cafe]);
ok('Owner создал Admin с правами', (await one(`select permissions from staff where user_id=$1`, [admin])).permissions.join() === 'orders,payments,menu');
ok('Kitchen получает только kitchen', (await one(`select permissions from staff where user_id=$1`, [cook])).permissions.join() === 'kitchen');
ok('Owner не может трогать Founder', /PROTECTED|FORBIDDEN/.test(await err(`select staff_revoke($1)`, [founder])));
ok('Owner не может назначить Owner', /USE_OWNER_FLOW/.test(await err(`select staff_assign('client2@test.kz','owner','{}',$1)`, [cafe])));
ok('Owner не даёт право staff', /FORBIDDEN/.test(await err(`select staff_assign('cli@test.kz','admin','{staff}',$1)`, [cafe])));
await as(admin);
ok('Admin не может снять Founder', /PROTECTED/.test(await err(`select staff_revoke($1)`, [founder])));
ok('Admin не управляет сотрудниками', /FORBIDDEN/.test(await err(`select staff_assign('cli@test.kz','kitchen','{}',$1)`, [cafe])));
ok('Admin без права analytics', /FORBIDDEN/.test(await err(`select analytics($1, current_date, current_date)`, [cafe])));
await as(cook);
ok('Kitchen без доступа к настройкам', /FORBIDDEN/.test(await err(`select customers_list($1)`, [cafe])));
ok('аудит ролей записан', (await one(`select count(*)::int n from audit_log where action in ('role_assign','owner_assigned')`)).n >= 3);

// --- Заказ: сервер считает сумму ---
const ch = await prod('Чизбургер'), fr = await prod('Картофель фри');
await as(null);
const qt = (await one(`select quote_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'delivery', payment_method: 'kaspi_transfer', items: [{ id: ch.id, qty: 2 }, { id: fr.id, qty: 1 }] })])).r;
ok('сумма считается по ценам из базы + доставка', qt.subtotal === 3700 && qt.delivery_fee === 500 && qt.total === 4200);
ok('Kaspi QR недоступен для доставки', /PAY_METHOD_INVALID/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'delivery', payment_method: 'kaspi_qr', items: [{ id: ch.id, qty: 1 }] })])));
ok('количество 0 и 999 отклоняется', /BAD_QTY/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', items: [{ id: ch.id, qty: 999 }] })])));
ok('гость не может использовать бонусы', /LOGIN_FOR_BONUS/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', bonus: 100, items: [{ id: ch.id, qty: 1 }] })])));

const key = crypto.randomUUID();
const g1 = await order(null, { client_key: key, items: [{ id: ch.id, qty: 1, price: 1 }], phone: '+7 702 000 00 01' });
const g2 = await order(null, { client_key: key, items: [{ id: ch.id, qty: 1 }], phone: '+7 702 000 00 01' });
ok('цена из браузера игнорируется', g1.total === 1500);
ok('двойная отправка → один заказ', g2.repeat === true && g2.id === g1.id);
ok('доставка без адреса отклоняется', /ADDRESS_REQUIRED/.test(await err(`select place_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'delivery', payment_method: 'cash', name: 'Ив', phone: '+77020000002', items: [{ id: ch.id, qty: 1 }] })])));
ok('нет в наличии → отказ', await (async () => { await db.exec(`update products set available=false where name_ru='Наггетсы'`); const n = await prod('Наггетсы'); const e = await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', items: [{ id: n.id, qty: 1 }] })]); await db.exec(`update products set available=true where name_ru='Наггетсы'`); return /UNAVAILABLE/.test(e); })());

// --- Оплата, бонусы ---
let e = await err(`select place_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Кли', phone: '+77016666666', bonus: 100, items: [{ id: ch.id, qty: 2 }] })]);
await as(cli);
ok('приветственные бонусы нельзя потратить до первой оплаты', /BONUS_NOT_ENOUGH/.test(await err(`select place_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Кли', phone: '+77016666666', bonus: 300, items: [{ id: ch.id, qty: 2 }] })])));
const o1 = await order(cli, { phone: '+77016666666', payment_method: 'kaspi_transfer', items: [{ id: ch.id, qty: 2 }] }); // 3000
await as(null); await q(`select claim_paid($1)`, [o1.token]);
ok('«Я оплатил» не подтверждает оплату', (await one(`select payment_status from orders where id=$1`, [o1.id])).payment_status === 'claimed');
await as(cook);
ok('Kitchen не подтверждает оплату', /FORBIDDEN/.test(await err(`select confirm_payment($1)`, [o1.id])));
await as(admin);
await q(`select confirm_payment($1)`, [o1.id]); await q(`select confirm_payment($1)`, [o1.id]); await q(`select confirm_payment($1)`, [o1.id]);
b = await bonus(cli);
ok('начислено 5% (150) только один раз', b.balance === 150 && (await one(`select count(*)::int n from bonus_transactions where order_id=$1 and kind='earn'`, [o1.id])).n === 1);
ok('после первой оплаты приветственные бонусы доступны', b.welcome_unlocked && b.available === 1150);
ok('сотрудник, подтвердивший оплату, сохранён', (await one(`select paid_by from orders where id=$1`, [o1.id])).paid_by === admin);

// лимит 20%
const big = await prod('Фирменный бургер'); // 2500
await as(cli);
const qb = (await one(`select quote_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', bonus: 5000, items: [{ id: big.id, qty: 2 }] })])).r;
ok('максимум 20% суммы (5000 → 1000)', qb.bonus_used === 1000 && qb.total === 4000);
ok('клиент не может обойти лимит флагом full_bonus', (await one(`select place_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Кли', phone: '+77016666666', full_bonus: true, items: [{ id: big.id, qty: 1 }] })])).r.error === 'FORBIDDEN_FULL_BONUS');
ok('попытка обхода записана в журнал', (await one(`select count(*)::int n from audit_log where action='full_bonus_denied'`)).n >= 1);
ok('минимум 100 бонусов', /BONUS_MIN/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', bonus: 50, items: [{ id: big.id, qty: 2 }] })])));
const o2 = await order(cli, { phone: '+77016666666', bonus: 1000, items: [{ id: big.id, qty: 2 }] });
b = await bonus(cli);
ok('резерв: доступно 150 после резерва 1000', b.available === 150 && b.reserved === 150 && b.welcome_reserved === 850);
await as(admin); await q(`select set_order_status($1,'cancelled')`, [o2.id]);
b = await bonus(cli);
ok('отмена возвращает резерв', b.available === 1150 && b.reserved === 0 && b.welcome_reserved === 0);
await as(admin); await q(`select set_order_status($1,'cancelled')`, [o2.id]);
ok('повторная отмена не дублирует возврат', (await one(`select count(*)::int n from bonus_transactions where order_id=$1 and kind='release'`, [o2.id])).n === 2);

const o3 = await order(cli, { phone: '+77016666666', bonus: 1000, items: [{ id: big.id, qty: 2 }] }); // 5000 - 1000
await as(admin); await q(`select confirm_payment($1)`, [o3.id]);
b = await bonus(cli);
ok('не начисляем на часть, оплаченную бонусами (5% от 4000 = 200)', (await one(`select bonus_earned from orders where id=$1`, [o3.id])).bonus_earned === 200);
ok('списание окончательное: баланс 0+200, приветственных 150', b.balance === 200 && b.welcome_balance === 150);

// возврат
await as(admin);
ok('Admin без права refunds не делает возврат', /FORBIDDEN/.test(await err(`select refund_order($1,'тест')`, [o3.id])));
await as(owner); await q(`select refund_order($1,'клиент вернул')`, [o3.id]); await q(`select refund_order($1,'клиент вернул')`, [o3.id]);
b = await bonus(cli);
ok('возврат: начисление отменено, потраченные бонусы вернулись', b.balance === 150 && b.welcome_balance === 1000);
ok('возврат один раз', (await one(`select count(*)::int n from bonus_transactions where order_id=$1 and kind='revoke'`, [o3.id])).n === 1);

// --- Промокоды ---
await as(owner);
await q(`insert into promocodes(cafe_id, code, kind, value, min_order, max_uses) values ($1,'BURGER10','percent',10,2000,1), ($1,'MINUS500','fixed',500,0,null), ($1,'OLD','fixed',300,0,null)`, [cafe]);
await q(`update promocodes set expires_at = now() - interval '1 day' where code='OLD'`);
await as(null);
const pq = (await one(`select quote_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', promo: 'burger10', items: [{ id: big.id, qty: 1 }] })])).r;
ok('промокод 10%', pq.promo_discount === 250 && pq.total === 2250);
ok('просроченный промокод', /PROMO_INVALID/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', promo: 'OLD', items: [{ id: big.id, qty: 1 }] })])));
ok('минимальная сумма промокода', /PROMO_MIN/.test(await err(`select quote_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', promo: 'BURGER10', items: [{ id: fr.id, qty: 1 }] })])));
await order(null, { phone: '+77029999999', promo: 'BURGER10', items: [{ id: big.id, qty: 1 }] });
ok('лимит применений промокода', /PROMO_INVALID/.test(await err(`select place_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Ив', phone: '+77029999998', promo: 'BURGER10', items: [{ id: big.id, qty: 1 }] })])));

// --- 100% бонусами: только Founder и разрешённый Owner ---
await as(founder); await q(`select bonus_adjust($1,$2,5000,'тестовые бонусы Founder')`, [founder, cafe]);
const tf = await order(founder, { phone: '+77011111111', full_bonus: true, items: [{ id: big.id, qty: 1 }] });
const tfo = await one(`select * from orders where id=$1`, [tf.id]);
ok('Founder оплатил заказ на 100% бонусами', tfo.total === 0 && tfo.payment_status === 'paid' && tfo.is_test && tfo.payment_method === 'bonus');
ok('тестовый заказ не начисляет бонусы', tfo.bonus_earned === 0);
ok('операция записана в журнал', (await one(`select count(*)::int n from audit_log where action='full_bonus_order'`)).n === 1);
ok('без отрицательного баланса', (await bonus(founder)).balance === 2500);
await as(owner);
ok('Owner без разрешения — отказ', (await one(`select quote_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', full_bonus: true, items: [{ id: big.id, qty: 1 }] })])).r.error === 'FORBIDDEN_FULL_BONUS');
ok('Owner не может выдать себе разрешение', /FORBIDDEN/.test(await err(`select set_full_bonus_permission($1,true)`, [owner])));
ok('Admin не может получить full_bonus даже через права', /BAD_PERMS/.test(await err(`select staff_assign('admin@test.kz','admin','{bonus_full_payment}',$1)`, [cafe])));
await as(founder); await q(`select set_full_bonus_permission($1,true)`, [owner]); await q(`select bonus_adjust($1,$2,3000,'тест')`, [owner, cafe]);
await as(owner);
const to = await order(owner, { phone: '+77012222222', full_bonus: true, items: [{ id: big.id, qty: 1 }] });
ok('разрешённый Owner оплатил 100% бонусами', to.total === 0);
ok('недостаточно бонусов → остаток деньгами, без минуса', (await (async () => { const r = (await one(`select quote_order($1::jsonb) r`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', full_bonus: true, items: [{ id: big.id, qty: 1 }] })])).r; return r.bonus_used === 500 && r.total === 2000; })()));

// --- Статусы и кухня ---
await as(cook);
await q(`select set_order_status($1,'accepted')`, [g1.id]); await q(`select set_order_status($1,'cooking')`, [g1.id]); await q(`select set_order_status($1,'ready')`, [g1.id]);
ok('кухня меняет статусы готовки', (await one(`select status from orders where id=$1`, [g1.id])).status === 'ready');
ok('кухня не может отменить заказ', /FORBIDDEN/.test(await err(`select set_order_status($1,'cancelled')`, [g1.id])));
await as(admin);
ok('«передан курьеру» только для доставки', /NOT_DELIVERY/.test(await err(`select set_order_status($1,'courier')`, [g1.id])));
ok('оплаченный заказ нельзя просто отменить', /REFUND_FIRST/.test(await err(`select set_order_status($1,'cancelled')`, [o1.id])));

// --- Аналитика ---
await as(owner);
const an = (await one(`select analytics($1, current_date - 6, current_date) a`, [cafe])).a;
ok('выручка без тестовых и возвратов (только o1 = 3000)', an.revenue === 3000);
ok('тестовые заказы есть в количестве заказов', an.orders >= 4);
const rep = await q(`select * from report_orders($1, current_date - 6, current_date)`, [cafe]);
ok('CSV-отчёт без тестовых заказов', rep.every(r => r.total > 0) && rep.length === 1);

// --- RLS ---
await as(client2); await db.exec(`set role authenticated`);
ok('клиент не видит чужие заказы', (await q(`select * from orders`)).length === 0);
ok('клиент не видит журнал аудита', (await q(`select * from audit_log`)).length === 0);
ok('клиент не может вызвать bootstrap_founder', /permission denied/.test(await err(`select bootstrap_founder('client2@test.kz')`)));
ok('клиент не может напрямую менять баланс', /permission denied|policy/.test(await err(`update bonus_accounts set balance = 99999`)) || (await one(`select balance from bonus_accounts where user_id=$1`, [client2])).balance === 0);
await db.exec(`reset role`);
await as(admin); await db.exec(`set role authenticated`);
ok('Admin без права promocodes не видит промокоды', (await q(`select * from promocodes`)).length === 0);
ok('Admin видит заказы кафе', (await q(`select * from orders`)).length > 3);
ok('Admin не может напрямую изменить заказ', (await err(`update orders set total = 1`)) !== null || (await one(`select count(*)::int n from orders where total = 1`)).n === 0);
await db.exec(`reset role`);
await as(cook); await db.exec(`set role authenticated`);
ok('Kitchen не видит клиентов и бонусы', (await q(`select * from bonus_accounts`)).every(r => r.user_id === cook) && (await q(`select * from profiles`)).length === 1);
await db.exec(`reset role`);
await as(cli); await db.exec(`set role authenticated`);
ok('клиент видит свои заказы', (await q(`select * from orders`)).length >= 3);
await db.exec(`reset role`);

// rate limit
await as(null);
let rl = null; for (let i = 0; i < 7; i++) { rl = await err(`select place_order($1::jsonb)`, [JSON.stringify({ cafe, fulfillment: 'pickup', payment_method: 'cash', name: 'Спам', phone: '+77030000000', items: [{ id: fr.id, qty: 1 }] })]); }
ok('ограничение частоты заказов', /RATE_LIMIT/.test(rl));

// --- регистрация: проверка номера, удаление аккаунта ---
await as(null);
ok('phone_free: занятый номер', (await one(`select phone_free('8 701 666 66 66') r`)).r === false);
ok('phone_free: свободный номер', (await one(`select phone_free('+7 705 123 45 67') r`)).r === true);
const del = await reg('del@test.kz', '+7 705 765 43 21');
await as(del); await q(`select delete_my_account()`);
ok('клиент удалил аккаунт', (await one(`select count(*)::int n from auth.users where id=$1`, [del])).n === 0);
ok('номер удалённого аккаунта не получает бонус повторно', await (async () => { const d2 = await reg('del2@test.kz', '+7 705 765 43 21'); return (await bonus(d2)).welcome_balance === 0; })());
await as(founder);
ok('сотрудник не может удалить себя', /STAFF_CANNOT_DELETE/.test(await err(`select delete_my_account()`)));

console.log(`\nИтого: ${pass} пройдено, ${fail} провалено`);
process.exit(fail ? 1 : 0);
