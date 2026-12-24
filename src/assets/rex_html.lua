-- Installed by rex-html setup. Do not edit: setup replaces this file.
-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar
--
-- Adds one action to Rex: "HTML: Open beside this pane" (html_open).
-- It binds no key. To bind one, add a line such as this to init.lua:
--   rex.bind("cmd+shift+h", "html_open")

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

rex.action{
  name = "html_open",
  title = "HTML: Open beside this pane",
  description = "Show an HTML file as pictures in a split beside the focused pane.",
  category = "HTML",
  keywords = "html web page view preview rex-html",
  args = { path = "string?" },
  run = function(ctx, args)
    local path = args.path
    if path == nil then
      path = rex.ui.input{ title = "HTML file", placeholder = "~/reports/page.html", confirm = "Open" }
      if path == nil then return end
    end
    path = trim(path)
    if path == "" then return end
    if path:sub(1, 2) == "~/" then
      path = (os.getenv("HOME") or "~") .. path:sub(2)
    elseif path:sub(1, 1) ~= "/" then
      -- A relative path starts at the directory of the focused pane.
      local where = rex.exec.session({ "pwd" }, { block = ctx.block_id })
      if where ~= nil and where.ok then path = trim(where.output) .. "/" .. path end
    end
    local file = io.open(path, "r")
    if file == nil then error("rex-html: there is no file " .. path, 0) end
    file:close()
    -- The command runs through the login shell environment, so Rex finds
    -- rex-html on the same PATH as the shell does.
    local split, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "rex-html", "view", path } },
      },
    }
    if err ~= nil then error(err, 0) end
    return { block_id = split.block_ids[1] }
  end,
}
