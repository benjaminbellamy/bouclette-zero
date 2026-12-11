-- bouclette-progress.lua
-- Progress bar shown over a message screen of bouclette-player.sh.
--
-- Script option (--script-opts=bouclette-progress-file=<path>):
--   file  file holding the progress as a percentage (0–100), rewritten by
--         bouclette-player.sh as the work advances

local mp      = require "mp"
local assdraw = require "mp.assdraw"

local opts = { file = "" }
require("mp.options").read_options(opts, "bouclette-progress")

local BAR_W_RATIO = 0.5    -- bar width, fraction of screen width
local BAR_H_RATIO = 0.015  -- bar height, fraction of screen height
local BAR_Y_RATIO = 0.6    -- bar top, fraction of screen height (below the text)

local overlay = mp.create_osd_overlay("ass-events")

-- A read can land while the file is being rewritten and find it empty: the
-- bar then keeps its previous value.
local last_percent = 0
local function read_percent()
    local file = assert(io.open(opts.file))
    local percent = tonumber(file:read("*l"))
    file:close()
    if percent then last_percent = math.max(0, math.min(100, percent)) end
    return last_percent
end

local function rectangle(ass, alpha, x1, y1, x2, y2)
    ass:new_event(); ass:an(7); ass:pos(0, 0)
    ass:append("{\\bord0\\shad0\\c&Hffffff&\\1a&H" .. alpha .. "&}")
    ass:draw_start()
    ass:move_to(x1, y1); ass:line_to(x2, y1)
    ass:line_to(x2, y2); ass:line_to(x1, y2)
    ass:draw_stop()
end

local function update()
    local W, H = mp.get_osd_size()
    if W <= 0 or H <= 0 then return end

    local x1 = math.floor(W * (1 - BAR_W_RATIO) / 2)
    local x2 = W - x1
    local y1 = math.floor(H * BAR_Y_RATIO)
    local y2 = y1 + math.max(1, math.floor(H * BAR_H_RATIO))
    local progress_x = x1 + math.floor((x2 - x1) * read_percent() / 100)

    local ass = assdraw.ass_new()
    rectangle(ass, "C0", x1, y1, x2, y2)          -- track, 25 % white
    rectangle(ass, "00", x1, y1, progress_x, y2)  -- progress, solid white

    overlay.res_x = W
    overlay.res_y = H
    overlay.data  = ass.text
    overlay:update()
end

mp.add_periodic_timer(0.5, update)
