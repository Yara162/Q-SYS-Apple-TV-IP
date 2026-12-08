-- Apple TV IP Control for Q-SYS
-- Controls an Apple TV over the network with Apple's Companion protocol (the protocol the iPhone's
-- Apple TV Remote uses): PIN pairing from the plugin, then the remote's keys. Runs entirely on the
-- Core; no bridge PC, IR emitter or extra hardware.
--
-- PAGES: Setup (status, discovery, pairing), Remote (keys, volume, track, skip, scrub,
--   available-control LEDs), Now Playing (with the Now Playing property: app, title, artist,
--   album, genre, state, position and seek bar, repeat, shuffle), Keyboard (types into the Apple
--   TV's active text field), Apps (App Buttons slots that open apps, pre-filled from the apps
--   installed on the Apple TV), About.
-- DISCOVERY: by Apple TV name over mDNS, or by IP address.
-- PAIRING: press Pair, type the PIN shown on the TV (with Now Playing on, a second PIN follows
--   for AirPlay). Credentials are kept in the plugin and in media/AppleTV-IP/ on the Core, so
--   they survive a redeploy.
-- NOW PLAYING: read over AirPlay 2's remote-control channel (MRP), as the iPhone does; no
--   audio or video is streamed.
-- SCOPE: no Sleep button (commission Apple TVs to never sleep), no AirPlay streaming, no Siri
--   audio.
--
-- Made by YZ at the SmartSpaces programming department. Provided as-is, without warranty.
-- Copyright (c) 2026 YZ, SmartSpaces. MIT License: see LICENSE, or the plugin's About page.
-- Includes Pure Lua Crypto by Phil Leblanc (MIT; licence text at the end of this file) and code
-- after TweetNaCl and ref10 (public domain). Protocol details from pyatv (MIT).
-- Tested on a Core Nano (10.5.2-2611.001) with an Apple TV 4K (A2737) on tvOS 27.2.1 (24K157).
-- Source: https://github.com/Yara162/Q-SYS-Apple-TV-IP

PluginInfo = {
  Name = "Smart Spaces WI~Apple TV IP",
  Version = "1.3.0",
  BuildVersion = "1.3.0.0",
  -- No version in the Id: Designer matches placed instances to the installed plugin by Id, so a
  -- stable Id lets a new version update a design in place instead of needing a re-drag.
  Id = "smartspaces.appletv-ip",
  Description = "Apple TV control over the network (Companion protocol): PIN pairing from the panel, remote keys, keyboard, apps, and Now Playing over AirPlay. No bridge or IR needed. MIT License.",
  Author = "Smart Spaces WI",
  Manufacturer = "Apple",
  ShowDebug = true,
}

local UI = {
  Panel   = { 40, 40, 40 },
  Stroke  = { 20, 20, 20 },
  Title   = { 235, 235, 235 },
  Readout = { 200, 200, 200 },
  Dim     = { 160, 160, 160 },
  Btn     = { 70, 110, 150 },
  Outline = { 95, 95, 95 },
  Text    = { 235, 235, 235 },
}

local MAX_APPS = 50

-- A property's value from Designer's props table, or a default.
local function prop(props, name, default)
  local p = props and props[name]
  if p and p.Value ~= nil then return p.Value end
  return default
end

local function app_count(props) return prop(props, "App Buttons", 8) end
local function now_playing(props) return prop(props, "Now Playing", false) == true end

-- Slot control names, two-digit like the Hue plugin's so the pins sort.
function AppKey(i, field) return string.format("App%02d%s", i, field) end

function PageNames(props)
  local pages = { "Setup", "Remote" }
  if now_playing(props) then pages[#pages + 1] = "Now Playing" end
  pages[#pages + 1] = "Keyboard"
  if app_count(props) > 0 then pages[#pages + 1] = "Apps" end
  pages[#pages + 1] = "About"
  return pages
end

function GetColor(props)
  return { 40, 40, 40 }
end

function GetPrettyName(props)
  return "Apple TV IP " .. PluginInfo.Version
end

function GetProperties()
  return {
    { Name = "App Buttons", Type = "integer", Min = 0, Max = MAX_APPS, Value = 8 },
    { Name = "Now Playing", Type = "boolean", Value = false },
    { Name = "Debug Output", Type = "enum", Choices = { "Off", "On" }, Value = "Off" },
  }
end

function RectifyProperties(props)
  return props
end

function GetPages(props)
  local pages = {}
  for _, name in ipairs(PageNames(props)) do pages[#pages + 1] = { name = name } end
  return pages
end

local REMOTE_KEYS = { "Up", "Down", "Left", "Right", "Select", "Menu", "Home", "PlayPause", "VolumeUp", "VolumeDown" }
local TRACK_KEYS = { "Previous", "Next", "SkipBack", "SkipForward" }
local HOLD_KEYS = { "Rewind", "FastForward" }
local AVAIL = { "AvailPlay", "AvailPause", "AvailNext", "AvailPrevious", "AvailFastForward",
  "AvailRewind", "AvailVolume", "AvailSkipForward", "AvailSkipBackward" }

-- Keyboard keys, in on-screen rows.
local KEY_ROWS = {
  { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
  { "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P" },
  { "A", "S", "D", "F", "G", "H", "J", "K", "L", "@" },
  { "Z", "X", "C", "V", "B", "N", "M", ".", "-", "_" },
}
-- Now Playing outputs and buttons (with the Now Playing property on).
NP_TEXT = { "NPStatus", "NPApp", "NPTitle", "NPArtist", "NPAlbum", "NPGenre", "NPState", "NPPosition",
  "NPDuration", "NPRepeat", "NPShuffle" }
NP_BUTTONS = { "NPPlayPause", "NPPrevious", "NPNext", "NPRepeatButton", "NPShuffleButton" }

local KEY_NAMES = { ["@"] = "KeyAt", ["."] = "KeyDot", ["-"] = "KeyDash", ["_"] = "KeyUnderscore" }
local function key_control(ch) return KEY_NAMES[ch] or ("Key" .. ch) end

function GetControls(props)
  local ctls = {
    { Name = "Status", ControlType = "Indicator", IndicatorType = "Status", PinStyle = "Output", UserPin = true, Count = 1 },
    { Name = "Connected", ControlType = "Indicator", IndicatorType = "Led", PinStyle = "Output", UserPin = true, Count = 1 },
    { Name = "DeviceName", ControlType = "Text", PinStyle = "Both", UserPin = true, Count = 1 },
    { Name = "IPAddress", ControlType = "Text", PinStyle = "Both", UserPin = true, Count = 1 },
    { Name = "Pair", ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 },
    { Name = "PIN", ControlType = "Text", PinStyle = "Input", UserPin = true, Count = 1 },
    { Name = "Unpair", ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 },
    { Name = "Credentials", ControlType = "Text", PinStyle = "Both", UserPin = true, Count = 1 },
  }
  for _, key in ipairs(REMOTE_KEYS) do
    ctls[#ctls + 1] = { Name = key, ControlType = "Button", ButtonType = "Momentary", PinStyle = "Input", UserPin = true, Count = 1 }
  end
  for _, key in ipairs(TRACK_KEYS) do
    ctls[#ctls + 1] = { Name = key, ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
  end
  for _, key in ipairs(HOLD_KEYS) do
    ctls[#ctls + 1] = { Name = key, ControlType = "Button", ButtonType = "Momentary", PinStyle = "Input", UserPin = true, Count = 1 }
  end
  for _, led in ipairs(AVAIL) do
    ctls[#ctls + 1] = { Name = led, ControlType = "Indicator", IndicatorType = "Led", PinStyle = "Output", UserPin = true, Count = 1 }
  end
  if now_playing(props) then
    ctls[#ctls + 1] = { Name = "AirPlayCredentials", ControlType = "Text", PinStyle = "Both", UserPin = true, Count = 1 }
    ctls[#ctls + 1] = { Name = "NowPlayingConnected", ControlType = "Indicator", IndicatorType = "Led", PinStyle = "Output", UserPin = true, Count = 1 }
    for _, name in ipairs(NP_TEXT) do
      ctls[#ctls + 1] = { Name = name, ControlType = "Indicator", IndicatorType = "Text", PinStyle = "Output", UserPin = true, Count = 1 }
    end
    ctls[#ctls + 1] = { Name = "NPProgress", ControlType = "Knob", ControlUnit = "Integer", Min = 0, Max = 1000, PinStyle = "Both", UserPin = true, Count = 1 }
    for _, name in ipairs(NP_BUTTONS) do
      ctls[#ctls + 1] = { Name = name, ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
    end
  end
  ctls[#ctls + 1] = { Name = "KeyboardActive", ControlType = "Indicator", IndicatorType = "Led", PinStyle = "Output", UserPin = true, Count = 1 }
  ctls[#ctls + 1] = { Name = "KeyboardText", ControlType = "Indicator", IndicatorType = "Text", PinStyle = "Output", UserPin = true, Count = 1 }
  ctls[#ctls + 1] = { Name = "KeyboardEntry", ControlType = "Text", PinStyle = "Input", UserPin = true, Count = 1 }
  for _, row in ipairs(KEY_ROWS) do
    for _, ch in ipairs(row) do
      ctls[#ctls + 1] = { Name = key_control(ch), ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
    end
  end
  for _, key in ipairs({ "KeySpace", "KeyBackspace", "KeyClear" }) do
    ctls[#ctls + 1] = { Name = key, ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
  end
  ctls[#ctls + 1] = { Name = "KeyShift", ControlType = "Button", ButtonType = "Toggle", PinStyle = "Input", UserPin = true, Count = 1 }
  local n = app_count(props)
  if n > 0 then
    ctls[#ctls + 1] = { Name = "RefreshApps", ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
  end
  for i = 1, n do
    ctls[#ctls + 1] = { Name = AppKey(i, "Select"), ControlType = "Text", PinStyle = "Both", UserPin = true, Count = 1 }
    ctls[#ctls + 1] = { Name = AppKey(i, "Launch"), ControlType = "Button", ButtonType = "Trigger", PinStyle = "Input", UserPin = true, Count = 1 }
    ctls[#ctls + 1] = { Name = AppKey(i, "Name"), ControlType = "Text", PinStyle = "Output", UserPin = true, Count = 1 }
  end
  return ctls
end

------------------------------------------------------------------ layout helpers

local function background(graphics, w, h)
  table.insert(graphics, {
    Type = "GroupBox", Position = { 0, 0 }, Size = { w, h },
    Fill = UI.Panel, CornerRadius = 0, StrokeColor = UI.Stroke, StrokeWidth = 1,
  })
end

local function title(graphics, text, pad, w)
  table.insert(graphics, {
    Type = "Label", Text = text, Position = { pad, 6 }, Size = { w - 2 * pad, 20 },
    Color = UI.Title, FontSize = 13, IsBold = true, HTextAlign = "Center",
  })
end

local function label(graphics, text, x, y, w)
  table.insert(graphics, {
    Type = "Label", Text = text, Position = { x, y }, Size = { w, 18 },
    Color = UI.Dim, FontSize = 10, IsBold = true, HTextAlign = "Right",
  })
end

local function field(layout, name, pretty, x, y, w)
  layout[name] = { PrettyName = pretty, Style = "Text", Position = { x, y }, Size = { w, 18 },
    Color = UI.Text, FontSize = 11, HTextAlign = "Left" }
end

local function button(layout, name, pretty, legend, x, y, w, h)
  layout[name] = { PrettyName = pretty, Style = "Button", Legend = legend, Position = { x, y }, Size = { w, h },
    Color = UI.Btn, FontSize = 11 }
end

local function setupLayout(props)
  local layout, graphics = {}, {}
  local w, pad = 400, 8
  background(graphics, w, now_playing(props) and 204 or 180)
  title(graphics, "APPLE TV SETUP", pad, w)

  label(graphics, "Status", pad, 34, 90)
  layout["Status"] = { PrettyName = "Status", Style = "Text", Position = { 105, 34 }, Size = { 240, 18 } }
  layout["Connected"] = { PrettyName = "Connected", Style = "Led", Position = { 355, 34 }, Size = { 18, 18 } }
  label(graphics, "Device name", pad, 59, 90)
  field(layout, "DeviceName", "Device Name", 105, 59, 270)
  label(graphics, "IP address", pad, 84, 90)
  field(layout, "IPAddress", "IP Address", 105, 84, 270)

  label(graphics, "Pairing", pad, 114, 90)
  button(layout, "Pair", "Pairing~Pair", "Pair", 105, 112, 70, 22)
  label(graphics, "PIN", 175, 114, 40)
  field(layout, "PIN", "Pairing~PIN", 220, 114, 60)
  button(layout, "Unpair", "Pairing~Unpair", "Unpair", 305, 112, 70, 22)
  label(graphics, "Credentials", pad, 144, 90)
  field(layout, "Credentials", "Pairing~Credentials", 105, 144, 270)
  if now_playing(props) then
    label(graphics, "AirPlay creds", pad, 174, 90)
    field(layout, "AirPlayCredentials", "Pairing~AirPlay Credentials", 105, 174, 240)
    layout["NowPlayingConnected"] = { PrettyName = "Now Playing~Connected", Style = "Led", Position = { 355, 174 }, Size = { 18, 18 } }
  end
  return layout, graphics
end

local function nowPlayingLayout()
  local layout, graphics = {}, {}
  local w, pad = 400, 8
  background(graphics, w, 300)
  title(graphics, "APPLE TV NOW PLAYING", pad, w)
  local rows = { { "NPApp", "App" }, { "NPTitle", "Title" }, { "NPArtist", "Artist" }, { "NPAlbum", "Album" },
    { "NPGenre", "Genre" }, { "NPState", "State" } }
  for i, r in ipairs(rows) do
    local y = 34 + (i - 1) * 22
    label(graphics, r[2], pad, y, 70)
    layout[r[1]] = { PrettyName = "Now Playing~" .. r[2], Style = "Text", Position = { 85, y }, Size = { w - 85 - pad, 18 },
      Color = UI.Readout, FontSize = 11, HTextAlign = "Left" }
  end
  label(graphics, "Repeat", pad, 166, 70)
  layout["NPRepeat"] = { PrettyName = "Now Playing~Repeat", Style = "Text", Position = { 85, 166 }, Size = { 100, 18 },
    Color = UI.Readout, FontSize = 11, HTextAlign = "Left" }
  label(graphics, "Shuffle", 195, 166, 70)
  layout["NPShuffle"] = { PrettyName = "Now Playing~Shuffle", Style = "Text", Position = { 272, 166 }, Size = { w - 272 - pad, 18 },
    Color = UI.Readout, FontSize = 11, HTextAlign = "Left" }

  layout["NPPosition"] = { PrettyName = "Now Playing~Position", Style = "Text", Position = { pad, 196 }, Size = { 60, 18 },
    Color = UI.Readout, FontSize = 10, HTextAlign = "Right" }
  layout["NPProgress"] = { PrettyName = "Now Playing~Seek", Style = "Fader", Position = { 74, 196 }, Size = { w - 148, 18 } }
  layout["NPDuration"] = { PrettyName = "Now Playing~Duration", Style = "Text", Position = { w - pad - 60, 196 }, Size = { 60, 18 },
    Color = UI.Readout, FontSize = 10, HTextAlign = "Left" }

  local bw, gap = 72, 5
  local x0 = (w - (5 * bw + 4 * gap)) // 2
  local buttons = { { "NPPrevious", "Previous", "Prev" }, { "NPPlayPause", "Play/Pause", "Play/Pause" },
    { "NPNext", "Next", "Next" }, { "NPRepeatButton", "Repeat", "Repeat" }, { "NPShuffleButton", "Shuffle", "Shuffle" } }
  for i, b in ipairs(buttons) do
    button(layout, b[1], "Now Playing~" .. b[2], b[3], x0 + (i - 1) * (bw + gap), 226, bw, 34)
  end
  label(graphics, "Status", pad, 272, 70)
  layout["NPStatus"] = { PrettyName = "Now Playing~Status", Style = "Text", Position = { 85, 272 }, Size = { w - 85 - pad, 18 },
    Color = UI.Dim, FontSize = 10, HTextAlign = "Left" }
  return layout, graphics
end

local function remoteLayout()
  local layout, graphics = {}, {}
  local w, pad = 400, 8
  background(graphics, w, 478)
  title(graphics, "APPLE TV REMOTE", pad, w)

  local cx, cy, b = 170, 40, 60
  button(layout, "Up", "Remote~Up", "Up", cx, cy, b, 40)
  button(layout, "Left", "Remote~Left", "Left", cx - b - 5, cy + 45, b, 40)
  button(layout, "Select", "Remote~Select", "OK", cx, cy + 45, b, 40)
  button(layout, "Right", "Remote~Right", "Right", cx + b + 5, cy + 45, b, 40)
  button(layout, "Down", "Remote~Down", "Down", cx, cy + 90, b, 40)

  button(layout, "Menu", "Remote~Menu", "Menu", 40, 195, 100, 40)
  button(layout, "Home", "Remote~Home", "Home", 150, 195, 100, 40)
  button(layout, "PlayPause", "Remote~Play/Pause", "Play/Pause", 260, 195, 100, 40)

  button(layout, "Previous", "Remote~Previous", "Previous", 40, 250, 100, 40)
  button(layout, "Next", "Remote~Next", "Next", 260, 250, 100, 40)

  button(layout, "VolumeUp", "Remote~Volume Up", "Vol +", 150, 250, 100, 40)
  button(layout, "VolumeDown", "Remote~Volume Down", "Vol -", 150, 295, 100, 40)

  -- Playback: skip, scrub, volume level, and what the playing app allows.
  button(layout, "SkipBack", "Playback~Skip Back 10 s", "-10 s", 40, 350, 70, 36)
  button(layout, "Rewind", "Playback~Rewind (hold)", "<<", 115, 350, 70, 36)
  button(layout, "FastForward", "Playback~Fast Forward (hold)", ">>", 215, 350, 70, 36)
  button(layout, "SkipForward", "Playback~Skip Forward 10 s", "+10 s", 290, 350, 70, 36)
  local led_names = { "Play", "Pause", "Previous", "Next", "Rewind", "FastForward", "SkipBackward", "SkipForward", "Volume" }
  local short = { "Play", "Pause", "Prev", "Next", "Rew", "FF", "Skip-", "Skip+", "Vol" }
  table.insert(graphics, { Type = "Label", Text = "Available now:", Position = { pad, 398 }, Size = { w - 2 * pad, 14 },
    Color = UI.Dim, FontSize = 9, IsBold = true, HTextAlign = "Left" })
  for i, n in ipairs(led_names) do
    local x = pad + (i - 1) * 43
    layout["Avail" .. n] = { PrettyName = "Playback~Available~" .. n, Style = "Led", Position = { x + 12, 414 }, Size = { 16, 16 } }
    table.insert(graphics, { Type = "Label", Text = short[i], Position = { x, 432 }, Size = { 40, 14 },
      Color = UI.Dim, FontSize = 8, HTextAlign = "Center" })
  end
  table.insert(graphics, {
    Type = "Label", Text = "Volume works when the Apple TV controls the TV or receiver (HDMI-CEC or IR).",
    Position = { pad, 452 }, Size = { w - 2 * pad, 16 }, Color = UI.Dim, FontSize = 9, HTextAlign = "Center",
  })
  return layout, graphics
end

local function appsLayout(props)
  local layout, graphics = {}, {}
  local w, pad, n = 350, 8, app_count(props)
  local top, row = 78, 30
  background(graphics, w, top + n * row + 12)
  title(graphics, "APPLE TV APPS", pad, w)
  button(layout, "RefreshApps", "Apps~Refresh Apps", "Refresh Apps", w - pad - 110, 34, 110, 22)
  table.insert(graphics, { Type = "Label", Text = "Choose app", Position = { 36, 60 }, Size = { 170, 16 },
    Color = UI.Dim, FontSize = 9, IsBold = true, HTextAlign = "Left" })
  table.insert(graphics, { Type = "Label", Text = "Open", Position = { 214, 60 }, Size = { 120, 16 },
    Color = UI.Dim, FontSize = 9, IsBold = true, HTextAlign = "Left" })
  for i = 1, n do
    local y = top + (i - 1) * row
    table.insert(graphics, { Type = "Label", Text = string.format("%d", i), Position = { pad, y + 2 }, Size = { 22, 20 },
      Color = UI.Dim, FontSize = 10, IsBold = true, HTextAlign = "Right" })
    layout[AppKey(i, "Select")] = { PrettyName = string.format("Apps~App %02d~App", i), Style = "ComboBox",
      Position = { 36, y }, Size = { 170, 22 }, FontSize = 10 }
    button(layout, AppKey(i, "Launch"), string.format("Apps~App %02d~Open", i), "", 214, y, 120, 22)
    -- AppNNName has no place here: it is an output pin; the button shows the name.
  end
  return layout, graphics
end

local function keyboardLayout()
  local layout, graphics = {}, {}
  local pad = 8
  local kw, kh, gap, stagger = 42, 36, 4, 10
  -- Wide enough for the most staggered row (the last letter row), plus padding.
  local w = pad + (#KEY_ROWS - 1) * stagger + 10 * kw + 9 * gap + pad
  local top = 100
  background(graphics, w, top + 5 * (kh + gap) + 40)
  title(graphics, "APPLE TV KEYBOARD", pad, w)
  label(graphics, "Text field", pad, 34, 80)
  layout["KeyboardActive"] = { PrettyName = "Keyboard~Text Field Active", Style = "Led", Position = { 94, 35 }, Size = { 16, 16 } }
  layout["KeyboardText"] = { PrettyName = "Keyboard~Current Text", Style = "Text", Position = { 118, 34 }, Size = { w - 126, 18 } }
  label(graphics, "Type & Enter", pad, 62, 80)
  field(layout, "KeyboardEntry", "Keyboard~Type and Enter", 94, 62, w - 102)
  for r, row in ipairs(KEY_ROWS) do
    for c, ch in ipairs(row) do
      button(layout, key_control(ch), "Keyboard~Key " .. ch, ch, pad + (c - 1) * (kw + gap) + (r - 1) * stagger,
        top + (r - 1) * (kh + gap), kw, kh)
    end
  end
  local y = top + 4 * (kh + gap)
  layout["KeyShift"] = { PrettyName = "Keyboard~Shift", Style = "Button", Legend = "Shift", Position = { pad, y },
    Size = { 80, kh }, Color = UI.Btn, FontSize = 11 }
  button(layout, "KeySpace", "Keyboard~Space", "Space", pad + 86, y, w - 2 * pad - 86 - 2 * 76, kh)
  button(layout, "KeyBackspace", "Keyboard~Backspace", "Back", w - pad - 2 * 76 + 6, y, 70, kh)
  button(layout, "KeyClear", "Keyboard~Clear", "Clear", w - pad - 70, y, 70, kh)
  table.insert(graphics, {
    Type = "Label", Text = "Types into the text field that is open on the Apple TV (search boxes, sign-in fields).",
    Position = { pad, y + kh + 8 }, Size = { w - 2 * pad, 16 }, Color = UI.Dim, FontSize = 9, HTextAlign = "Center",
  })
  return layout, graphics
end

-- The SmartSpaces logo on a white card (PNG, base64), filled in by tools/build_qplug.sh from
-- assets/smartspaces-logo-card.png.
ABOUT_LOGO = ABOUT_LOGO or ""

local function aboutLayout()
  local layout, graphics = {}, {}
  local pad, panel_w = 8, 520
  background(graphics, panel_w, 1)
  title(graphics, "APPLE TV IP FOR Q-SYS", pad, panel_w)
  local logo_w, logo_h = 232, 116
  if ABOUT_LOGO ~= "" then
    table.insert(graphics, {
      Type = "Image", Image = ABOUT_LOGO,
      Position = { math.floor((panel_w - logo_w) / 2), 36 }, Size = { logo_w, logo_h },
    })
  end
  local lines = {
    { "Version " .. PluginInfo.Version, true },
    { "Made by YZ at the SmartSpaces programming department.", false },
    { "", false },
    { "Provided as-is, without warranty of any kind.", false },
    { "MIT License: free to use, change and share, as long as the", false },
    { "copyright notice and licence text stay with it.", false },
    { "Copyright (c) 2026 YZ, SmartSpaces", false },
    { "", false },
    { "github.com/Yara162/Q-SYS-Apple-TV-IP", false },
    { "", false },
    { "Includes Pure Lua Crypto by Phil Leblanc (MIT) and code after", false },
    { "TweetNaCl and ref10 (public domain). Protocol details from pyatv.", false },
    { "", false },
    { "Apple TV is a trademark of Apple Inc. This plugin is not made,", false },
    { "endorsed or supported by Apple.", false },
  }
  local y = 36 + logo_h + 14
  for _, line in ipairs(lines) do
    table.insert(graphics, {
      Type = "Label", Text = line[1], Position = { pad, y }, Size = { panel_w - 2 * pad, 16 },
      Color = line[2] and UI.Title or UI.Readout, FontSize = line[2] and 12 or 10, IsBold = line[2],
      HTextAlign = "Center",
    })
    y = y + 18
  end
  graphics[1].Size = { panel_w, y + pad }
  return layout, graphics
end

function GetControlLayout(props)
  local page_index = props and props["page_index"] and props["page_index"].Value or 1
  local page = PageNames(props)[page_index]
  if page == "About" then return aboutLayout() end
  if page == "Remote" then return remoteLayout() end
  if page == "Keyboard" then return keyboardLayout() end
  if page == "Apps" then return appsLayout(props) end
  if page == "Now Playing" then return nowPlayingLayout() end
  return setupLayout(props)
end
