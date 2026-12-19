local serial = require("./serial.luau")
local IconTheme = {}
local pending = {}
local working = false
local published = {}
local RECHECK_SECONDS = 300

local PNG_SIGNATURE = "\137PNG\r\n\26\n"
local MAX_IMAGE_SIZE = 8 * 1024 * 1024

local function enabled()
  return noctalia.getConfig("publish_hicolor_icons") ~= false
end

local function u32(data, at)
  local a, b, c, d = data:byte(at, at + 3)
  if d then
    return a + b * 256 + c * 65536 + d * 16777216
  end
  return nil
end

local function be32(data, at)
  local a, b, c, d = data:byte(at, at + 3)
  if d then
    return a * 16777216 + b * 65536 + c * 256 + d
  end
  return nil
end

local function pngDimensions(data)
  if
    not data
    or #data < 45
    or #data > MAX_IMAGE_SIZE
    or data:sub(1, 8) ~= PNG_SIGNATURE
    or data:sub(9, 16) ~= "\0\0\0\13IHDR"
    or data:sub(-12) ~= "\0\0\0\0IEND\174\66\96\130"
  then
    return nil
  end
  local width, height = be32(data, 17), be32(data, 21)
  if width and height and width >= 16 and height >= 16 and width <= 1024 and height <= 1024 then
    return width, height
  end
  return nil
end

local function icoFrames(data)
  if not data or #data < 22 or data:sub(1, 4) ~= "\0\0\1\0" then
    return {}
  end
  local count = data:byte(5) + data:byte(6) * 256
  if count == 0 or count > 256 or 6 + count * 16 > #data then
    return {}
  end
  local frames = {}
  for index = 0, count - 1 do
    local entry = 7 + index * 16
    local width, height = data:byte(entry, entry + 1)
    width, height = width == 0 and 256 or width, height == 0 and 256 or height
    local bpp = data:byte(entry + 6) + data:byte(entry + 7) * 256
    local length, offset = u32(data, entry + 8), u32(data, entry + 12)
    if length and length > 0 and offset >= 6 + count * 16 and offset + length <= #data then
      local image = data:sub(offset + 1, offset + length)
      local pngWidth, pngHeight = pngDimensions(image)
      if pngWidth then
        width, height = pngWidth, pngHeight
      end
      if width == height and width >= 16 and width <= 1024 then
        local key = tostring(width)
        local previous = frames[key]
        if not previous or bpp > previous.bpp or (bpp == previous.bpp and pngWidth and not previous.png) then
          frames[key] = { index = index, bpp = bpp, png = pngWidth and image or nil, size = width }
        end
      end
    end
  end
  local selected = {}
  for _, frame in pairs(frames) do
    selected[#selected + 1] = frame
  end
  table.sort(selected, function(a, b)
    return a.size < b.size
  end)
  return selected
end

local function dataHome()
  local home = noctalia.getenv("XDG_DATA_HOME")
  if home and home:sub(1, 1) == "/" then
    return home
  end
  return noctalia.expandPath("~/.local/share")
end

local function ensureThemeIndex(done)
  local themeRoot = dataHome() .. "/icons/hicolor"
  if not noctalia.mkdirAll(themeRoot) then
    done()
    return
  end
  if noctalia.fileExists(themeRoot .. "/index.theme") then
    done()
    return
  end
  local dirs = noctalia.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
  for base in dirs:gmatch("[^:]+") do
    if base:sub(1, 1) == "/" then
      local index = base .. "/icons/hicolor/index.theme"
      if noctalia.fileExists(index) then
        if
          not noctalia.runAsync({ "ln", "-s", "--", index, themeRoot .. "/index.theme" }, function()
            done()
          end)
        then
          done()
        end
        return
      end
    end
  end
  done()
end

local function savePng(path, data, size)
  local width, height = pngDimensions(data)
  if width ~= size or height ~= size then
    return false
  end
  local temporary = path .. "-ready"
  if not noctalia.writeFile(temporary, data) then
    return false
  end
  if noctalia.renameFile(temporary, path) then
    return true
  end
  noctalia.removeFile(temporary)
  return false
end

local function linkIcon(appid, size, source, directoryRoot, canPublish, done)
  if not canPublish() then
    done()
    return
  end
  local directory = dataHome() .. "/icons/hicolor/" .. size .. "x" .. size .. "/apps"
  if not noctalia.mkdirAll(directory) then
    done()
    return
  end
  local link = directory .. "/steam_app_" .. appid .. ".png"
  if
    not noctalia.runAsync({ "readlink", "--", link }, function(result)
      if not canPublish() then
        done()
        return
      end
      if result.exitCode == 0 then
        local previous = result.stdout:gsub("\n$", "")
        local ownedPrefix = directoryRoot .. "/theme-" .. appid .. "-"
        if previous:sub(1, #ownedPrefix) ~= ownedPrefix then
          done()
          return
        end
        if previous == source then
          done(true)
          return
        end
        if
          not noctalia.runAsync({ "ln", "-sfnT", "--", source, link }, function(created)
            done(created.exitCode == 0)
          end)
        then
          done()
        end
      elseif noctalia.fileExists(link) then
        done()
      elseif
        not noctalia.runAsync({ "ln", "-s", "--", source, link }, function(created)
          done(created.exitCode == 0)
        end)
      then
        done()
      end
    end)
  then
    done()
  end
end

local function publish(task, done)
  local appid, resource, path = task.appid, task.resource, task.path
  local function canPublish()
    return enabled() and task.isVisible()
  end
  if not canPublish() then
    done()
    return
  end
  local key = resource.hash .. "-" .. resource.format
  local cached = published[appid]
  if cached and cached.key == key and cached.untilTime > os.time() then
    done()
    return
  end
  published[appid] = nil
  local directory = noctalia.pluginDataDir()
  if not directory or not appid:match("^%d+$") or not resource.hash:match("^[0-9a-fA-F]+$") then
    done()
    return
  end
  directory = directory .. "/theme-icons"
  if not noctalia.mkdirAll(directory) then
    done()
    return
  end
  if
    not noctalia.readFileAsync(path, function(data)
      if not data or not canPublish() then
        done()
        return
      end
      local frames
      if pngDimensions(data) then
        local width, height = pngDimensions(data)
        frames = width == height and { { size = width, png = data } } or {}
      else
        frames = icoFrames(data)
      end
      local index, linked = 1, 0
      local function nextFrame()
        if not canPublish() then
          done()
          return
        end
        local frame = frames[index]
        if not frame then
          if linked > 0 and linked == #frames then
            published[appid] = { key = key, untilTime = os.time() + RECHECK_SECONDS }
          end
          done()
          return
        end
        index = index + 1
        local size = frame.size
        local output = directory .. "/theme-" .. appid .. "-" .. resource.hash .. "-" .. resource.format .. "-" .. size
        local function ready()
          linkIcon(appid, size, output, directory, canPublish, function(success)
            if success then
              linked = linked + 1
            end
            nextFrame()
          end)
        end
        local function generate()
          if not canPublish() then
            done()
            return
          end
          if frame.png then
            if savePng(output, frame.png, size) then
              ready()
            else
              nextFrame()
            end
          elseif noctalia.commandExists("magick") then
            local temporary = output .. "-ready"
            if
              not noctalia.runAsync(
                { "magick", path .. "[" .. frame.index .. "]", "PNG32:" .. temporary },
                function(result)
                  if result.exitCode ~= 0 then
                    noctalia.removeFile(temporary)
                    nextFrame()
                    return
                  end
                  if
                    not noctalia.readFileAsync(temporary, function(image)
                      local width, height = pngDimensions(image)
                      if
                        canPublish()
                        and width == size
                        and height == size
                        and noctalia.renameFile(temporary, output)
                      then
                        ready()
                      else
                        noctalia.removeFile(temporary)
                        nextFrame()
                      end
                    end)
                  then
                    noctalia.removeFile(temporary)
                    nextFrame()
                  end
                end
              )
            then
              nextFrame()
            end
          else
            nextFrame()
          end
        end
        if noctalia.fileExists(output) then
          if
            not noctalia.readFileAsync(output, function(image)
              local width, height = pngDimensions(image)
              if width == size and height == size then
                ready()
              else
                generate()
              end
            end)
          then
            generate()
          end
        else
          generate()
        end
      end
      ensureThemeIndex(nextFrame)
    end)
  then
    done()
  end
end

local function cleanup(installed, current, done)
  for appid, cached in pairs(published) do
    if not installed[appid] or (current[appid] and current[appid] ~= cached.key) then
      published[appid] = nil
    end
  end
  local root = noctalia.pluginDataDir()
  if not root then
    done()
    return
  end
  local directory = root .. "/theme-icons"
  local names = noctalia.listDir(directory)
  if not names then
    done()
    return
  end
  local index = 1
  local function nextFile()
    while names[index] do
      local name = names[index]
      index = index + 1
      local appid, hash, format, size = name:match("^theme%-(%d+)%-(%x+)%-([a-z]+)%-(%d+)$")
      if appid and (not installed[appid] or (current[appid] and current[appid] ~= hash .. "-" .. format)) then
        local source = directory .. "/" .. name
        local link = dataHome() .. "/icons/hicolor/" .. size .. "x" .. size .. "/apps/steam_app_" .. appid .. ".png"
        if
          noctalia.runAsync({ "readlink", "--", link }, function(result)
            local pointsHere = result.exitCode == 0 and result.stdout:gsub("\n$", "") == source
            if not pointsHere or (not installed[appid] and noctalia.removeFile(link)) then
              noctalia.removeFile(source)
            end
            nextFile()
          end)
        then
          return
        end
      end
    end
    done()
  end
  nextFile()
end

local advance = serial(function(nextTask)
  local task = table.remove(pending, 1)
  if not task then
    working = false
    return
  end
  if task.installed then
    cleanup(task.installed, task.current, nextTask)
  else
    publish(task, nextTask)
  end
end)

function IconTheme.publish(appid, resource, path, isVisible)
  if not enabled() or not isVisible() then
    return
  end
  pending[#pending + 1] = { appid = appid, resource = resource, path = path, isVisible = isVisible }
  if not working then
    working = true
    advance()
  end
end

function IconTheme.cleanup(apps, current)
  local installed = {}
  if enabled() then
    for _, app in ipairs(apps) do
      installed[app.appid] = true
    end
  end
  pending[#pending + 1] = { installed = installed, current = current or {} }
  if not working then
    working = true
    advance()
  end
end

return IconTheme
