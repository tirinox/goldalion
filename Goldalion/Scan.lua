-- Полный скан аукциона, дневная история цен и список предметов дешевле обычной цены.
--   /gold        показать или скрыть окно
--   /gold scan   полный скан (аукцион должен быть открыт)

local ADDON, ns = ...
local AH = C_AuctionHouse
local frame = CreateFrame("Frame")

local DB_VERSION = 2        -- 1 — старые режимы сделок; при смене база начинается заново
local BATCH = 500           -- лотов за кадр
local RETRY_PASSES = 5      -- повторных проходов по лотам без данных предмета
-- ponytail: 15% на нейтральном — как в Classic, в Forever не проверено
local NEUTRAL_CUT = 0.15

local db
local t0, total, lotsByKey, infoByKey, deferred, requested

-- UI.lua подменяет: refresh(true) — изменился список, refresh() — только статус.
ns.refresh = function() end
ns.toggleUI = function() end

local function say(...)
  print("|cffffd100Goldalion:|r", ...)
end

local function setStatus(text)
  ns.status = text
  ns.refresh()
end

-- Цена монетами Blizzard; медяки отбрасываются, если есть хотя бы серебро.
function ns.money(copper)
  copper = math.floor(copper + 0.5)
  if copper >= 100 then copper = copper - copper % 100 end
  return GetMoneyString(copper)
end

-- Рынки раздельные: у каждой фракции свой аукцион, нейтральный общий для обеих.
-- Нейтральные аукционы стоят только в этих зонах (UiMap ID).
local NEUTRAL_ZONES = { [1434] = true, [1446] = true, [1452] = true } -- Тернистая долина, Танарис, Зимние Ключи
ns.MARKET_NAMES = { Neutral = "нейтральный", Horde = "Орда", Alliance = "Альянс" }

local function faction() return UnitFactionGroup("player") or "?" end

-- Рынок последнего открытого аукциона; у персонажа другой фракции — его собственный.
-- ponytail: набор правил в ключ не входит; добавить, если играешь на нескольких
function ns.market()
  local m = db.market
  return (m == "Neutral" or m == faction()) and m or faction()
end

-- Купить на первом рынке, продать на втором: по умолчанию с нейтрального на свою фракцию.
function ns.arbMarkets(reverse)
  if reverse then return faction(), "Neutral" end
  return "Neutral", faction()
end

-- Последний скан рынка m: текущего лежит в db.lastScan, остальных — в db.saved.
local function lastScanOf(m)
  if m == (db.market or faction()) then return db.lastScan end
  return db.saved and db.saved[m] and db.saved[m].lastScan
end

function ns.history()
  local m = ns.market()
  db.history[m] = db.history[m] or {}
  return db.history[m]
end

-- Последний скан и список сделок принадлежат рынку db.market; при смене рынка
-- откладываем их и достаём сохранённые для нового.
local function switchMarket(m)
  local cur = db.market or faction()
  if m == cur then return end
  db.saved = db.saved or {}
  db.saved[cur] = { lastScan = db.lastScan, deals = db.deals }
  local s = db.saved[m] or {}
  db.saved[m] = nil
  db.market, db.lastScan, db.deals = m, s.lastScan, s.deals or {}
  ns.scan = nil -- лоты чужого рынка нельзя сравнивать с этой историей
  ns.refresh(true)
end

-- Ключ предмета: itemID, у вещи со случайным суффиксом ещё ":suffixID" (7-е поле ссылки).
-- Название в ключ не входит: оно зависит от языка клиента.
function ns.keyOf(link)
  local id = link:match("item:(%d+)")
  local suffix = link:match("item:%d+:[^:|]*:[^:|]*:[^:|]*:[^:|]*:[^:|]*:(%-?%d+)")
  if not id or not suffix or suffix == "0" then return id end
  return id .. ":" .. suffix
end

function ns.scanStale()
  local last = db.lastScan
  return not last or time() - last.time >= ns.opts.remindHours * 3600
end

-- Пересчитывает список по лотам последнего скана с текущими настройками.
function ns.evaluate()
  local scan = ns.scan
  if not scan then return end -- после /reload лотов в памяти нет: остаётся сохранённый список
  local history, opts, deals = ns.history(), ns.opts, {}
  if ns.market() == "Neutral" then opts = setmetatable({ cut = NEUTRAL_CUT }, { __index = ns.opts }) end
  for key, lots in pairs(scan.lots) do
    local info = scan.info[key]
    local deal = ns.findDeal(lots, ns.stats(history[key], scan.day, opts.windowDays), info.stack, opts)
    if deal then
      deal.key, deal.link = key, info.link
      deals[#deals + 1] = deal
    end
  end
  table.sort(deals, function(a, b) return a.profit > b.profit end)
  db.deals = deals

  -- Арбитраж: купить по лотам этого скана, продать на другом рынке по его последнему скану.
  local buyAt = ns.market()
  local sellAt = buyAt == "Neutral" and faction() or "Neutral"
  local sellScan = lastScanOf(sellAt)
  if not sellScan then return end
  local sellDay, sellHistory, arb = math.floor(sellScan.time / 86400), db.history[sellAt] or {}, {}
  local cut = sellAt == "Neutral" and NEUTRAL_CUT or ns.opts.cut
  for key, lots in pairs(scan.lots) do
    local p = sellHistory[key]
    local n = p and #p or 0
    if n > 0 and p[n - 3] >= sellDay then -- предмет был в последнем скане рынка продажи или искался позже
      local info = scan.info[key]
      local deal = ns.findArbitrage(lots, p[n - 1], p[n], info.stack, ns.opts, cut)
      if deal then
        deal.key, deal.link = key, info.link
        arb[#arb + 1] = deal
      end
    end
  end
  db.arbitrage[buyAt .. ">" .. sellAt] = { buyTime = db.lastScan.time, sellTime = sellScan.time, deals = arb }
end

-- Настройки меняются ползунком, поэтому пересчёт откладываем и склеиваем.
local evaluatePending
function ns.optionsChanged()
  if evaluatePending then return end
  evaluatePending = true
  C_Timer.After(0.3, function()
    evaluatePending = false
    ns.evaluate()
    ns.refresh(true)
  end)
end

-- false, если данные предмета ещё не загружены и лот надо перечитать позже.
local function addLot(index)
  local _, _, count, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID, hasAllInfo = AH.GetReplicateItemInfo(index)
  if not itemID then return true end
  if not hasAllInfo then
    if not requested[itemID] then
      requested[itemID] = true
      C_Item.RequestLoadItemDataByID(itemID)
    end
    return false
  end
  if quality == 0 or buyout == 0 or count == 0 then return true end -- серые не храним

  local link = AH.GetReplicateItemLink(index)
  local key = link and ns.keyOf(link)
  if not key then return true end

  local info = infoByKey[key]
  if info == nil then
    local baseName, _, _, _, level, _, _, stack = C_Item.GetItemInfo(itemID)
    level = level or 0
    -- случайный суффикс: в ссылке название длиннее базового. Таких вариантов тысячи,
    -- поэтому низкоуровневые не храним.
    if baseName and baseName ~= link:match("%[(.-)%]") and level < ns.opts.suffixMinLevel then
      info = false
    else
      info = { link = link, itemID = itemID, level = level, stack = stack or 1 }
      lotsByKey[key] = {}
    end
    infoByKey[key] = info
  end
  if info then
    local lots = lotsByKey[key]
    lots[#lots + 1] = { price = buyout / count, count = count }
  end
  return true
end

local function byPrice(a, b) return a.price < b.price end

-- Точка за день по лотам предмета { price за штуку, count }; лоты сортируются по цене.
local function record(history, day, key, lots)
  table.sort(lots, byPrice)
  local qty = 0
  for _, lot in ipairs(lots) do qty = qty + lot.count end
  history[key] = history[key] or {}
  ns.addPoint(history[key], day, lots[1].price, ns.marketPrice(lots, qty), qty)
end

local function finishScan()
  local day, history = ns.today(), ns.history()
  local items, scanInfo = 0, {}
  for key, lots in pairs(lotsByKey) do
    items = items + 1
    scanInfo[key] = infoByKey[key]
    record(history, day, key, lots)
  end

  for key, points in pairs(history) do
    points = ns.prunePoints(points, day - ns.KEEP_DAYS + 1)
    history[key] = #points > 0 and points or nil
  end

  -- ponytail: лоты последнего скана остаются в памяти до следующего скана или /reload,
  -- чтобы настройки применялись без рескана; хранить только кандидатов, если память станет проблемой
  ns.scan = { lots = lotsByKey, info = scanInfo, day = day }
  db.lastScan = { time = time(), lots = total, items = items, withoutItemData = #deferred, seconds = GetTime() - t0 }
  ns.scanning, ns.status = nil, nil
  lotsByKey, infoByKey, deferred, requested = nil, nil, nil, nil
  ns.evaluate()
  ns.refresh(true)
end

-- Читает лоты из списка индексов пачками по кадрам; лоты без данных предмета перечитывает позже.
local function read(list, pos, passes)
  if ns.scanning ~= "read" then return end
  local last = math.min(pos + BATCH - 1, #list)
  for i = pos, last do
    if not addLot(list[i]) then deferred[#deferred + 1] = list[i] end
  end
  if last < #list then
    if passes == RETRY_PASSES then
      setStatus(("Читаю лоты: %d%%"):format(math.floor(last / #list * 100)))
    end
    C_Timer.After(0, function() read(list, last + 1, passes) end)
  elseif #deferred > 0 and passes > 0 then
    local again = deferred
    deferred = {}
    setStatus(("Догружаю данные предметов, осталось лотов: %d"):format(#again))
    C_Timer.After(1, function() read(again, 1, passes - 1) end)
  else
    finishScan()
  end
end

function ns.startScan()
  if not ns.auctionOpen or ns.scanning then return end
  ns.scanning, t0 = "wait", GetTime()
  local started = t0
  AH.ReplicateItems()
  setStatus("Жду ответа сервера (около 30 с)…")
  C_Timer.After(90, function()
    if ns.scanning == "wait" and t0 == started then
      ns.scanning = nil
      setStatus(nil)
      say("нет ответа за 90 с — возможно, кулдаун полного скана (в retail 15 минут)")
    end
  end)
end

-- При открытии аукциона: сколько прошло с последнего скана, и напоминание, если давно.
local function remindScan()
  local last, market = db.lastScan, "аукцион " .. (ns.MARKET_NAMES[ns.market()] or ns.market()) .. ": "
  if not last then
    say(market .. "сканов ещё не было — нажми «Сканировать»")
  elseif ns.scanStale() then
    say(market .. ("|cffff6060последний скан %s назад — пора сканировать|r"):format(ns.ago(time() - last.time)))
  else
    say(market .. ("последний скан %s назад"):format(ns.ago(time() - last.time)))
  end
end

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("AUCTION_HOUSE_SHOW")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
frame:SetScript("OnEvent", function(_, event, name)
  if event == "ADDON_LOADED" then
    if name == ADDON then
      if not GoldalionDB or GoldalionDB.version ~= DB_VERSION then
        GoldalionDB = { version = DB_VERSION }
      end
      db = GoldalionDB
      db.history = db.history or {} -- рынок (фракция или Neutral) → ключ → точки (см. ns.addPoint)
      db.deals = db.deals or {}
      db.arbitrage = db.arbitrage or {} -- "купить>продать" → { buyTime, sellTime, deals }
      db.bought = db.bought or {} -- ключ → последний выкуп { price = за штуку, count, time }
      -- ponytail: список по старым правилам (среднее вместо обычной цены) не показываем; убрать через пару недель
      if db.deals[1] and not db.deals[1].ref then db.deals = {} end
      db.opts = db.opts or {}
      -- ponytail: перенос ключей «itemID:название»; убрать, когда старые точки отживут 30 дней
      local migrated = 0
      for _, history in pairs(db.history) do migrated = migrated + ns.migrateKeys(history) end
      if migrated > 0 then db.deals, db.arbitrage = {}, {} end -- в списках старые ключи
      ns.db = db
      -- В db.opts лежит только то, что игрок поменял; остальное берётся из значений по умолчанию.
      ns.defaults = ns.opts
      ns.opts = setmetatable(db.opts, { __index = ns.defaults })
      if ns.initUI then ns.initUI() end
    end
  elseif event == "AUCTION_HOUSE_SHOW" then
    ns.auctionOpen = true
    switchMarket(NEUTRAL_ZONES[C_Map.GetBestMapForUnit("player")] and "Neutral" or faction())
    remindScan()
    if ns.opts.openWithAuction then ns.toggleUI(true) end
    ns.refresh()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ns.auctionOpen = false
    if ns.scanning then
      ns.scanning = nil
      say("аукцион закрыт, скан прерван")
    end
    setStatus(nil)
  elseif ns.scanning == "wait" then -- первый REPLICATE_ITEM_LIST_UPDATE; дальше он сыплется на каждый догруженный предмет
    ns.scanning, total = "read", AH.GetNumReplicateItems()
    lotsByKey, infoByKey, deferred, requested = {}, {}, {}, {}
    local list = {}
    for i = 1, total do list[i] = i - 1 end -- индексы лотов с нуля
    read(list, 1, RETRY_PASSES)
  end
end)

---------------------------------------------------------------- выкупы

-- Последний выкуп предмета для подсказки. Ставки не записываются, только выкуп.
-- Покупку запоминаем при вызове и записываем, когда сервер подтвердит её событием.
local pendingItems, pendingCommodity = {}, nil -- auctionID → { ключ, цена }; { ключ, итог, штук }

local function remember(key, total, count)
  if key and total and count > 0 then db.bought[key] = { price = total / count, count = count, time = time() } end
end

hooksecurefunc(AH, "PlaceBid", function(auctionID, bidAmount)
  local info = AH.GetAuctionInfoByID(auctionID)
  if info and info.itemLink and info.buyoutAmount and bidAmount >= info.buyoutAmount then
    pendingItems[auctionID] = { ns.keyOf(info.itemLink), bidAmount }
  end
end)
hooksecurefunc(AH, "StartCommoditiesPurchase", function(itemID, quantity)
  pendingCommodity = { tostring(itemID), nil, quantity }
end)

local purchases = CreateFrame("Frame")
purchases:RegisterEvent("AUCTION_HOUSE_PURCHASE_COMPLETED")
purchases:RegisterEvent("COMMODITY_PRICE_UPDATED")
purchases:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED")
purchases:RegisterEvent("COMMODITY_PURCHASE_FAILED")
purchases:SetScript("OnEvent", function(_, event, a, b)
  if event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    local p = pendingItems[a]
    pendingItems[a] = nil
    -- ponytail: в AuctionInfo нет количества, лот предмета считаем одной штукой (стакаются commodities)
    if p then remember(p[1], p[2], 1) end
  elseif event == "COMMODITY_PRICE_UPDATED" then
    if pendingCommodity then pendingCommodity[2] = b end -- итог за всё количество
  elseif pendingCommodity then
    local c = pendingCommodity
    if event == "COMMODITY_PURCHASE_SUCCEEDED" then remember(c[1], c[2], c[3]) end
    pendingCommodity = nil
  end
end)

---------------------------------------------------------------- поиск в окне аукциона

-- Поиск предмета в штатном окне аукциона (и клик по строке Goldalion) тоже даёт точку за сегодня:
-- отслеживаемые предметы обновляются чаще полного скана. Своих запросов не шлём — читаем то, что
-- запросило окно Blizzard. Неполный список не пишем: штук было бы меньше, чем на аукционе.
local searches = CreateFrame("Frame")
searches:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
searches:RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED")
searches:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
searches:RegisterEvent("ITEM_SEARCH_RESULTS_ADDED")
searches:SetScript("OnEvent", function(_, event, arg)
  local byKey = {}
  if event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
    if not AH.HasFullCommoditySearchResults(arg) then return end
    local lots = {}
    for i = 1, AH.GetNumCommoditySearchResults(arg) do
      local r = AH.GetCommoditySearchResultInfo(arg, i)
      if r and r.quantity > 0 then lots[#lots + 1] = { price = r.unitPrice, count = r.quantity } end
    end
    byKey[tostring(arg)] = lots[1] and lots
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
    if not AH.HasFullItemSearchResults(arg) then return end
    for i = 1, AH.GetNumItemSearchResults(arg) do
      local r = AH.GetItemSearchResultInfo(arg, i)
      local key = r and r.buyoutAmount and r.quantity > 0 and r.itemLink and ns.keyOf(r.itemLink)
      if key then
        byKey[key] = byKey[key] or {}
        table.insert(byKey[key], { price = r.buyoutAmount / r.quantity, count = r.quantity })
      end
    end
  else
    return
  end
  local day, history = ns.today(), ns.history()
  for key, lots in pairs(byKey) do record(history, day, key, lots) end
end)

SLASH_GOLDALION1 = "/gold"
SlashCmdList.GOLDALION = function(msg)
  if msg == "scan" then
    if not ns.auctionOpen then return say("сначала открой аукцион") end
    ns.toggleUI(true)
    ns.startScan()
  else
    ns.toggleUI()
  end
end
