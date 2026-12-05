-- Главное окно с вкладками «дешевле обычной цены», «арбитраж» и «Ярмарка», окно графика цены (клик по строке),
-- окно настроек и строка истории в подсказке любого предмета.

local _, ns = ...

local ROW_HEIGHT = 22
local CELL_GAP = 8
local FIRST_CELL_X = 28 -- место под иконку
local COLUMNS = { -- ключ, ширина, выравнивание, заголовки на вкладках: дешевле обычной, арбитраж, Ярмарка
  { "name", 220, "LEFT", "Предмет", "Предмет", "Колода и карты" },
  { "price", 75, "RIGHT", "Цена", "Цена", "Сейчас" },
  { "ref", 75, "RIGHT", "Обычная", "Продажа", "Обычная" },
  { "dev", 50, "RIGHT", "Откл.", "Откл.", "Откл." },
  { "units", 45, "RIGHT", "Штук", "Штук", "Штук" },
  { "cost", 75, "RIGHT", "Выкуп", "Выкуп", "Из карт" },
  { "profit", 75, "RIGHT", "Прибыль", "Прибыль", "Экономия" },
  { "days", 50, "RIGHT", "Дней", "Там шт.", "Дней" }, -- у арбитража: штук на рынке продажи (deal.qty)
}
local TABS = { "Дешевле обычной", "Арбитраж", "Ярмарка" }
local ARB_TAB, FAIR_TAB = 2, 3
local tab = 1

local function marketName(m)
  return m == "Neutral" and "Гоблин" or ns.MARKET_NAMES[m] or m
end

-- Список вкладки арбитража: { buyTime, sellTime, deals } для выбранного направления или nil.
local function arbitrage()
  return ns.db.arbitrage[table.concat({ ns.arbMarkets(ns.db.arbReverse) }, ">")]
end

-- Строки «Ярмарки» по истории текущего рынка; «сейчас» — день последнего скана.
local function fairRows()
  local last = ns.db.lastScan
  local rows = ns.fairRows(ns.history(), last and math.floor(last.time / 86400), ns.today(), ns.opts.windowDays)
  for _, r in ipairs(rows) do
    r.link = select(2, C_Item.GetItemInfo(r.id)) or ("|cffffffff|Hitem:%d|h[#%d]|h|r"):format(r.id, r.id)
  end
  return rows
end

local function currentDeals()
  if tab == FAIR_TAB then return fairRows() end
  if tab ~= ARB_TAB then return ns.db.deals end
  local arb = arbitrage()
  return arb and arb.deals or {}
end
local ASCENDING = { name = true, dev = true } -- эти колонки по первому клику сортируются по возрастанию
local POPUP_WIDTH, CHART_W, CHART_H = 320, 290, 150
local AXIS_W = 52 -- поле слева под подписи цен; сам график уже на столько

local function percent(fraction)
  return ("%+.0f%%"):format(fraction * 100)
end

-- Пустая ячейка вместо цены, которой нет (на вкладке «Ярмарка»).
local function money(copper) return copper and ns.money(copper) or "" end

-- Строка над графиком колоды: во что обойдутся карты.
local function fairNote(deal)
  if not deal.deck then return end
  local now = deal.cost and money(deal.cost) or ("нет %d из 8 карт"):format(deal.missing)
  return ("Из карт: сейчас %s, по обычным ценам %s"):format(now, deal.usual and money(deal.usual) or "—")
end

local function createCells(parent, font)
  local cells, x = {}, FIRST_CELL_X
  for _, column in ipairs(COLUMNS) do
    local cell = parent:CreateFontString(nil, "OVERLAY", font)
    cell:SetPoint("LEFT", parent, "LEFT", x, 0)
    cell:SetWidth(column[2])
    cell:SetJustifyH(column[3])
    cell:SetWordWrap(false)
    cells[column[1]] = cell
    x = x + column[2] + CELL_GAP
  end
  return cells
end

-- Ищет предмет в штатном окне аукциона, чтобы его можно было купить.
local function searchAuction(name)
  local auction = AuctionHouseFrame
  if not (name and auction and auction:IsShown()) then return end
  auction.SearchBar.SearchBox:SetText(name)
  auction.SearchBar:StartSearch()
end

local function initRow(row, deal)
  if not row.created then
    row.created = true
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", 4, 0)
    row.cells = createCells(row, "GameFontHighlightSmall")
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row:RegisterForClicks("LeftButtonUp")
    row:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetHyperlink(self.deal.link) -- строку истории добавит хук подсказки
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
      -- shift-клик вставляет ссылку в чат, обычный клик открывает график и ищет предмет на аукционе
      if not HandleModifiedItemClick(self.deal.link) then
        ns.showChart(self.deal.key, self.deal.link, fairNote(self.deal))
        searchAuction(self.deal.link:match("%[(.-)%]"))
      end
    end)
  end
  row.deal = deal
  row.icon:SetTexture((select(5, C_Item.GetItemInfoInstant(deal.link))))
  local cells = row.cells
  cells.name:SetText((tab == FAIR_TAB and not deal.deck and "    " or "") .. deal.link) -- карты под колодой
  cells.price:SetText(money(deal.price))
  cells.ref:SetText(money(deal.ref))
  cells.dev:SetText(deal.dev and percent(deal.dev) or "")
  cells.units:SetText(deal.units)
  if deal.missing and deal.missing > 0 then
    cells.cost:SetText(("|cffff6060нет %d|r"):format(deal.missing))
  else
    cells.cost:SetText(money(deal.cost))
  end
  local profit = deal.profit
  cells.profit:SetText(profit and profit < 0 and "|cffff6060-|r" .. ns.money(-profit) or money(profit))
  cells.days:SetText(deal.days or deal.qty)
end

-- Сортировка списка: клик по заголовку колонки, повторный клик меняет направление.
local sortKey, sortDesc = "profit", true

local function sortValue(deal)
  -- ponytail: названия сравниваются побайтно (в UTF-8 «ё» окажется после «я»)
  if sortKey == "name" then return deal.link:match("%[(.-)%]") or "" end
  return deal[sortKey] or deal.qty -- у арбитража вместо дней штуки на рынке продажи
end

local function sortDeals(deals)
  table.sort(deals, function(a, b)
    local x, y = sortValue(a), sortValue(b)
    if x == y then return a.profit > b.profit end
    if sortDesc then return x > y end
    return x < y
  end)
end

local function idleStatus()
  if tab == FAIR_TAB then
    local last = ns.db.lastScan
    return ("Аукцион %s, скан %s. «Сейчас» — рыночная цена в нём, «Экономия» — готовая колода минус карты."):format(
      ns.MARKET_NAMES[ns.market()] or ns.market(), last and ns.ago(time() - last.time) .. " назад" or "не делался")
  end
  if tab == ARB_TAB then
    local buy, sell = ns.arbMarkets(ns.db.arbReverse)
    local arb = arbitrage()
    if not arb then
      return ("Отсканируй аукцион «%s» (цены продажи), потом «%s» (лоты для покупки)."):format(
        marketName(sell), marketName(buy))
    end
    return ("Купить: %s, скан %s назад. Продать: %s, скан %s назад. Выгодно: %d."):format(marketName(buy),
      ns.ago(time() - arb.buyTime), marketName(sell), ns.ago(time() - arb.sellTime), #arb.deals)
  end
  local last = ns.db.lastScan
  if not last then return "Открой аукцион и нажми «Сканировать»." end
  local text = ("Аукцион %s. Скан %s назад: лотов %d, предметов %d, дешевле обычной цены %d."):format(
    ns.MARKET_NAMES[ns.market()] or ns.market(), ns.ago(time() - last.time), last.lots, last.items, #ns.db.deals)
  if not ns.scan then text = text .. " Список с прошлого сеанса." end
  if ns.scanStale() then text = "|cffff6060" .. text .. "|r" end
  return text
end

---------------------------------------------------------------- настройки

-- Суммы выбираются по логарифмической шкале: 10с, 20с, 50с, 1з … 500з, 1000з.
local COST_STEPS = {}
for _, unit in ipairs({ 1000, 10000, 100000, 1000000 }) do
  for _, factor in ipairs({ 1, 2, 5 }) do COST_STEPS[#COST_STEPS + 1] = unit * factor end
end
COST_STEPS[#COST_STEPS + 1] = 10000000

local function costToStep(copper)
  for step, value in ipairs(COST_STEPS) do
    if value >= copper then return step end
  end
  return #COST_STEPS
end

local function stepToCost(step)
  return COST_STEPS[math.floor(step + 0.5)]
end

local function costLabel(step)
  local copper = stepToCost(step)
  if copper >= 10000 then return ("%d з"):format(copper / 10000) end
  return ("%d с"):format(copper / 100)
end

local function same(value) return value end

local function text(format)
  return function(value) return format:format(value) end
end

local function scaled(scale)
  return function(value) return math.floor(value / scale + 0.5) end, function(value) return value * scale end
end

local function anyLevel(value)
  return value == 0 and "любой" or tostring(value)
end

-- key → { get, set } в единицах элемента (проценты, ступени); через них же работают тесты.
local controls = {}
ns.settingControls = controls

local function setOption(key, value)
  ns.opts[key] = value
  ns.optionsChanged()
end

local function tip(region, label, tooltip)
  region:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(label)
    GameTooltip:AddLine(tooltip, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  region:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Элементы складываются на странице сверху вниз, page.y — отступ следующего.
local function title(page, label)
  local fs = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  fs:SetPoint("TOPLEFT", 0, page.y)
  fs:SetText(label)
  return fs
end

-- toUI переводит значение из ns.opts (медь, доли) в единицы ползунка, fromUI — обратно.
local function slider(page, key, label, tooltip, min, max, step, formatter, toUI, fromUI)
  toUI, fromUI = toUI or same, fromUI or same
  local s = CreateFrame("Frame", nil, page, "MinimalSliderWithSteppersTemplate")
  s:SetPoint("TOPLEFT", title(page, label), "BOTTOMLEFT", 0, -2)
  s:SetSize(200, 26)
  s:Init(toUI(ns.opts[key]), min, max, (max - min) / step, { [MinimalSliderWithSteppersMixin.Label.Right] = formatter })
  controls[key] = {
    get = function() return toUI(ns.opts[key]) end,
    set = function(value) setOption(key, fromUI(value)) end,
  }
  s:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, value)
    controls[key].set(math.floor(value + 0.5)) -- все шкалы целочисленные
  end, s)
  tip(s.Slider, label, tooltip)
  page.y = page.y - 46
end

local function checkbox(page, key, label, tooltip)
  local c = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
  c:SetPoint("TOPLEFT", -6, page.y + 4)
  c.Text:SetText(label)
  c:SetChecked(ns.opts[key])
  controls[key] = { get = function() return ns.opts[key] end, set = function(value) setOption(key, value) end }
  c:SetScript("OnClick", function(self) controls[key].set(self:GetChecked()) end)
  tip(c, label, tooltip)
  page.y = page.y - 30
end

-- Всплывающие окна справа от главного: настройки и график, видно одно из двух.
local function popup(f, name, height)
  local p = CreateFrame("Frame", name, f, "ButtonFrameTemplate")
  ButtonFrameTemplate_HidePortrait(p)
  ButtonFrameTemplate_HideButtonBar(p)
  p:SetSize(POPUP_WIDTH, height)
  p:SetPoint("TOPLEFT", f, "TOPRIGHT", 2, 0)
  p:EnableMouse(true)
  p:Hide()
  tinsert(UISpecialFrames, name)
  local page = CreateFrame("Frame", nil, p)
  page:SetPoint("TOPLEFT", p.Inset, "TOPLEFT", 14, -12)
  page:SetPoint("BOTTOMRIGHT", p.Inset, "BOTTOMRIGHT", -8, 8)
  page.y = 0
  return p, page
end

local function createSettings(f)
  local p, page = popup(f, "GoldalionSettingsFrame", 526)
  p:SetTitle("Настройки")
  slider(page, "minDiscount", "Дешевле обычной цены минимум на",
    "Обычная цена — медиана рыночной за окно, но не выше вчерашней. Выкупаются лоты, которые дешевле её хотя бы на столько процентов.", 5, 60, 5,
    text("%d%%"), scaled(0.01))
  slider(page, "windowDays", "Обычная цена за дней",
    "За сколько прошлых дней считается обычная цена. Сегодняшний день не считается.", 7, ns.KEEP_DAYS, 1, text("%d"))
  slider(page, "minDays", "Минимум дней с ценой",
    "Предмет должен был быть на аукционе хотя бы столько дней из этого окна: и статистика надёжнее, и продать будет проще.",
    2, ns.KEEP_DAYS, 1, text("%d"))
  slider(page, "minQty", "Штук на аукционе не меньше",
    "Столько штук должно было быть выставлено в каждый день окна. Отсекает неликвид: одиночную вещь, которая висит по одной цене и не продаётся.",
    1, 50, 1, text("%d"))
  slider(page, "maxCost", "Бюджет на предмет",
    "Сколько тратить на выкуп одного предмета. Складываемое можно купить частично.", 1, #COST_STEPS, 1,
    costLabel, costToStep, stepToCost)
  slider(page, "minStackValue", "Полный стак не дешевле",
    "Обычная цена × размер стака. Отсекает копеечное, но ткань и рыбу, которые дорогие стаком, оставляет. Для несклада — цена штуки.",
    1, #COST_STEPS, 1, costLabel, costToStep, stepToCost)
  slider(page, "suffixMinLevel", "Вещи с суффиксом: уровень от",
    "Экипировка со случайным суффиксом («…медведя») сохраняется в истории, только если требуемый уровень не ниже этого. Применяется со следующего скана.",
    0, 60, 1, anyLevel)
  slider(page, "remindHours", "Напоминать о скане через",
    "При открытии аукциона аддон пишет, сколько прошло с последнего скана, и предупреждает, если больше стольких часов.",
    1, 24, 1, text("%d ч"))
  checkbox(page, "openWithAuction", "Открывать вместе с аукционом", "Показывать окно Goldalion при открытии аукциона.")
  return p
end

---------------------------------------------------------------- график

-- Рисует историю цен в области area размером plotW × plotH: деления цен слева от неё, даты под ней.
-- Возвращает draw(points, stats, today); линии и точки переиспользуются между вызовами.
local function newPlot(area, plotW, plotH)
  local bg = area:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.35)
  local band = area:CreateTexture(nil, "BORDER") -- среднее ± σ
  band:SetColorTexture(1, 1, 1, 0.08)
  local refLine = area:CreateLine(nil, "ARTWORK")
  refLine:SetThickness(1)
  refLine:SetColorTexture(1, 1, 1, 0.6)

  local function label(point, x, y)
    local fs = area:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    fs:SetPoint(point, area, point, x, y)
    return fs
  end
  local firstDate, lastDate = label("BOTTOMLEFT", 0, -14), label("BOTTOMRIGHT", 0, -14)

  local pools = { market = {}, min = {} }
  local ticks = {} -- { line, подпись } на каждое деление оси цен
  local function tick(i)
    if not ticks[i] then
      local line = area:CreateLine(nil, "BORDER")
      line:SetThickness(1)
      line:SetColorTexture(1, 1, 1, 0.12)
      local fs = area:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      fs:SetJustifyH("RIGHT")
      ticks[i] = { line, fs }
    end
    ticks[i][1]:Show()
    ticks[i][2]:Show()
    return ticks[i][1], ticks[i][2]
  end
  local COLORS = { market = { 1, 0.82, 0 }, min = { 0.6, 0.6, 0.6 } }
  local function element(kind, i, isDot)
    local pool = pools[kind]
    local index = isDot and -i or i
    if not pool[index] then
      local c = COLORS[kind]
      if isDot then
        pool[index] = area:CreateTexture(nil, "OVERLAY")
        pool[index]:SetSize(4, 4)
      else
        pool[index] = area:CreateLine(nil, "ARTWORK")
        pool[index]:SetThickness(kind == "market" and 2 or 1)
      end
      pool[index]:SetColorTexture(c[1], c[2], c[3])
    end
    pool[index]:Show()
    return pool[index]
  end

  local function dayLabel(day)
    return date("%d.%m", day * 86400 + 43200)
  end

  return function(points, stats, today)
    for _, pool in pairs(pools) do
      for _, region in pairs(pool) do region:Hide() end
    end
    for _, t in pairs(ticks) do t[1]:Hide(); t[2]:Hide() end
    band:Hide()
    refLine:Hide()
    local lo, hi = math.huge, 0
    for i = 1, #points, 4 do
      lo, hi = math.min(lo, points[i + 1]), math.max(hi, points[i + 2])
    end
    if stats then lo, hi = math.min(lo, stats.ref - stats.sd), math.max(hi, stats.ref + stats.sd) end
    if #points == 0 then lo, hi = 0, 1 end
    lo = math.max(0, lo)
    if hi <= lo then hi = lo + 1 end
    local step
    lo, hi, step = ns.axisTicks(lo, hi)
    local first = today - ns.KEEP_DAYS + 1
    local function x(day) return (day - first) / (ns.KEEP_DAYS - 1) * plotW end
    local function y(price) return (math.min(math.max(price, lo), hi) - lo) / (hi - lo) * plotH end
    for i = 0, math.floor((hi - lo) / step + 0.5) do
      local price = lo + i * step
      local line, fs = tick(i)
      line:SetStartPoint("BOTTOMLEFT", area, 0, y(price))
      line:SetEndPoint("BOTTOMLEFT", area, plotW, y(price))
      fs:SetPoint("RIGHT", area, "BOTTOMLEFT", -4, y(price))
      fs:SetText(ns.money(price))
    end
    firstDate:SetText(dayLabel(first))
    lastDate:SetText(dayLabel(today))

    if stats then
      band:SetPoint("BOTTOMLEFT", area, "BOTTOMLEFT", 0, y(stats.ref - stats.sd))
      band:SetPoint("TOPRIGHT", area, "BOTTOMRIGHT", 0, math.max(y(stats.ref + stats.sd), y(stats.ref - stats.sd) + 1))
      band:Show()
      refLine:SetStartPoint("BOTTOMLEFT", area, 0, y(stats.ref))
      refLine:SetEndPoint("BOTTOMLEFT", area, plotW, y(stats.ref))
      refLine:Show()
    end
    for kind, offset in pairs({ min = 1, market = 2 }) do
      local n = 0
      for i = 1, #points, 4 do
        n = n + 1
        local px, py = x(points[i]), y(points[i + offset])
        element(kind, n, true):SetPoint("CENTER", area, "BOTTOMLEFT", px, py)
        if i > 1 then
          local line = element(kind, n - 1)
          line:SetStartPoint("BOTTOMLEFT", area, x(points[i - 4]), y(points[i - 4 + offset]))
          line:SetEndPoint("BOTTOMLEFT", area, px, py)
        end
      end
    end
  end
end

local function createChart(f)
  local p, page = popup(f, "GoldalionChartFrame", 350)
  local info = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  info:SetPoint("TOPLEFT")
  info:SetWidth(CHART_W)
  info:SetJustifyH("LEFT")
  info:SetSpacing(2)

  local plotW = CHART_W - AXIS_W
  local area = CreateFrame("Frame", nil, page)
  area:SetSize(plotW, CHART_H)
  area:SetPoint("BOTTOMLEFT", AXIS_W, 16)
  local draw = newPlot(area, plotW, CHART_H)

  -- note — дополнительная строка над легендой (у колод Ярмарки — цена из карт).
  function ns.showChart(key, link, note)
    local points, today = ns.history()[key] or {}, ns.today()
    local stats = ns.stats(points, today, ns.opts.windowDays)
    p:SetTitle(link:match("%[(.-)%]") or "")

    local lines, last = {}, #points - 3
    if last >= 1 and points[last] == today then
      local now = points[last + 2]
      lines[#lines + 1] = ("Сегодня: мин %s, рыночная %s, штук %d"):format(
        ns.money(points[last + 1]), ns.money(now), points[last + 3])
      if stats then
        local dev = ("Отклонение рыночной: %s"):format(percent(now / stats.ref - 1))
        if stats.sd > 0 then dev = dev .. (" (%+.1f сигмы)"):format((now - stats.ref) / stats.sd) end
        lines[#lines + 1] = dev
      end
    else
      lines[#lines + 1] = "Сегодня скана с этим предметом не было."
    end
    if stats then
      lines[#lines + 1] = ("За %d дн. (с ценой %d): обычная %s, медиана %s, мин %s, сигма %s (%.0f%%)"):format(
        ns.opts.windowDays, stats.days, ns.money(stats.ref), ns.money(stats.median), ns.money(stats.min),
        ns.money(stats.sd), stats.sd / stats.mean * 100)
      local reason = ns.rejectReason(stats, ns.opts)
      if reason then lines[#lines + 1] = "|cffff6060Не для перепродажи: " .. reason .. "|r" end
    else
      lines[#lines + 1] = "Прошлых дней в истории нет."
    end
    lines[#lines + 1] = note
    lines[#lines + 1] = "|cffffd100— рыночная|r  |cff999999— минимум|r  |cffffffff— обычная ± сигма|r"
    info:SetText(table.concat(lines, "\n"))

    draw(points, stats, today)
    p.otherPopup:Hide()
    p:Show()
  end
  return p
end

---------------------------------------------------------------- подсказка предмета

-- Маленький график в подсказке: по одному на основную подсказку и на подсказку ссылки из чата.
-- Сравнительные подсказки (надетый предмет) без графика.
local TIP_PLOT_W, TIP_PLOT_H = 190, 70
local tipCharts = {}
local function addChart(tooltip, points, stats)
  if not (GameTooltip_InsertFrame and (tooltip == GameTooltip or tooltip == ItemRefTooltip)) then return end
  local chart = tipCharts[tooltip]
  if not chart then
    local box = CreateFrame("Frame", nil, tooltip)
    box:SetSize(AXIS_W + TIP_PLOT_W, TIP_PLOT_H + 24) -- снизу даты, сверху половина верхней подписи
    local area = CreateFrame("Frame", nil, box)
    area:SetSize(TIP_PLOT_W, TIP_PLOT_H)
    area:SetPoint("BOTTOMLEFT", AXIS_W, 16)
    chart = { box = box, draw = newPlot(area, TIP_PLOT_W, TIP_PLOT_H) }
    tipCharts[tooltip] = chart
  end
  chart.draw(points, stats, ns.today())
  -- Резервирует пустые строки под фрейм; при очистке подсказки Blizzard сам его прячет.
  GameTooltip_InsertFrame(tooltip, chart.box)
end

-- Строки истории и последнего выкупа и график в подсказке любого предмета: в сумках, на аукционе, в чате.
local function addHistoryLine(tooltip)
  if not (ns.db and TooltipUtil) then return end
  local _, link = TooltipUtil.GetDisplayedItem(tooltip)
  local key = link and ns.keyOf(link)
  if not key then return end
  local points = ns.history()[key]
  local stats = points and ns.stats(points, ns.today(), ns.opts.windowDays)
  if stats then
    local market = ns.market() == "Neutral" and "нейтр., " or ""
    tooltip:AddDoubleLine(("Goldalion, %s%d дн."):format(market, stats.days),
      ("обычная %s, мин %s"):format(ns.money(stats.ref), ns.money(stats.min)), 1, 0.82, 0, 1, 1, 1)
  end
  local bought = ns.db.bought[key]
  if bought then
    tooltip:AddDoubleLine(("Выкуп %s назад"):format(ns.ago(time() - bought.time)),
      ("%s за шт., %d шт."):format(ns.money(bought.price), bought.count), 1, 0.82, 0, 1, 1, 1)
  end
  if stats then addChart(tooltip, points, stats) end
end

if TooltipDataProcessor then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, addHistoryLine)
end

---------------------------------------------------------------- окно

function ns.initUI()
  local width = FIRST_CELL_X + 60 -- отступы и полоса прокрутки
  for _, column in ipairs(COLUMNS) do width = width + column[2] + CELL_GAP end

  local f = CreateFrame("Frame", "GoldalionFrame", UIParent, "ButtonFrameTemplate")
  ButtonFrameTemplate_HidePortrait(f)
  ButtonFrameTemplate_HideButtonBar(f)
  f:SetTitle("Goldalion")
  f:SetSize(width, 460)
  f:SetPoint("CENTER")
  f:SetToplevel(true)
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:Hide()
  tinsert(UISpecialFrames, "GoldalionFrame") -- закрытие по Esc

  f.Inset:ClearAllPoints()
  f.Inset:SetPoint("TOPLEFT", 4, -76)
  f.Inset:SetPoint("BOTTOMRIGHT", -6, 6)

  local scanButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  scanButton:SetSize(120, 22)
  scanButton:SetPoint("TOPLEFT", 12, -28)
  scanButton:SetText("Сканировать")
  scanButton:SetScript("OnClick", function() ns.startScan() end)

  local settingsButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  settingsButton:SetSize(100, 22)
  settingsButton:SetPoint("TOPRIGHT", -12, -28)
  settingsButton:SetText("Настройки")
  local settings, chart = createSettings(f), createChart(f)
  chart.otherPopup = settings
  settingsButton:SetScript("OnClick", function()
    chart:Hide()
    settings:SetShown(not settings:IsShown())
  end)

  local directionButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  directionButton:SetSize(130, 22)
  directionButton:SetPoint("RIGHT", settingsButton, "LEFT", -6, 0)
  directionButton:SetScript("OnClick", function()
    ns.db.arbReverse = not ns.db.arbReverse
    ns.refresh(true)
  end)

  local status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  status:SetPoint("LEFT", scanButton, "RIGHT", 10, 0)
  status:SetJustifyH("LEFT")
  status:SetWordWrap(false)

  local scrollBox = CreateFrame("Frame", nil, f, "WowScrollBoxList")
  scrollBox:SetPoint("TOPLEFT", f.Inset, "TOPLEFT", 4, -4)
  scrollBox:SetPoint("BOTTOMRIGHT", f.Inset, "BOTTOMRIGHT", -22, 4)
  local scrollBar = CreateFrame("EventFrame", nil, f, "MinimalScrollBar")
  scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 6, 0)
  scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 6, 0)
  local view = CreateScrollBoxListLinearView()
  view:SetElementExtent(ROW_HEIGHT)
  view:SetElementInitializer("Button", initRow)
  ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)

  local header = CreateFrame("Frame", nil, f)
  header:SetHeight(18)
  header:SetPoint("BOTTOMLEFT", scrollBox, "TOPLEFT", 0, 6)
  header:SetPoint("BOTTOMRIGHT", scrollBox, "TOPRIGHT", 0, 6)
  local arrow = header:CreateTexture(nil, "OVERLAY")
  arrow:SetAtlas("auctionhouse-ui-sortarrow", true)
  local headerTexts = {}

  local function showArrow()
    arrow:SetShown(tab ~= FAIR_TAB) -- «Ярмарка» не сортируется: карты стоят под своей колодой
    local text = headerTexts[sortKey]
    arrow:ClearAllPoints()
    if text:GetJustifyH() == "RIGHT" then
      arrow:SetPoint("RIGHT", text, "LEFT", -3, 0)
    else
      arrow:SetPoint("LEFT", text, "RIGHT", 3, 0)
    end
    if sortDesc then arrow:SetTexCoord(0, 1, 0, 1) else arrow:SetTexCoord(0, 1, 1, 0) end
  end

  function ns.sortBy(key)
    if tab == FAIR_TAB then return end
    if key == sortKey then
      sortDesc = not sortDesc
    else
      sortKey, sortDesc = key, not ASCENDING[key]
    end
    showArrow()
    ns.refresh(true)
  end

  local x = FIRST_CELL_X
  for _, column in ipairs(COLUMNS) do
    local key, align = column[1], column[3]
    local button = CreateFrame("Button", nil, header)
    button:SetSize(column[2], 18)
    button:SetPoint("LEFT", x, 0)
    local text = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    text:SetPoint(align) -- без ширины: стрелка прижимается к самому тексту
    text:SetJustifyH(align)
    text:SetText(column[4])
    button:SetScript("OnClick", function() ns.sortBy(key) end)
    headerTexts[key] = text
    x = x + column[2] + CELL_GAP
  end
  showArrow()

  local empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  empty:SetPoint("CENTER", f.Inset)
  empty:SetWidth(width - 80)

  function ns.refresh(dealsChanged)
    if not f:IsShown() then return end
    status:SetText(ns.status or idleStatus())
    scanButton:SetEnabled(ns.auctionOpen == true and ns.scanning == nil)
    if dealsChanged then
      local deals = currentDeals()
      if tab ~= FAIR_TAB then sortDeals(deals) end
      scrollBox:SetDataProvider(CreateDataProvider(deals))
      empty:SetShown(#deals == 0)
      if tab == ARB_TAB then
        local buy, sell = ns.arbMarkets(ns.db.arbReverse)
        directionButton:SetText(marketName(buy) .. " → " .. marketName(sell))
        empty:SetText("Лотов, которые выгодно перепродать, нет. Список считается при скане аукциона покупки.")
      elseif tab == FAIR_TAB then
        empty:SetText("Карт и колод Ярмарки Новолуния в истории этого аукциона нет: отсканируй его.")
      else
        empty:SetText(("Предметов дешевле обычной цены нет. Нужна история минимум за %d дн.: сканируй раз в день.")
          :format(ns.opts.minDays))
      end
    end
  end

  for id, title in ipairs(TABS) do
    local button = CreateFrame("Button", "GoldalionFrameTab" .. id, f, "PanelTabButtonTemplate", id)
    button:SetText(title)
    button:SetScript("OnClick", function() ns.selectTab(id) end)
    if id == 1 then
      button:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 11, 2)
    else
      button:SetPoint("LEFT", "GoldalionFrameTab" .. (id - 1), "RIGHT", 3, 0)
    end
  end
  PanelTemplates_SetNumTabs(f, #TABS)

  function ns.selectTab(id)
    tab, ns.db.tab = id, id
    PanelTemplates_SetTab(f, id)
    directionButton:SetShown(id == ARB_TAB)
    status:SetPoint("RIGHT", id == ARB_TAB and directionButton or settingsButton, "LEFT", -10, 0)
    for _, column in ipairs(COLUMNS) do headerTexts[column[1]]:SetText(column[3 + id]) end
    showArrow()
    ns.refresh(true)
  end
  ns.selectTab(ns.db.tab or 1)

  function ns.toggleUI(show)
    if show == nil then show = not f:IsShown() end
    f:SetShown(show)
  end

  f:SetScript("OnShow", function() ns.refresh(true) end)
end
