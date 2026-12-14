-- OpenOS installer. Keep each revision and its two checksums in sync.
local tool = (...) or "solid"
assert(tool == "solid" or tool == "molten", "Choose solid or molten")
local revision = "066108c0b8e89d750d78edd130a81d414facf89c"
local expectedSize, expectedAdler = 189502, 2127488512
if tool == "molten" then
  revision = "90ed31baf46e4f9370792a233ba7314b394c1d84"
  expectedSize, expectedAdler = 111096, 1879037248
end
local url = "https://raw.githubusercontent.com/gisi1037/OC-Solidifier/" .. revision .. "/" .. tool .. ".lua"
local fs = require("filesystem")
local internet = require("internet")
local target = "/bin/" .. tool .. ".lua"

local function unused(path)
  local name, i = path, 0
  while fs.exists(name) do
    i = i + 1
    name = path .. "." .. i
  end
  return name
end

-- Re-read the file from disk. A successful HTTP request alone doesn't mean
-- every buffered write reached disk.
local function verify(path)
  if fs.size(path) ~= expectedSize then return false end
  local file = assert(io.open(path, "rb"))
  local a, b, count = 1, 0, 0
  while true do
    local chunk = file:read(4096)
    if not chunk or #chunk == 0 then break end
    for i = 1, #chunk do
      a = (a + chunk:byte(i)) % 65521
      b = (b + a) % 65521
    end
    count = count + #chunk
    os.sleep(0)
  end
  file:close()
  return count == expectedSize and b * 65536 + a == expectedAdler
end

if fs.exists(target) and verify(target) then
  print("Already installed and verified. Run " .. tool .. " list")
  return
end

local stage = unused(target .. ".part")
local file, response
local ok, reason = pcall(function()
  print("Downloading " .. expectedSize .. " bytes to /bin ...")
  response = internet.request(url, nil, {["user-agent"]="OpenComputers/OC-Solidifier"})
  file = assert(io.open(stage, "wb"))
  local total = 0
  for chunk in response do
    total = total + #chunk
    assert(total <= expectedSize, "Unexpected download size")
    assert(file:write(chunk))
  end
  file:close()
  file = nil
  assert(verify(stage), "Incomplete download or checksum mismatch. Check free space with df.")
  assert(loadfile(stage))
end)
if not ok then
  if response then pcall(function() response.close() end) end
  if file then pcall(function() file:close() end) end
  if fs.exists(stage) then fs.remove(stage) end
  error("Install stopped. Original untouched. " .. tostring(reason), 0)
end

local backup
if fs.exists(target) then
  backup = unused(target .. ".bak")
  assert(fs.rename(target, backup))
  print("Previous copy saved at " .. backup)
end
local moved, err = fs.rename(stage, target)
if not moved then
  if backup then assert(fs.rename(backup, target), "Restore manually from " .. backup) end
  error("Install failed: " .. tostring(err), 0)
end
print("Verified and installed. Run " .. tool .. " list")
