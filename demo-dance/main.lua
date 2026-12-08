-- demo-dance — a TPBot dances to music, driven by radio.
--
-- The robot's micro:bit runs tpbot-radio.lua. A second
-- micro:bit, on the Compy's cable, calls it. This program
-- finds the robot by itself; robot.txt can hold the robot's
-- five-letter name to choose one robot out of several.
--
-- Space or Enter: the robot dances and the music plays.
-- Press again: both stop. Ctrl+Q leaves.

local serial = compy.serial
local gfx = love.graphics

-- One dance step: headlights, a sign on the micro:bit, a
-- move, then the headlights off, also when the move fails.
-- Each step is short: the robot sends no sign of life while
-- it runs a line, and the link drops after six seconds of
-- silence. A stop waits for the step under way to end.
local SETUP = "function step(r, g, b, c, a, d, s) light(r, g, b)"
    .. " require('microbit.display').printAsync(c)"
    .. " local ok, e = pcall(move, a, d, s) light(0, 0, 0)"
    .. " if not ok then error(e, 0) end end"

local DANCE = {
  "step(255, 0, 0, '*', 70, -70, 0.6)",
  "step(0, 0, 255, '+', -70, 70, 0.6)",
  "step(0, 255, 0, 'o', 60, 60, 0.4)",
  "step(255, 255, 0, 'o', -60, -60, 0.4)",
  "step(255, 0, 255, 'x', 80, -80, 0.25)",
  "step(0, 255, 255, '+', -80, 80, 0.25)",
  "step(255, 0, 255, 'x', 80, -80, 0.25)",
  "step(0, 255, 255, '+', -80, 80, 0.25)",
  "step(255, 128, 0, '#', 90, 30, 0.7)",
  "step(128, 0, 255, '#', -90, -30, 0.7)",
  "step(255, 255, 255, '*', 80, -80, 1)",
}

local STOP = "require('microbit.display').clear() light(0, 0, 0)"

-- The names of the robots that are listening come back on
-- lines of their own; the echo of this line has a quote
-- after FOUND, so it never reads as one.
local SCAN = "for k, v in pairs(require('microbit.radio').scan())"
    .. " do print('FOUND ' .. k .. ' ' .. tostring(v)) end"

-- ---------------------------------------------------------
-- Music: a loop of our own, made once at the start

local RATE = 22050
local BPM = 132
local EIGHTH = 60 / BPM / 2
local FADE = RATE * 0.004

local function hz(semitones)
  return 440 * 2 ^ (semitones / 12)
end

-- semitones from A4; false is a rest
local C5, D5, E5, F5, G5, A5, B5 = 3, 5, 7, 8, 10, 12, 14
local C6, D6 = 15, 17
local LEAD = {
  G5, E5, G5, C6, G5, E5, D5, E5,
  A5, false, C6, A5, E5, false, A5, G5,
  F5, A5, C6, A5, F5, A5, G5, F5,
  G5, false, B5, D6, B5, G5, D5, false,
}
-- one root a bar, C Am F G, two octaves below
local BASS = { C5 - 24, A5 - 36, F5 - 24, G5 - 24 }

local function makeMusic()
  local steps = #LEAD
  local per = math.floor(EIGHTH * RATE)
  local total = per * steps
  local sd = love.sound.newSoundData(total, RATE, 16, 1)
  local seed = 1
  local function noise()
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed / 1073741824 - 1
  end
  for i = 0, total - 1 do
    local step = math.floor(i / per)
    local t = (i % per) / RATE
    local v = 0
    -- lead: a square wave that fades over its eighth
    local note = LEAD[step + 1]
    if note then
      local f = hz(note)
      local phase = (i / RATE * f) % 1
      local env = math.max(0, 1 - t / EIGHTH * 0.8)
      v = v + (phase < 0.5 and 0.16 or -0.16) * env
    end
    -- bass: a triangle bouncing root, octave on the eighths
    local bar = math.floor(step / 8)
    local b = BASS[bar + 1] + (step % 2 == 1 and 12 or 0)
    local bp = (i / RATE * hz(b)) % 1
    local tri = bp < 0.5 and (4 * bp - 1) or (3 - 4 * bp)
    v = v + tri * 0.22 * math.max(0, 1 - t / EIGHTH * 0.5)
    -- drums: kick on 1 and 3, snare on 2 and 4, hats between
    local beat = step % 8
    if beat == 0 or beat == 4 then
      local kf = 120 * math.exp(-t * 20) + 45
      v = v + math.sin(2 * math.pi * kf * t) * 0.5
          * math.exp(-t * 12)
    elseif beat == 2 or beat == 6 then
      v = v + noise() * 0.3 * math.exp(-t * 18)
    else
      v = v + noise() * 0.08 * math.exp(-t * 60)
    end
    -- a few milliseconds of fade at each end: no click
    -- where the loop starts again
    local fade = math.min(1, i / FADE, (total - 1 - i) / FADE)
    sd:setSample(i, math.max(-1, math.min(1, v * fade)))
  end
  local src = love.audio.newSource(sd, "static")
  src:setLooping(true)
  return src
end

local music = makeMusic()

-- ---------------------------------------------------------
-- The link: the cable micro:bit's prompt, a scan, a call

local pinned, badPin
do
  local text = readfile("robot.txt", true)
  if text and text:match("%S") then
    pinned = text:match("^%s*(%l%l%l%l%l)%s*$")
    badPin = not pinned
  end
end

local state = "cable"   -- cable, hello, scan, call, linked
local heard = ""        -- what the board said since we last sent
local recent = ""       -- what it said since the link was made
local waited = 0        -- seconds in this state
local robot             -- the name of the robot we call
local idle = false      -- the robot's prompt is there
local lost = false      -- the link is being called back
local dancing = false
local stopOwed = false  -- the lights go off at the next prompt
local setupOwed = false -- the robot needs step() defined
local nextStep = 1
local note = ""         -- a word for the screen
local softTried = false

-- Markers the boards print: the echo of the line that asks
-- for one holds it split in two, so only the answer matches
local READY = "print('REA' .. 'DY')"
local DONE = " print('SCAN' .. 'DONE')"

local function send(line)
  heard = ""
  serial.send(line)
end

local function enter(s)
  state, waited = s, 0
end

-- The robot's prompt, at the start of a line of its own
local function prompted()
  return heard:sub(-3) == "\n> "
end

local function halt()
  if dancing then
    dancing = false
    music:stop()
  end
end

local function startOver()
  halt()
  idle, lost, softTried = false, false, false
  enter("cable")
end

function serial.onBytes(bytes)
  heard = (heard .. bytes):sub(-4000)
  recent = (recent .. bytes):sub(-200)
end

function serial.onDisconnect()
  startOver()
end

local function hello()
  -- Ctrl+D ends a link left open by an earlier run, Ctrl+C
  -- a listen() or a half-typed line; the marker says when
  -- the board has dealt with both
  send("\4\3")
  serial.send(READY .. "\r")
  enter("hello")
end

local function update(dt)
  waited = waited + dt
  if state == "cable" then
    if badPin then
      note = "robot.txt must hold a robot's five-letter name."
    elseif serial.isConnected() then
      note = ""
      hello()
    end
  elseif state == "hello" then
    if heard:find("[\r\n]READY[\r\n]") and prompted() then
      send(SCAN .. DONE .. "\r")
      enter("scan")
    elseif 3 < waited and not softTried then
      -- no answer: restart the board, then ask again
      softTried = true
      serial.reset()
      heard = ""
      waited = 0
    elseif softTried and 8 < waited and waited - dt <= 8 then
      send("\3")
      serial.send(READY .. "\r")
    elseif 20 < waited then
      note = "The micro:bit on the cable does not answer."
      startOver()
    end
  elseif state == "scan" then
    if heard:find("SCANDONE", 1, true) and prompted() then
      local found, taken
      for name, free in heard:gmatch("FOUND (%l+) (%a+)") do
        if not pinned or name == pinned then
          if free == "true" then
            found = found or name
          else
            taken = taken or name
          end
        end
      end
      if found then
        robot = found
        send("connect('" .. robot .. "')\r")
        enter("call")
      else
        if taken then
          note = "Robot " .. taken .. " waits for another"
              .. " micro:bit. Switch the robot off and on."
        elseif pinned then
          note = "Robot " .. pinned .. " not found. Switch it on."
        else
          note = "No robot found. Switch it on."
        end
        send(SCAN .. DONE .. "\r")
        enter("scan")
      end
    elseif 20 < waited then
      startOver()
    end
  elseif state == "call" then
    if heard:find(robot .. " connected.", 1, true) then
      note = ""
      setupOwed, stopOwed, idle = true, true, false
      recent = ""
      enter("linked")
    elseif heard:find("Connection timed out.", 1, true)
        or 15 < waited then
      hello()
    end
  elseif state == "linked" then
    if heard:find(" disconnected.", 1, true)
        or recent:find("Lua 5.1 REPL", 1, true) then
      -- the link is over, or the cable board restarted
      startOver()
      return
    end
    -- the notices in the order they came: what follows the
    -- last one is what counts
    if heard:find(" lost; calling again", 1, true) then
      lost, idle = true, false
      halt()
      heard = heard:gsub(".*calling again, Ctrl%+D stops%.", "")
    end
    if heard:find(robot .. " connected.", 1, true) then
      -- the robot may have restarted: it needs step() again
      lost, setupOwed, stopOwed, idle = false, true, true, false
      heard = heard:gsub(".*connected%.", "")
    end
    local err = heard:match("Runtime error: ([^\r\n]*)")
        or heard:match("Compile error: ([^\r\n]*)")
    if err then
      note = err
      if err:find("global 'step'", 1, true) then
        setupOwed = true
      end
    end
    if heard:sub(-3) == ">> " then
      send("\3")
      return
    end
    if prompted() then
      idle = true
      waited = 0
    end
    if not idle then
      -- a prompt that went missing: Ctrl+C drops whatever
      -- half a line arrived and asks for a fresh prompt
      if 8 < waited and not lost then
        send("\3")
        waited = 0
      end
      return
    end
    local line
    if setupOwed then
      line, setupOwed = SETUP, false
    elseif dancing then
      line = DANCE[nextStep]
      nextStep = nextStep % #DANCE + 1
    elseif stopOwed then
      line, stopOwed = STOP, false
    end
    if line then
      if not err then
        note = ""
      end
      idle = false
      waited = 0
      send(line .. "\r")
    end
  end
end

function love.update(dt)
  update(dt)
end

local function toggle()
  if state ~= "linked" or lost then
    return
  end
  dancing = not dancing
  if dancing then
    nextStep = 1
    music:play()
  else
    stopOwed = true
    music:stop()
  end
end

function love.keypressed(key, _, isrepeat)
  if isrepeat then
    return
  end
  if key == "space" or key == "return" then
    toggle()
  end
end

compy.before_exit = function()
  music:stop()
  -- ends the link, or the calling while the robot is away
  if state == "linked" then
    serial.send("\4")
  end
end

-- ---------------------------------------------------------
-- The screen

local big = gfx.newFont(64)
local mid = gfx.newFont(28)
local small = gfx.newFont(20)
local clock = 0

local STATUS = {
  cable = "Plug the micro:bit in.",
  hello = "Waking the micro:bit...",
  scan = "Looking for the robot...",
  call = "Calling the robot...",
}

local function centered(font, text, y)
  gfx.setFont(font)
  local w = gfx.getWidth()
  gfx.printf(text, 0, y, w, "center")
end

function love.draw()
  clock = clock + love.timer.getDelta()
  local w, h = gfx.getDimensions()
  if dancing then
    local beat = (clock / (EIGHTH * 2)) % 1
    local hue = math.floor(clock / (EIGHTH * 2)) % 6
    local colors = {
      { 0.6, 0.1, 0.3 }, { 0.1, 0.3, 0.6 }, { 0.1, 0.5, 0.2 },
      { 0.6, 0.5, 0.1 }, { 0.4, 0.1, 0.6 }, { 0.1, 0.5, 0.5 },
    }
    local c = colors[hue + 1]
    local k = 1 - beat * 0.6
    gfx.clear(c[1] * k, c[2] * k, c[3] * k)
    for i = 0, 11 do
      local x = (i + 0.5) * w / 12
      local bar = (math.sin(clock * 6 + i * 0.9) * 0.5 + 0.5)
          * h * 0.25 * k
      gfx.setColor(1, 1, 1, 0.25)
      gfx.rectangle("fill", x - 15, h - bar, 30, bar)
    end
  else
    gfx.clear(0.08, 0.08, 0.14)
  end
  gfx.setColor(1, 1, 1)
  centered(big, "Robot Dance", h * 0.12)
  if state == "linked" then
    centered(mid, "Robot: " .. robot, h * 0.35)
    if lost then
      centered(mid, "The robot is out of reach. Calling it...",
        h * 0.48)
    elseif dancing then
      centered(mid, "Dancing! Space stops.", h * 0.48)
    else
      centered(mid, "Press Space to dance.", h * 0.48)
    end
  else
    centered(mid, STATUS[state], h * 0.42)
  end
  if note ~= "" then
    gfx.setColor(1, 0.85, 0.4)
    centered(small, note, h * 0.62)
  end
end
