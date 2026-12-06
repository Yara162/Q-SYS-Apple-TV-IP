-- Apple TV IP control for Q-SYS: plugin definition (what Designer reads).
-- The runtime code follows in the built .qplug inside `if Controls then`.
-- Source and documentation: https://github.com/Yara162/Q-SYS-Apple-TV-IP

PluginInfo = {
  Name = "Apple TV~Apple TV IP Control",
  Version = "0.1.0",
  BuildVersion = "0.1.0.0",
  Id = "6f3c2a71-5e0b-4d8e-9a54-2b7c1f0e9d31",
  Description = "Controls an Apple TV over the network (Apple's Companion protocol): PIN pairing, remote keys. No bridge PC or IR needed.",
  ShowDebug = true,
  Author = "Q-SYS-Apple-TV-IP contributors",
}

local Colors = {
  White = { 255, 255, 255 },
  Black = { 0, 0, 0 },
  Panel = { 236, 236, 236 },
  Dark = { 60, 60, 60 },
}

function GetColor(props)
  return { 102, 102, 102 }
end

function GetPrettyName(props)
  return "Apple TV IP Control " .. PluginInfo.Version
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
  return { { name = "Control" } }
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

function GetControlLayout(props)
  local layout, graphics = {}, {}

  local function label(text, x, y, w)
    table.insert(graphics, { Type = "Text", Text = text, Position = { x, y }, Size = { w or 90, 18 },
      FontSize = 12, HTextAlign = "Right", Color = Colors.Black })
  end

  table.insert(graphics, { Type = "GroupBox", Text = "Apple TV", Fill = Colors.Panel, CornerRadius = 8,
    StrokeColor = Colors.Dark, StrokeWidth = 1, Position = { 0, 0 }, Size = { 400, 430 }, HTextAlign = "Left" })

  -- Connection
  label("Status", 10, 30)
  layout["Status"] = { PrettyName = "Status", Style = "Text", Position = { 105, 30 }, Size = { 230, 18 } }
  layout["Connected"] = { PrettyName = "Connected", Style = "Led", Position = { 345, 30 }, Size = { 18, 18 } }
  label("Device name", 10, 55)
  layout["DeviceName"] = { PrettyName = "Device Name", Style = "Text", Position = { 105, 55 }, Size = { 270, 18 } }
  label("IP address", 10, 80)
  layout["IPAddress"] = { PrettyName = "IP Address", Style = "Text", Position = { 105, 80 }, Size = { 270, 18 } }

  -- Pairing
  label("Pairing", 10, 110)
  layout["Pair"] = { PrettyName = "Pairing~Pair", Style = "Button", Legend = "Pair", Position = { 105, 110 }, Size = { 70, 22 } }
  label("PIN", 175, 112, 40)
  layout["PIN"] = { PrettyName = "Pairing~PIN", Style = "Text", Position = { 220, 112 }, Size = { 60, 18 } }
  layout["Unpair"] = { PrettyName = "Pairing~Unpair", Style = "Button", Legend = "Unpair", Position = { 305, 110 }, Size = { 70, 22 } }
  label("Credentials", 10, 140)
  layout["Credentials"] = { PrettyName = "Pairing~Credentials", Style = "Text", Position = { 105, 140 }, Size = { 270, 18 } }

  -- Remote
  local cx, cy, b = 160, 200, 60
  layout["Up"] = { PrettyName = "Remote~Up", Style = "Button", Legend = "Up", Position = { cx, cy }, Size = { b, 40 } }
  layout["Left"] = { PrettyName = "Remote~Left", Style = "Button", Legend = "Left", Position = { cx - b - 5, cy + 45 }, Size = { b, 40 } }
  layout["Select"] = { PrettyName = "Remote~Select", Style = "Button", Legend = "OK", Position = { cx, cy + 45 }, Size = { b, 40 } }
  layout["Right"] = { PrettyName = "Remote~Right", Style = "Button", Legend = "Right", Position = { cx + b + 5, cy + 45 }, Size = { b, 40 } }
  layout["Down"] = { PrettyName = "Remote~Down", Style = "Button", Legend = "Down", Position = { cx, cy + 90 }, Size = { b, 40 } }
  layout["Menu"] = { PrettyName = "Remote~Menu", Style = "Button", Legend = "Menu", Position = { 40, 360 }, Size = { 90, 40 } }
  layout["Home"] = { PrettyName = "Remote~Home", Style = "Button", Legend = "Home", Position = { 155, 360 }, Size = { 90, 40 } }
  layout["PlayPause"] = { PrettyName = "Remote~Play/Pause", Style = "Button", Legend = "Play/Pause", Position = { 270, 360 }, Size = { 90, 40 } }

  return layout, graphics
end
