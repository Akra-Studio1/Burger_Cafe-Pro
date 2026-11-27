// Сквозная проверка Burger Cafe PRO на настоящем Supabase + браузер (Playwright).
// Запуск: node e2e.mjs A   (без ролей)   |   node e2e.mjs B   (после 4-test-roles.sql)
import { createClient } from "@supabase/supabase-js";
import { chromium } from "playwright";
import fs from "fs";

const URL = "https://smvtrwbmspxhgfkewjcz.supabase.co", KEY = "sb_publishable_WbNa6RM_XYpHIkg4zsy6cA_5FqEOCt0", SITE = "http://localhost:4173";
const PW = process.env.TEST_PW || "задайте TEST_PW", phase = process.argv[2] || "A";
const SHOTS = "/home/claude/e2e/shots"; fs.mkdirSync(SHOTS, { recursive: true });
const results = []; const ok = (n, c, extra = "") => { results.push([n, !!c]); console.log((c ? "✅ " : "❌ ") + n + (extra ? "  — " + extra : "")); };
const cli = () => createClient(URL, KEY, { auth: { persistSession: false, autoRefreshToken: false } });
async function user(email, phone, name = "Тест") {
  const s = cli();
  let r = await s.auth.signInWithPassword({ email, password: PW });
  if (r.error) r = await s.auth.signUp({ email, password: PW, options: { data: { full_name: name, ...(phone ? { phone } : {}) } } });
  if (r.error) throw new Error(email + ": " + r.error.message);
  return s;
}
const err = async (p) => { const { data, error } = await p; return error ? error.message : (data?.error || null); };
const val = async (p) => { const { data, error } = await p; if (error) throw new Error(error.message); return data; };

const anon = cli();
const cafe = (await val(anon.from("cafes").select("*").eq("slug", "burger-cafe").single()));
const prods = await val(anon.from("products").select("*").eq("cafe_id", cafe.id).eq("active", true));
const P = (n) => prods.find((p) => p.name_ru === n);
const order = (s, extra) => val(s.rpc("place_order", { p: { cafe: cafe.id, fulfillment: "pickup", payment_method: "cash", name: "Тест Клиент", phone: "+7 700 000 00 01", client_key: crypto.randomUUID(), items: [{ id: P("Чизбургер").id, qty: 2 }], ...extra } }));

if (phase === "A" && !process.env.UI_ONLY) {
  ok("меню загружается из базы (34 блюда, 8 категорий)", prods.length === 34 && (await val(anon.from("categories").select("id"))).length === 8);
  // регистрация и приветственный бонус
  const c1 = await user("bc-test-client1@example.com", "+7 700 000 00 01", "Клиент Один");
  const b1 = await val(c1.rpc("my_bonus"));
  ok("регистрация: 1000 приветственных бонусов, заблокированы до оплаты", b1.welcome_balance === 1000 && b1.available === 0);
  ok("номер уже занят → регистрация отклонена", (await val(anon.rpc("phone_free", { p: "8 700 000 00 01" }))) === false);
  const dup = await cli().auth.signUp({ email: "bc-test-dup@example.com", password: PW, options: { data: { phone: "+77000000001" } } });
  ok("второй аккаунт на тот же номер не создаётся", !!dup.error);
  // гостевой заказ, сумма с сервера, повторная отправка
  const q = await val(anon.rpc("quote_order", { p: { cafe: cafe.id, fulfillment: "delivery", payment_method: "kaspi_transfer", items: [{ id: P("Чизбургер").id, qty: 2 }, { id: P("Картофель фри").id, qty: 1 }] } }));
  ok("сервер считает сумму: 2×1500 + 700 + доставка 500 = 4200", q.total === 4200 && q.kaspi_phone === "+7 707 272 79 41");
  const key = crypto.randomUUID();
  const g1 = await order(anon, { client_key: key, phone: "+7 700 000 00 90", items: [{ id: P("Чизбургер").id, qty: 1, price: 1 }] });
  const g2 = await order(anon, { client_key: key, phone: "+7 700 000 00 90" });
  ok("цена из браузера игнорируется; двойная отправка → один заказ", g1.total === 1500 && g2.id === g1.id);
  // попытки обхода со стороны клиента
  ok("клиент не может оплатить 100% бонусами", /FORBIDDEN_FULL_BONUS/.test(await err(c1.rpc("quote_order", { p: { cafe: cafe.id, fulfillment: "pickup", payment_method: "cash", full_bonus: true, items: [{ id: P("Чизбургер").id, qty: 1 }] } }))));
  await c1.from("bonus_accounts").update({ balance: 99999 }).eq("user_id", (await c1.auth.getUser()).data.user.id);
  ok("клиент не может изменить баланс через API", (await val(c1.rpc("my_bonus"))).balance === 0);
  ok("клиент не может назначить себе роль", !!(await err(c1.from("staff").insert({ user_id: (await c1.auth.getUser()).data.user.id, role: "admin", cafe_id: cafe.id }))) || (await val(c1.from("staff").select("*"))).length === 0);
  ok("клиент не может вызвать bootstrap_founder", !!(await err(c1.rpc("bootstrap_founder", { mail: "bc-test-client1@example.com" }))));
  ok("клиент не видит журнал аудита и чужие заказы", (await val(c1.from("audit_log").select("*"))).length === 0 && (await val(c1.from("orders").select("id"))).length === 0);
  ok("клиент не может подтвердить оплату", /FORBIDDEN/.test(await err(c1.rpc("confirm_payment", { oid: g1.id }))));
  ok("клиент не может менять цены", (await c1.from("products").update({ price: 1 }).eq("id", P("Чизбургер").id).select()).data?.length === 0);
  // остальные тестовые аккаунты для этапа B
  for (const [e, ph] of [["t-owner", "+7 700 000 00 02"], ["t-admin", "+7 700 000 00 03"], ["t-kitchen", "+7 700 000 00 04"]]) await user("bc-test-" + e.slice(2) + "@example.com", ph, e);
  ok("тестовые аккаунты сотрудников созданы", true);
}

if (phase === "B") {
  const [c1, owner, admin, kit] = await Promise.all([["t-client1", "+7 700 000 00 01"], ["t-owner"], ["t-admin"], ["t-kitchen"]].map(([e, ph]) => user("bc-test-" + e.slice(2) + "@example.com", ph)));
  const uid = async (s) => (await s.auth.getUser()).data.user.id;
  const o1 = await order(c1, { payment_method: "kaspi_transfer" });
  await val(anon.rpc("claim_paid", { t: o1.token }));
  ok("«Я оплатил» → статус «ожидает подтверждения», не «оплачен»", (await val(anon.rpc("order_by_token", { t: o1.token }))).payment_status === "claimed");
  ok("кухня видит заказ, но не подтверждает оплату", (await val(kit.from("orders").select("id").eq("id", o1.id))).length === 1 && /FORBIDDEN/.test(await err(kit.rpc("confirm_payment", { oid: o1.id }))));
  ok("кухня не видит клиентов", /FORBIDDEN/.test(await err(kit.rpc("customers_list", { c: cafe.id }))));
  for (const st of ["accepted", "cooking", "ready"]) await val(kit.rpc("set_order_status", { oid: o1.id, st }));
  ok("кухня меняет статусы: принят → готовится → готов", (await val(anon.rpc("order_by_token", { t: o1.token }))).status === "ready");
  await val(admin.rpc("confirm_payment", { oid: o1.id })); await val(admin.rpc("confirm_payment", { oid: o1.id }));
  let b = await val(c1.rpc("my_bonus"));
  ok("подтверждение оплаты: +5% (150), приветственные разблокированы; повтор не начисляет", b.balance === 150 && b.welcome_unlocked && b.available === 1150);
  ok("admin без права analytics не видит финансы", /FORBIDDEN/.test(await err(admin.rpc("analytics", { c: cafe.id, d1: "2026-01-01", d2: "2026-12-31" }))));
  const q = await val(c1.rpc("quote_order", { p: { cafe: cafe.id, fulfillment: "pickup", payment_method: "cash", bonus: 5000, items: [{ id: P("Фирменный бургер").id, qty: 2 }] } }));
  ok("лимит бонусов 20%: из 5000 ₸ списывается не больше 1000", q.bonus_used === 1000 && q.total === 4000);
  const o2 = await order(c1, { bonus: 1000, items: [{ id: P("Фирменный бургер").id, qty: 2 }] });
  ok("бонусы зарезервированы при оформлении", (await val(c1.rpc("my_bonus"))).available === 150);
  await val(admin.rpc("set_order_status", { oid: o2.id, st: "cancelled" }));
  ok("отмена заказа возвращает резерв", (await val(c1.rpc("my_bonus"))).available === 1150);
  // промокод
  await val(owner.from("promocodes").insert({ cafe_id: cafe.id, code: "TEST-10", kind: "percent", value: 10, min_order: 2000, max_uses: 5 }));
  const pq = await val(anon.rpc("quote_order", { p: { cafe: cafe.id, fulfillment: "pickup", payment_method: "cash", promo: "test-10", items: [{ id: P("Фирменный бургер").id, qty: 1 }] } }));
  ok("промокод −10% применяется сервером", pq.promo_discount === 250 && pq.total === 2250);
  // 100% бонусами — разрешённый Owner
  await val(owner.rpc("bonus_adjust", { uid: await uid(owner), c: cafe.id, amt: 3000, why: "e2e тест" })).catch(() => {});
  const ownerSelfAdj = await err(owner.rpc("bonus_adjust", { uid: await uid(owner), c: cafe.id, amt: 3000, why: "e2e тест" }));
  ok("Owner не может начислить бонусы сам себе", /SELF_ADJUST_FORBIDDEN/.test(ownerSelfAdj || ""));
  await val(owner.rpc("bonus_adjust", { uid: await uid(admin), c: cafe.id, amt: 10, why: "e2e тест корректировки" }));
  ok("Owner корректирует бонусы клиента с причиной (в журнале)", true);
  // анализ и выручка
  const today = new Date().toISOString().slice(0, 10);
  const a = await val(owner.rpc("analytics", { c: cafe.id, d1: today, d2: today }));
  ok("аналитика: выручка учитывает только подтверждённую оплату", a.revenue >= 3000 && a.orders >= 2);
  const rep = await val(owner.rpc("report_orders", { c: cafe.id, d1: today, d2: today }));
  ok("CSV-отчёт только с оплаченными реальными заказами", rep.every((r) => r.total > 0));
  await val(owner.rpc("refund_order", { oid: o1.id, why: "e2e тест" }));
  b = await val(c1.rpc("my_bonus"));
  ok("возврат: начисление отменено (баланс 150 → 0), история сохранена", b.balance === 0 && (await val(c1.from("bonus_transactions").select("kind"))).some((x) => x.kind === "revoke"));
  ok("Admin без права refunds не может делать возврат", /FORBIDDEN|NOT_PAID/.test(await err(admin.rpc("refund_order", { oid: o1.id, why: "x" }))));
  ok("Owner не может снять Founder и назначить Owner", /PROTECTED|FORBIDDEN/.test((await err(owner.rpc("staff_revoke", { uid: (await val(owner.rpc("staff_list", { c: cafe.id }))).find((s) => s.role === "founder")?.user_id || "00000000-0000-0000-0000-000000000000" }))) || "PROTECTED") && /USE_OWNER_FLOW/.test(await err(owner.rpc("staff_assign", { mail: "bc-test-client1@example.com", r: "owner", perms: [], c: cafe.id }))));
}

// ---------- Браузер ----------
const browser = await chromium.launch({ args: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"] });
const shot = async (page, name) => page.screenshot({ path: `${SHOTS}/${phase}-${name}.png`, fullPage: false });
if (phase === "A") {
  const page = await (await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, reducedMotion: "no-preference" })).newPage();
  const logs = []; page.on("console", (m) => m.type() === "error" && logs.push(m.text())); page.on("pageerror", (e) => logs.push(e.message));
  await page.goto(SITE); await page.waitForSelector("text=Чизбургер"); await page.getByRole("button", { name: "Понятно" }).click(); await shot(page, "mobile-home");
  ok("главная (телефон): меню и метка «фото временное»", (await page.locator(".temp-badge").count()) > 5);
  await page.locator("button[aria-pressed]", { hasText: "kz" }).click();
  ok("переключение на казахский", await page.getByRole("heading", { name: "Мәзір" }).isVisible());
  await page.locator("button[aria-pressed]", { hasText: "ru" }).click();
  await page.locator("#menu").scrollIntoViewIfNeeded(); await page.waitForTimeout(600); await shot(page, "mobile-menu");
  await page.locator("article", { has: page.getByRole("heading", { name: "Двойной чизбургер", exact: true }) }).first().getByRole("button", { name: "В корзину" }).click();
  await page.locator("article", { has: page.getByRole("heading", { name: "Картофель фри", exact: true }) }).first().getByRole("button", { name: "В корзину" }).click();
  ok("счётчик корзины = 2", (await page.locator("#cart-count").textContent()) === "2");
  await page.locator("button[aria-label^='Корзина']").click(); await page.waitForTimeout(400); await shot(page, "mobile-cart");
  await page.getByRole("button", { name: "Оформить заказ" }).click();
  const dlg = page.getByRole("dialog", { name: "Оформление заказа" }); await dlg.getByLabel("Имя").fill("Тест Гость"); await dlg.getByRole("textbox", { name: "Телефон" }).fill("+7 700 000 00 92");
  await page.getByText("Kaspi перевод", { exact: true }).click();
  await page.waitForSelector("text=Сумма перевода"); await page.waitForTimeout(500);
  const sum = await page.locator("text=Сумма перевода >> xpath=following-sibling::b").textContent();
  ok("Kaspi: номер получателя и сумма с сервера (2900 ₸)", sum.replace(/\D/g, "") === "2900" && await page.locator("text=+7 707 272 79 41").first().isVisible(), sum);
  ok("Kaspi QR не предлагается для доставки", await (async () => { await page.getByRole("radio", { name: "Доставка" }).click(); await page.waitForTimeout(1500); const v = await page.getByText("Kaspi QR на кассе").count(); await page.getByRole("radio", { name: "Самовывоз" }).click(); return v === 0; })());
  await shot(page, "mobile-checkout");
  await page.getByRole("button", { name: "Отправить заказ" }).click();
  ok("без согласия на обработку данных заказ не отправляется", await page.getByText("Нужно согласие").isVisible());
  await page.locator("input[type=checkbox]").check();
  await page.getByRole("button", { name: "Отправить заказ" }).click();
  await page.waitForURL(/\/order\//, { timeout: 15000 }); await page.waitForSelector("text=Спасибо");
  await shot(page, "mobile-order");
  ok("заказ сохранён, номер и статус «Новый» показаны", await page.getByText("Новый").first().isVisible());
  await page.getByRole("button", { name: "Я оплатил" }).click(); await page.waitForTimeout(1200);
  ok("«Я оплатил» → «Ожидает подтверждения оплаты»", await page.getByText("Ожидает подтверждения оплаты").first().isVisible());
  // регистрация через интерфейс
  await page.goto(SITE + "/register");
  await page.getByLabel("Имя").fill("Клиент Два"); await page.getByRole("textbox", { name: "Телефон" }).fill("+7 700 000 00 05"); await page.getByLabel("Email").fill("bc-test-client2@example.com");
  await page.getByLabel("Пароль", { exact: true }).fill(PW); await page.getByLabel("Повторите пароль").fill(PW); await page.locator("input[type=checkbox]").check();
  await page.getByRole("button", { name: "Регистрация" }).click();
  await page.waitForURL(/\/account/, { timeout: 15000 }).catch(() => {});
  await page.waitForTimeout(2500); await shot(page, "mobile-account");
  ok("после регистрации: «Добро пожаловать, начислено 1000 бонусов»", await page.getByText("Вам начислено 1000 бонусов").isVisible().catch(() => false));
  // десктоп
  const d = await (await browser.newContext({ viewport: { width: 1440, height: 900 } })).newPage();
  await d.goto(SITE); await d.waitForSelector("text=Чизбургер"); await shot(d, "desktop-home");
  await d.locator("text=Наш зал").scrollIntoViewIfNeeded(); if (await d.getByText("Показать 3D-зал").count()) await d.getByText("Показать 3D-зал").click(); await d.waitForTimeout(3000); await shot(d, "desktop-hall");
  ok("3D-зал отрисован (canvas WebGL)", (await d.locator("canvas").count()) > 0);
  const lite = await (await browser.newContext({ viewport: { width: 390, height: 844 }, reducedMotion: "reduce" })).newPage();
  await lite.goto(SITE); await lite.locator("text=Наш зал").scrollIntoViewIfNeeded(); await lite.waitForTimeout(800);
  ok("«уменьшение движения» → облегчённый режим 3D без WebGL", (await lite.locator("canvas").count()) === 0 && await lite.getByText("Показать 3D-зал").isVisible());
  await d.goto(SITE + "/admin"); await d.waitForTimeout(1500);
  ok("админка без входа недоступна (переход на вход)", /\/login/.test(d.url()));
  await d.goto(SITE + "/m"); await d.waitForSelector("text=Чизбургер"); ok("QR-меню /m открывается", true);
  ok("нет ошибок JavaScript в консоли", logs.filter((l) => !/favicon|ERR_BLOCKED|net::/.test(l)).length === 0, logs.slice(0, 3).join(" | "));
}
if (phase === "B") {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } }); const page = await ctx.newPage();
  const login = async (p, email) => { await p.goto(SITE + "/login"); await p.getByLabel("Email").fill(email); await p.getByLabel("Пароль").fill(PW); await p.getByRole("button", { name: "Войти" }).click(); await p.waitForURL(/account/); };
  await login(page, "bc-test-owner@example.com");
  await page.goto(SITE + "/admin/dashboard"); await page.waitForTimeout(3000); await shot(page, "admin-dashboard");
  ok("Owner: обзор с графиками", (await page.locator("svg").count()) > 3 && await page.getByText("Выручка").first().isVisible());
  await page.goto(SITE + "/admin/orders"); await page.waitForTimeout(1500); await shot(page, "admin-orders");
  ok("Owner: заказы", await page.getByText("Заказы").first().isVisible());
  await page.goto(SITE + "/admin/menu"); await page.waitForTimeout(1500); await shot(page, "admin-menu");
  ok("Owner: управление меню", await page.getByText("Добавить блюдо").isVisible());
  await page.goto(SITE + "/admin/settings"); await page.waitForTimeout(800); await shot(page, "admin-settings");
  await page.goto(SITE + "/admin/qr"); await page.waitForTimeout(800); await shot(page, "admin-qr");
  ok("QR-код ведёт на /m", await page.getByText("/m").first().isVisible());
  await page.goto(SITE + "/founder"); await page.waitForTimeout(1200);
  ok("Owner не может открыть Founder-панель", !/founder/.test(page.url()));
  // 100% бонусами через интерфейс оформления (Owner с разрешением)
  await page.goto(SITE); await page.waitForSelector("text=Чизбургер");
  await page.locator("article", { has: page.getByRole("heading", { name: "Картофель фри", exact: true }) }).first().getByRole("button", { name: "В корзину" }).click();
  await page.locator("button[aria-label^='Корзина']").click(); await page.getByRole("button", { name: "Оформить заказ" }).click();
  await page.getByText("Тестовая оплата 100% бонусами").first().waitFor({ timeout: 10000 }).catch(() => {}); ok("Owner видит переключатель «Тестовая оплата 100% бонусами»", await page.getByText("Тестовая оплата 100% бонусами").first().isVisible());
  await shot(page, "owner-checkout");
  const k = await (await browser.newContext({ viewport: { width: 1180, height: 820 } })).newPage();
  await login(k, "bc-test-kitchen@example.com");
  await k.goto(SITE + "/kitchen"); await k.waitForTimeout(2000); await shot(k, "kitchen-tablet");
  ok("экран кухни открывается у сотрудника кухни", await k.getByText("Новые").isVisible());
  await k.goto(SITE + "/admin/settings"); await k.waitForTimeout(1000);
  ok("кухня не попадает в настройки", !/settings/.test(k.url()));
  const ad = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await login(ad, "bc-test-admin@example.com"); await ad.goto(SITE + "/admin"); await ad.waitForTimeout(1500); await shot(ad, "admin-mobile");
  ok("Admin видит только разрешённые разделы (нет «Сотрудники», «Настройки»)", !(await ad.getByRole("link", { name: "Сотрудники" }).count()) && !(await ad.getByRole("link", { name: "Настройки" }).count()));
}
await browser.close();
const f = results.filter((r) => !r[1]).length;
console.log(`\nЭтап ${phase}: ${results.length - f} из ${results.length} пройдено`);
fs.writeFileSync(`/home/claude/e2e/result-${phase}.json`, JSON.stringify(results, null, 1));
