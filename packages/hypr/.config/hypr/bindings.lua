-- Keep only your personal keybinding overrides here. Add new bindings or
-- unbind defaults before replacing them.

-- See current bindings and descriptions:
--   omarchy menu keybindings --print

-- To disable every Omarchy default binding, set this in
-- ~/.config/hypr/hyprland.lua before require("default.hypr.omarchy"), then add
-- only the bindings you want below:
--   omarchy_default_bindings = false

-- To disable all preinstalled app/webapp bindings, set:
--   omarchy_preinstalled_bindings = false

-- Add a new binding.
-- o.bind("SUPER + SHIFT + R", "SSH", "alacritty -e ssh your-server")

-- Change an existing binding by unbinding it first, then binding the key again.
-- This example changes SUPER+SPACE from the launcher to the Omarchy root menu.
-- hl.unbind("SUPER + SPACE")
-- o.bind("SUPER + SPACE", "Omarchy menu", "omarchy-menu toggle root")

-- Disable a default binding without replacing it.
-- hl.unbind("SUPER + SHIFT + B")

-- Logitech MX Keys examples:
-- o.bind("SUPER + SHIFT + S", nil, "omarchy-capture-screenshot")
-- o.bind("SUPER + H", nil, "voxtype record toggle")
-- o.bind("SUPER + PERIOD", nil, "omarchy-shell shell toggle omarchy.emojis")

-- Universal clipboard by physical key code. Omarchy's defaults name the keys
-- ("C", "V"...), which fails with "send_key_state: key not found" while the
-- Greek layout is active. code:38 = A, 53 = X, 54 = C, 55 = V.
local function send_once(mods, key)
  hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "down" }))
  hl.timer(function()
    hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "up" }))
  end, { timeout = 50, type = "oneshot" })
end

local function clipboard_shortcut(key, terminal_aware)
  return function()
    local mods = "CTRL"
    local window = terminal_aware and hl.get_active_window()
    for _, tag in ipairs(window and window.tags or {}) do
      if tag:gsub("%*$", "") == "terminal" then
        mods = "CTRL SHIFT"
      end
    end
    send_once(mods, key)
  end
end

for _, keys in ipairs({ "SUPER + A", "SUPER + C", "SUPER + V", "SUPER + X" }) do
  hl.unbind(keys)
end

o.universal_paste = clipboard_shortcut("code:55", true)
o.bind("SUPER + A", "Select all", clipboard_shortcut("code:38"))
o.bind("SUPER + C", "Universal copy", clipboard_shortcut("code:54", true))
o.bind("SUPER + V", "Universal paste", o.universal_paste)
o.bind("SUPER + X", "Universal cut", clipboard_shortcut("code:53"))

-- Notes web app (focuses the window if it's already open).
-- Not ALT + SHIFT + N: Left Alt + Left Shift switches the keyboard layout.
o.bind("SUPER + ALT + N", "Notes", {
  launch = "/opt/brave-bin/brave --profile-directory=Default --app-id=dimidkombjldiegbpedeehphoaidemdb",
  focus = "brave-dimidkombjldiegbpedeehphoaidemdb-Default",
})

-- Notes web app takes over Obsidian's shortcut.
o.rebind("SUPER + SHIFT + O", "Notes", {
  launch = "/opt/brave-bin/brave --profile-directory=Default --app-id=dimidkombjldiegbpedeehphoaidemdb",
  focus = "brave-dimidkombjldiegbpedeehphoaidemdb-Default",
})
