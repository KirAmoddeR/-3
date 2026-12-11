-- USP Match CS Sounds | GoreBox Modding API v2.2
local TAG = "[USP Match CS]"
local PREFAB_PATH = "PickUpAbles/USP Match"
local FILE_NORMAL = "USP S no glushitel.mp3"
local FILE_SUPPRESSED = "usp s glushutel.mp3"

local clipNormal, clipSuppressed
local audioObject, fallbackAudio
local prefabSources, originalClips = {}, {}
local prefabPatchReady = false
local lastApplied, lastPoll = nil, 0
local pollMs = 200
local lastUnknownInfo = false
local lastOtherWeaponLog = false

local function log(msg)
    pcall(function() Debug.Log(TAG .. " " .. tostring(msg)) end)
end

local function err(msg)
    pcall(function() Debug.LogError(TAG .. " " .. tostring(msg)) end)
end

local function get(obj, key)
    if obj == nil then return nil end
    local ok, value = pcall(function() return obj[key] end)
    if ok then return value end
    return nil
end

local function call(obj, method, args)
    if obj == nil then return false, nil end
    return pcall(function() return obj.CallMethod(method, args or {}) end)
end

local function norm(value)
    if value == nil then return "" end
    local ok, value2 = pcall(function()
        return string.lower(string.gsub(tostring(value), "[^%w]", ""))
    end)
    if ok then return value2 end
    return ""
end

local function getPath(fileName)
    local root = nil
    pcall(function() root = File.GetModRoot() end)
    if root == nil or root == "" then return fileName end
    local last = string.sub(root, -1)
    if last ~= "/" and last ~= "\\" then root = root .. "/" end
    return root .. fileName
end

local function importClip(fileName)
    local path = getPath(fileName)
    local exists = false
    pcall(function() exists = File.FileExist(path) end)
    if not exists then
        err("Не найден файл: " .. path)
        return nil
    end

    local importer = ResourceImporter
    if importer == nil then importer = Importer end
    if importer == nil then
        err("В API не найден ResourceImporter/Importer.")
        return nil
    end

    local ok, clip = pcall(function() return importer.ImportAudioClip(path) end)
    if not ok or clip == nil then
        err("Не удалось импортировать " .. fileName .. ": " .. tostring(clip))
        return nil
    end

    log("Звук загружен: " .. fileName)
    return clip
end

local function rawClip(clip)
    if clip == nil then return nil end
    return get(clip, "clip") or clip
end

local function getInfo()
    local ok, info = pcall(function() return PlayerMaster.GetHeldWeaponInfo() end)
    if ok then return info end
    return nil
end

local function findUSP(value, depth)
    if value == nil or depth > 5 then return nil end
    local t = type(value)

    if t == "string" then
        if string.find(norm(value), "uspmatch", 1, true) then return value end
        return nil
    elseif t == "table" then
        for _, child in pairs(value) do
            local found = findUSP(child, depth + 1)
            if found ~= nil then return found end
        end
    elseif t == "userdata" then
        local keys = {
            "Name", "name", "WeaponName", "weaponName", "CurrentWeaponName",
            "currentWeaponName", "ItemName", "itemName", "DisplayName",
            "displayName", "Weapon", "weapon", "Item", "item", "Path", "path"
        }
        for _, key in ipairs(keys) do
            local found = findUSP(get(value, key), depth + 1)
            if found ~= nil then return found end
        end
    end
    return nil
end

local function heldState()
    local info = getInfo()
    local name = nil

    pcall(function()
        local current = PlayerMaster.CurrentWeaponName
        if type(current) == "string" and current ~= "" then name = current end
    end)

    if name == nil then name = findUSP(info, 0) end
    local isUSP = name ~= nil and string.find(norm(name), "uspmatch", 1, true) ~= nil
    return name, info, isUSP
end

local function scanSuppressor(value, key, depth)
    if value == nil or depth > 6 then return false, false end

    local keyName = norm(key)
    local keyMatches = string.find(keyName, "suppressor", 1, true) ~= nil
        or string.find(keyName, "silencer", 1, true) ~= nil
        or string.find(keyName, "silenced", 1, true) ~= nil

    if keyMatches then
        if value == true or value == 1 then return true, true end
        if value == false or value == 0 then return false, true end
        if type(value) == "string" then
            local v = string.lower(value)
            if string.find(v, "no ", 1, true) or v == "none" or v == "false" then
                return false, true
            end
            if string.find(v, "suppressor", 1, true)
                or string.find(v, "silencer", 1, true)
                or string.find(v, "silenced", 1, true) then
                return true, true
            end
        end
    end

    if type(value) == "string" then
        local v = string.lower(value)
        if string.find(v, "no suppressor", 1, true)
            or string.find(v, "no silencer", 1, true) then
            return false, true
        end
        if string.find(v, "suppressor", 1, true)
            or string.find(v, "silencer", 1, true)
            or string.find(v, "silenced", 1, true) then
            return true, true
        end
        return false, false
    elseif type(value) == "table" then
        local seen = false
        for k, v in pairs(value) do
            local yes, known = scanSuppressor(v, k, depth + 1)
            if yes then return true, true end
            if known then seen = true end
        end
        return false, seen
    elseif type(value) == "userdata" then
        local keys = {"Suppressor", "suppressor", "Silencer", "silencer",
            "Silenced", "silenced", "Modules", "modules", "Attachments",
            "attachments", "Barrel", "barrel"}
        local seen = false
        for _, k in ipairs(keys) do
            local v = get(value, k)
            if v ~= nil then
                local yes, known = scanSuppressor(v, k, depth + 1)
                if yes then return true, true end
                if known then seen = true end
            end
        end
        return false, seen
    end
    return false, false
end

local function sourceName(source)
    local go = get(source, "GameObject")
    local name = get(go, "Name")
    if type(name) == "string" then return string.lower(name) end
    return ""
end

local function isShotSource(source)
    local n = sourceName(source)
    if string.find(n, "reload", 1, true)
        or string.find(n, "empty", 1, true)
        or string.find(n, "dry", 1, true)
        or string.find(n, "slide", 1, true)
        or string.find(n, "cock", 1, true) then
        return false
    end
    return string.find(n, "shot", 1, true) ~= nil
        or string.find(n, "shoot", 1, true) ~= nil
        or string.find(n, "fire", 1, true) ~= nil
        or string.find(n, "gun", 1, true) ~= nil
        or string.find(n, "weapon", 1, true) ~= nil
        or string.find(n, "sfx", 1, true) ~= nil
end

local function getClipFromSource(source)
    local ok, clip = call(source, "get_clip", {})
    if ok then return clip end
    return nil
end

local function assignClip(source, clip)
    local raw = rawClip(clip)
    if raw == nil then return false end

    local ok = call(source, "set_clip", {raw})
    if ok then return true end

    return pcall(function() source.SetField("clip", raw) end)
end

local function preparePrefab()
    local ok, prefab = pcall(function() return GameObject.GetPrefab(PREFAB_PATH) end)
    if not ok or prefab == nil then
        log("Префаб не найден: " .. PREFAB_PATH .. "; будет резервное воспроизведение.")
        return false
    end

    local got, allSources = pcall(function()
        return prefab.GetComponentsInChildren("AudioSource")
    end)
    if not got or allSources == nil or #allSources == 0 then
        log("В префабе USP Match нет AudioSource; будет резервное воспроизведение.")
        return false
    end

    local matching = {}
    for i = 1, #allSources do
        if isShotSource(allSources[i]) then
            table.insert(matching, allSources[i])
        end
    end

    if #matching > 0 then
        prefabSources = matching
    elseif #allSources == 1 then
        prefabSources = {allSources[1]}
    else
        log("У префаба несколько AudioSource, имя источника выстрела не распознано. Не трогаю остальные звуки.")
        return false
    end

    for i = 1, #prefabSources do
        table.insert(originalClips, {
            source = prefabSources[i],
            clip = getClipFromSource(prefabSources[i])
        })
    end

    log("Источники звука USP Match найдены: " .. tostring(#prefabSources))
    return true
end

local function applyPrefabClip(suppressed)
    local selected = suppressed and clipSuppressed or clipNormal
    if selected == nil then return false end

    local state = suppressed and "suppressed" or "normal"
    if lastApplied == state and prefabPatchReady then return true end

    local changed = 0
    for i = 1, #prefabSources do
        if assignClip(prefabSources[i], selected) then changed = changed + 1 end
    end

    prefabPatchReady = changed > 0
    if prefabPatchReady then
        lastApplied = state
        log("Клип префаба переключён: " .. state .. ". Источников: " .. tostring(changed))
    else
        log("Не получилось заменить клип префаба; используется резервный режим.")
    end
    return prefabPatchReady
end

local function createFallback()
    local ok, go = pcall(function()
        return GameObject.Create("USP Match CS Sound Fallback")
    end)
    if not ok or go == nil then
        err("Не удалось создать резервный объект AudioSource.")
        return false
    end

    audioObject = go
    pcall(function() audioObject.DontDestroyOnLoad() end)

    local added, component = pcall(function()
        return audioObject.AddComponent("AudioSource")
    end)
    if not added or component == nil then
        err("Не удалось добавить AudioSource.")
        return false
    end

    fallbackAudio = component
    call(fallbackAudio, "set_playOnAwake", {false})
    call(fallbackAudio, "set_spatialBlend", {0})
    call(fallbackAudio, "set_volume", {1})
    log("Резервный AudioSource готов.")
    return true
end

local function playFallback(clip)
    if fallbackAudio == nil and not createFallback() then return false end
    local raw = rawClip(clip)
    if raw == nil then return false end

    local ok = call(fallbackAudio, "PlayOneShot", {raw})
    if ok then return true end

    if assignClip(fallbackAudio, clip) then
        local played = call(fallbackAudio, "Play", {})
        return played == true
    end
    return false
end

function Start()
    log("Запуск мода для USP Match.")
    clipNormal = importClip(FILE_NORMAL)
    clipSuppressed = importClip(FILE_SUPPRESSED)
    if clipNormal == nil or clipSuppressed == nil then
        err("Не удалось загрузить оба MP3. Проверь имена файлов.")
    end
    preparePrefab()
    createFallback()
    log("Инициализация завершена; OnWeaponFire подключён.")
end

function Update()
    local now = 0
    pcall(function() now = Time.GetRealTimeMs() end)
    if now ~= 0 and now - lastPoll < pollMs then return end
    lastPoll = now

    local name, info, isUSP = heldState()
    if not isUSP then return end

    local suppressed, known = scanSuppressor(info, "root", 0)
    if not known and not lastUnknownInfo then
        log("GetHeldWeaponInfo не показал признак глушителя; выбран звук без глушителя.")
        lastUnknownInfo = true
    end

    applyPrefabClip(suppressed)
end

function OnWeaponFire()
    local name, info, isUSP = heldState()
    if not isUSP then
        if not lastOtherWeaponLog then
            log("Хук выстрела работает, но текущее оружие не распознано как USP Match. Имя: " .. tostring(name))
            lastOtherWeaponLog = true
        end
        return
    end

    local suppressed, known = scanSuppressor(info, "root", 0)
    if not known and not lastUnknownInfo then
        log("В информации об оружии нет поля глушителя; временно выбран звук без глушителя.")
        lastUnknownInfo = true
    end

    if not prefabPatchReady then
        local selected = suppressed and clipSuppressed or clipNormal
        if playFallback(selected) then
            log("Резервный режим: звук воспроизводится поверх штатного выстрела.")
        else
            err("Не удалось воспроизвести резервный CS-звук.")
        end
    end
end

function OnUnload()
    for i = 1, #originalClips do
        local item = originalClips[i]
        if item.source ~= nil and item.clip ~= nil then
            pcall(function() item.source.CallMethod("set_clip", {item.clip}) end)
        end
    end

    if audioObject ~= nil then
        pcall(function() audioObject.Destroy() end)
    end
    log("Мод выгружен; исходные клипы восстановлены.")
end
