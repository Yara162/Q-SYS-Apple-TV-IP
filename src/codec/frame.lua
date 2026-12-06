-- Companion protocol framing: 1-byte frame type, 3-byte big-endian payload
-- length, then the payload. For encrypted frames the length includes the
-- 16-byte Poly1305 tag, and the 4-byte header is the AEAD's associated data,
-- which is why the reader hands the header back with each frame.
--
--   frame.T                     frame type numbers (pyatv FrameType)
--   frame.header(type, length)  -> 4 bytes
--   local r = frame.reader()
--   r:push(bytes)               append data as it arrives from the socket
--   r:next()                    -> type, header, payload; or nil if no
--                                  complete frame is buffered yet
--   r:buffered()                -> number of bytes waiting

local M = {}

M.T = {
  noop = 1, ps_start = 3, ps_next = 4, pv_start = 5, pv_next = 6,
  u_opack = 7, e_opack = 8, p_opack = 9,
}

local HEADER_LEN = 4

function M.header(frame_type, length)
  assert(frame_type >= 0 and frame_type <= 255, "frame: type must be 0..255")
  if length < 0 or length > 0xFFFFFF then error("frame: length out of range") end
  return string.char(frame_type) .. string.pack(">I3", length)
end

local Reader = {}
Reader.__index = Reader

function M.reader()
  return setmetatable({ buf = "", pos = 1 }, Reader)
end

function Reader:push(data)
  -- Drop consumed bytes once they make up most of the buffer.
  if self.pos > 1 and self.pos > #self.buf // 2 then
    self.buf = self.buf:sub(self.pos)
    self.pos = 1
  end
  self.buf = self.buf .. data
end

function Reader:buffered()
  return #self.buf - self.pos + 1
end

function Reader:next()
  if self:buffered() < HEADER_LEN then return nil end
  local header = self.buf:sub(self.pos, self.pos + HEADER_LEN - 1)
  local length = string.unpack(">I3", header, 2)
  if self:buffered() < HEADER_LEN + length then return nil end
  local start = self.pos + HEADER_LEN
  local payload = self.buf:sub(start, start + length - 1)
  self.pos = start + length
  return header:byte(1), header, payload
end

return M
