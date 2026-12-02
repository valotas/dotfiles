-- Compiles and runs a lightweight native pointer watcher for a bar item.
-- Needed when bar.topmost = "off": macOS's MenuBarAgent sits above the bar
-- at layer 25 and clips YBar's NSTrackingArea hover events.
local M = {}

local here = debug.getinfo(1, "S").source:match("@?(.*/)") or "./"
local src = here .. "hover_watch.m"
local cache_root = os.getenv("HOME") .. "/.cache/ybar"
local bin = cache_root .. "/bin/hover_watch"

local function quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function find_ybar_cli()
  local home = os.getenv("HOME") or ""
  local candidates = {
    home .. "/Applications/YBar.app/Contents/MacOS/ybar",
    "/opt/homebrew/bin/ybar",
    "/usr/local/bin/ybar",
  }
  for _, path in ipairs(candidates) do
    if os.execute("test -x " .. quote(path)) == true then
      return path
    end
  end
  return "ybar"
end

local function ensure_binary()
  os.execute("mkdir -p " .. quote(cache_root .. "/bin"))
  local fresh = os.execute(string.format(
    "test -x %s -a %s -nt %s",
    quote(bin), quote(bin), quote(src)
  )) == true
  if fresh then
    return true
  end
  return os.execute(string.format(
    "/usr/bin/clang -fobjc-arc -framework AppKit -framework CoreGraphics -O2 -o %s %s",
    quote(bin), quote(src)
  )) == true
end

function M.start(item_name, enter_event, exit_event)
  if not ensure_binary() then
    return false
  end
  local cli = find_ybar_cli()
  local safe = tostring(item_name):gsub("[^%w._-]", "_")
  local pidfile = cache_root .. "/hover_watch." .. safe .. ".pid"
  -- Detach with closed stdio so sbar.exec returns immediately without holding
  -- open pipes, and pass $PPID (the YBar daemon PID) so the watcher exits if
  -- YBar exits.
  local cmd = string.format(
    "nohup %s %s %s %s %s %s \"$PPID\" </dev/null >/dev/null 2>&1 &",
    quote(bin), quote(cli), quote(item_name), quote(enter_event), quote(exit_event), quote(pidfile)
  )
  sbar.exec(cmd)
  return true
end

return M
