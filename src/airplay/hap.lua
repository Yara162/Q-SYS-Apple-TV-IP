-- HAP framing for AirPlay 2 connections after pair-verify (pyatv
-- auth/hap_session.py): plaintext goes in blocks of at most 1024 bytes, each
-- sent as a 2-byte little-endian length (also the AAD), then the
-- ChaCha20-Poly1305 ciphertext and tag. Each direction counts its blocks
-- from 0 (aead.hap_nonce).
--
--   local h = hap.new(out_key, in_key)
--   h:seal(plain) -> bytes          outgoing data, sealed at once (requests
--                                   and commands are small)
--   h:seal_task(plain) -> task      the same, as a task: bytes
--   h:receive_task(bytes) -> task   buffer incoming bytes and decrypt every
--                                   complete block; result: the plaintext
--                                   ("" if no block is complete yet), or
--                                   false if a block fails authentication.
--                                   Call in arrival order: counters are taken
--                                   when the task is made.
--   h:buffered() -> bytes waiting for the rest of a block

local task = require("task")
local aead = require("crypto.aead")

local M = {}

M.BLOCK = 1024
local TAG = 16

local Hap = {}
Hap.__index = Hap

function M.new(out_key, in_key)
  return setmetatable({ out_key = out_key, in_key = in_key, out_n = 0, in_n = 0, buf = "" }, Hap)
end

function Hap:seal(plain)
  local out = {}
  for pos = 1, #plain, M.BLOCK do
    local block = plain:sub(pos, pos + M.BLOCK - 1)
    local aad = string.pack("<I2", #block)
    out[#out + 1] = aad .. aead.seal(self.out_key, aead.hap_nonce(self.out_n), block, aad)
    self.out_n = self.out_n + 1
  end
  return table.concat(out)
end

-- The same as a task (counters are taken now, so tasks made in order send
-- in order).
function Hap:seal_task(plain)
  local steps, out = {}, {}
  for pos = 1, math.max(#plain, 1), M.BLOCK do
    local block = plain:sub(pos, pos + M.BLOCK - 1)
    local aad = string.pack("<I2", #block)
    local n = self.out_n
    self.out_n = n + 1
    steps[#steps + 1] = function() return aead.seal_task(self.out_key, aead.hap_nonce(n), block, aad) end
    steps[#steps + 1] = function(sealed) out[#out + 1] = aad .. sealed end
  end
  steps[#steps + 1] = function() return table.concat(out) end
  return task.seq(steps)
end

function Hap:buffered()
  return #self.buf
end

function Hap:receive_task(bytes)
  local buf = self.buf .. bytes
  local blocks, pos = {}, 1
  while #buf - pos + 1 >= 2 do
    local len = string.unpack("<I2", buf, pos)
    local stop = pos + 2 + len + TAG - 1
    if stop > #buf then break end
    blocks[#blocks + 1] = { n = self.in_n, aad = buf:sub(pos, pos + 1), sealed = buf:sub(pos + 2, stop) }
    self.in_n = self.in_n + 1
    pos = stop + 1
  end
  self.buf = buf:sub(pos)
  if #blocks == 0 then return task.value("") end
  local plain, steps = {}, {}
  for _, b in ipairs(blocks) do
    steps[#steps + 1] = function(prev)
      if prev == false then return false end
      return aead.open_task(self.in_key, aead.hap_nonce(b.n), b.sealed, b.aad)
    end
    steps[#steps + 1] = function(p)
      if not p then return false end
      plain[#plain + 1] = p
      return true
    end
  end
  steps[#steps + 1] = function(ok)
    if not ok then return false end
    return table.concat(plain)
  end
  return task.seq(steps)
end

return M
