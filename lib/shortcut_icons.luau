local ShortcutIcons = {}
local failedUntil = {}

local PNG_SIGNATURE = "\137PNG\r\n\26\n"
local MAX_RESOURCE_SIZE = 8 * 1024 * 1024

local function u32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  if not d then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function be32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  if not d then return nil end
  return a * 16777216 + b * 65536 + c * 256 + d
end

local function pngSize(data)
  if type(data) ~= "string" or #data < 45 or #data > MAX_RESOURCE_SIZE or data:sub(1, 8) ~= PNG_SIGNATURE
      or data:sub(9, 12) ~= "\0\0\0\13" or data:sub(13, 16) ~= "IHDR"
      or data:sub(-12) ~= "\0\0\0\0IEND\174\66\96\130" then
    return nil
  end
  local width, height = be32(data, 17), be32(data, 21)
  if width and height and width >= 32 and height >= 32 and width <= 4096 and height <= 4096 then
    return width * height
  end
end

local function icoPng(data)
  if #data < 6 or data:sub(1, 4) ~= "\0\0\1\0" then return nil end
  local count = data:byte(5) + data:byte(6) * 256
  if count > 256 or 6 + count * 16 > #data then return nil end
  local best, bestSize
  for index = 0, count - 1 do
    local entry = 7 + index * 16
    local size, offset = u32(data, entry + 8), u32(data, entry + 12)
    if size and offset and size <= MAX_RESOURCE_SIZE and offset + size <= #data then
      local image = data:sub(offset + 1, offset + size)
      local area = pngSize(image)
      if area and (not bestSize or area > bestSize) then
        best, bestSize = image, area
      end
    end
  end
  return best
end

local function savePng(path, image)
  if not pngSize(image) then return nil end
  if noctalia.writeFile(path, image) then return path end
end

local function fromZip(path, destination, done)
  if not noctalia.commandExists("unzip") then done(nil); return end
  if not noctalia.runAsync({ "unzip", "-Z", "-1", path }, function(result)
    if result.exitCode ~= 0 or result.stdoutTruncated then done(nil); return end
    local best, bestSize
    for name in result.stdout:gmatch("[^\r\n]+") do
      local size = tonumber(name:match("^(%d+)%.png$"))
      if size and size >= 32 and (not bestSize or size > bestSize) then
        best, bestSize = name, size
      end
    end
    if not best or not noctalia.runAsync({ "unzip", "-p", path, best }, function(extracted)
      if extracted.exitCode == 0 and not extracted.stdoutTruncated then
        done(savePng(destination, extracted.stdout))
      else
        done(nil)
      end
    end) then done(nil) end
  end) then done(nil) end
end

local function convert(path, destination, done)
  if not noctalia.readFileAsync(path, function(data, err)
    if not data then
      if err == "file too large" then
        fromZip(path, destination, done)
      else
        done(nil)
      end
    elseif data:sub(1, 4) == "PK\3\4" then
      fromZip(path, destination, done)
    elseif data:sub(1, 4) == "\0\0\1\0" then
      done(savePng(destination, icoPng(data)))
    else
      done(nil)
    end
  end) then done(nil) end
end

function ShortcutIcons.resolve(appid, cacheRoot, resource, done)
  local directory = noctalia.pluginDataDir()
  if not directory then done(nil); return end
  directory = directory .. "/shortcut-icons"
  if not noctalia.mkdirAll(directory) then done(nil); return end
  local output = directory .. "/" .. appid .. "-" .. resource.hash .. ".png"
  local file = resource.hash .. "." .. resource.format
  local localPath = cacheRoot .. "/steam/games/" .. file
  local function download()
    local failureKey = appid .. ":" .. file
    if (failedUntil[failureKey] and os.time() < failedUntil[failureKey]) then
      done(nil)
      return
    end
    local archive = directory .. "/" .. file
    local function useArchive()
      convert(archive, output, function(image)
        if not image then
          noctalia.removeFile(archive)
          failedUntil[failureKey] = os.time() + 300
        else
          failedUntil[failureKey] = nil
        end
        done(image)
      end)
    end
    if noctalia.fileExists(archive) then useArchive(); return end
    local url = "https://media.steampowered.com/steamcommunity/public/images/apps/" .. appid .. "/" .. file
    if not noctalia.download(url, archive, function(ok)
      local info = ok and noctalia.fileInfo(archive)
      if info and not info.isDir and info.size <= MAX_RESOURCE_SIZE then
        useArchive()
      else
        noctalia.removeFile(archive)
        failedUntil[failureKey] = os.time() + 300
        done(nil)
      end
    end) then
      failedUntil[failureKey] = os.time() + 300
      done(nil)
    end
  end
  local function resolveUncached()
    if noctalia.fileExists(localPath) then
      convert(localPath, output, function(image)
        if image then done(image) else download() end
      end)
    else
      download()
    end
  end
  if noctalia.fileExists(output) then
    if not noctalia.readFileAsync(output, function(image)
      if pngSize(image) then
        done(output)
      else
        noctalia.removeFile(output)
        resolveUncached()
      end
    end) then resolveUncached() end
  else
    resolveUncached()
  end
end

return ShortcutIcons
