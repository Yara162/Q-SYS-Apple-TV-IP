-- TLV8 as used by HomeKit-style pairing: 1-byte type, 1-byte length, value.
-- Values longer than 255 bytes are split into consecutive items of the same
-- type; decoding joins repeated types back together (as pyatv does).
--
--   tlv8.encode({ {type, value}, ... }) -> bytes   (items encoded in order)
--   tlv8.decode(bytes) -> { [type] = value }, or nil, error

local M = {}

M.T = {
  method = 0x00, identifier = 0x01, salt = 0x02, public_key = 0x03,
  proof = 0x04, encrypted_data = 0x05, state = 0x06, error = 0x07,
  backoff = 0x08, signature = 0x0A, name = 0x11, flags = 0x13,
}

function M.encode(items)
  local out = {}
  for _, item in ipairs(items) do
    local tag, value = item[1], item[2]
    assert(tag >= 0 and tag <= 255, "tlv8: type must be 0..255")
    if #value == 0 then
      out[#out + 1] = string.char(tag, 0)
    else
      for pos = 1, #value, 255 do
        local chunk = value:sub(pos, pos + 254)
        out[#out + 1] = string.char(tag, #chunk) .. chunk
      end
    end
  end
  return table.concat(out)
end

function M.decode(data)
  local result, pos = {}, 1
  while pos <= #data do
    if pos + 1 > #data then return nil, "tlv8: truncated header" end
    local tag, len = data:byte(pos, pos + 1)
    if pos + 1 + len > #data then return nil, "tlv8: truncated value" end
    local value = data:sub(pos + 2, pos + 1 + len)
    result[tag] = (result[tag] or "") .. value
    pos = pos + 2 + len
  end
  return result
end

return M
