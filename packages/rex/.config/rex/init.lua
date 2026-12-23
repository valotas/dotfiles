-- Rex config, migrated from packages/herdr/.config/herdr/config.toml.
-- Prefix is Ctrl-a (tmux-style): `prefix+x` in Herdr is the sequence `ctrl+a>x` here.
-- Sessions (Rex's name for Herdr workspaces) live in Rex's own state, not here.
-- Reload with: rex config reload

local prefix = "ctrl+a"

-- Press the prefix twice to send a literal ctrl+a to the program in the pane.
rex.bind(prefix .. ">ctrl+a", "pane.send_key", { key = "ctrl+a" })

-- Sessions (herdr: workspaces)
rex.bind(prefix .. ">s", "session.switch")            -- workspace_picker
rex.bind("shift+up", "session.previous")              -- previous_workspace
rex.bind("shift+down", "session.next")                -- next_workspace

-- Tabs
rex.bind(prefix .. ">c", "client.tab.new")            -- new_tab
rex.bind(prefix .. ">p", "client.tab.previous")       -- previous_tab
rex.bind("shift+left", "client.tab.previous")
rex.bind(prefix .. ">n", "client.tab.next")           -- next_tab
rex.bind("shift+right", "client.tab.next")

-- Panes
rex.bind(prefix .. ">v", "pane.split", { direction = "right" })      -- split_vertical
rex.bind(prefix .. ">-", "pane.split", { direction = "down" })       -- split_horizontal
rex.bind(prefix .. ">[", "pane.copy_mode.enter")                     -- copy_mode

for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  rex.bind(prefix .. ">" .. key, "pane.focus", { direction = dir })  -- focus_pane_*
  rex.bind("ctrl+alt+" .. key, "pane.focus", { direction = dir })
end

for _, dir in ipairs({ "up", "down", "left", "right" }) do
  rex.bind("ctrl+alt+" .. dir, "pane.resize", { direction = dir })   -- resize_pane_*
end

-- Settings (herdr: settings = prefix+comma)
rex.bind(prefix .. ">,", "client.settings")

-- Popups (herdr: [[keys.command]] type = "popup", 80% x 80%).
-- Floating pane in the focused pane's directory; closes when the program exits.
local function popup(name, title, command, key)
  rex.action{
    name  = name,
    title = title,
    run   = function(ctx)
      local term = "com.superlogical.terminal"
      local cwd = rex.block.call(term, "pwd", {}).pwd
      if cwd == nil or cwd == "" then
        local proc = rex.block.call(term, "process", {})
        cwd = proc.foreground and proc.foreground.cwd or nil
      end
      local _, err = rex.session.new_layer{
        bounds = { 0.1, 0.1, 0.8, 0.8 },
        focus  = true,
        layout = rex.layout.block{
          flavor  = term .. ".shell",
          options = { command = { command }, cwd = cwd },
        },
      }
      if err ~= nil then error(err, 0) end
    end,
  }
  rex.bind(key, name)
end

popup("lazygit", "Run lazygit", "lazygit", prefix .. ">shift+l")
popup("serie", "Run serie", "serie", prefix .. ">shift+s")

-- Not migrated (no Rex counterpart, or set in the Rex app instead):
--   detach (prefix+d)  Rex sessions always persist; just close the window.
--   [ui], [theme], [advanced], [experimental], [terminal]: see Rex Settings
--     (theme, mouse/copy-on-select, scrollback, notifications, kitty graphics).
