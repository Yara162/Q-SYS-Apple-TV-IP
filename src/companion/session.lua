-- The encrypted Companion session after pair-verify: E_OPACK frames sealed
-- with ChaCha20-Poly1305, one nonce counter per direction (counter first,
-- little-endian; the 4-byte frame header is the AAD), carrying OPACK
-- messages {_i = name, _t = type, _c = content, _x = transaction id}.
-- _t is 1 for an event, 2 for a request and 3 for a response.
--
--   local s = session.new(out_key, in_key, write)   write(bytes) -> socket
--   s:request(name, content, on_reply)   on_reply(msg) or on_reply(nil, err)
--                                        (err is the response's _em)
--   s:event(name, content)
--   s:hid(code, pressed)                 _hidC press (true) or release
--   s:on_event(name, fn)                 fn(content, msg)
--   s.on_message                         optional fn(msg) for every message
--   s:receive_task(frame_type, header, payload) -> task: true, or false
--                                        with s.err; incoming frames must
--                                        be handled in arrival order
--   s:pending() -> number of requests awaiting a reply
--   s.defer                              optional fn(f): run f later (on the
--                                        Core, in a fresh timer callback), so
--                                        a reply handler's work does not share
--                                        a callback with the decryption
--
-- Outgoing messages are sealed at once (they are small); large incoming
-- frames (an app list is about 3.5 KB) are decrypted as tasks.

local task = require("task")
local aead = require("crypto.aead")
local opack = require("codec.opack")
local frame = require("codec.frame")
local random = require("runtime.random")

local M = {}

local Session = {}
Session.__index = Session

function M.new(out_key, in_key, write)
  return setmetatable({
    out_key = out_key, in_key = in_key, write = write,
    out_n = 0, in_n = 0,
    xid = (string.unpack("<I2", random.bytes(2))),
    replies = {}, handlers = {}, waiting = 0,
  }, Session)
end

-- Seal an OPACK payload into an E_OPACK frame and advance the counter.
function Session:seal_frame(plain)
  local header = frame.header(frame.T.e_opack, #plain + 16)
  local sealed = aead.seal(self.out_key, aead.counter_nonce(self.out_n), plain, header)
  self.out_n = self.out_n + 1
  return header .. sealed
end

function Session:send(msg)
  self.write(self:seal_frame(opack.encode(msg)))
end

local function message(name, msg_type, content, x)
  local d = opack.dict()
  d._i = name
  d._t = msg_type
  d._c = content or opack.dict()
  d._x = x
  return d
end

function Session:next_x()
  self.xid = self.xid + 1
  return self.xid
end

function Session:request(name, content, on_reply)
  local x = self:next_x()
  if on_reply then
    self.replies[x] = on_reply
    self.waiting = self.waiting + 1
  end
  self:send(message(name, 2, content, x))
  return x
end

function Session:event(name, content)
  self:send(message(name, 1, content, self:next_x()))
end

function Session:hid(code, pressed)
  local c = opack.dict()
  c._hBtS = pressed and 1 or 2
  c._hidC = code
  self:request("_hidC", c, nil)
end

function Session:on_event(name, fn)
  self.handlers[name] = fn
end

function Session:pending()
  return self.waiting
end

function Session:dispatch(msg)
  if self.on_message then self.on_message(msg) end
  if type(msg) ~= "table" then return end
  if msg._t == 3 then
    local cb = self.replies[msg._x]
    if cb then
      self.replies[msg._x] = nil
      self.waiting = self.waiting - 1
      if msg._em then cb(nil, tostring(msg._em)) else cb(msg) end
    end
  elseif msg._t == 1 then
    local h = self.handlers[msg._i]
    if h then h(msg._c, msg) end
  end
end

function Session:receive_task(frame_type, header, payload)
  if frame_type ~= frame.T.e_opack then
    self.err = "unexpected frame type " .. tostring(frame_type)
    return task.value(false)
  end
  -- Take this frame's counter now: frames are handed over in arrival order.
  local n = self.in_n
  self.in_n = n + 1
  return task.seq({
    function() return aead.open_task(self.in_key, aead.counter_nonce(n), payload, header) end,
    { function(plain)
        if not plain then
          self.err = "frame failed authentication"
          return false
        end
        local msg, err = opack.decode(plain)
        if msg == nil then
          self.err = err
          return false
        end
        if self.defer then
          self.defer(function() self:dispatch(msg) end)
        else
          self:dispatch(msg)
        end
        return true
      end, opack.decode_cost(#payload) + 2000 },
  })
end

return M
