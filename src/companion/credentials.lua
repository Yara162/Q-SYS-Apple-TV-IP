-- Pairing credentials in pyatv's string format, so a pyatv pairing can be
-- pasted straight into the plugin:
--   hex(ltpk):hex(ltsk):hex(atv_id):hex(client_id)
-- ltpk      the Apple TV's long-term Ed25519 public key (32 bytes)
-- ltsk      our long-term Ed25519 private seed (32 bytes)
-- atv_id    the Apple TV's pairing identifier
-- client_id our pairing identifier (a UUID string)
--
--   credentials.parse(s) -> {ltpk, ltsk, atv_id, client_id} | nil, err
--   credentials.format(c) -> string

local M = {}

local function unhex(h)
  if #h % 2 ~= 0 or h:find("[^%x]") then return nil end
  return (h:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
end

local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

function M.parse(s)
  if type(s) ~= "string" then return nil, "credentials missing" end
  s = s:match("^%s*(.-)%s*$")
  local fields = {}
  for f in (s .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = f end
  if #fields ~= 4 then return nil, "credentials need 4 fields separated by ':'" end
  local bin = {}
  for i, f in ipairs(fields) do
    bin[i] = unhex(f)
    if not bin[i] or #bin[i] == 0 then return nil, "credentials field " .. i .. " is not hex" end
  end
  if #bin[1] ~= 32 or #bin[2] ~= 32 then return nil, "credentials keys must be 32 bytes" end
  return { ltpk = bin[1], ltsk = bin[2], atv_id = bin[3], client_id = bin[4] }
end

function M.format(c)
  return table.concat({ hex(c.ltpk), hex(c.ltsk), hex(c.atv_id), hex(c.client_id) }, ":")
end

return M
