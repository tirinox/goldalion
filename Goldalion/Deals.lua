-- История цен и поиск предметов дешевле обычной цены: правила в docs/requirements.md.
-- Чистая логика без API игры, проверяется в tests/goldalion_test.lua.

local _, ns = ...

-- Значения по умолчанию, цены в меди. После загрузки ns.opts — сохранённые настройки
-- игрока, а эта таблица остаётся в ns.defaults.
ns.opts = {
  minDiscount = 0.2,        -- лот дешевле обычной цены минимум на 20%
  windowDays = 14,          -- за сколько прошлых дней считается обычная цена
  minDays = 5,              -- столько дней окна у предмета должна быть цена
  minQty = 8,               -- столько штук было на аукционе в каждый из этих дней
  maxCost = 5 * 10000,      -- бюджет на выкуп одного предмета: 5 з
  minStackValue = 50 * 100, -- полный стак по средней цене стоит не меньше 50 с
  suffixMinLevel = 30,      -- вещи со случайным суффиксом сохраняются от этого требуемого уровня
  remindHours = 8,          -- напомнить о скане, если прошло больше
  -- ponytail: комиссия 5% взята из Classic и в Forever не проверена; сверить по первому письму о продаже
  cut = 0.05,
  openWithAuction = true,   -- показывать окно при открытии аукциона
}

ns.KEEP_DAYS = 30     -- столько дней истории хранится и рисуется на графике
local MARKET_SHARE = 0.2 -- рыночная цена — средняя по самым дешёвым 20% штук
local MAX_SPREAD = 3     -- рыночная цена в окне различается больше чем в 3 раза — история шумная
local MAX_DROP = 6       -- лот дешевле обычной цены больше чем в 6 раз — ошибка или обвал, не берём

function ns.today()
  return math.floor(time() / 86400)
end

-- «5 мин», «9 ч 5 мин», «2 дн 3 ч».
function ns.ago(seconds)
  local minutes = math.floor(seconds / 60)
  if minutes < 60 then return ("%d мин"):format(minutes) end
  local hours = math.floor(minutes / 60)
  if hours < 24 then return ("%d ч %d мин"):format(hours, minutes % 60) end
  return ("%d дн %d ч"):format(math.floor(hours / 24), hours % 24)
end

-- lots отсортированы по цене за штуку; total — штук во всех лотах.
-- Один демпинговый лот рыночную цену почти не сдвигает, в отличие от минимума.
function ns.marketPrice(lots, total)
  local need = math.max(1, math.ceil(total * MARKET_SHARE))
  local left, sum = need, 0
  for _, lot in ipairs(lots) do
    local take = math.min(lot.count, left)
    sum, left = sum + take * lot.price, left - take
    if left == 0 then break end
  end
  return sum / need
end

-- points — плоский массив { день, минимум, рыночная, штук, день, … }, дни по возрастанию.
-- Повторный скан за тот же день: минимум — меньший из двух, остальное — из последнего скана.
function ns.addPoint(points, day, min, market, qty)
  local n = #points
  if n > 0 and points[n - 3] == day then
    points[n - 2], points[n - 1], points[n] = math.min(points[n - 2], min), market, qty
  else
    points[n + 1], points[n + 2], points[n + 3], points[n + 4] = day, min, market, qty
  end
end

-- Ключи старого формата «itemID:название» зависели от языка клиента: после смены языка история
-- предмета начиналась заново. Точки переносятся под ключ itemID, если на каждом языке у предмета одно
-- название (суффиксов нет); старые суффиксные варианты к suffixID не привязать — они отбрасываются.
-- Возвращает, сколько старых ключей было.
function ns.migrateKeys(history)
  local groups, count = {}, 0
  for key in pairs(history) do
    local id, name = key:match("^(%d+):(.+)$")
    if id and not name:match("^%-?%d+$") then
      local lang = name:find("[\128-\255]") and "ru" or "en"
      local g = groups[id] or { keys = {}, per = {} }
      groups[id] = g
      g.keys[#g.keys + 1], g.per[lang] = key, (g.per[lang] or 0) + 1
      count = count + 1
    end
  end
  for id, g in pairs(groups) do
    local rows, plain = {}, true
    for _, n in pairs(g.per) do plain = plain and n == 1 end
    if plain then g.keys[#g.keys + 1] = id end
    for _, key in ipairs(g.keys) do
      local p = history[key] or {}
      for i = 1, #p, 4 do rows[#rows + 1] = { p[i], p[i + 1], p[i + 2], p[i + 3] } end
      history[key] = nil
    end
    if plain then
      table.sort(rows, function(a, b) return a[1] < b[1] end)
      local points = {}
      for _, r in ipairs(rows) do ns.addPoint(points, r[1], r[2], r[3], r[4]) end
      history[id] = points
    end
  end
  return count
end

-- Точки старше firstDay отбрасываются; возвращает тот же или новый массив.
function ns.prunePoints(points, firstDay)
  local i = 1
  while i <= #points and points[i] < firstDay do i = i + 4 end
  if i == 1 then return points end
  local kept = {}
  for j = i, #points do kept[#kept + 1] = points[j] end
  return kept
end

-- Круглый шаг оси (1, 2 или 5 × 10^k медяков) и границы, кратные ему: около четырёх делений.
-- Шаг не мельче серебра, когда цены от серебра: медяки в них всё равно не показываются.
function ns.axisTicks(lo, hi)
  local raw = math.max(hi - lo, 1) / 4
  local mag = 10 ^ math.floor(math.log(raw) / math.log(10))
  local norm = raw / mag
  local step = (norm <= 1 and 1 or norm <= 2 and 2 or norm <= 5 and 5 or 10) * mag
  step = math.max(step, hi >= 100 and 100 or 1)
  return math.floor(lo / step) * step, math.ceil(hi / step) * step, step
end

-- Цена падает день за днём: из последних четырёх дней снижалась хотя бы дважды и всего больше чем на 20%.
local function falling(markets)
  local first, drops = math.max(1, #markets - 3), 0
  for i = first + 1, #markets do
    if markets[i] < markets[i - 1] * 0.97 then drops = drops + 1 end
  end
  return drops >= 2 and markets[#markets] < markets[first] * 0.8
end

-- Рыночная цена за дни [today − window, today): сегодняшний день не считается, чтобы
-- текущая цена сравнивалась с прошлыми. nil, если дней нет. Поля: days, mean, sd, min (минимум
-- минимальных), minQty (меньше всего штук за день), median, ref (обычная цена: медиана, но не выше
-- вчерашней), spread (наибольшая / наименьшая), falling.
function ns.stats(points, today, window)
  local markets, sum, squares, low, minQty = {}, 0, 0, math.huge, math.huge
  for i = 1, #(points or {}), 4 do
    local day = points[i]
    if day < today and day >= today - window then
      local market = points[i + 2]
      markets[#markets + 1] = market
      sum, squares = sum + market, squares + market * market
      low, minQty = math.min(low, points[i + 1]), math.min(minQty, points[i + 3])
    end
  end
  local n = #markets
  if n == 0 then return nil end
  local mean, last, isFalling = sum / n, markets[n], falling(markets)
  table.sort(markets)
  local median = n % 2 == 1 and markets[(n + 1) / 2] or (markets[n / 2] + markets[n / 2 + 1]) / 2
  return { days = n, mean = mean, sd = math.sqrt(math.max(0, squares / n - mean * mean)), min = low,
           minQty = minQty, median = median, ref = math.min(median, last),
           spread = markets[n] / markets[1], falling = isFalling }
end

-- Почему предмет не годится для перепродажи, или nil, если годится.
function ns.rejectReason(stats, opts)
  if not stats or stats.days < opts.minDays then return "мало дней истории" end
  if stats.minQty < opts.minQty then return ("бывало меньше %d шт. на аукционе"):format(opts.minQty) end
  if stats.spread > MAX_SPREAD then return ("цена скачет больше чем в %d раза"):format(MAX_SPREAD) end
  if stats.falling then return "цена падает день за днём" end
end

-- Лоты по возрастанию цены выкупаются, пока цена не выше limit и хватает бюджета; стак можно
-- купить частично (на аукционе Forever складываемое — товары, покупается любое количество).
-- Лоты дешевле skipBelow пропускаются. Возвращает цену первого выкупленного лота, штук, сумму.
local function buy(lots, limit, skipBelow, budget)
  local cost, units, price = 0, 0, nil
  for _, lot in ipairs(lots) do
    if lot.price > limit then break end
    if lot.price >= skipBelow then
      local take = math.min(lot.count, math.floor((budget - cost) / lot.price))
      if take <= 0 then break end
      price, cost, units = price or lot.price, cost + take * lot.price, units + take
    end
  end
  return price, units, cost
end

-- lots отсортированы по цене за штуку; stats — из ns.stats; stack — размер полного стака.
-- Выкупаются лоты не дороже обычной цены × (1 − скидка), см. buy.
-- Возвращает { price, ref, days, dev, units, cost, profit } или nil.
function ns.findDeal(lots, stats, stack, opts)
  if ns.rejectReason(stats, opts) then return nil end
  local ref = stats.ref
  -- дешёвое считается стаком: ткань по 50 м — это 10 с за стак
  if ref * stack < opts.minStackValue then return nil end
  local price, units, cost = buy(lots, ref * (1 - opts.minDiscount), ref / MAX_DROP, opts.maxCost)
  if units == 0 then return nil end
  return { price = price, ref = ref, days = stats.days, dev = price / ref - 1, units = units, cost = cost,
           profit = units * ref * (1 - opts.cut) - cost }
end

-- Арбитраж: лоты этого аукциона дешевле цены на другом. sell — рыночная цена в последнем скане
-- рынка продажи, qty — штук там, cut — его комиссия. Порог = sell × (1 − cut) × (1 − скидка).
-- Возвращает { price, ref = sell, qty, dev, units, cost, profit } или nil.
function ns.findArbitrage(lots, sell, qty, stack, opts, cut)
  if qty < opts.minQty or sell * stack < opts.minStackValue then return nil end
  local net = sell * (1 - cut)
  local price, units, cost = buy(lots, net * (1 - opts.minDiscount), 0, opts.maxCost)
  if units == 0 then return nil end
  return { price = price, ref = sell, qty = qty, dev = price / sell - 1, units = units, cost = cost,
           profit = units * net - cost }
end

-- Колоды Ярмарки Новолуния: ID колоды (у классических мастей их два, берётся тот, что есть в истории)
-- и восемь карт от туза до восьмёрки. ID из ItemSparse клиента Forever 1.60.1.
ns.FAIR_DECKS = {
  { decks = { 19228, 235278 }, cards = { 19227, 19230, 19231, 19232, 19233, 19234, 19235, 19236 } }, -- Звери
  { decks = { 19257, 235277 }, cards = { 19258, 19259, 19260, 19261, 19262, 19263, 19264, 19265 } }, -- Полководцы
  { decks = { 19267, 235276 }, cards = { 19268, 19269, 19270, 19271, 19272, 19273, 19274, 19275 } }, -- Элементали
  { decks = { 19277, 235275 }, cards = { 19276, 19278, 19279, 19280, 19281, 19282, 19283, 19284 } }, -- Порталы
  { decks = { 221272 }, cards = { 221271, 221273, 221274, 221275, 221276, 221277, 221278, 221279 } }, -- Дикие земли
  { decks = { 221280 }, cards = { 221281, 221282, 221283, 221284, 221285, 221286, 221287, 221288 } }, -- Чума
  { decks = { 221289 }, cards = { 221290, 221291, 221292, 221293, 221294, 221295, 221296, 221297 } }, -- Дюны
  { decks = { 221299 }, cards = { 221298, 221300, 221301, 221302, 221303, 221304, 221305, 221306 } }, -- Кошмары
}

-- Строки вкладки «Ярмарка»: колода, за ней её восемь карт; масти, которых нет в истории, пропускаются.
-- day — день последнего скана: «сейчас» — рыночная цена и штуки из него или более поздней точки
-- (поиск на аукционе); nil, если предмета там не было.
-- Строка: { id, key, price, units, ref, days, dev, deck }. У колоды ещё missing — карт нет на аукционе,
-- cost — карты сейчас (если есть все), usual — карты по обычным ценам (если она есть у всех),
-- profit — готовая сейчас минус карты сейчас: больше нуля — собрать дешевле.
function ns.fairRows(history, day, today, window)
  local function row(id)
    local p = history[tostring(id)]
    local r = { id = id, key = p and tostring(id) }
    if not p then return r end
    local n = #p
    if p[n - 3] >= day then r.price, r.units = p[n - 1], p[n] end -- поиск после скана свежее
    local s = ns.stats(p, today, window)
    if s then r.ref, r.days = s.ref, s.days end
    if r.price and r.ref then r.dev = r.price / r.ref - 1 end
    return r
  end

  local rows = {}
  for _, suit in ipairs(ns.FAIR_DECKS) do
    local deckID = suit.decks[1]
    for _, id in ipairs(suit.decks) do
      if history[tostring(id)] then deckID = id break end
    end
    local deck, cards = row(deckID), {}
    local seen, cost, usual, missing = deck.key ~= nil, 0, 0, 0
    for i, id in ipairs(suit.cards) do
      local c = row(id)
      cards[i], seen = c, seen or c.key ~= nil
      if c.price then cost = cost + c.price else missing = missing + 1 end
      usual = usual and c.ref and usual + c.ref
    end
    if seen then
      deck.deck, deck.missing, deck.usual = true, missing, usual
      if missing == 0 then
        deck.cost = cost
        deck.profit = deck.price and deck.price - cost
      end
      rows[#rows + 1] = deck
      for _, c in ipairs(cards) do rows[#rows + 1] = c end
    end
  end
  return rows
end
