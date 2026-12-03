local keyvalues = require("./keyvalues.luau")
local appinfo = require("./appinfo.luau")
local shortcutIcons = require("./shortcut_icons.luau")
local iconTheme = require("./icon_theme.luau")

local SteamLibrary = {}

local function addRoot(roots, seen, path, client)
  if type(path) == "string" and path:sub(1, 1) == "/" and not seen[path] then
    seen[path] = true
    roots[#roots + 1] = { path = path, client = client }
  end
end

local function clientRoots()
  local roots, seen = {}, {}
  local dataHome = noctalia.getenv("XDG_DATA_HOME")
  if dataHome then
    addRoot(roots, seen, dataHome .. "/Steam", "native")
  end
  addRoot(roots, seen, noctalia.expandPath("~/.local/share/Steam"), "native")
  addRoot(roots, seen, noctalia.expandPath("~/.steam/steam"), "native")
  addRoot(roots, seen, noctalia.expandPath("~/.steam/root"), "native")
  addRoot(roots, seen, noctalia.expandPath("~/.var/app/com.valvesoftware.Steam/.local/share/Steam"), "flatpak")
  return roots
end

local function installedApp(contents, appid, library)
  local document, parseError = keyvalues.parse(contents)
  if not document then
    return nil, parseError
  end
  local state = document.AppState
  if type(state) ~= "table" or state.appid ~= appid or type(state.name) ~= "string" or state.name == "" then
    return nil
  end

  local flags = tonumber(state.StateFlags)
  if not flags or flags % 8 < 4 then
    return nil
  end

  local dir = state.installdir
  if type(dir) ~= "string" or dir == "" or dir == "." or dir == ".." or dir:find("/", 1, true) or dir:find("\\", 1, true) then
    return nil
  end
  local installDir = library .. "/steamapps/common/" .. dir
  local info = noctalia.fileInfo(installDir)
  if not info or not info.isDir then
    return nil
  end

  return { appid = appid, name = state.name, installDir = installDir, library = library }
end

-- Reads one file per completion so no query callback parses an entire Steam library.
function SteamLibrary.scanAsync(onApps, onIcon, onFinished)
  local roots = clientRoots()
  local rootPaths = {}
  for _, root in ipairs(roots) do
    rootPaths[root.path] = true
  end
  local libraries, seenLibraries = {}, {}
  local files, apps, errors, seenApps = {}, {}, {}, {}
  local rootIndex, libraryIndex, fileIndex, iconIndex = 1, 1, 1, 1
  local publishedIcons = {}

  local function addLibrary(path, client, cacheRoot)
    if type(path) == "string" and path:sub(1, 1) == "/" and not seenLibraries[path] then
      seenLibraries[path] = true
      libraries[#libraries + 1] = { path = path, client = client, cacheRoot = cacheRoot }
    end
  end

  local function iconPath(cacheRoot, appid)
    local dir = cacheRoot .. "/appcache/librarycache/" .. appid
    local filenames = noctalia.listDir(dir)
    if not filenames then
      return nil
    end
    table.sort(filenames)
    for _, filename in ipairs(filenames) do
      if filename:match("^[0-9a-f]+%.jpg$") and #filename == 44 then
        local path = dir .. "/" .. filename
        local info = noctalia.fileInfo(path)
        if info and not info.isDir then
          return path
        end
      end
    end
    return nil
  end

  local scanRoots, scanLibraries, scanFiles, scanIcons
  function scanIcons()
    local root = roots[iconIndex]
    if not root then
      if #errors == 0 then iconTheme.cleanup(apps, publishedIcons) end
      onFinished(errors)
      return
    end
    iconIndex = iconIndex + 1
    local requested = {}
    local matching = {}
    for _, app in ipairs(apps) do
      if app.cacheRoot == root.path then
        requested[app.appid] = true
        matching[#matching + 1] = app
      end
    end
    if #matching == 0 then scanIcons(); return end

    local path = root.path .. "/appcache/appinfo.vdf"
    if not noctalia.fileExists(path) then scanIcons(); return end
    if not noctalia.readFileAsync(path, function(contents, err)
      if not contents then
        errors[#errors + 1] = path .. ": " .. tostring(err)
        scanIcons()
        return
      end
      local parser, parseError = appinfo.newParser(contents, requested)
      if not parser then
        errors[#errors + 1] = path .. ": " .. parseError
        scanIcons()
        return
      end
      local function advance()
        local resources, stepError, finished = parser(64)
        if stepError then
          errors[#errors + 1] = path .. ": " .. stepError
          scanIcons()
          return
        end
        if not finished then
          -- A fresh callback gives the next batch its own CPU budget.
          if not noctalia.readFileAsync("/dev/null", function(_, scheduleError)
            if scheduleError then
              errors[#errors + 1] = path .. ": " .. scheduleError
              scanIcons()
            else
              advance()
            end
          end) then
            errors[#errors + 1] = path .. ": could not queue parser continuation"
            scanIcons()
          end
          return
        end
        local index = 1
        local function nextIcon()
          local app = matching[index]
          if not app then scanIcons(); return end
          index = index + 1
          local resource = resources[tonumber(app.appid)]
          if not resource then nextIcon(); return end
          shortcutIcons.resolve(app.appid, root.path, resource, function(image)
            if image then
              app.iconPath = image
              onIcon(app)
              publishedIcons[app.appid] = resource.hash .. "-" .. resource.format
              iconTheme.publish(app.appid, resource, image)
              nextIcon()
            elseif resource.fallback then
              shortcutIcons.resolve(app.appid, root.path, resource.fallback, function(fallbackImage)
                if fallbackImage then
                  app.iconPath = fallbackImage
                  onIcon(app)
                  publishedIcons[app.appid] = resource.fallback.hash .. "-" .. resource.fallback.format
                  iconTheme.publish(app.appid, resource.fallback, fallbackImage)
                end
                nextIcon()
              end)
            else
              nextIcon()
            end
          end)
        end
        nextIcon()
      end
      advance()
    end) then
      errors[#errors + 1] = path .. ": could not queue read"
      scanIcons()
    end
  end

  function scanRoots()
    local root = roots[rootIndex]
    if not root then
      scanLibraries()
      return
    end
    rootIndex = rootIndex + 1
    addLibrary(root.path, root.client, root.path)
    local path = root.path .. "/steamapps/libraryfolders.vdf"
    if not noctalia.fileExists(path) then
      scanRoots()
      return
    end
    if not noctalia.readFileAsync(path, function(contents, err)
      if contents then
        local document, parseError = keyvalues.parse(contents)
        if document and type(document.libraryfolders) == "table" then
          for _, folder in pairs(document.libraryfolders) do
            if type(folder) == "table" then
              addLibrary(folder.path, root.client, root.path)
            end
          end
        else
          errors[#errors + 1] = path .. ": " .. (parseError or "missing libraryfolders")
        end
      else
        errors[#errors + 1] = path .. ": " .. tostring(err)
      end
      scanRoots()
    end) then
      errors[#errors + 1] = path .. ": could not queue read"
      scanRoots()
    end
  end

  function scanLibraries()
    local library = libraries[libraryIndex]
    if not library then
      scanFiles()
      return
    end
    libraryIndex = libraryIndex + 1
    local steamapps = library.path .. "/steamapps"
    local filenames, err = noctalia.listDir(steamapps)
    if filenames then
      table.sort(filenames)
      for _, filename in ipairs(filenames) do
        local appid = filename:match("^appmanifest_(%d+)%.acf$")
        if appid and not seenApps[appid] then
          seenApps[appid] = true
          files[#files + 1] = { path = steamapps .. "/" .. filename, appid = appid, library = library }
        end
      end
    elseif not rootPaths[library.path] or noctalia.fileExists(steamapps) then
      errors[#errors + 1] = steamapps .. ": " .. tostring(err)
    end
    scanLibraries()
  end

  function scanFiles()
    local file = files[fileIndex]
    if not file then
      table.sort(apps, function(a, b)
        if a.name == b.name then
          return a.appid < b.appid
        end
        return a.name < b.name
      end)
      onApps(apps, errors)
      if #apps == 0 then
        scanIcons()
      else
        shortcutIcons.prepare(scanIcons)
      end
      return
    end
    fileIndex = fileIndex + 1
    if not noctalia.readFileAsync(file.path, function(contents, err)
      if contents then
        local app, parseError = installedApp(contents, file.appid, file.library.path)
        if app then
          app.client = file.library.client
          app.cacheRoot = file.library.cacheRoot
          app.iconPath = iconPath(file.library.cacheRoot, app.appid)
          apps[#apps + 1] = app
        elseif parseError then
          errors[#errors + 1] = file.path .. ": " .. parseError
        end
      else
        errors[#errors + 1] = file.path .. ": " .. tostring(err)
      end
      scanFiles()
    end) then
      errors[#errors + 1] = file.path .. ": could not queue read"
      scanFiles()
    end
  end

  scanRoots()
end

return SteamLibrary
