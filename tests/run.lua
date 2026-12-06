-- Test runner: lua5.3 tests/run.lua [pattern]
-- Runs every tests/test_*.lua (sorted). Exits non-zero on any failure.
-- Set SLOW=1 to include tests marked slow.
package.path = "src/?.lua;tests/?.lua;" .. package.path

local t = require("lib.t")

local filter = arg[1]
local files = {}
local p = io.popen("ls tests/test_*.lua 2>/dev/null")
for f in p:lines() do
  if not filter or f:find(filter, 1, true) then files[#files + 1] = f end
end
p:close()
table.sort(files)

for _, f in ipairs(files) do
  t.begin_file(f)
  local ok, err = pcall(dofile, f)
  if not ok then t.file_error(f, err) end
end

local passed, failed = t.summary()
print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
