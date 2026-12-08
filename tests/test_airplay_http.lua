local t = require("lib.t")
local http = require("airplay.http")

t.test("request is formatted like pyatv's _format_message", function()
  local bytes = http.request("POST", "/pair-setup", "HTTP/1.1", {
    { "User-Agent", "AirPlay/320.20" }, { "Connection", "keep-alive" },
    { "X-Apple-HKP", 3 }, { "Content-Type", "application/octet-stream" },
  }, "\0\1\0\6\1\1")
  t.eq(bytes, "POST /pair-setup HTTP/1.1\r\nContent-Length: 6\r\nUser-Agent: AirPlay/320.20\r\n"
    .. "Connection: keep-alive\r\nX-Apple-HKP: 3\r\nContent-Type: application/octet-stream\r\n\r\n\0\1\0\6\1\1")
end)

t.test("request without a body has no Content-Length and the default User-Agent", function()
  t.eq(http.request("RECORD", "rtsp://10.0.0.2/42", "RTSP/1.0", { { "CSeq", 1 } }),
    "RECORD rtsp://10.0.0.2/42 RTSP/1.0\r\nUser-Agent: AirPlay/550.10\r\nCSeq: 1\r\n\r\n")
end)

t.test("parser waits for the whole body, then splits messages", function()
  local p = http.parser()
  local a = "RTSP/1.0 200 OK\r\nCSeq: 3\r\nContent-Length: 4\r\nServer: AirTunes\r\n\r\nbody"
  local b = "POST /command RTSP/1.0\r\nCSeq: 7\r\n\r\n"
  p:push(a:sub(1, 30))
  t.eq(p:next(), nil)
  p:push(a:sub(31, -2))
  t.eq(p:next(), nil)
  p:push(a:sub(-1) .. b)
  local m = p:next()
  t.eq(m.code, 200); t.eq(m.protocol, "RTSP/1.0"); t.eq(m.reason, "OK")
  t.eq(m.headers.cseq, "3"); t.eq(m.body, "body")
  local r = p:next()
  t.eq(r.method, "POST"); t.eq(r.path, "/command"); t.eq(r.headers.cseq, "7"); t.eq(r.body, "")
  t.eq(p:next(), nil)
end)

t.test("response for the event channel", function()
  t.eq(http.response("RTSP/1.0", 200, "OK", { { "Content-Length", 0 }, { "CSeq", "7" } }),
    "RTSP/1.0 200 OK\r\nContent-Length: 0\r\nCSeq: 7\r\n\r\n")
end)

t.test("a bad first line is an error", function()
  local p = http.parser()
  p:push("hello\r\n\r\n")
  local m, err = p:next()
  t.eq(m, nil); t.ok(err)
end)
