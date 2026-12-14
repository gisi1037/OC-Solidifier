-- OpenOS installer. Update these three constants together for each release.
local revision = "b648a01d14bcc3a4c21320f0d0357230fc6f9d7a"
local expectedSize, expectedAdler = 188409, 2057537695
local url = "https://raw.githubusercontent.com/gisi1037/OC-Solidifier/" .. revision .. "/solid.lua"
local fs = require("filesystem")
local internet = require("internet")
local target = "/bin/solid.lua"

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
  print("Already installed and verified. Run solid list")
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
print("Verified and installed. Run solid list")
