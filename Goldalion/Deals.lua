-- История цен и поиск предметов дешевле среднего: правила в docs/requirements.md.
-- Чистая логика без API игры, проверяется в tests/goldalion_test.lua.

local _, ns = ...

-- Значения по умолчанию, цены в меди. После загрузки ns.opts — сохранённые настройки
-- игрока, а эта таблица остаётся в ns.defaults.
ns.opts = {
  minDiscount = 0.2,        -- лот дешевле среднего минимум на 20%
  windowDays = 14,          -- за сколько прошлых дней считается среднее
  minDays = 5,              -- столько дней окна у предмета должна быть цена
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

-- Рыночная цена за дни [today − window, today): сегодняшний день не считается, чтобы
-- текущая цена сравнивалась с прошлыми. { days, mean, sd, min } или nil, если дней нет.
function ns.stats(points, today, window)
  local n, sum, squares, low = 0, 0, 0, nil
  for i = 1, #(points or {}), 4 do
    local day = points[i]
    if day < today and day >= today - window then
      local market = points[i + 2]
      n, sum, squares = n + 1, sum + market, squares + market * market
      if not low or points[i + 1] < low then low = points[i + 1] end
    end
  end
  if n == 0 then return nil end
  local mean = sum / n
  return { days = n, mean = mean, sd = math.sqrt(math.max(0, squares / n - mean * mean)), min = low }
end

-- lots отсортированы по цене за штуку; stats — из ns.stats; stack — размер полного стака.
-- Выкупаются лоты не дороже среднего × (1 − скидка), пока хватает бюджета; стак можно
-- купить частично (на аукционе Forever складываемое — товары, покупается любое количество).
-- Возвращает { price, mean, sd, min, days, dev, units, cost, profit } или nil.
function ns.findDeal(lots, stats, stack, opts)
  if not stats or stats.days < opts.minDays then return nil end
  -- дешёвое считается стаком: ткань по 50 м — это 10 с за стак
  if stats.mean * stack < opts.minStackValue then return nil end
  local limit = stats.mean * (1 - opts.minDiscount)
  local cost, units = 0, 0
  for _, lot in ipairs(lots) do
    if lot.price > limit then break end
    local take = math.min(lot.count, math.floor((opts.maxCost - cost) / lot.price))
    if take <= 0 then break end
    cost, units = cost + take * lot.price, units + take
  end
  if units == 0 then return nil end
  local price = lots[1].price
  return { price = price, mean = stats.mean, sd = stats.sd, min = stats.min, days = stats.days,
           dev = price / stats.mean - 1, units = units, cost = cost,
           profit = units * stats.mean * (1 - opts.cut) - cost }
end
