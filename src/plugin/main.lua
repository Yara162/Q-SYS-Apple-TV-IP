-- Runtime entry point inside the built .qplug's `if Controls then` block.
local controller = require("plugin.controller")
controller.start({
  Controls = Controls,
  Properties = Properties,
  TcpSocket = TcpSocket,
  UdpSocket = UdpSocket,
  Timer = Timer,
  print = print,
  io = io,
  dir = dir,
  os = os,
  Network = rawget(_G, "Network"),
  -- Only set by the end-to-end test (tests/e2e/run.lua); nil on a Core.
  mdns_port = rawget(_G, "APPLETV_TEST_MDNS_PORT"),
  airplay_port = rawget(_G, "APPLETV_TEST_AIRPLAY_PORT"),
})
