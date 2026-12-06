-- Apple TV IP Control for Q-SYS
-- Controls an Apple TV over the network with Apple's Companion protocol (the protocol the iPhone's
-- Apple TV Remote uses): PIN pairing from the plugin, then the remote's keys. Runs entirely on the
-- Core; no bridge PC, IR emitter or extra hardware.
--
-- PAGES: Control (status, discovery, pairing, remote keys), About.
-- DISCOVERY: by Apple TV name over mDNS, or by IP address.
-- PAIRING: press Pair, type the PIN shown on the TV. Credentials are kept in the plugin and in
--   media/AppleTV-IP/ on the Core, so they survive a redeploy.
-- SCOPE: no Sleep button (commission Apple TVs to never sleep), no AirPlay, no Siri audio.
--
-- Made by YZ at the SmartSpaces programming department. Provided as-is, without warranty.
-- Copyright (c) 2026 YZ, SmartSpaces. MIT License: see LICENSE, or the plugin's About page.
-- Includes Pure Lua Crypto by Phil Leblanc (MIT; licence text at the end of this file) and code
-- after TweetNaCl and ref10 (public domain). Protocol details from pyatv (MIT).
-- Tested on a Core Nano with an Apple TV 4K (A2737) on tvOS 27.2.1.
-- Source: https://github.com/Yara162/Q-SYS-Apple-TV-IP

PluginInfo = {
  Name = "Smart Spaces WI~Apple TV IP",
  Version = "1.0.1",
  BuildVersion = "1.0.1.0",
  -- No version in the Id: Designer matches placed instances to the installed plugin by Id, so a
  -- stable Id lets a new version update a design in place instead of needing a re-drag.
  Id = "smartspaces.appletv-ip",
  Description = "Apple TV control over the network (Companion protocol): PIN pairing from the panel, remote keys, status. No bridge or IR needed. MIT License.",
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

local PAGES = { "Control", "About" }

function GetColor(props)
  return { 40, 40, 40 }
end

function GetPrettyName(props)
  return "Apple TV IP " .. PluginInfo.Version
end

function GetProperties()
  return {
    { Name = "Debug Output", Type = "enum", Choices = { "Off", "On" }, Value = "Off" },
  }
end

function RectifyProperties(props)
  return props
end

function GetPages(props)
  local pages = {}
  for _, name in ipairs(PAGES) do pages[#pages + 1] = { name = name } end
  return pages
end

local REMOTE_KEYS = { "Up", "Down", "Left", "Right", "Select", "Menu", "Home", "PlayPause" }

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

local function controlLayout()
  local layout, graphics = {}, {}
  local w, pad = 400, 8
  background(graphics, w, 430)
  title(graphics, "APPLE TV", pad, w)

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

  local cx, cy, b = 170, 190, 60
  button(layout, "Up", "Remote~Up", "Up", cx, cy, b, 40)
  button(layout, "Left", "Remote~Left", "Left", cx - b - 5, cy + 45, b, 40)
  button(layout, "Select", "Remote~Select", "OK", cx, cy + 45, b, 40)
  button(layout, "Right", "Remote~Right", "Right", cx + b + 5, cy + 45, b, 40)
  button(layout, "Down", "Remote~Down", "Down", cx, cy + 90, b, 40)
  button(layout, "Menu", "Remote~Menu", "Menu", 40, 360, 100, 40)
  button(layout, "Home", "Remote~Home", "Home", 150, 360, 100, 40)
  button(layout, "PlayPause", "Remote~Play/Pause", "Play/Pause", 260, 360, 100, 40)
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
  if PAGES[page_index] == "About" then return aboutLayout() end
  return controlLayout()
end
