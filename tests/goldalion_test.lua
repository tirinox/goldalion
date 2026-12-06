-- lua tests/goldalion_test.lua
-- 1) расчёты на цифрах из docs/requirements.md; 2) шесть дней сканов на заглушках API.

local ns = {}
local now = 20000 * 86400 + 12 * 3600 -- полдень дня 20000
time = function() return now end
assert(loadfile("Goldalion/Deals.lua"))("Goldalion", ns)
local opts = ns.opts

---------------------------------------------------------------- расчёты

-- Рыночная цена — средняя по самым дешёвым 20% штук: из 50 штук берутся 10.
local lots = { { price = 100, count = 4 }, { price = 200, count = 6 }, { price = 900, count = 40 } }
assert(ns.marketPrice(lots, 50) == (4 * 100 + 6 * 200) / 10)
assert(ns.marketPrice({ { price = 700, count = 1 } }, 1) == 700, "один лот — его цена")

-- Точки: повторный скан за день — меньший минимум и последние рыночная цена и количество.
local points = {}
ns.addPoint(points, 10, 500, 600, 30)
ns.addPoint(points, 10, 550, 650, 25)
assert(points[2] == 500 and points[3] == 650 and points[4] == 25 and #points == 4)
ns.addPoint(points, 11, 400, 450, 10)
assert(#points == 8)
points = ns.prunePoints(points, 11)
assert(#points == 4 and points[1] == 11)
assert(#ns.prunePoints({}, 5) == 0)

-- Статистика: сегодняшний день и дни раньше окна не считаются.
points = {}
for _, day in ipairs({ 1, 5, 6, 7, 8 }) do
  local market = ({ [1] = 9999, [5] = 400, [6] = 600, [7] = 500, [8] = 1 })[day]
  ns.addPoint(points, day, market - 50, market, 1)
end
local s = ns.stats(points, 8, 4) -- окно: дни 4–7
assert(s.days == 3 and s.mean == 500 and s.min == 350 and s.median == 500 and s.ref == 500)
assert(s.minQty == 1 and s.spread == 1.5 and not s.falling)
assert(math.abs(s.sd - math.sqrt(20000 / 3)) < 1e-9)
assert(ns.stats(points, 2, 0) == nil and ns.stats(nil, 8, 14) == nil)

-- Ось графика: 4з–20з85с → 0–25з с шагом 5з; шаг не мельче видимой монеты.
local axisLo, axisHi, axisStep = ns.axisTicks(40000, 208500)
assert(axisLo == 0 and axisHi == 250000 and axisStep == 50000)
axisLo, axisHi, axisStep = ns.axisTicks(1230, 1290)
assert(axisStep == 100 and axisLo == 1200 and axisHi == 1300, "не мельче серебра")
axisLo, axisHi, axisStep = ns.axisTicks(50, 51)
assert(axisStep == 1 and axisLo == 50 and axisHi == 51)

-- Медиана не замечает разового скачка в 50 раз, а среднее улетает.
local function history(markets, qty)
  local p = {}
  for day, market in ipairs(markets) do ns.addPoint(p, day, market, market, qty or 40) end
  return ns.stats(p, #markets + 1, 14)
end
s = history({ 100, 100, 5000, 100, 100 })
assert(s.median == 100 and s.mean == 1080 and s.spread == 50)
assert(ns.rejectReason(s, opts) == "цена скачет больше чем в 3 раза")
-- Обычная цена не выше вчерашней; ровная цена годится.
assert(history({ 400, 500, 500, 500, 300 }).ref == 300)
assert(ns.rejectReason(history({ 400, 500, 450, 500, 420 }), opts) == nil)
-- Падает день за днём (шкура 31,5 → 29 → 26 → 23 з) — не берём; колебания — берём.
assert(history({ 3150, 3150, 2900, 2600, 2300 }).falling)
assert(not history({ 396, 239, 424, 355 }).falling)
-- Неликвид: в один из дней было меньше 8 штук.
assert(ns.rejectReason(history({ 500, 500, 500, 500, 500 }, 3), opts) == "бывало меньше 8 шт. на аукционе")
assert(ns.rejectReason(history({ 500, 500, 500, 500 }), opts) == "мало дней истории")

-- Сделка: обычная цена 5 с, порог 4 с; 10 штук по 3 с выкупаются, лоты по 5 с — нет.
local function deal(days, ref) return { days = days, ref = ref, minQty = 40, spread = 1, falling = false } end
local stats = deal(5, 500)
local d = ns.findDeal({ { price = 300, count = 10 }, { price = 500, count = 40 } }, stats, 20, opts)
assert(d.units == 10 and d.cost == 3000 and d.price == 300 and d.ref == 500)
assert(d.profit == 10 * 500 * 0.95 - 3000 and math.abs(d.dev + 0.4) < 1e-9)
-- Ровно на пороге — выкупается; дороже порога — нет.
assert(ns.findDeal({ { price = 400, count = 1 } }, stats, 20, opts).units == 1)
assert(ns.findDeal({ { price = 401, count = 1 } }, stats, 20, opts) == nil)
-- Мало дней истории.
assert(ns.findDeal({ { price = 300, count = 1 } }, deal(4, 500), 20, opts) == nil)
-- Лот дешевле обычной цены больше чем в 6 раз пропускается, следующий берётся.
d = ns.findDeal({ { price = 50, count = 1 }, { price = 300, count = 2 } }, stats, 20, opts)
assert(d.units == 2 and d.price == 300 and d.cost == 600)
-- Стак по обычной цене дешевле 50 с: 20 × 2 с = 40 с — мимо; у несклада считается штука.
assert(ns.findDeal({ { price = 100, count = 20 } }, deal(5, 200), 20, opts) == nil)
assert(ns.findDeal({ { price = 3000, count = 1 } }, deal(5, 4000), 1, opts) == nil)
-- Бюджет: стак покупается частично, дорогой несклад не влезает целиком — сделки нет.
local tight = setmetatable({ maxCost = 1000 }, { __index = opts })
d = ns.findDeal({ { price = 300, count = 10 } }, stats, 20, tight)
assert(d.units == 3 and d.cost == 900)
assert(ns.findDeal({ { price = 3000, count = 1 } }, deal(5, 9000), 1, tight) == nil)

-- Арбитраж: на другом рынке 5 с при комиссии 5%, порог 5 × 0,95 × 0,8 = 3,8 с.
d = ns.findArbitrage({ { price = 300, count = 10 }, { price = 380, count = 1 }, { price = 381, count = 5 } }, 500, 40, 20, opts, 0.05)
assert(d.units == 11 and d.cost == 3380 and d.price == 300 and d.ref == 500 and d.qty == 40)
assert(d.profit == 11 * 475 - 3380)
assert(ns.findArbitrage({ { price = 300, count = 10 } }, 500, 7, 20, opts, 0.05) == nil, "на продаже меньше 8 шт.")
assert(ns.findArbitrage({ { price = 350, count = 10 } }, 500, 40, 20, opts, 0.15) == nil, "15%: порог 3,4 с")

-- Ярмарка: колода Зверей 5 з обычно, сейчас 4 з; туз 1 з → 80 с, остальные карты по 30 с, восьмёрки сейчас нет.
local function fairHistory(ref, now)
  local p = {}
  for day = 15, 19 do ns.addPoint(p, day, ref, ref, 10) end
  if now then ns.addPoint(p, 20, now, now, 2) end
  return p
end
local fair = { ["19228"] = fairHistory(50000, 40000), ["19227"] = fairHistory(10000, 8000),
               ["235275"] = fairHistory(70000) }
for i = 19230, 19235 do fair[tostring(i)] = fairHistory(3000, 3000) end
fair["19236"] = fairHistory(3000)
local rows = ns.fairRows(fair, 20, 20, 14)
assert(#rows == 18, "Звери и Порталы с картами; Полководцев нет в истории")
local beasts = rows[1]
assert(beasts.deck and beasts.id == 19228 and beasts.price == 40000 and beasts.ref == 50000 and math.abs(beasts.dev + 0.2) < 1e-9)
assert(beasts.missing == 1 and beasts.cost == nil and beasts.profit == nil and beasts.usual == 10000 + 7 * 3000)
assert(rows[2].id == 19227 and rows[2].price == 8000 and not rows[2].deck and rows[9].price == nil)
assert(rows[10].id == 235275 and rows[10].price == nil and rows[10].missing == 8, "второй ID колоды Порталов")
ns.addPoint(fair["19236"], 20, 3000, 3000, 1)
beasts = ns.fairRows(fair, 20, 20, 14)[1]
assert(beasts.cost == 8000 + 7 * 3000 and beasts.profit == 40000 - 29000, "собрать на 1 з 10 с дешевле")

-- Перенос старых ключей «itemID:название»: смена языка не обнуляет историю, суффиксные варианты отбрасываются.
local old = { ["5633:Зелье ярости"] = { 1, 10, 10, 5, 2, 20, 20, 5 }, ["5633:Rage Potion"] = { 3, 30, 30, 5 },
              ["4041"] = { 4, 40, 40, 5 }, ["4041:Клобук зари"] = { 2, 20, 20, 5 },
              ["9000:Пояс медведя"] = { 1, 1, 1, 1 }, ["9000:Пояс обезьяны"] = { 1, 1, 1, 1 }, ["7:-17"] = { 1, 1, 1, 1 } }
assert(ns.migrateKeys(old) == 5)
assert(table.concat(old["5633"], ",") == "1,10,10,5,2,20,20,5,3,30,30,5" and #old["4041"] == 8 and old["4041"][1] == 2)
assert(old["9000"] == nil and old["9000:Пояс медведя"] == nil and old["7:-17"] and old["5633:Rage Potion"] == nil)
assert(ns.migrateKeys(old) == 0)

assert(ns.ago(59) == "0 мин" and ns.ago(9 * 3600 + 300) == "9 ч 5 мин" and ns.ago(51 * 3600) == "2 дн 3 ч")

---------------------------------------------------------------- сквозной сценарий

-- Заглушка виджета: любое поле — такая же заглушка, любой вызов возвращает заглушку.
local dummyMeta = {}
local function dummy() return setmetatable({}, dummyMeta) end
dummyMeta.__index = function(t, k)
  if k == "created" then return nil end -- флаг одноразовой инициализации строки
  local v = dummy()
  rawset(t, k, v)
  return v
end
dummyMeta.__call = function() return dummy() end

local handlers, timers, loaded = {}, {}, false
local rowInit, shown, provider, tooltipHook, chartShown = nil, false, nil, nil, nil
local said = {}

-- itemID → { базовое название, требуемый уровень, стак }
local ITEMS = {
  [100] = { "Перчатки", 20, 1 },  -- с суффиксом и 20-го уровня: не храним
  [101] = { "Пояс", 35, 1 },      -- с суффиксом и 35-го: храним
  [102] = { "Кольцо", 10, 1 },    -- без суффикса: уровень не важен
  [300] = { "Хлам", 0, 20 },      -- серое: не храним
  [501] = { "Шёлк", 0, 20 },
  [502] = { "Магическая ткань", 0, 20 },
}
-- Лоты дня: { название, количество, качество, выкуп, itemID, данные загружены сразу }
local AUCTIONS
local function normalDay()
  AUCTIONS = {
    { "Перчатки обезьяны", 1, 2, 9000, 100, true },
    { "Пояс медведя", 1, 2, 20000, 101, true },
    { "Кольцо", 1, 2, 10000, 102, true },
    { "Хлам", 1, 0, 50, 300, true },
    { "Шёлк", 10, 1, 2000, 501, true },
    { "Шёлк", 10, 1, 2000, 501, true },
    { "Без выкупа", 1, 2, 0, 102, true },
  }
  for _ = 1, 4 do AUCTIONS[#AUCTIONS + 1] = { "Магическая ткань", 10, 1, 5000, 502, true } end
end

print = function(...) said[#said + 1] = table.concat({ ... }, " ") end
SlashCmdList, UISpecialFrames, UIParent = {}, {}, dummy()
tinsert, GetTime, date = table.insert, os.clock, os.date
GameTooltip = dummy()
Enum = dummy()
TooltipDataProcessor = { AddTooltipPostCall = function(_, fn) tooltipHook = fn end }
local tooltipLink
TooltipUtil = { GetDisplayedItem = function() return "", tooltipLink end }
function HandleModifiedItemClick() return false end
function ButtonFrameTemplate_HidePortrait() end
function ButtonFrameTemplate_HideButtonBar() end
function CreateDataProvider(list) return list end
function PanelTemplates_SetNumTabs() end
function PanelTemplates_SetTab() end
MinimalSliderWithSteppersMixin = dummy()
ScrollUtil = dummy()
function CreateScrollBoxListLinearView()
  local view = dummy()
  view.SetElementInitializer = function(_, _, init) rowInit = init end
  return view
end
function CreateFrame(_, name, _, template)
  local f = dummy()
  f.SetScript = function(_, script, fn) if script == "OnEvent" then handlers[#handlers + 1] = fn end end
  if name == "GoldalionFrame" then
    f.IsShown = function() return shown end
    f.SetShown = function(_, value) shown = value end
  elseif template == "TooltipBackdropTemplate" then
    f.Show = function() chartShown = true end
  elseif template == "WowScrollBoxList" then
    f.SetDataProvider = function(_, list) provider = list end
  end
  return f
end
local factionGroup, mapID = "Horde", 1454 -- Оргриммар
function UnitFactionGroup() return factionGroup end
C_Map = { GetBestMapForUnit = function() return mapID end }
function GetMoneyString(copper) return tostring(copper) end
C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
C_Item = {
  RequestLoadItemDataByID = function() end,
  GetItemInfoInstant = function() return 1, "", "", "", 134400, 4, 0 end,
  GetItemInfo = function(id)
    local item = ITEMS[id]
    if not item then return nil end
    return item[1], "", 1, 1, item[2], "", "", item[3]
  end,
}
local function link(id, name) return "|cnIQ2:|Hitem:" .. id .. "::::::::30:1489|h[" .. name .. "]|h|r" end
-- hooksecurefunc: исходная функция, затем хук.
function hooksecurefunc(t, name, hook)
  local orig = t[name]
  t[name] = function(...) orig(...); hook(...) end
end
C_AuctionHouse = {
  PlaceBid = function() end,
  StartCommoditiesPurchase = function() end,
  GetAuctionInfoByID = function(id)
    return { itemLink = "|Hitem:15210::::::-17:123:60|h[Меч обезьяны]|h", buyoutAmount = id == 1 and 5000 or nil }
  end,
  ReplicateItems = function() end,
  GetNumReplicateItems = function() return #AUCTIONS end,
  GetReplicateItemInfo = function(i)
    local a = AUCTIONS[i + 1]
    return a[1], 1, a[2], a[3], true, 1, "", 0, 0, a[4], 0, nil, nil, nil, nil, 0, a[5], a[6] or loaded
  end,
  GetReplicateItemLink = function(i) return link(AUCTIONS[i + 1][5], AUCTIONS[i + 1][1]) end,
}

-- База старой версии сбрасывается целиком: старые настройки значили другое.
GoldalionDB = { history = { Horde = { ["1:Старое"] = { [19990] = 5 } } }, opts = { minDiscount = 0.5 } }
assert(loadfile("Goldalion/Scan.lua"))("Goldalion", ns)
assert(loadfile("Goldalion/UI.lua"))("Goldalion", ns)
assert(ns.keyOf("|Hitem:15210::::::-17:123:60|h[Меч обезьяны]|h") == "15210:-17")
assert(ns.keyOf("|Hitem:502::::::::30:1489|h[Ткань]|h") == "502" and ns.keyOf("|Hitem:502|h[Ткань]|h") == "502")
local function fire(event, ...)
  for _, h in ipairs(handlers) do h(nil, event, ...) end
end
local function runTimers()
  while #timers > 0 do table.remove(timers, 1)() end
end

fire("ADDON_LOADED", "Goldalion")
local db = GoldalionDB
assert(db.version == 2 and next(db.history) == nil and ns.opts.minDiscount == 0.2)
local controls = ns.settingControls
assert(controls.minDiscount.get() == 20 and controls.maxCost.get() == 6 and controls.minStackValue.get() == 3)
assert(controls.minQty.get() == 8)

ns.startScan()
assert(ns.scanning == nil, "без открытого аукциона скан не стартует")

-- Первое открытие аукциона: сканов ещё не было.
fire("AUCTION_HOUSE_SHOW")
assert(shown == true, "окно открывается вместе с аукционом")
assert(said[#said]:find("аукцион Орда: сканов ещё не было", 1, true))

local function scanDay()
  ns.startScan()
  assert(ns.scanning == "wait")
  fire("REPLICATE_ITEM_LIST_UPDATE")
  fire("REPLICATE_ITEM_LIST_UPDATE") -- повторное событие не должно начать чтение заново
  loaded = true
  runTimers()
  loaded = false
  assert(ns.scanning == nil and ns.status == nil)
end

-- Пять обычных дней. Одна пачка ткани догружается со второго прохода.
local day0 = ns.today()
for i = 0, 4 do
  now = (day0 + i) * 86400 + 12 * 3600
  normalDay()
  AUCTIONS[#AUCTIONS][6] = false
  scanDay()
  assert(#db.deals == 0, "без пяти прошлых дней сделок нет")
end
local history = db.history.Horde
local cloth = history["502"]
assert(#cloth == 20 and cloth[2] == 500 and cloth[3] == 500 and cloth[4] == 40, "пачка ткани догружена")
assert(history["101"] and history["102"] and history["501"])
assert(history["100"] == nil, "суффикс ниже 30-го уровня не хранится")
assert(history["300"] == nil, "серое не хранится")
assert(db.lastScan.items == 4 and db.lastScan.withoutItemData == 0)

-- Напоминание: через час — просто время, через 9 часов — пора сканировать.
now = now + 3600
fire("AUCTION_HOUSE_SHOW")
assert(said[#said]:find("1 ч 0 мин назад", 1, true) and not said[#said]:find("пора", 1, true))
now = now + 8 * 3600
fire("AUCTION_HOUSE_SHOW")
assert(said[#said]:find("9 ч 0 мин назад — пора сканировать", 1, true))
assert(ns.scanStale())

-- Шестой день: ткань и пояс подешевели на 40%, кольцо на 10%, шёлк на 50%.
now = (day0 + 5) * 86400 + 12 * 3600
normalDay()
AUCTIONS[#AUCTIONS + 1] = { "Магическая ткань", 10, 1, 3000, 502, true }
AUCTIONS[2][4], AUCTIONS[3][4] = 12000, 9000
AUCTIONS[5][4], AUCTIONS[6][4] = 1000, 1000
scanDay()
assert(#db.deals == 1 and db.deals[1].key == "502", "пояс один на аукционе — неликвид")
controls.minQty.set(1)
runTimers()
assert(#db.deals == 2, "ожидались ткань и пояс, получено " .. #db.deals)
local belt, mage = db.deals[1], db.deals[2]
assert(belt.link:find("Пояс медведя", 1, true) and belt.cost == 12000 and belt.profit == 19000 - 12000)
assert(mage.link:find("Магическая ткань", 1, true) and mage.units == 10 and mage.cost == 3000 and mage.days == 5)
assert(math.abs(mage.dev + 0.4) < 1e-9 and provider == db.deals)

-- Шёлк: стак 20 × 2 с = 40 с — ниже порога 50 с. Порог 20 с его показывает.
controls.minStackValue.set(2)
runTimers()
assert(ns.opts.minStackValue == 2000 and #db.deals == 3)
-- Бюджет 10 с: ткани 3 штуки, шёлка 10 штук по 1 с, пояс за 1 з 20 с не влезает.
controls.maxCost.set(1)
runTimers()
for _, deal in ipairs(db.deals) do
  assert(deal.cost <= 1000)
  if deal.key == "502" then assert(deal.units == 3) end
  assert(deal.key ~= "101")
end
controls.maxCost.set(6)
controls.minStackValue.set(3)
runTimers()
assert(#db.deals == 2)

-- Строка списка, график и подсказка работают без ошибок.
local row = dummy()
rowInit(row, mage)
assert(row.deal == mage and row.created == true)
ns.showChart(mage.key, mage.link)
ns.showChart("999", link(999, "Нет истории"))
local added
local tooltip = { AddDoubleLine = function(_, left, right) added = right end }
tooltipLink = link(502, "Магическая ткань")
tooltipHook(tooltip)
assert(added == "обычная 500, мин 500")
added, tooltipLink = nil, link(999, "Нет истории")
tooltipHook(tooltip)
assert(added == nil)
-- График показывается только у основной подсказки и только для предмета с историей.
tooltipHook(tooltip)
assert(not chartShown)
tooltipLink = link(502, "Магическая ткань")
tooltipHook(GameTooltip)
assert(chartShown)
-- Выкупы: ставка без выкупа и неудачная покупка не записываются; товар — цена за штуку.
local lines = {}
tooltip.AddDoubleLine = function(_, left, right) lines[#lines + 1] = left .. " | " .. right end
C_AuctionHouse.PlaceBid(2, 300) -- лот без цены выкупа: это ставка
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 2)
C_AuctionHouse.PlaceBid(1, 5000)
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 1)
assert(db.bought["15210:-17"].price == 5000 and db.bought["15210:-17"].count == 1 and not db.bought["15210"])
C_AuctionHouse.StartCommoditiesPurchase(501, 20)
fire("COMMODITY_PRICE_UPDATED", 250, 5000)
fire("COMMODITY_PURCHASE_FAILED")
assert(not db.bought["501"])
C_AuctionHouse.StartCommoditiesPurchase(501, 20)
fire("COMMODITY_PRICE_UPDATED", 250, 5000)
fire("COMMODITY_PURCHASE_SUCCEEDED")
assert(db.bought["501"].price == 250 and db.bought["501"].count == 20)
tooltipLink = link(501, "Шёлк") -- строка выкупа идёт после строки истории
tooltipHook(tooltip)
assert(#lines == 2 and lines[2] == "Выкуп 0 мин назад | 200 за шт., 20 шт.", lines[2])
lines, tooltipLink = {}, "|Hitem:15210::::::-17:123:60|h[Меч обезьяны]|h" -- истории нет, выкуп есть
tooltipHook(tooltip)
assert(#lines == 1 and lines[1] == "Выкуп 0 мин назад | 5000 за шт., 1 шт.", lines[1])
assert(ns.money(14599) == "14500" and ns.money(99.6) == "100" and ns.money(7) == "7", "медяки скрыты от 1 с")

-- Сортировка: отклонение по первому клику по возрастанию, прибыль — по убыванию.
ns.sortBy("dev")
assert(db.deals[1].dev <= db.deals[2].dev)
ns.sortBy("cost")
assert(db.deals[1].cost == 12000)
ns.sortBy("cost")
assert(db.deals[1].cost == 3000)
ns.sortBy("profit")

-- Выключенная настройка не открывает окно; /gold переключает его.
controls.openWithAuction.set(false)
runTimers()
shown = false
fire("AUCTION_HOUSE_CLOSED")
fire("AUCTION_HOUSE_SHOW")
assert(shown == false)
SlashCmdList.GOLDALION("")
assert(shown == true)

-- Через 30 дней старые точки вычищаются, предметы без точек удаляются.
history["1"] = { day0 - 40, 1, 1, 1 }
now = (day0 + 30) * 86400 + 12 * 3600
normalDay()
scanDay()
assert(history["1"] == nil and #history["502"] == 4 * 6, "остались дни 1–5 и 30")

-- Нейтральный аукцион: своя история, свой последний скан и список; данные Орды не трогаются.
local hordeDeals, hordeScan = db.deals, db.lastScan
fire("AUCTION_HOUSE_CLOSED")
mapID = 1446 -- Танарис
fire("AUCTION_HOUSE_SHOW")
assert(ns.market() == "Neutral" and db.lastScan == nil and #db.deals == 0 and ns.scan == nil)
assert(said[#said]:find("аукцион нейтральный: сканов ещё не было", 1, true))
assert(next(db.arbitrage) == nil, "без скана нейтрального арбитража нет")
normalDay()
AUCTIONS[#AUCTIONS + 1] = { "Магическая ткань", 10, 1, 3000, 502, true } -- у гоблина 3 с, в Орде 5 с
scanDay()
assert(#db.history.Neutral["502"] == 4 and db.lastScan ~= hordeScan)
-- Арбитраж: лоты этого скана против последнего скана Орды.
local arb = db.arbitrage["Neutral>Horde"]
assert(arb and #arb.deals == 1 and arb.sellTime == hordeScan.time, "ожидалась одна ткань")
assert(arb.deals[1].key == "502" and arb.deals[1].units == 10 and arb.deals[1].profit == 10 * 475 - 3000)
ns.selectTab(2)
assert(provider == arb.deals)
rowInit(dummy(), arb.deals[1])
ns.sortBy("days") -- у арбитража в этой колонке штуки на продаже
ns.db.arbReverse = true
ns.refresh(true)
assert(#provider == 0, "Орда → гоблин ещё не считался")
ns.db.arbReverse = false
-- Ярмарка: колода на нейтральном аукционе — строки, ячейки и график с ценой из карт.
history = db.history.Neutral
history["19228"] = { day0 + 30, 40000, 40000, 2 }
history["19227"] = { day0 + 30, 8000, 8000, 3 }
ns.selectTab(3)
assert(#provider == 9 and provider[1].deck and provider[1].missing == 7 and provider[2].units == 3)
assert(provider[1].link:find("[#19228]", 1, true), "ссылка по id, если предмета нет в кэше")
local fairRow, click = dummy(), nil
fairRow.SetScript = function(_, script, fn) if script == "OnClick" then click = fn end end
rowInit(fairRow, provider[1])
rowInit(dummy(), provider[2])
click(fairRow) -- график колоды со строкой «из карт»
ns.sortBy("cost")
assert(provider[1].deck, "Ярмарка не сортируется")
history["19228"], history["19227"] = nil, nil
history = db.history.Horde
ns.selectTab(1)
assert(#history["502"] == 4 * 6, "история Орды не тронута")
fire("AUCTION_HOUSE_CLOSED")
mapID = 1454
fire("AUCTION_HOUSE_SHOW")
assert(ns.market() == "Horde" and db.deals == hordeDeals and db.lastScan == hordeScan, "данные Орды вернулись")
-- Персонаж другой фракции видит историю своей фракции, а не Орды.
factionGroup = "Alliance"
assert(ns.market() == "Alliance" and ns.history() ~= history)
factionGroup = "Horde"

-- Поиск в окне аукциона на следующий день дописывает точку без полного скана; неполный список — нет.
now = now + 86400
local full, results = false, { { quantity = 30, unitPrice = 400 }, { quantity = 70, unitPrice = 600 } }
C_AuctionHouse.HasFullCommoditySearchResults = function() return full end
C_AuctionHouse.GetNumCommoditySearchResults = function() return #results end
C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i) return results[i] end
fire("COMMODITY_SEARCH_RESULTS_UPDATED", 502)
assert(#history["502"] == 4 * 6, "список ещё догружается")
full = true
fire("COMMODITY_SEARCH_RESULTS_UPDATED", 502)
fire("COMMODITY_SEARCH_RESULTS_ADDED", 502) -- повтор не плодит точек
local p = history["502"]
assert(#p == 4 * 7 and p[#p - 3] == ns.today() and p[#p - 2] == 400 and p[#p - 1] == 400 and p[#p] == 100)
-- Предметы: ключ по ссылке лота (с суффиксом), лот без выкупа пропускается.
local itemLots = { { quantity = 1, buyoutAmount = 7000, itemLink = "|Hitem:15210::::::-17:123:60|h[Меч обезьяны]|h" },
                   { quantity = 1, itemLink = "|Hitem:15210::::::-17:123:60|h[Меч обезьяны]|h" } }
C_AuctionHouse.HasFullItemSearchResults = function() return true end
C_AuctionHouse.GetNumItemSearchResults = function() return #itemLots end
C_AuctionHouse.GetItemSearchResultInfo = function(_, i) return itemLots[i] end
fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 15210 })
p = history["15210:-17"]
assert(#p == 4 and p[1] == ns.today() and p[2] == 7000 and p[3] == 7000 and p[4] == 1)

-- Закрытие аукциона посреди скана прерывает его.
ns.startScan()
fire("AUCTION_HOUSE_CLOSED")
assert(ns.scanning == nil and ns.status == nil)

io.write("ok\n")
