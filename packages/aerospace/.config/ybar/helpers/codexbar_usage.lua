-- Read CodexBar's JSON in-process. The slow part is the fetch, not this parse.

local here = debug.getinfo(1, "S").source:match("@?(.*/)") or "./"
local json = dofile(here .. "../../sketchybar/helpers/json.lua")

local function present(value)
  return type(value) == "table" and value ~= json.null
end

local function decode(raw)
  if type(raw) ~= "string" or raw:match("^%s*$") then
    return nil
  end
  local ok, data = pcall(json.parse, raw)
  if not ok or not present(data) then
    return nil
  end
  local payload = data[1]
  if payload == nil then
    payload = (data.usage or data.provider) and data or nil
  end
  if not present(payload) then
    return nil
  end
  if present(payload.error) then
    return nil
  end
  return payload
end

local function parse_utc(iso)
  if type(iso) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, s = iso:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then
    return nil
  end
  local as_local = os.time({
    year = tonumber(y),
    month = tonumber(mo),
    day = tonumber(d),
    hour = tonumber(h),
    min = tonumber(mi),
    sec = tonumber(s),
  })
  if not as_local then
    return nil
  end
  local z = os.date("%z", as_local)
  local sign = z:sub(1, 1) == "-" and -1 or 1
  local offset = sign * ((tonumber(z:sub(2, 3)) or 0) * 3600 + (tonumber(z:sub(4, 5)) or 0) * 60)
  return as_local + offset
end

local function noon(epoch)
  local t = os.date("*t", epoch)
  return os.time({ year = t.year, month = t.month, day = t.day, hour = 12 })
end

-- Compact is 2d / 6h / 40m / now. The sentence is what the popup shows.
local function countdown_from(moment)
  if not moment then
    return "", ""
  end
  local secs = os.difftime(moment, os.time())
  local clock = os.date("%a %H:%M", moment)
  local weekday, hm = clock:match("^(%S+)%s+(.+)$")
  if secs <= 90 then
    return "now", "Resets now"
  end
  if secs < 86400 then
    if secs >= 3600 then
      local n = math.max(1, math.floor(secs / 3600 + 0.5))
      local unit = n == 1 and "hour" or "hours"
      local sentence = string.format("In %d %s", n, unit)
      if hm then
        sentence = sentence .. " · " .. hm
      end
      return n .. "h", sentence
    end
    local n = math.max(1, math.floor(secs / 60 + 0.5))
    local sentence = string.format("In %d min", n)
    if hm then
      sentence = sentence .. " · " .. hm
    end
    return n .. "m", sentence
  end
  local day_delta = math.floor(os.difftime(noon(moment), noon(os.time())) / 86400 + 0.5)
  if day_delta <= 1 then
    if hm then
      return "1d", "Tomorrow at " .. hm
    end
    return "1d", "Tomorrow"
  end
  if weekday and hm then
    return day_delta .. "d", string.format("In %d days · %s %s", day_delta, weekday, hm)
  end
  return day_delta .. "d", string.format("In %d days", day_delta)
end

local function countdown(iso)
  return countdown_from(parse_utc(iso))
end

local function pct(window)
  if not present(window) or type(window.usedPercent) ~= "number" then
    return nil
  end
  return math.floor(window.usedPercent + 0.5)
end

local function plain(text)
  return tostring(text):gsub("[\t\n]", " ")
end

local function money(amount, symbol)
  local rounded = math.floor(amount + 0.5)
  if math.abs(amount - rounded) < 0.001 then
    return string.format("%s%d", symbol, rounded)
  end
  return string.format("%s%.2f", symbol, amount)
end

local function currency(code)
  if code == nil or code == "USD" then
    return "$"
  end
  return tostring(code) .. " "
end

-- The bar is how much of the window has been consumed.
local function used_row(title, used, suffix)
  local value = used .. "%"
  if suffix and suffix ~= "" then
    value = value .. " · " .. suffix
  end
  return {
    title = title,
    used = math.min(100, used),
    fill = math.min(100, math.max(0, used)),
    value = value,
  }
end

local function pace_view(pace)
  if not present(pace) then
    return "", "muted"
  end
  local primary = present(pace.primary) and pace.primary or pace
  if not present(primary) or type(primary.deltaPercent) ~= "number" then
    return "", "muted"
  end
  local n = math.floor(math.abs(primary.deltaPercent) + 0.5)
  local stage = primary.stage
  if n == 0 or stage == "onpace" or stage == "on_pace" or stage == "even" then
    return "On pace", "good"
  end
  if primary.deltaPercent < 0 or stage == "behind" then
    local line = n .. "% in reserve"
    if primary.willLastToReset == true then
      line = line .. " · lasts until reset"
    end
    return line, "good"
  end
  local tone = primary.willLastToReset == false and "bad" or "warn"
  return n .. "% ahead of pace", tone
end

-- One rate window, drawn like the Cursor plan: percent, reset, pace.
local infer_reset_epoch
local derived_pace

local function window_stat(title, window, pace)
  if not present(window) then
    return nil
  end
  local used = pct(window)
  if not used then
    return nil
  end
  local moment = parse_utc(window.resetsAt) or infer_reset_epoch(window.resetDescription, window.windowMinutes)
  local compact, sentence = countdown_from(moment)
  if sentence == "" then
    local desc = window.resetDescription
    if type(desc) == "string" and desc ~= "" then
      sentence = plain(desc)
    end
  end
  local pace_line, pace_tone = pace_view(pace)
  if pace_line == "" then
    pace_line, pace_tone = pace_view(derived_pace(window))
  end
  return {
    title = plain(title),
    used = used,
    fill = math.min(100, math.max(0, used)),
    value = used .. "%",
    sentence = sentence,
    compact = compact,
    pace = pace_line,
    pace_tone = pace_tone,
  }
end

local function pace_of(pace, key)
  if not present(pace) or not present(pace[key]) then
    return nil
  end
  return { primary = pace[key] }
end

local MONTHS = {
  jan = 1,
  feb = 2,
  mar = 3,
  apr = 4,
  may = 5,
  jun = 6,
  jul = 7,
  aug = 8,
  sep = 9,
  oct = 10,
  nov = 11,
  dec = 12,
}

-- Claude's CLI reset line is "Resets 11:30am (Europe/Zurich) · 4h 32m of 5h".
-- The progress suffix keeps the date parser from filling resetsAt, so the
-- JSON has no pace block. The clock before the dot is the real reset.
local function reset_clock_text(text)
  if type(text) ~= "string" then
    return nil
  end
  local raw = text:match("^(.-)%s*·") or text
  raw = raw:lower()
  raw = raw:gsub("^resets?:?%s*", "")
  raw = raw:gsub("%b()", " ")
  raw = raw:gsub("%s+at%s+", " ")
  raw = raw:gsub(",", " ")
  raw = raw:gsub("(%d)%.(%d%d)", "%1:%2")
  raw = raw:gsub("%s*([ap]m)", "%1")
  raw = raw:gsub("%s+", " ")
  raw = raw:gsub("^%s+", ""):gsub("%s+$", "")
  if raw == "" then
    return nil
  end
  return raw
end

local function hour24(hour, ap)
  hour = tonumber(hour)
  if not hour then
    return nil
  end
  if ap == "am" then
    if hour == 12 then
      hour = 0
    end
  elseif ap == "pm" then
    if hour < 12 then
      hour = hour + 12
    end
  end
  if hour < 0 or hour > 23 then
    return nil
  end
  return hour
end

local function minute_of(value)
  local minute = tonumber(value)
  if not minute or minute < 0 or minute > 59 then
    return nil
  end
  return minute
end

local function parse_clock(raw)
  local function dated(month, day, hour, minute)
    month = MONTHS[month]
    day = tonumber(day)
    if not month or not day or day < 1 or day > 31 or not hour or not minute then
      return nil
    end
    return { month = month, day = day, hour = hour, min = minute }
  end

  local mon, day, h, mi, ap = raw:match("^(%a%a%a)%a* (%d+) (%d+):(%d+)([ap]m)$")
  if mon then
    return dated(mon, day, hour24(h, ap), minute_of(mi))
  end
  mon, day, h, ap = raw:match("^(%a%a%a)%a* (%d+) (%d+)([ap]m)$")
  if mon then
    return dated(mon, day, hour24(h, ap), 0)
  end
  mon, day, h, mi = raw:match("^(%a%a%a)%a* (%d+) (%d+):(%d+)$")
  if mon then
    return dated(mon, day, hour24(h), minute_of(mi))
  end

  h, mi, ap = raw:match("^(%d+):(%d+)([ap]m)$")
  if h then
    local hour = hour24(h, ap)
    local minute = minute_of(mi)
    if hour and minute then
      return { hour = hour, min = minute }
    end
  end
  h, ap = raw:match("^(%d+)([ap]m)$")
  if h then
    local hour = hour24(h, ap)
    if hour then
      return { hour = hour, min = 0 }
    end
  end
  h, mi = raw:match("^(%d+):(%d+)$")
  if h then
    local hour = hour24(h)
    local minute = minute_of(mi)
    if hour and minute then
      return { hour = hour, min = minute }
    end
  end
  return nil
end

local function local_stamp(year, month, day, hour, minute)
  local stamp = os.time({
    year = year,
    month = month,
    day = day,
    hour = hour,
    min = minute,
    sec = 0,
  })
  if not stamp then
    return nil
  end
  local back = os.date("*t", stamp)
  if back.year ~= year or back.month ~= month or back.day ~= day or back.hour ~= hour or back.min ~= minute then
    return nil
  end
  return stamp
end

function infer_reset_epoch(text, window_minutes)
  if type(window_minutes) ~= "number" or window_minutes <= 0 then
    return nil
  end
  local raw = reset_clock_text(text)
  if not raw then
    return nil
  end
  local clock = parse_clock(raw)
  if not clock then
    return nil
  end
  local now = os.time()
  local today = os.date("*t", now)
  local horizon = window_minutes * 60
  local best
  local function consider(year, month, day)
    local stamp = local_stamp(year, month, day, clock.hour, clock.min)
    if not stamp then
      return
    end
    local left = os.difftime(stamp, now)
    if left > 0 and left <= horizon and (not best or stamp < best) then
      best = stamp
    end
  end
  if clock.month then
    for year = today.year - 1, today.year + 1 do
      consider(year, clock.month, clock.day)
    end
  else
    for offset = 0, 1 do
      local day = os.time({
        year = today.year,
        month = today.month,
        day = today.day + offset,
        hour = 12,
      })
      local when = os.date("*t", day)
      consider(when.year, when.month, when.day)
    end
  end
  return best
end

-- "4h 32m of 5h" is the elapsed share CodexBar already printed.
local function duration_minutes(spec)
  local total = 0
  local rest = spec:gsub("^%s+", ""):gsub("%s+$", "")
  if rest == "" then
    return nil
  end
  while rest ~= "" do
    local count, unit, tail = rest:match("^(%d+)%s*([dhm])%s*(.*)$")
    count = tonumber(count)
    if not count then
      return nil
    end
    if unit == "d" then
      total = total + count * 1440
    elseif unit == "h" then
      total = total + count * 60
    else
      total = total + count
    end
    rest = tail
  end
  if total <= 0 then
    return nil
  end
  return total
end

local function elapsed_share(text)
  if type(text) ~= "string" then
    return nil
  end
  local suffix = text:match("·%s*(.+)$")
  if not suffix then
    return nil
  end
  local left, right = suffix:lower():match("^(.-)%s+of%s+(.+)$")
  if not left then
    return nil
  end
  local elapsed = duration_minutes(left)
  local span = duration_minutes(right)
  if not elapsed or not span then
    return nil
  end
  local share = elapsed / span
  if share <= 0 then
    return nil
  end
  if share > 1 then
    share = 1
  end
  return share
end

local function pace_from_share(used, share)
  if not share or share <= 0 then
    return nil
  end
  local will_last = used <= 0 or used / share <= 100
  return {
    primary = {
      deltaPercent = used - share * 100,
      willLastToReset = will_last,
    },
  }
end

-- CodexBar ships no pace for Antigravity. Claude's usage JSON omits it too
-- when the reset line has no parseable instant. Expected use is the elapsed
-- share of the window; delta is used minus that.
function derived_pace(window)
  if not present(window) or type(window.usedPercent) ~= "number" then
    return nil
  end
  local used = window.usedPercent
  local minutes = window.windowMinutes
  local reset = parse_utc(window.resetsAt)
  if not reset then
    reset = infer_reset_epoch(window.resetDescription, minutes)
  end
  if type(minutes) == "number" and minutes > 0 and reset then
    local span = minutes * 60
    local left = os.difftime(reset, os.time())
    if left > 0 and left <= span then
      return pace_from_share(used, (span - left) / span)
    end
  end
  return pace_from_share(used, elapsed_share(window.resetDescription))
end

local function lower_text(value)
  if type(value) ~= "string" then
    return ""
  end
  return value:lower()
end

-- Hydrogen and Neon draw from these shared pools. A model-specific bucket
-- such as Argon has a longer id (gemini-argon-wtu-weekly) and stays hidden.
local SHARED_GEMINI = {
  ["gemini-5h"] = "session",
  ["gemini-5hr"] = "session",
  ["gemini-5-hour"] = "session",
  ["gemini-session"] = "session",
  ["gemini-weekly"] = "weekly",
  ["gemini-week"] = "weekly",
}

local function shared_gemini_kind(extra, window)
  local id = lower_text(extra.id)
  if id ~= "" then
    local slug = id:match("(gemini[-%w]*)$")
    return slug and SHARED_GEMINI[slug] or nil
  end
  local title = lower_text(extra.title)
  if title == "" or not title:find("gemini", 1, true) then
    return nil
  end
  if title:find("weekly", 1, true) then
    return "weekly"
  end
  if title:find("5-hour", 1, true) or title:find("5h", 1, true) or title:find("session", 1, true) then
    return "session"
  end
  local minutes = present(window) and window.windowMinutes or nil
  if minutes == 300 or minutes == 360 then
    return "session"
  end
  if type(minutes) == "number" and minutes >= 10080 then
    return "weekly"
  end
  return nil
end

local function usage_known(extra, window)
  if extra.usageKnown == false then
    return false
  end
  return not (present(window) and window.usageKnown == false)
end

local function remember_window(found, kind, stat)
  for _, item in ipairs(found) do
    if item.kind == kind and item.stat.used == stat.used and item.stat.sentence == stat.sentence then
      return
    end
  end
  found[#found + 1] = { kind = kind, stat = stat }
end

local function gemini_plan(usage)
  local identity = present(usage.identity) and usage.identity or {}
  local plan = identity.loginMethod or usage.loginMethod
  if type(plan) ~= "string" or plan == "" then
    return "Gemini"
  end
  return plain(plan)
end

local function gemini_view(payload)
  local usage = payload.usage
  if not present(usage) then
    return nil
  end

  local found = {}
  if present(usage.extraRateWindows) then
    for _, extra in ipairs(usage.extraRateWindows) do
      if present(extra) then
        local window = present(extra.window) and extra.window or extra
        local kind = usage_known(extra, window) and shared_gemini_kind(extra, window) or nil
        if kind then
          local title = kind == "session" and "5-hour" or "Weekly"
          local stat = window_stat(title, window, derived_pace(window))
          if stat then
            remember_window(found, kind, stat)
          end
        end
      end
    end
  end

  if #found == 0 then
    local labels = present(payload.rateWindowLabels) and payload.rateWindowLabels or {}
    local lanes = {
      { labels.primary, usage.primary },
      { labels.secondary, usage.secondary },
      { labels.tertiary, usage.tertiary },
    }
    for _, lane in ipairs(lanes) do
      local label = lane[1]
      local window = lane[2]
      if type(label) == "string" and present(window) then
        local kind = shared_gemini_kind({ title = label }, window)
        if kind then
          local title = kind == "session" and "5-hour" or "Weekly"
          local stat = window_stat(title, window, derived_pace(window))
          if stat then
            remember_window(found, kind, stat)
          end
        end
      end
    end
  end

  if #found == 0 then
    return nil
  end

  local rank = { session = 1, weekly = 2 }
  table.sort(found, function(a, b)
    local ra = rank[a.kind] or 9
    local rb = rank[b.kind] or 9
    if ra ~= rb then
      return ra < rb
    end
    return a.stat.used > b.stat.used
  end)

  local windows = {}
  for _, item in ipairs(found) do
    windows[#windows + 1] = item.stat
  end
  return {
    plan = gemini_plan(usage),
    windows = windows,
  }
end

local function claude_view(payload)
  local usage = payload.usage
  if not present(usage) then
    return nil
  end
  local labels = present(payload.rateWindowLabels) and payload.rateWindowLabels or {}
  local identity = present(usage.identity) and usage.identity or {}
  local plan = identity.loginMethod or usage.loginMethod or "Claude"
  local pace = payload.pace
  local session = window_stat(labels.primary or "Session", usage.primary, pace_of(pace, "primary"))
  local weekly = window_stat(labels.secondary or "Weekly", usage.secondary, pace_of(pace, "secondary"))
  if not session and not weekly then
    return nil
  end
  return {
    plan = plain(plan),
    session = session,
    weekly = weekly,
  }
end

local function cursor_view(payload)
  local usage = payload.usage
  if not present(usage) then
    return nil
  end
  local labels = present(payload.rateWindowLabels) and payload.rateWindowLabels or {}
  local identity = present(usage.identity) and usage.identity or {}
  local plan = identity.loginMethod or usage.loginMethod or "Cursor"
  local primary = present(usage.primary) and usage.primary or {}
  local compact, sentence = countdown(primary.resetsAt)
  if sentence == "" then
    local desc = primary.resetDescription
    if type(desc) == "string" and desc ~= "" then
      sentence = plain(desc)
    end
  end

  local windows = {
    { labels.secondary or "Cursor", usage.secondary },
    { labels.tertiary or "Third Party", usage.tertiary },
  }
  if present(usage.extraRateWindows) then
    for _, extra in ipairs(usage.extraRateWindows) do
      if present(extra) then
        local window = present(extra.window) and extra.window or extra
        windows[#windows + 1] = { extra.title or "Extra", window }
      end
    end
  end

  local rows = {}
  for _, pair in ipairs(windows) do
    local used = pct(pair[2])
    if used then
      local window = present(pair[2]) and pair[2] or {}
      local row_compact = countdown(window.resetsAt)
      local suffix = ""
      if row_compact ~= "" and row_compact ~= compact then
        suffix = row_compact
      end
      rows[#rows + 1] = used_row(plain(pair[1]), used, suffix)
    end
  end

  local cost = usage.providerCost
  if present(cost) and type(cost.used) == "number" and type(cost.limit) == "number" and cost.limit > 0 then
    local symbol = currency(cost.currencyCode)
    local ratio = math.floor(cost.used / cost.limit * 100 + 0.5)
    local shown = math.min(100, math.max(0, ratio))
    rows[#rows + 1] = {
      title = "On-demand",
      used = shown,
      fill = shown,
      value = money(cost.used, symbol) .. " / " .. money(cost.limit, symbol),
    }
  end

  local pace, pace_tone = pace_view(payload.pace)
  if pace == "" then
    pace, pace_tone = pace_view(derived_pace(primary))
  end
  return {
    plan = plain(plan),
    used = pct(primary),
    sentence = sentence,
    compact = compact,
    pace = pace,
    pace_tone = pace_tone,
    rows = rows,
  }
end

local function tidy_money(text)
  if type(text) ~= "string" then
    return ""
  end
  return plain(text):gsub("%.00", "")
end

local function amount_of(text)
  if type(text) ~= "string" then
    return nil
  end
  return tonumber((text:gsub("[^%d.%-]", "")))
end

local function openrouter_view(payload)
  local usage = payload.usage
  if not present(usage) then
    return nil
  end
  local remaining, spent, total
  if present(usage.details) then
    for _, block in ipairs(usage.details) do
      if present(block) and block.title == "Credits" and present(block.rows) then
        for _, detail in ipairs(block.rows) do
          if present(detail) then
            if detail.label == "Remaining" then remaining = detail.value end
            if detail.label == "Used" then spent = detail.value end
            if detail.label == "Total added" then total = detail.value end
          end
        end
      end
    end
  end

  -- Credits are a balance: the bar and the figure are what is left.
  -- `used` only picks the warning color as that balance runs down.
  local spent_n = amount_of(spent)
  local total_n = amount_of(total)
  local remain_n = amount_of(remaining)
  if not remain_n and spent_n and total_n then
    remain_n = math.max(0, total_n - spent_n)
  end

  local value = tidy_money(remaining)
  if value == "" then
    local identity = present(usage.identity) and usage.identity or {}
    local balance = identity.loginMethod or usage.loginMethod or ""
    if type(balance) == "string" and balance:lower():sub(1, 8) == "balance:" then
      value = tidy_money(balance:sub(9))
    end
  end
  if value == "" then
    return nil
  end
  if not value:find("left", 1, true) then
    value = value .. " left"
  end

  local used, fill
  if remain_n and total_n and total_n > 0 then
    fill = math.max(0, math.min(100, math.floor(remain_n / total_n * 100 + 0.5)))
    used = math.min(100, 100 - fill)
  end

  return {
    title = "OpenRouter",
    used = used,
    fill = fill,
    value = value,
  }
end

-- The menu bar app writes this file. It is the snapshot the widget is
-- already showing. CodexBarCLI is a second fetcher and is not consulted.
local APP_CACHE_MAX_AGE = 3600

local function fresh_usage(entry)
  if not present(entry) or not present(entry.usage) then
    return nil
  end
  local updated = parse_utc(entry.usage.updatedAt)
  local age = updated and os.difftime(os.time(), updated) or nil
  if not age or age < 0 or age > APP_CACHE_MAX_AGE then
    return nil
  end
  return entry.usage
end

local function cursor_payload(usage)
  -- The cache keeps the three monthly lanes and drops the plan name.
  -- Primary is Total, secondary is the Cursor lane, tertiary is Third Party.
  local copy = {}
  for key, value in pairs(usage) do
    copy[key] = value
  end
  if not present(copy.identity) and (copy.loginMethod == nil or copy.loginMethod == "") then
    copy.loginMethod = "Total"
  end
  return {
    usage = copy,
    rateWindowLabels = { secondary = "Cursor", tertiary = "Third Party" },
  }
end

local function parse(raw)
  if type(raw) ~= "string" or raw:match("^%s*$") then
    return nil
  end
  local ok, data = pcall(json.parse, raw)
  if not ok or not present(data) or type(data.entries) ~= "table" then
    return nil
  end
  local usage = {}
  for _, entry in ipairs(data.entries) do
    if present(entry) and type(entry.provider) == "string" then
      local fresh = fresh_usage(entry)
      if fresh then
        usage[entry.provider] = fresh
      end
    end
  end
  local view = usage.cursor and cursor_view(cursor_payload(usage.cursor)) or nil
  local claude = usage.claude and claude_view({ usage = usage.claude }) or nil
  local gemini = usage.antigravity and gemini_view({ usage = usage.antigravity }) or nil
  if not view and not claude and not gemini then
    return nil
  end
  return {
    plan = view and view.plan or "",
    used = view and view.used or nil,
    sentence = view and view.sentence or "",
    compact = view and view.compact or "",
    pace = view and view.pace or "",
    pace_tone = view and view.pace_tone or "muted",
    rows = view and view.rows or {},
    claude = claude,
    gemini = gemini,
    -- The app cache stores rate windows only, not the OpenRouter balance.
    credits = nil,
  }
end

return parse
