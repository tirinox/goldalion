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

-- Точки старше firstDay отбрасываются; возвращает тот же или новый массив.
function ns.prunePoints(points, firstDay)
  local i = 1
  while i <= #points and points[i] < firstDay do i = i + 4 end
  if i == 1 then return points end
  local kept = {}
  for j = i, #points do kept[#kept + 1] = points[j] end
  return kept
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
