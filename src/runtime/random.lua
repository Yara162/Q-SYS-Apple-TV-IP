-- Secure random bytes. On the Q-SYS Core this uses Crypto.GetRandomBytes,
-- whose output format the docs do not state: a binary result of the right
-- length is used as is, a hex result of twice the length is decoded, and
-- anything else is an error (never a silent weak fallback). On a PC it reads
-- /dev/urandom. Tests can inject a source with random.set_source(fn).
--
--   random.bytes(n) -> n bytes

local M = {}

local source

local function default_source(n)
  if type(Crypto) == "table" and Crypto.GetRandomBytes then
    return Crypto.GetRandomBytes(n)
  end
  local f = io.open("/dev/urandom", "rb")
  if not f then error("random: no secure random source") end
  local s = f:read(n)
  f:close()
  return s
end

function M.set_source(fn) source = fn end

function M.bytes(n)
  local s = (source or default_source)(n)
  if type(s) == "string" and #s == n then return s end
  if type(s) == "string" and #s == 2 * n and not s:find("[^%x]") then
    return (s:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
  end
  error(string.format("random: source returned %s of length %s for %d bytes",
    type(s), type(s) == "string" and #s or "?", n))
end

return M
