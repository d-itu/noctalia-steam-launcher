local AppInfo = {}

local MAX_DEPTH = 64

local function uint32(input, position, limit)
  if position + 3 > limit then
    error("truncated uint32 at offset " .. position)
  end
  local a, b, c, d = input:byte(position, position + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function cstring(input, position, limit)
  local last = input:find("\0", position, true)
  if not last or last > limit then
    error("unterminated string at offset " .. position)
  end
  return input:sub(position, last - 1), last + 1
end

local function validHash(value)
  return type(value) == "string" and #value == 40 and value:match("^[0-9a-fA-F]+$") ~= nil
end

local function newParser(input, requested)
  if type(input) ~= "string" or type(requested) ~= "table" then
    error("expected binary contents and a set of AppIDs")
  end
  local length = #input
  if length < 16 or input:sub(2, 4) ~= "DV\7" then
    error("invalid appinfo header")
  end
  local version = input:byte(1)
  if version ~= 41 then
    error("unsupported appinfo version " .. version)
  end

  local tableOffset = uint32(input, 9, length) + 1
  if uint32(input, 13, length) ~= 0 or tableOffset < 17 or tableOffset > length - 3 then
    error("invalid string table offset")
  end
  local count = uint32(input, tableOffset, length)
  if count > length - tableOffset - 3 then
    error("invalid string table size")
  end
  local strings = {}
  local tablePosition = tableOffset + 4
  for index = 0, count - 1 do
    strings[index], tablePosition = cstring(input, tablePosition, length)
  end

  local position = 17
  local cursor, recordEnd, appid, stack, appType, linuxIcon, clientIcon
  local results = {}

  local function step(limit)
    for _ = 1, limit do
      if not cursor then
        if position + 3 >= tableOffset then
          error("missing appinfo record terminator")
        end
        appid = uint32(input, position, tableOffset - 1)
        position = position + 4
        if appid == 0 then
          return results, true
        end
        local size = uint32(input, position, tableOffset - 1)
        recordEnd = position + 4 + size
        if size < 60 or recordEnd > tableOffset then
          error("invalid record size for AppID " .. appid)
        end
        if requested[appid] or requested[tostring(appid)] then
          cursor = position + 64
          stack, appType, linuxIcon, clientIcon = {}, nil, nil, nil
        end
        position = recordEnd
      else
        if cursor >= recordEnd then
          error("unterminated object for AppID " .. appid)
        end
        local kind = input:byte(cursor)
        cursor = cursor + 1
        if kind == 8 or kind == 11 then
          if #stack > 0 then
            stack[#stack] = nil
          else
            if cursor ~= recordEnd then
              error("unexpected trailing data for AppID " .. appid)
            end
            local icon
            if linuxIcon then
              icon = { hash = linuxIcon, format = "zip" }
              if clientIcon then
                icon.fallback = { hash = clientIcon, format = "ico" }
              end
            elseif clientIcon then
              icon = { hash = clientIcon, format = "ico" }
            end
            if appType or icon then
              results[appid] = { appType = appType, icon = icon }
            end
            cursor = nil
          end
        else
          local keyIndex = uint32(input, cursor, recordEnd - 1)
          cursor = cursor + 4
          local key = strings[keyIndex]
          if not key then
            error("invalid key index for AppID " .. appid)
          end
          if kind == 0 then
            if #stack >= MAX_DEPTH then
              error("appinfo nesting limit exceeded for AppID " .. appid)
            end
            stack[#stack + 1] = #stack == 1 and key == "common"
          elseif kind == 1 then
            local value
            value, cursor = cstring(input, cursor, recordEnd - 1)
            if stack[#stack] then
              if key == "type" and value ~= "" then
                appType = value
              elseif key == "linuxclienticon" and validHash(value) then
                linuxIcon = value:lower()
              elseif key == "clienticon" and validHash(value) then
                clientIcon = value:lower()
              end
            end
          else
            local bytes
            if kind == 2 or kind == 3 or kind == 4 or kind == 6 then
              bytes = 4
            elseif kind == 7 or kind == 10 then
              bytes = 8
            elseif kind == 5 then
              bytes = uint32(input, cursor, recordEnd - 1) * 2 + 4
            elseif kind == 9 then
              bytes = uint32(input, cursor, recordEnd - 1) + 4
            else
              error("unsupported value type " .. kind .. " for AppID " .. appid)
            end
            if cursor + bytes > recordEnd then
              error("truncated value for AppID " .. appid)
            end
            cursor = cursor + bytes
          end
        end
      end
    end
    return nil, false
  end
  return step
end

-- Each step resumes at the last record or KeyValues field.
function AppInfo.newParser(input, requested)
  local ok, parser = pcall(newParser, input, requested)
  if not ok then
    return nil, parser
  end
  return function(limit)
    local success, result, finished = pcall(parser, limit or 128)
    if success then
      return result, nil, finished
    end
    return nil, result, true
  end
end

-- requested is a set keyed by numeric or string AppID; absent icons are omitted.
function AppInfo.iconResources(input, requested)
  local parser, err = AppInfo.newParser(input, requested)
  if not parser then
    return nil, err
  end
  while true do
    local result, parseError, finished = parser(128)
    if parseError then
      return nil, parseError
    end
    if finished then
      local resources = {}
      for appid, metadata in pairs(result) do
        resources[appid] = metadata.icon
      end
      return resources
    end
  end
end

function AppInfo.iconHashes(input, requested)
  local resources, err = AppInfo.iconResources(input, requested)
  if not resources then
    return nil, err
  end
  local hashes = {}
  for appid, resource in pairs(resources) do
    hashes[appid] = resource.hash
  end
  return hashes
end

return AppInfo
