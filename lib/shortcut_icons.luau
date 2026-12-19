local ShortcutIcons = {}
local failedUntil = {}
local unusable = {}
local loaded = false

local PNG_SIGNATURE = "\137PNG\r\n\26\n"
local MAX_RESOURCE_SIZE = 8 * 1024 * 1024
local PARSER_VERSION = 2

local function cacheDirectory()
  local directory = noctalia.pluginDataDir()
  if directory then
    return directory .. "/shortcut-icons"
  end
  return nil
end

function ShortcutIcons.prepare(done)
  if loaded then
    done()
    return
  end
  local directory = cacheDirectory()
  if not directory or not noctalia.mkdirAll(directory) then
    done()
    return
  end
  if
    not noctalia.readFileAsync(directory .. "/unusable.json", function(contents)
      if contents then
        local data = noctalia.json.decode(contents)
        if type(data) == "table" and data.parserVersion == PARSER_VERSION and type(data.unusable) == "table" then
          unusable = data.unusable
        end
      end
      loaded = true
      done()
    end)
  then
    done()
  end
end

local function markUnusable(directory, key, reason)
  unusable[key] = reason
  local contents = noctalia.json.encode({ parserVersion = PARSER_VERSION, unusable = unusable })
  if contents then
    noctalia.writeFile(directory .. "/unusable.json", contents)
  end
end

local function u32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  if not d then
    return nil
  end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function be32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  if not d then
    return nil
  end
  return a * 16777216 + b * 65536 + c * 256 + d
end

local function pngSize(data)
  if
    type(data) ~= "string"
    or #data < 45
    or #data > MAX_RESOURCE_SIZE
    or data:sub(1, 8) ~= PNG_SIGNATURE
    or data:sub(9, 12) ~= "\0\0\0\13"
    or data:sub(13, 16) ~= "IHDR"
    or data:sub(-12) ~= "\0\0\0\0IEND\174\66\96\130"
  then
    return nil
  end
  local width, height = be32(data, 17), be32(data, 21)
  if width and height and width >= 32 and height >= 32 and width <= 4096 and height <= 4096 then
    return width * height
  end
  return nil
end

local function icoSize(data)
  if type(data) ~= "string" or #data < 22 or #data > MAX_RESOURCE_SIZE or data:sub(1, 4) ~= "\0\0\1\0" then
    return nil
  end
  local count = data:byte(5) + data:byte(6) * 256
  if count == 0 or count > 256 or 6 + count * 16 > #data then
    return nil
  end
  local best, bestBpp, bestOffset, bestLength
  for index = 0, count - 1 do
    local entry = 7 + index * 16
    local width, height = data:byte(entry, entry + 1)
    local bpp = data:byte(entry + 6) + data:byte(entry + 7) * 256
    local area = (width == 0 and 256 or width) * (height == 0 and 256 or height)
    local size, offset = u32(data, entry + 8), u32(data, entry + 12)
    if area > (best or 0) or (area == best and bpp > bestBpp) then
      best, bestBpp, bestOffset, bestLength = area, bpp, offset, size
    end
  end
  if
    not best
    or best < 32 * 32
    or bestLength < 40
    or bestOffset < 6 + count * 16
    or bestOffset + bestLength > #data
  then
    return nil
  end
  local image = data:sub(bestOffset + 1, bestOffset + bestLength)
  if image:sub(1, 8) == PNG_SIGNATURE then
    if pngSize(image) then
      return best
    end
  else
    local headerSize = u32(image, 1)
    local width, height = u32(image, 5), u32(image, 9)
    local bpp = image:byte(15) + image:byte(16) * 256
    if
      headerSize
      and headerSize >= 40
      and headerSize <= #image
      and width
      and height
      and width > 0
      and width <= 1024
      and height > 0
      and height <= 2048
      and bpp > 0
    then
      local rows = math.floor(height / 2)
      local stride = math.floor((width * bpp + 31) / 32) * 4
      if rows >= 32 and headerSize + stride * rows <= #image then
        return best
      end
    end
  end
  return nil
end

local function saveFinal(output, image)
  local staging = output .. "-ready"
  if not noctalia.writeFile(staging, image) then
    return nil
  end
  if noctalia.renameFile(staging, output) then
    return output
  end
  noctalia.removeFile(staging)
  return nil
end

local function fromZip(path, done)
  if not noctalia.commandExists("unzip") then
    done(nil)
    return
  end
  if
    not noctalia.runAsync({ "unzip", "-Z", "-1", path }, function(result)
      if result.exitCode ~= 0 or result.stdoutTruncated then
        done(nil)
        return
      end
      local best, bestSize
      for name in result.stdout:gmatch("[^\r\n]+") do
        local size = tonumber(name:match("^(%d+)%.png$"))
        if size and size >= 32 and (not bestSize or size > bestSize) then
          best, bestSize = name, size
        end
      end
      if not best then
        done(nil, "no_supported_png")
        return
      end
      if
        not noctalia.runAsync({ "unzip", "-p", path, best }, function(extracted)
          if extracted.exitCode == 0 and not extracted.stdoutTruncated then
            if pngSize(extracted.stdout) then
              done(extracted.stdout)
            else
              done(nil, "no_supported_png")
            end
          else
            done(nil)
          end
        end)
      then
        done(nil)
      end
    end)
  then
    done(nil)
  end
end

local function inspect(path, format, done)
  if
    not noctalia.readFileAsync(path, function(data, err)
      if not data then
        if err == "file too large" then
          if format == "zip" then
            fromZip(path, done)
          else
            done(nil)
          end
        else
          done(nil)
        end
      elseif format == "zip" then
        if data:sub(1, 4) == "PK\3\4" then
          fromZip(path, done)
        else
          done(nil, "unsupported_format")
        end
      elseif data:sub(1, 4) == "PK\3\4" then
        fromZip(path, done)
      elseif data:sub(1, 4) == "\0\0\1\0" then
        if icoSize(data) then
          done(data)
        else
          done(nil, "invalid_ico")
        end
      else
        done(nil, "unsupported_format")
      end
    end)
  then
    done(nil)
  end
end

function ShortcutIcons.resolve(appid, cacheRoot, resource, isVisible, done)
  if not isVisible() then
    done(nil)
    return
  end
  local directory = cacheDirectory()
  if not directory or not noctalia.mkdirAll(directory) then
    done(nil)
    return
  end
  local output = directory .. "/" .. appid .. "-" .. resource.hash .. "-" .. resource.format
  local file = resource.hash .. "." .. resource.format
  local failureKey = appid .. ":" .. file
  local localPath = cacheRoot .. "/steam/games/" .. file

  local function download()
    if not isVisible() or unusable[failureKey] or (failedUntil[failureKey] and os.time() < failedUntil[failureKey]) then
      done(nil)
      return
    end
    local staging = output .. "-source"
    local url = "https://media.steampowered.com/steamcommunity/public/images/apps/" .. appid .. "/" .. file
    if
      not noctalia.download(url, staging, function(ok)
        if not isVisible() then
          noctalia.removeFile(staging)
          done(nil)
          return
        end
        local info = ok and noctalia.fileInfo(staging)
        if not info or info.isDir or info.size > MAX_RESOURCE_SIZE then
          noctalia.removeFile(staging)
          failedUntil[failureKey] = os.time() + 300
          done(nil)
          return
        end
        inspect(staging, resource.format, function(image, reason)
          noctalia.removeFile(staging)
          if not isVisible() then
            done(nil)
            return
          end
          if image then
            local result = saveFinal(output, image)
            if result then
              failedUntil[failureKey] = nil
            end
            done(result)
          else
            if reason then
              markUnusable(directory, failureKey, reason)
            else
              failedUntil[failureKey] = os.time() + 300
            end
            done(nil)
          end
        end)
      end)
    then
      noctalia.removeFile(staging)
      failedUntil[failureKey] = os.time() + 300
      done(nil)
    end
  end

  local function resolveUncached()
    if not isVisible() then
      done(nil)
      return
    end
    if noctalia.fileExists(localPath) then
      inspect(localPath, resource.format, function(image, reason)
        if not isVisible() then
          done(nil)
          return
        end
        if image then
          if image:sub(1, 4) == "\0\0\1\0" then
            done(localPath)
          else
            local result = saveFinal(output, image)
            if result then
              done(result)
            else
              done(nil)
            end
          end
        elseif resource.format == "zip" and reason == "unsupported_format" then
          done(nil)
        else
          download()
        end
      end)
    else
      download()
    end
  end

  if noctalia.fileExists(output) then
    if
      not noctalia.readFileAsync(output, function(image)
        if not isVisible() then
          done(nil)
          return
        end
        if
          (resource.format == "zip" and pngSize(image))
          or (resource.format ~= "zip" and (pngSize(image) or icoSize(image)))
        then
          done(output)
        else
          noctalia.removeFile(output)
          resolveUncached()
        end
      end)
    then
      resolveUncached()
    end
  else
    resolveUncached()
  end
end

return ShortcutIcons
