-- ==========================================================
--                       ENGINE SWAP
-- ==========================================================
-- Engine options of a vehicle (its store item's motor configurations) and
-- the server-side change of the fitted engine option.
--
-- FS25 applies a configuration to an existing vehicle only while loading it,
-- so the change reloads the vehicle the way the game's own vehicle reload
-- does: the vehicle and every implement attached to it are saved into a
-- temporary savegame XML with the new motor configuration, the old objects
-- leave physics and the unique id registry, and the XML is loaded again at
-- the same position. Only after every vehicle has loaded are the old objects
-- deleted; a failed load deletes the new objects and puts the old ones back.
-- Unique ids, ownership, attachments and the ADS state ride the normal save
-- and load, so work orders and reservations keyed by unique id stay valid.
-- A driver is moved out by the native Enterable:onDelete; the local player
-- of a host re-enters the new vehicle.
--
-- The new engine option becomes the only bought motor option, so the shop
-- cannot switch back to the old engine for free.
--
-- Some vehicles bundle the transmission into the engine options (Valtra T:
-- each hp level as Active, Versu and Direct). A swap changes the engine
-- only: its targets are the options with the fitted option's transmission
-- name, and the pricing reference is the cheapest option of that group.
-- Options without transmission names form one group. The transmission name
-- per option is the one ADS_VehicleProfile reads to type the gearbox.
-- A different top speed counts as a transmission change too (Fendt 800:
-- each engine as 40 and 50 km/h), but only when the speed the vehicle can
-- actually reach differs: the lower of the motor's maxForwardSpeed and the
-- fastest gear, not the speed in the option's name or label.
--
-- An option's hp is the power its torque curve produces, the figure ADS
-- simulates with (peakMotorPower x 1.36), not the store label: mods often
-- label options with hp their curves never reach. The curve of an option
-- that is not fitted is read from the vehicle XML with the native fallback
-- to the first motor configuration; the store label stays as labelHp and
-- is the hp when no curve can be read.
--
-- Shop lock: engine options are chosen only on the new-purchase store page.
-- When the shop customizes an owned vehicle (new or used alike), its engine
-- row offers only the fitted option and moves below the other rows: a row
-- with a single option may refuse the controller focus
-- (MultiTextOptionElement:canReceiveFocus), and as the first row it would
-- leave the focus on the scroll bar. If the focus still starts there, it
-- moves to the first usable option once per opened vehicle. The server keeps
-- the fitted motor in any configuration change it receives, so the engine of
-- an owned vehicle changes only through an engine swap.
--
-- Swap kits: the parts menu of an owned vehicle with several engine options
-- sells one kit per swap target (ADS_PartsShop takes the entries from
-- getKitEntries, on the client and again on the server). A kit is one engine
-- unit on its own pallet (ADS_SparePartsBox, ENGINE_ID) with a record per
-- included part (ENGINE_SWAP.PARTS the vehicle has). Its price is
--   min(P + HP_RATE x extra hp, P + extra option price, vehicle price)
-- with P = the parts' list prices x PARTS_DISCOUNT, all for the model at its
-- default options, and hp and option price compared with the reference
-- option. Without hp the first term is skipped. The vehicle shop sells no
-- kits: without a vehicle the server can check neither the fitted
-- transmission nor the hp.
--
-- Prototype stage: ads_engineChange (ADS_ConsoleCommands) drives the change
-- and leaves the parts alone; ads_engineBox makes a unit of the fitted
-- engine. The swap procedure that installs a unit builds on this module.

ADS_EngineSwap = ADS_EngineSwap or {}

local M = ADS_EngineSwap

-- ==========================================================
--                        CONSTANTS
-- ==========================================================

M.MOTOR_CONFIG_NAME = "motor"
-- Order id of a kit in the parts menu: the prefix and the option's save id.
M.KIT_ID_PREFIX = "engineSwap:"

local RELOAD_XML_NAME = "adsEngineChangeXML"

local MOTOR_KEY = "vehicle.motorized.motorConfigurations.motorConfiguration(%d).motor"
local TRANSMISSION_KEY = "vehicle.motorized.motorConfigurations.motorConfiguration(%d).transmission"
-- Top speeds closer than this (km/h) are the same transmission.
local TOP_SPEED_TOLERANCE = 0.5
-- ADS states engine power in metric hp per kW (ADS_VehicleProfile).
local HP_PER_KW = 1.36
-- The store label is shown besides the actual hp when they differ by more.
local LABEL_HP_TOLERANCE = 3
-- An engine unit without it is not an engine (electric vehicles).
local CORE_PART_ID = "cylinderPistonCranktrain"

-- ==========================================================
--                      ENGINE OPTIONS
-- ==========================================================

local function getStoreItem(vehicle)
    if vehicle == nil or vehicle.configFileName == nil or g_storeManager == nil then
        return nil
    end
    return g_storeManager:getItemByXMLFilename(vehicle.configFileName)
end

local function getMotorConfigItems(vehicle)
    local storeItem = getStoreItem(vehicle)
    local configurations = storeItem ~= nil and storeItem.configurations or nil
    return configurations ~= nil and configurations[M.MOTOR_CONFIG_NAME] or nil
end

-- Transmission name of one engine option, from the store specs (loaded on
-- demand) or the vehicle XML, the sources ADS_VehicleProfile uses; nil when
-- the vehicle names none.
local function getOptionTransmissionName(vehicle, storeItem, index)
    if storeItem ~= nil and storeItem.specs == nil
        and StoreItemUtil ~= nil and StoreItemUtil.loadSpecsFromXML ~= nil then
        pcall(StoreItemUtil.loadSpecsFromXML, storeItem)
    end
    local specs = storeItem ~= nil and storeItem.specs or nil
    if specs ~= nil and type(specs.transmission) == "table" then
        local name = specs.transmission[index] or specs.transmission[1]
        if name ~= nil then
            return tostring(name)
        end
    end
    local xmlFile = vehicle.xmlFile
    if xmlFile ~= nil and xmlFile.hasProperty ~= nil and xmlFile.getValue ~= nil then
        local key = string.format("vehicle.motorized.motorConfigurations.motorConfiguration(%d).transmission#name", index - 1)
        if xmlFile:hasProperty(key) then
            return tostring(xmlFile:getValue(key))
        end
    end
    return nil
end

-- Value of a motor attribute with the native fallback to the first motor
-- configuration.
local function getMotorValue(xmlFile, key, fallbackKey, attribute)
    local value = xmlFile:getValue(key .. attribute)
    if value == nil then
        value = xmlFile:getValue(fallbackKey .. attribute)
    end
    return tonumber(value)
end

-- Torque points {rpm, torque} of one motor key, nil when it has none.
local function readTorquePoints(xmlFile, key, maxRpm)
    local points = nil
    local i = 0
    while true do
        local pointKey = string.format("%s.torque(%d)", key, i)
        if not xmlFile:hasProperty(pointKey) then
            break
        end
        local torque = tonumber(xmlFile:getValue(pointKey .. "#torque"))
        local rpm = tonumber(xmlFile:getValue(pointKey .. "#rpm"))
        local normRpm = tonumber(xmlFile:getValue(pointKey .. "#normRpm"))
        if rpm == nil and normRpm ~= nil and maxRpm ~= nil then
            rpm = normRpm * maxRpm
        end
        if torque ~= nil and rpm ~= nil then
            points = points or {}
            points[#points + 1] = { rpm, torque }
        end
        i = i + 1
    end
    return points
end

-- Peak of rpm x torque along a linearly interpolated curve. Inside a segment
-- the product is a parabola, so its vertex is checked besides the points.
local function getPeakCurveProduct(points)
    local peak = 0
    for i, point in ipairs(points) do
        peak = math.max(peak, point[1] * point[2])
        local nextPoint = points[i + 1]
        if nextPoint ~= nil and nextPoint[1] > point[1] then
            local slope = (nextPoint[2] - point[2]) / (nextPoint[1] - point[1])
            if slope < 0 then
                local intercept = point[2] - slope * point[1]
                local vertexRpm = -intercept / (2 * slope)
                if vertexRpm > point[1] and vertexRpm < nextPoint[1] then
                    peak = math.max(peak, vertexRpm * (intercept + slope * vertexRpm))
                end
            end
        end
    end
    return peak
end

-- Power of one engine option's torque curve in hp, nil when the vehicle XML
-- has no readable curve. Torque is in kNm, so kNm x rad/s gives kW.
local function getOptionCurveHp(vehicle, index)
    local xmlFile = vehicle.xmlFile
    if xmlFile == nil or xmlFile.getValue == nil or xmlFile.hasProperty == nil then
        return nil
    end
    local key = string.format(MOTOR_KEY, index - 1)
    local fallbackKey = string.format(MOTOR_KEY, 0)
    local torqueScale = getMotorValue(xmlFile, key, fallbackKey, "#torqueScale") or 1
    local maxRpm = getMotorValue(xmlFile, key, fallbackKey, "#maxRpm")
    local points = readTorquePoints(xmlFile, key, maxRpm) or readTorquePoints(xmlFile, fallbackKey, maxRpm)
    if points == nil then
        return nil
    end
    local peakKw = getPeakCurveProduct(points) * torqueScale * math.pi / 30
    if peakKw <= 0 then
        return nil
    end
    return peakKw * HP_PER_KW
end

-- Highest forward speed (km/h) of a transmission key's gears that state
-- one, scaled by the highest group ratio; nil when no gear states a speed
-- (gear-ratio transmissions).
local function readTopGearSpeed(xmlFile, key)
    local topSpeed = nil
    local i = 0
    while xmlFile:hasProperty(string.format("%s.forwardGear(%d)", key, i)) do
        local speed = tonumber(xmlFile:getValue(string.format("%s.forwardGear(%d)#maxSpeed", key, i)))
        if speed ~= nil and (topSpeed == nil or speed > topSpeed) then
            topSpeed = speed
        end
        i = i + 1
    end
    if topSpeed == nil then
        return nil
    end
    local topRatio = nil
    i = 0
    while xmlFile:hasProperty(string.format("%s.groups.group(%d)", key, i)) do
        local ratio = tonumber(xmlFile:getValue(string.format("%s.groups.group(%d)#ratio", key, i)))
        if ratio ~= nil and (topRatio == nil or ratio > topRatio) then
            topRatio = ratio
        end
        i = i + 1
    end
    return topSpeed * (topRatio or 1)
end

-- Forward speed (km/h) an engine option's drivetrain can reach: the lower
-- of the motor's maxForwardSpeed and its fastest gear, each with the native
-- fallback to the first motor configuration. Nil when neither is stated.
local function getOptionTopSpeed(vehicle, index)
    local xmlFile = vehicle.xmlFile
    if xmlFile == nil or xmlFile.getValue == nil or xmlFile.hasProperty == nil then
        return nil
    end
    local motorSpeed = getMotorValue(xmlFile, string.format(MOTOR_KEY, index - 1),
        string.format(MOTOR_KEY, 0), "#maxForwardSpeed")
    local gearSpeed = readTopGearSpeed(xmlFile, string.format(TRANSMISSION_KEY, index - 1))
        or readTopGearSpeed(xmlFile, string.format(TRANSMISSION_KEY, 0))
    if motorSpeed ~= nil and gearSpeed ~= nil then
        return math.min(motorSpeed, gearSpeed)
    end
    return motorSpeed or gearSpeed
end

-- Whether two top speeds are the same; an unknown speed changes nothing.
local function isSameTopSpeed(a, b)
    return a == nil or b == nil or math.abs(a - b) <= TOP_SPEED_TOLERANCE
end

-- hp, transmission and top speed of the options never change for a vehicle
-- file, and the parts menu asks for them on every order change: read once
-- per loaded vehicle XML. A released vehicle drops its entry.
local optionDataByXml = setmetatable({}, { __mode = "k" })

local function getOptionData(vehicle, storeItem, index)
    local cache = nil
    if vehicle.xmlFile ~= nil then
        cache = optionDataByXml[vehicle.xmlFile]
        if cache == nil then
            cache = {}
            optionDataByXml[vehicle.xmlFile] = cache
        end
        if cache[index] ~= nil then
            return cache[index]
        end
    end
    local data = {
        curveHp = getOptionCurveHp(vehicle, index),
        transmission = getOptionTransmissionName(vehicle, storeItem, index),
        topSpeed = getOptionTopSpeed(vehicle, index)
    }
    if cache ~= nil then
        cache[index] = data
    end
    return data
end

--- The engine options of a vehicle in shop order: {index, saveId, name,
--- hp, labelHp, price, vehicleName, transmission, topSpeed, isFitted,
--- isSwapTarget, isReference}. Empty for a vehicle without motor configurations. hp is
--- the torque curve's power, else the store label (labelHp); nil when the
--- vehicle file has neither. Swap targets share the fitted option's
--- transmission and top speed (the fitted option included: a same-engine
--- swap);
--- the reference is the cheapest swap target, lowest index first.
function M.getEngineOptions(vehicle)
    local options = {}
    local items = getMotorConfigItems(vehicle)
    if items == nil then
        return options
    end
    local storeItem = getStoreItem(vehicle)
    local fittedIndex = vehicle.configurations ~= nil and vehicle.configurations[M.MOTOR_CONFIG_NAME] or nil
    for index, item in ipairs(items) do
        local labelHp = tonumber(item.power)
        local data = getOptionData(vehicle, storeItem, index)
        options[#options + 1] = {
            index = index,
            saveId = item.saveId,
            name = item.name,
            hp = data.curveHp or labelHp,
            labelHp = labelHp,
            price = tonumber(item.price) or 0,
            vehicleName = item.vehicleName,
            transmission = data.transmission,
            topSpeed = data.topSpeed,
            isFitted = index == fittedIndex,
            isSwapTarget = false,
            isReference = false
        }
    end

    local fitted = fittedIndex ~= nil and options[fittedIndex] or nil
    local reference = nil
    for _, option in ipairs(options) do
        option.isSwapTarget = fitted == nil or (option.transmission == fitted.transmission
            and isSameTopSpeed(option.topSpeed, fitted.topSpeed))
        if option.isSwapTarget and (reference == nil or option.price < reference.price) then
            reference = option
        end
    end
    if reference ~= nil then
        reference.isReference = true
    end
    return options
end

--- Whether the vehicle offers a choice of engine.
function M.hasEngineOptions(vehicle)
    local items = getMotorConfigItems(vehicle)
    return items ~= nil and #items > 1
end

-- ==========================================================
--                         SWAP KITS
-- ==========================================================

local function getConfig()
    return ADS_Config ~= nil and ADS_Config.ENGINE_SWAP or {}
end

function M.isEnabled()
    return getConfig().ENABLED ~= false
end

--- Ids of the engine unit's parts the vehicle has, in ENGINE_SWAP.PARTS
--- order; empty for a vehicle without a combustion engine.
function M.getSwapPartIds(vehicle)
    local applicable = {}
    for _, definition in ipairs(ADS_Components.getApplicableComponents(vehicle)) do
        applicable[definition.id] = true
    end
    local ids = {}
    if applicable[CORE_PART_ID] then
        for _, id in ipairs(getConfig().PARTS or {}) do
            if applicable[id] then
                ids[#ids + 1] = id
            end
        end
    end
    return ids
end

--- Price of the kit of one engine option in whole money units (see the
--- module header). modelTarget: ADS_PartsShop.createModelTarget.
function M.getKitPrice(modelTarget, partIds, option, reference, tier)
    local config = getConfig()
    local partType = AdvancedDamageSystem.PART_TYPES[tier]
    local parts = 0
    for _, id in ipairs(partIds) do
        parts = parts + ADS_Maintenance.getPartPrice(modelTarget, id, partType)
    end
    parts = parts * math.max(tonumber(config.PARTS_DISCOUNT) or 0.9, 0)

    local price = parts + math.max(option.price - reference.price, 0)
    if option.hp ~= nil and reference.hp ~= nil then
        local rate = math.max(tonumber(config.HP_RATE) or 400, 0)
        price = math.min(price, parts + rate * math.max(option.hp - reference.hp, 0))
    end
    local vehiclePrice = tonumber(modelTarget.vehiclePrice) or 0
    if vehiclePrice > 0 then
        price = math.min(price, vehiclePrice)
    end
    return math.floor(price + 0.5)
end

--- Engine name with its power, such as "397 Pumped, 151 hp (listed 100 hp)".
function M.formatEngine(name, hp, labelHp)
    hp, labelHp = tonumber(hp), tonumber(labelHp)
    if hp == nil or hp <= 0 then
        return tostring(name)
    end
    local text = string.format("%s, %s", tostring(name),
        string.format(g_i18n:getText("ads_engine_swap_hp"), math.floor(hp + 0.5)))
    if labelHp ~= nil and math.abs(labelHp - hp) > LABEL_HP_TOLERANCE then
        text = text .. " " .. string.format(g_i18n:getText("ads_engine_swap_hp_listed"), math.floor(labelHp + 0.5))
    end
    return text
end

--- Item name of an engine unit.
function M.getUnitName(name, hp)
    return string.format(g_i18n:getText("ads_engine_swap_unit"), M.formatEngine(name, hp))
end

--- Identity an engine box keeps of an option: {saveId, name, hp}.
function M.getEngineIdentity(option)
    return {
        saveId = tostring(option.saveId or option.index),
        name = tostring(option.name or option.vehicleName or option.index),
        hp = option.hp
    }
end

--- Parts menu entries of the kits sold for a vehicle, one per swap target
--- (the fitted engine included). Same shape as the other ADS_PartsShop
--- catalog entries, plus name, iconId, engine (identity), partIds and
--- isInstalled for the fitted engine.
function M.getKitEntries(vehicle, modelTarget, tiers)
    local entries = {}
    if not M.isEnabled() or modelTarget == nil or not M.hasEngineOptions(vehicle) then
        return entries
    end
    local partIds = M.getSwapPartIds(vehicle)
    if #partIds == 0 then
        return entries
    end
    local options = M.getEngineOptions(vehicle)
    local reference = nil
    for _, option in ipairs(options) do
        if option.isReference then
            reference = option
        end
    end
    for _, option in ipairs(options) do
        if option.isSwapTarget and reference ~= nil then
            local engine = M.getEngineIdentity(option)
            local entry = {
                componentId = M.KIT_ID_PREFIX .. engine.saveId,
                nameKey = "ads_engine_swap_kit",
                name = string.format(g_i18n:getText("ads_engine_swap_kit"),
                    M.formatEngine(engine.name, option.hp, option.labelHp)),
                iconId = ADS_SparePartsBox.ENGINE_ID,
                engine = engine,
                isInstalled = option.isFitted == true,
                partIds = partIds,
                prices = {}
            }
            for _, tier in ipairs(tiers) do
                entry.prices[tier] = M.getKitPrice(modelTarget, partIds, option, reference, tier)
            end
            entries[#entries + 1] = entry
        end
    end
    return entries
end

--- Server: identity of the fitted engine and a record per installed part of
--- it, as an engine box stores them (ADS_SparePartsBox.spawnEngineBox). The
--- vehicle is not changed. Nil without a fitted option or installed parts.
function M.getFittedEngineUnit(vehicle)
    local fitted = nil
    for _, option in ipairs(M.getEngineOptions(vehicle)) do
        if option.isFitted then
            fitted = option
        end
    end
    if fitted == nil then
        return nil
    end
    local records = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle)) do
        local part = ADS_Components.getInstalledPartSnapshot(vehicle, id)
        if part ~= nil then
            part.componentId = id
            part.tier = ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, part.partType) or "OEM"
            -- A removed part keeps its make; its wear says that it is used.
            if part.tier == "USED" then
                part.tier = "OEM"
            end
            records[#records + 1] = part
        end
    end
    if #records == 0 then
        return nil
    end
    return M.getEngineIdentity(fitted), records
end

-- ==========================================================
--                     ENGINE CHANGE (SERVER)
-- ==========================================================

-- The vehicle and everything attached to it, root first, as the native
-- reload collects them. Returns nil and a reason when one of them is not
-- saved with the savegame: it could not be loaded again.
local function collectReloadVehicles(vehicle, list, seen)
    if seen[vehicle] then
        return list
    end
    seen[vehicle] = true
    if not vehicle.isVehicleSaved then
        return nil, "attachedNotSaved"
    end
    list[#list + 1] = vehicle
    if vehicle.getAttachedImplements ~= nil then
        for _, implement in pairs(vehicle:getAttachedImplements()) do
            if implement.object ~= nil then
                local _, reason = collectReloadVehicles(implement.object, list, seen)
                if reason ~= nil then
                    return nil, reason
                end
            end
        end
    end
    return list
end

local function getVehicleSystem()
    return g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
end

--- Whether the engine of the vehicle can be changed to the option configId
--- now. Returns true, or false and a reason id.
function M.canChangeEngine(vehicle, configId)
    if vehicle == nil or vehicle.isDeleted then
        return false, "noVehicle"
    end
    if not vehicle.isServer then
        return false, "notServer"
    end
    local items = getMotorConfigItems(vehicle)
    if items == nil or #items == 0 then
        return false, "noEngineOptions"
    end
    if items[configId] == nil then
        return false, "unknownEngineOption"
    end
    local options = M.getEngineOptions(vehicle)
    local target = options[configId]
    if not target.isSwapTarget then
        local fitted = options[vehicle.configurations[M.MOTOR_CONFIG_NAME]]
        if fitted ~= nil and target.transmission == fitted.transmission then
            return false, "otherTopSpeed"
        end
        return false, "otherTransmission"
    end
    local vehicleSystem = getVehicleSystem()
    if vehicleSystem == nil then
        return false, "noVehicleSystem"
    end
    if vehicleSystem.isReloadRunning or vehicle.isReconfigurating then
        return false, "reloadRunning"
    end
    local root = vehicle.rootVehicle or vehicle
    if root ~= vehicle then
        return false, "notRootVehicle"
    end
    if vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() then
        return false, "aiActive"
    end
    local _, reason = collectReloadVehicles(vehicle, {}, {})
    if reason ~= nil then
        return false, reason
    end
    return true
end

-- Restores the old objects after a failed reload.
local function restoreVehicles(vehicleSystem, vehicles)
    for _, vehicle in ipairs(vehicles) do
        vehicle.isReconfigurating = false
        if not vehicle.isDeleted then
            vehicle:addToPhysics()
            vehicleSystem.vehicleByUniqueId[vehicle:getUniqueId()] = vehicle
        end
    end
end

--- Server: fits the engine option configId to the vehicle by reloading it
--- (see the module header). callback(success, newVehicle, reason) runs once
--- the reload has finished or failed; the call itself returns false and a
--- reason when the change cannot start.
function M.changeEngine(vehicle, configId, callback)
    local canChange, reason = M.canChangeEngine(vehicle, configId)
    if not canChange then
        return false, reason
    end

    local vehicleSystem = getVehicleSystem()
    local affectedVehicles = collectReloadVehicles(vehicle, {}, {})
    local xmlFile = XMLFile.create(RELOAD_XML_NAME, "", "vehicles", Vehicle.xmlSchemaSavegame)
    if xmlFile == nil then
        return false, "xmlCreateFailed"
    end

    vehicleSystem.isReloadRunning = true
    for _, affected in ipairs(affectedVehicles) do
        affected.isReconfigurating = true
        vehicleSystem.vehicleByUniqueId[affected:getUniqueId()] = nil
    end

    -- The saved XML carries the new engine; the live object keeps its own
    -- values in case the load fails. Only the new option stays bought.
    local configurations = vehicle.configurations
    vehicle.boughtConfigurations = vehicle.boughtConfigurations or {}
    local previousConfigId = configurations[M.MOTOR_CONFIG_NAME]
    local previousBought = vehicle.boughtConfigurations[M.MOTOR_CONFIG_NAME]
    configurations[M.MOTOR_CONFIG_NAME] = configId
    vehicle.boughtConfigurations[M.MOTOR_CONFIG_NAME] = {[configId] = true}
    local saved, saveError = pcall(vehicleSystem.saveToXML, vehicleSystem, affectedVehicles, xmlFile, {})
    configurations[M.MOTOR_CONFIG_NAME] = previousConfigId
    vehicle.boughtConfigurations[M.MOTOR_CONFIG_NAME] = previousBought
    if not saved then
        xmlFile:delete()
        restoreVehicles(vehicleSystem, affectedVehicles)
        vehicleSystem.isReloadRunning = false
        Logging.error("ADS: Engine change could not save '%s': %s", tostring(vehicle.configFileName), tostring(saveError))
        return false, "saveFailed"
    end

    for _, affected in ipairs(affectedVehicles) do
        affected:removeFromPhysics()
    end

    local rootUniqueId = vehicle:getUniqueId()
    local localPlayer = g_localPlayer
    local enteredUniqueId = nil
    if localPlayer ~= nil and localPlayer.getCurrentVehicle ~= nil then
        local current = localPlayer:getCurrentVehicle()
        for _, affected in ipairs(affectedVehicles) do
            if affected == current then
                enteredUniqueId = current:getUniqueId()
            end
        end
    end

    local function onLoaded(_, vehicles, loadState)
        local success = loadState == VehicleLoadingState.OK and vehicles ~= nil
            and #vehicles == #affectedVehicles
        local newRoot = nil
        if success then
            for _, affected in ipairs(affectedVehicles) do
                affected:delete()
            end
            for _, loaded in ipairs(vehicles) do
                local uniqueId = loaded:getUniqueId()
                if uniqueId == rootUniqueId then
                    newRoot = loaded
                end
                if enteredUniqueId ~= nil and uniqueId == enteredUniqueId and localPlayer.requestToEnterVehicle ~= nil then
                    localPlayer:requestToEnterVehicle(loaded)
                end
            end
        else
            Logging.error("ADS: Engine change failed to load '%s' (state %s, %d of %d vehicles).",
                tostring(vehicle.configFileName), tostring(loadState),
                vehicles ~= nil and #vehicles or 0, #affectedVehicles)
            for _, loaded in ipairs(vehicles or {}) do
                loaded:delete()
            end
            restoreVehicles(vehicleSystem, affectedVehicles)
        end

        xmlFile:delete()
        vehicleSystem.isReloadRunning = false
        if callback ~= nil then
            callback(success, newRoot, success and nil or "loadFailed")
        end
    end

    g_asyncTaskManager:addTask(function()
        local resetVehicles, keepPosition = false, true
        vehicleSystem:loadFromXMLFile(xmlFile, onLoaded, nil, nil, resetVehicles, keepPosition)
    end)
    return true
end

-- ==========================================================
--                        SHOP LOCK
-- ==========================================================

local function isOwnedEngineLocked()
    -- Without swaps the shop stays the only way to change an engine.
    return M.isEnabled() and getConfig().LOCK_OWNED_ENGINE ~= false
end

-- One engine row cut to the fitted option, so it offers no other engine.
-- Per-option lists (texts, prices, icons) keep only the fitted entry. Nil
-- when the fitted option is not among the row's options.
local function lockEngineRow(row, fittedIndex)
    local items = row.options
    local count = #items
    local position = nil
    for i, item in ipairs(items) do
        if type(item) == "table" and item.index == fittedIndex then
            position = i
            break
        end
    end
    if position == nil then
        return nil
    end
    local locked = {}
    for key, value in pairs(row) do
        if type(value) == "table" and key ~= "options" and #value == count then
            locked[key] = { value[position] }
        else
            locked[key] = value
        end
    end
    locked.options = { items[position] }
    locked.defaultIndex = 1
    return locked
end

--- Offers only an owned vehicle's fitted engine on the shop's configuration
--- rows, below the other rows; returns how many rows were locked. The rows
--- are the screen's configSelection.options sets, as the game builds them.
function M.lockShopEngineRows(screen, vehicle)
    local fittedIndex = vehicle ~= nil and vehicle.configurations ~= nil
        and vehicle.configurations[M.MOTOR_CONFIG_NAME] or nil
    local selection = screen ~= nil and screen.configSelection or nil
    if fittedIndex == nil or type(selection) ~= "table" or type(selection.options) ~= "table" then
        return 0
    end
    local lockedCount = 0
    for _, rows in pairs(selection.options) do
        if type(rows) == "table" then
            local lockedRows = {}
            for i = #rows, 1, -1 do
                local row = rows[i]
                if type(row) == "table" and row.name == M.MOTOR_CONFIG_NAME and type(row.options) == "table" then
                    local locked = lockEngineRow(row, fittedIndex)
                    if locked ~= nil then
                        table.remove(rows, i)
                        table.insert(lockedRows, 1, locked)
                    end
                end
            end
            for _, locked in ipairs(lockedRows) do
                rows[#rows + 1] = locked
                lockedCount = lockedCount + 1
            end
        end
    end
    if type(screen.configurations) == "table" then
        screen.configurations[M.MOTOR_CONFIG_NAME] = fittedIndex
    end
    return lockedCount
end

-- The configure screen builds its rows; an owned vehicle's engine row is
-- then locked. A failure leaves the normal rows, the server check holds.
local function processStoreItemConfigurations(screen, superFunc, storeItem, vehicle, ...)
    local result = superFunc(screen, storeItem, vehicle, ...)
    if vehicle ~= nil and isOwnedEngineLocked() then
        local ok, err = pcall(M.lockShopEngineRows, screen, vehicle)
        if not ok then
            Logging.warning("ADS: Could not lock the engine option in the shop: %s", tostring(err))
        end
    end
    return result
end

local function isUsableOption(element)
    return MultiTextOptionElement ~= nil and element.isa ~= nil and element:isa(MultiTextOptionElement)
        and element:canReceiveFocus()
end

local function findFirstUsableOption(element)
    for _, child in ipairs(element.elements or {}) do
        if isUsableOption(child) then
            return child
        end
        local found = findFirstUsableOption(child)
        if found ~= nil then
            return found
        end
    end
    return nil
end

--- Moves the focus from the scroll bar (or from nowhere) to the first usable
--- option. Returns true when the start focus is settled, false to try again
--- later: the screen is not the open GUI yet or has no usable option.
function M.settleShopFocus(screen)
    if FocusManager == nil or FocusManager.currentGui ~= screen.name then
        return false
    end
    local focused = FocusManager:getFocusedElement()
    local onScrollBar = focused ~= nil and SliderElement ~= nil and focused.isa ~= nil and focused:isa(SliderElement)
    if focused ~= nil and not onScrollBar and focused:getIsFocused() and focused:canReceiveFocus() then
        Logging.info("ADS: Shop focus starts on '%s'", tostring(focused.typeName or focused.id))
        return true
    end
    local option = findFirstUsableOption(screen)
    local moved = option ~= nil and FocusManager:setFocus(option) == true
    Logging.info("ADS: Shop focus started on '%s', usable option found: %s, moved: %s",
        tostring(focused ~= nil and (focused.typeName or focused.id) or nil), tostring(option ~= nil), tostring(moved))
    return moved
end

local function trySettleShopFocus(screen)
    if not screen.adsShopFocusPending then
        return
    end
    local ok, settled = pcall(M.settleShopFocus, screen)
    if not ok then
        Logging.warning("ADS: Could not check the shop focus: %s", tostring(settled))
    end
    if not ok or settled then
        screen.adsShopFocusPending = false
    end
end

local function afterSetStoreItem(screen, storeItem, vehicle)
    screen.adsShopFocusPending = vehicle ~= nil and isOwnedEngineLocked()
    trySettleShopFocus(screen)
end

--- Keeps the fitted motor in a configuration change of an owned vehicle;
--- returns true when the request asked for another engine.
function M.keepFittedEngine(vehicle, buyData)
    local configurations = buyData ~= nil and buyData.configurations or nil
    local fittedIndex = vehicle ~= nil and vehicle.configurations ~= nil
        and vehicle.configurations[M.MOTOR_CONFIG_NAME] or nil
    if type(configurations) ~= "table" or fittedIndex == nil then
        return false
    end
    local requested = configurations[M.MOTOR_CONFIG_NAME]
    if requested == nil or requested == fittedIndex then
        return false
    end
    configurations[M.MOTOR_CONFIG_NAME] = fittedIndex
    return true
end

local function runChangeVehicleConfigEvent(event, superFunc, connection, ...)
    if g_server ~= nil and isOwnedEngineLocked() and event.vehicle ~= nil then
        local buyData = event.vehicleBuyData or event.buyVehicleData
        if M.keepFittedEngine(event.vehicle, buyData) then
            Logging.info("ADS: Kept the fitted engine of '%s'; owned vehicles change engines by engine swap only.",
                tostring(event.vehicle.configFileName))
        end
    end
    return superFunc(event, connection, ...)
end

function M.installShopLock()
    if M._shopLockInstalled or Utils == nil or Utils.overwrittenFunction == nil then
        return
    end
    M._shopLockInstalled = true
    if ShopConfigScreen ~= nil and ShopConfigScreen.processStoreItemConfigurations ~= nil then
        ShopConfigScreen.processStoreItemConfigurations = Utils.overwrittenFunction(
            ShopConfigScreen.processStoreItemConfigurations, processStoreItemConfigurations)
    end
    if ShopConfigScreen ~= nil and Utils.appendedFunction ~= nil then
        if ShopConfigScreen.setStoreItem ~= nil then
            ShopConfigScreen.setStoreItem = Utils.appendedFunction(ShopConfigScreen.setStoreItem, afterSetStoreItem)
        end
        -- The preview vehicle loads asynchronously, with the screen open.
        if ShopConfigScreen.onFinishedLoading ~= nil then
            ShopConfigScreen.onFinishedLoading = Utils.appendedFunction(
                ShopConfigScreen.onFinishedLoading, trySettleShopFocus)
        end
    end
    if ChangeVehicleConfigEvent ~= nil and ChangeVehicleConfigEvent.run ~= nil then
        ChangeVehicleConfigEvent.run = Utils.overwrittenFunction(
            ChangeVehicleConfigEvent.run, runChangeVehicleConfigEvent)
    end
end

M.installShopLock()
