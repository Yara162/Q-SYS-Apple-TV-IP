-- Text input on the Apple TV (Apple's "RTI", remote text input), as pyatv
-- 0.18.0 does it over Companion (protocols/companion/api.py,
-- text_input_command; plist_payloads/rti_text_operations.py).
--
-- Each operation restarts the text-input session (_tiStop, then _tiStart),
-- whose reply carries _tiD: an NSKeyedArchiver plist with the session id
-- and the field's current text. It then sends _tiC events with pyatv's two
-- payloads: clear, and insert text. No _tiD means no text field is active.
--
--   keyboard.clear_payload(session_uuid) -> bplist bytes
--   keyboard.insert_payload(session_uuid, text) -> bplist bytes
--   keyboard.read_state(tiD) -> session_uuid, text  (nil if not a text session)
--   keyboard.drop_last_char(text) -> text           (UTF-8 aware)
--   keyboard.run(session, op, arg, done)
--       op: "append" | "set" | "clear" | "backspace"; done(text) with the
--       field's new text, or done(nil, err) ("no text field" when none)

local bplist = require("codec.bplist")
local opack = require("codec.opack")

local M = {}

local D, U, A = bplist.dict, bplist.uid, bplist.array

local function class(name)
  return D({ { "$classname", name }, { "$classes", A({ name, "NSObject" }) } })
end

local function archive(objects)
  return bplist.encode(D({
    { "$version", 100000 },
    { "$archiver", "RTIKeyedArchiver" },
    { "$top", D({ { "textOperations", U(1) } }) },
    { "$objects", A(objects) },
  }))
end

function M.clear_payload(session_uuid)
  return archive({
    "$null",
    D({ { "$class", U(7) }, { "targetSessionUUID", U(5) }, { "keyboardOutput", U(2) }, { "textToAssert", U(4) } }),
    D({ { "$class", U(3) } }),
    class("TIKeyboardOutput"),
    "",
    D({ { "NS.uuidbytes", bplist.data(session_uuid) }, { "$class", U(6) } }),
    class("NSUUID"),
    class("RTITextOperations"),
  })
end

function M.insert_payload(session_uuid, text)
  return archive({
    "$null",
    D({ { "keyboardOutput", U(2) }, { "$class", U(7) }, { "targetSessionUUID", U(5) } }),
    D({ { "insertionText", U(3) }, { "$class", U(4) } }),
    text,
    class("TIKeyboardOutput"),
    D({ { "NS.uuidbytes", bplist.data(session_uuid) }, { "$class", U(6) } }),
    class("NSUUID"),
    class("RTITextOperations"),
  })
end

function M.read_state(tiD)
  local a = bplist.decode(tiD)
  if not a then return nil end
  local uuid = bplist.archive_get(a, { "sessionUUID" })
  if bplist.is_data(uuid) then uuid = uuid.data end
  if type(uuid) ~= "string" then return nil end
  local text = bplist.archive_get(a, { "documentState", "docSt", "contextBeforeInput" })
  if type(text) ~= "string" then text = "" end
  return uuid, text
end

function M.drop_last_char(text)
  local last = utf8.offset(text, -1)
  if not last then return text:sub(1, -2) end
  return text:sub(1, last - 1)
end

-- The _tiD bytes of a _tiStart reply (or _tiStarted event), if any.
function M.tiD_of(content)
  local d = type(content) == "table" and content._tiD
  if opack.kind(d) == "bytes" then return d.data end
  if type(d) == "string" then return d end
  return nil
end

local function ti_event(session, payload)
  local c = opack.dict()
  c._tiV = 1
  c._tiD = opack.bytes(payload)
  session:event("_tiC", c)
end

function M.run(session, op, arg, done)
  session:request("_tiStop", opack.dict(), function()
    session:request("_tiStart", opack.dict(), function(msg, err)
      if not msg then return done(nil, err) end
      local tiD = M.tiD_of(msg._c)
      local uuid, current
      if tiD then uuid, current = M.read_state(tiD) end
      if not uuid then return done(nil, "no text field") end
      local new_text
      if op == "append" then
        new_text = current .. arg
        ti_event(session, M.insert_payload(uuid, arg))
      else
        if op == "set" then new_text = arg
        elseif op == "clear" then new_text = ""
        else new_text = M.drop_last_char(current) end -- backspace
        ti_event(session, M.clear_payload(uuid))
        if new_text ~= "" then ti_event(session, M.insert_payload(uuid, new_text)) end
      end
      done(new_text)
    end)
  end)
end

return M
