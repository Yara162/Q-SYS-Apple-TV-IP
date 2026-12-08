-- HTTP/RTSP messages on AirPlay 2 connections, formatted like pyatv's
-- support/http.py (_format_message) and parsed incrementally.
--
--   http.request(method, uri, protocol, headers, body) -> bytes
--       headers: list of {name, value}, written in order after
--       User-Agent (unless given), Content-Type and Content-Length (only
--       with a body; Content-Type comes from the headers list)
--   http.response(protocol, code, reason, headers) -> bytes   (no body)
--   local p = http.parser()
--   p:push(bytes); p:next() -> message | nil, err
--       message = { start = first line, protocol, code, reason (responses),
--                   method, path (requests), headers = {lower-case name =
--                   value}, body }

local M = {}

M.USER_AGENT = "AirPlay/550.10"

function M.request(method, uri, protocol, headers, body)
  local lines = { method .. " " .. uri .. " " .. protocol }
  local has_ua = false
  for _, h in ipairs(headers or {}) do
    if h[1]:lower() == "user-agent" then has_ua = true end
  end
  if not has_ua then lines[#lines + 1] = "User-Agent: " .. M.USER_AGENT end
  if body and #body > 0 then lines[#lines + 1] = "Content-Length: " .. #body end
  for _, h in ipairs(headers or {}) do lines[#lines + 1] = h[1] .. ": " .. tostring(h[2]) end
  return table.concat(lines, "\r\n") .. "\r\n\r\n" .. (body or "")
end

function M.response(protocol, code, reason, headers)
  local lines = { protocol .. " " .. code .. " " .. reason }
  for _, h in ipairs(headers or {}) do lines[#lines + 1] = h[1] .. ": " .. tostring(h[2]) end
  return table.concat(lines, "\r\n") .. "\r\n\r\n"
end

local Parser = {}
Parser.__index = Parser

function M.parser()
  return setmetatable({ buf = "" }, Parser)
end

function Parser:push(bytes)
  self.buf = self.buf .. bytes
end

function Parser:next()
  local stop = self.buf:find("\r\n\r\n", 1, true)
  if not stop then
    if #self.buf > 65536 then return nil, "http: header too long" end
    return nil
  end
  local head = self.buf:sub(1, stop - 1)
  local msg = { headers = {} }
  local first = true
  for line in (head .. "\r\n"):gmatch("(.-)\r\n") do
    if first then
      msg.start = line
      first = false
    else
      local k, v = line:match("^([^:]+):%s*(.-)%s*$")
      if k then msg.headers[k:lower()] = v end
    end
  end
  local len = tonumber(msg.headers["content-length"] or "0")
  if not len or len < 0 then return nil, "http: bad Content-Length" end
  if #self.buf < stop + 3 + len then return nil end
  msg.body = self.buf:sub(stop + 4, stop + 3 + len)
  self.buf = self.buf:sub(stop + 4 + len)
  local proto, code, reason = msg.start:match("^(%u+/[%d.]+) (%d+) ?(.*)$")
  if proto then
    msg.protocol, msg.code, msg.reason = proto, tonumber(code), reason
  else
    local method, path, p = msg.start:match("^([%u_]+) (%S+) (%u+/[%d.]+)$")
    if not method then return nil, "http: bad first line: " .. msg.start end
    msg.method, msg.path, msg.protocol = method, path, p
  end
  return msg
end

return M
