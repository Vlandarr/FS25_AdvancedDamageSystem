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
-- included part (ENGINE_SWAP.PARTS that engine has). Its price is
--   min(P + HP_RATE x extra hp, P + extra option price, vehicle price)
-- with P = the parts' list prices x PARTS_DISCOUNT, all for the model at its
-- default options, and hp and option price compared with the reference
-- option. Without hp the first term is skipped. The vehicle shop sells no
-- kits: without a vehicle the server can check neither the fitted
-- transmission nor the hp.
--
-- Swap order: the SWAP_ENGINE procedure of a workshop order (dealer, or an
-- own workshop with the crane) fits a kit or a unit from storage. Its price
-- is the kit price, the replacement labor of every part and the parts the
-- vehicle needs in a larger size for that engine (getRequiredParts). When it
-- completes, on the vehicle as it is:
--   1. the old engine leaves as one used unit with its parts' records, to
--      where the workshop's removed parts go (a dealer keeps it);
--   2. the parts of the new engine are installed, engine oil and coolant are
--      drained (a new engine comes empty);
--   3. the required parts are replaced, each with its own log entry;
--   4. the engine option is stored as pending (spec.pendingEngine).
-- The order then runs to its end and is logged. Only afterwards the vehicle
-- is reloaded with the pending option (updatePendingChanges), so the reload
-- never carries a running order and a failed or interrupted reload repeats
-- the reload alone, never the exchange of the parts. The pending option is
-- saved with the vehicle. The same engine again needs no reload.
--
-- What follows the power of the new engine: the oil capacities, at no cost
-- (levels are shares of the capacity, so the gearbox and hydraulic oil keep
-- their fill, quality and condition), and the size grades of air filter and
-- battery, which are replaced when they are too small. The hydraulic pump and
-- the steering stay as built (spec.hydraulicHp) until an engine needs another
-- type of pump (ADS_Hydraulic.needsLargerPump), which is then replaced too.
--
-- By hand: the player's own work with the impact wrench takes an engine out
-- and puts one in as two orders, with the crane and scanner of a swap
-- (ADS_PlayerWorkshop offers them, ADS_ServicePointHud shows them):
--   - REMOVE_ENGINE puts the old engine down beside the vehicle as a used
--     unit and dismantles every part of it. The transmission stays.
--   - INSTALL_ENGINE fits a unit that lies nearby, for its time share of the
--     swap's labor, and is a swap from there on. The unit is used up; the
--     required parts are bought with the work at list price, in the make of
--     the engine, and the old ones lie where the pallet was.
-- Engine oil and coolant are drained by hand before both (rule engineFluids)
-- and filled by hand afterwards. A removed engine leaves the workshops the
-- swap order: it fits an engine all the same and has no old one to return.
--
-- Console: ads_engineChange changes the option and leaves the parts alone;
-- ads_engineBox makes a unit of the fitted engine.

ADS_EngineSwap = ADS_EngineSwap or {}

local M = ADS_EngineSwap

-- ==========================================================
--                        CONSTANTS
-- ==========================================================

M.MOTOR_CONFIG_NAME = "motor"
-- Order id of a kit in the parts menu: the prefix and the option's save id.
M.KIT_ID_PREFIX = "engineSwap:"
-- An engine unit without it is not an engine (electric vehicles).
M.CORE_PART_ID = "cylinderPistonCranktrain"

local RELOAD_XML_NAME = "adsEngineChangeXML"

local MOTOR_KEY = "vehicle.motorized.motorConfigurations.motorConfiguration(%d).motor"
local TRANSMISSION_KEY = "vehicle.motorized.motorConfigurations.motorConfiguration(%d).transmission"
-- Top speeds closer than this (km/h) are the same transmission.
local TOP_SPEED_TOLERANCE = 0.5
-- ADS states engine power in metric hp per kW (ADS_VehicleProfile).
local HP_PER_KW = 1.36
-- The store label is shown besides the actual hp when they differ by more.
local LABEL_HP_TOLERANCE = 3
local TURBO_PART_ID = "turbocharger"
-- Engines of two options closer than this (hp) are the same engine.
local ENGINE_HP_TOLERANCE = 1
-- Fluids that leave with the old engine. By hand they are drained before; the
-- amount (l) that counts as empty is the one of the drain points (ADS_FieldDrain).
local ENGINE_FLUIDS = {"motorOil", "coolant"}
local FLUID_RESIDUE_LITERS = 0.05
-- Old parts that a new engine replaces lie this far (m) apart.
local REPLACED_PART_SPACING = 0.6
local REPLACED_PART_DROP_HEIGHT = 0.15
-- A pending engine change is tried again after this time; a change that
-- failed to load waits longer and is given up after MAX_LOAD_FAILURES until
-- the savegame is loaded again.
local PENDING_RETRY_MS = 1000
local PENDING_FAILURE_RETRY_MS = 60000
local MAX_LOAD_FAILURES = 3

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

--- The options an engine swap can fit, in shop order, and the pricing
--- reference among them.
function M.getSwapTargets(vehicle)
    local targets, reference = {}, nil
    for _, option in ipairs(M.getEngineOptions(vehicle)) do
        if option.isSwapTarget then
            targets[#targets + 1] = option
            reference = option.isReference and option or reference
        end
    end
    return targets, reference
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
--- order; empty for a vehicle without a combustion engine. With an engine
--- option: the parts it has with that engine, which only differ by the
--- turbocharger.
function M.getSwapPartIds(vehicle, option)
    local applicable = {}
    for _, definition in ipairs(ADS_Components.getApplicableComponents(vehicle)) do
        applicable[definition.id] = true
    end
    if option ~= nil then
        local hasTurbo = ADS_VehicleProfile.getHasTurbochargerAtPower(vehicle, option.hp)
        if hasTurbo ~= nil then
            applicable[TURBO_PART_ID] = hasTurbo
        end
    end
    local ids = {}
    if applicable[M.CORE_PART_ID] then
        for _, id in ipairs(getConfig().PARTS or {}) do
            if applicable[id] then
                ids[#ids + 1] = id
            end
        end
    end
    return ids
end

--- Ids of the engine unit's parts that are on the vehicle (both sides).
function M.getInstalledPartIds(vehicle)
    local ids = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle)) do
        if ADS_Components.isComponentInstalled(vehicle, id) then
            ids[#ids + 1] = id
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

--- Id of the kit that fits an engine option, such as "engineSwap:3".
function M.getKitId(option)
    return M.KIT_ID_PREFIX .. M.getEngineIdentity(option).saveId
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
    if #M.getSwapPartIds(vehicle) == 0 then
        return entries
    end
    local options, reference = M.getSwapTargets(vehicle)
    for _, option in ipairs(options) do
        if reference ~= nil then
            local engine = M.getEngineIdentity(option)
            local partIds = M.getSwapPartIds(vehicle, option)
            local entry = {
                componentId = M.getKitId(option),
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

local function findOption(options, saveId)
    for _, option in ipairs(options) do
        if M.getEngineIdentity(option).saveId == saveId then
            return option
        end
    end
    return nil
end

--- The swap target a kit id names and the pricing reference, or nil.
function M.getKitOption(vehicle, kitId)
    kitId = tostring(kitId or "")
    if string.sub(kitId, 1, #M.KIT_ID_PREFIX) ~= M.KIT_ID_PREFIX then
        return nil
    end
    local targets, reference = M.getSwapTargets(vehicle)
    return findOption(targets, string.sub(kitId, #M.KIT_ID_PREFIX + 1)), reference
end

--- The swap target an engine unit (box state) fits: its own option, or the
--- option with the same engine on the fitted transmission.
function M.getUnitOption(vehicle, state)
    local targets = M.getSwapTargets(vehicle)
    local own = findOption(targets, state.motorConfigSaveId)
    if own ~= nil or (tonumber(state.engineHp) or 0) <= 0 then
        return own
    end
    for _, option in ipairs(targets) do
        if option.hp ~= nil and math.abs(option.hp - state.engineHp) <= ENGINE_HP_TOLERANCE then
            return option
        end
    end
    return nil
end

--- Whether an engine unit fits the vehicle as the engine a kit id names.
function M.isUnitForKit(vehicle, state, kitId)
    if string.sub(tostring(kitId or ""), 1, #M.KIT_ID_PREFIX) ~= M.KIT_ID_PREFIX then
        return false
    end
    local option = M.getUnitOption(vehicle, state)
    return option ~= nil and M.getKitId(option) == kitId
end

--- Name of the engine a kit id stands for, such as "120 C, 117 hp"; the
--- option may have left the swap targets since it was logged.
function M.getKitEngineName(vehicle, kitId)
    local saveId = string.sub(tostring(kitId or ""), #M.KIT_ID_PREFIX + 1)
    local option = findOption(M.getEngineOptions(vehicle), saveId)
    return option ~= nil and M.formatEngine(M.getEngineIdentity(option).name, option.hp, option.labelHp) or saveId
end

--- Name of the swap a kit id stands for, such as "Engine swap: 120 C, 117 hp".
function M.getKitName(vehicle, kitId)
    return string.format(g_i18n:getText("ads_engine_swap_kit"), M.getKitEngineName(vehicle, kitId))
end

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

--- Why the vehicle cannot be reloaded now, or nil (both sides).
function M.getReloadObstacle(vehicle)
    if (vehicle.rootVehicle or vehicle) ~= vehicle then
        return "notRootVehicle"
    end
    if vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() then
        return "aiActive"
    end
    local _, reason = collectReloadVehicles(vehicle, {}, {})
    return reason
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
    local reason = M.getReloadObstacle(vehicle)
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

-- ----------------------------------------------------------
--                      PENDING CHANGE
-- ----------------------------------------------------------

-- Vehicles whose fitted engine unit still waits for its engine option
-- (spec.pendingEngine), with the time to the next try and the failures.
local pendingChanges = setmetatable({}, {__mode = "k"})

local function setPendingEngine(vehicle, saveId)
    vehicle.spec_AdvancedDamageSystem.pendingEngine = saveId
    pendingChanges[vehicle] = saveId ~= nil and {delay = 0, failures = 0} or nil
end

--- Save id of the engine option waiting for the reload, or nil (server).
function M.getPendingEngine(vehicle)
    local spec = vehicle ~= nil and vehicle.spec_AdvancedDamageSystem or nil
    return spec ~= nil and spec.pendingEngine or nil
end

-- Reloads the vehicle with its pending option once no order runs on it.
local function applyPendingEngine(vehicle, state)
    local spec = vehicle.spec_AdvancedDamageSystem
    local saveId = spec.pendingEngine
    state.delay = PENDING_RETRY_MS
    if ADS_Maintenance.isUnderService(vehicle) then
        return
    end
    local option = findOption(M.getEngineOptions(vehicle), saveId)
    if option == nil or option.isFitted then
        if option == nil then
            Logging.warning("ADS: '%s' no longer has the engine option '%s' of its engine swap.",
                tostring(vehicle.configFileName), tostring(saveId))
        end
        setPendingEngine(vehicle, nil)
        return
    end
    -- The reload saves at once: the new vehicle must not repeat the change,
    -- the old one keeps it in case the load fails.
    spec.pendingEngine = nil
    local started, reason = M.changeEngine(vehicle, option.index, function(success)
        if success then
            return
        end
        state.failures = state.failures + 1
        state.delay = PENDING_FAILURE_RETRY_MS
        if state.failures < MAX_LOAD_FAILURES then
            pendingChanges[vehicle] = state
        else
            Logging.error("ADS: The engine change of '%s' is given up until the savegame is loaded again.",
                tostring(vehicle.configFileName))
        end
    end)
    spec.pendingEngine = saveId
    if started then
        pendingChanges[vehicle] = nil
    elseif state.reason ~= reason then
        state.reason = reason
        Logging.info("ADS: The engine change of '%s' waits (%s).", tostring(vehicle.configFileName), tostring(reason))
    end
end

--- Server, every frame: idle unless an engine change is pending.
function M.updatePendingChanges(dt)
    if next(pendingChanges) == nil then
        return
    end
    -- A failed start keeps its entry; entries are only cleared meanwhile.
    for vehicle, state in pairs(pendingChanges) do
        state.delay = state.delay - dt
        if vehicle.isDeleted then
            pendingChanges[vehicle] = nil
        elseif state.delay <= 0 then
            applyPendingEngine(vehicle, state)
        end
    end
end

-- ==========================================================
--                       SWAP ORDER
-- ==========================================================

local SWAP_ENGINE = ADS_Maintenance.PROCEDURE_TYPES.SWAP_ENGINE

-- Whether the engine of a kit id can go into the vehicle at all.
local function isKitAvailable(vehicle, kitId)
    return M.isEnabled() and M.hasEngineOptions(vehicle)
        and M.getKitOption(vehicle, kitId) ~= nil and #M.getSwapPartIds(vehicle) > 0
end

-- Vehicles whose engine is not the farm's, or is just being changed.
local function getEngineRefusal(vehicle)
    if ADS_Leasing.isLeasedVehicle(vehicle) or ADS_RepairContracts.isContractVehicle(vehicle) then
        return "engineSwapNotOwned"
    end
    return M.getPendingEngine(vehicle) ~= nil and "engineSwapPending" or nil
end

-- The refusals above and the texts of getReloadObstacle.
local function getVehicleRefusal(vehicle)
    local refusal = getEngineRefusal(vehicle)
    if refusal ~= nil then
        return refusal
    end
    local obstacle = M.getReloadObstacle(vehicle)
    if obstacle == "aiActive" then
        return "engineSwapHelperActive"
    elseif obstacle ~= nil then
        return "engineSwapAttachments"
    end
    return nil
end

--- Parts outside the engine unit that are too small for the engine option: {type, targetId, grade} with the procedure type that
--- replaces the part.
function M.getRequiredParts(vehicle, option)
    local parts = {}
    if option.isFitted then
        return parts
    end
    local types = ADS_Maintenance.PROCEDURE_TYPES
    for _, id in ipairs(ADS_VehicleProfile.GRADED_CONSUMABLES) do
        local grade = ADS_VehicleProfile.getLargerConsumableGrade(vehicle, id, option.hp)
        if grade ~= nil and ADS_Consumables.isConsumableApplicable(vehicle, id) then
            parts[#parts + 1] = {type = types.REPLACE_CONSUMABLE, targetId = id, grade = grade}
        end
    end
    if ADS_Hydraulic.needsLargerPump(vehicle, option.hp) then
        parts[#parts + 1] = {type = types.REPLACE_COMPONENT, targetId = ADS_Hydraulic.PUMP_COMPONENT_ID}
    end
    return parts
end

--- Ids of every part a swap order replaces: the engine and the required parts.
function M.getReplacedPartIds(vehicle, targetId)
    local ids = {unpack(ADS_Config.ENGINE_SWAP.PARTS)}
    local option = M.getKitOption(vehicle, targetId)
    for _, part in ipairs(option ~= nil and M.getRequiredParts(vehicle, option) or {}) do
        ids[#ids + 1] = part.targetId
    end
    return ids
end

-- Price of a required part; the workshop always supplies it new, in the make
-- of the engine.
local function getRequiredPartQuote(vehicle, part, partType, tier, ctx)
    if part.type == ADS_Maintenance.PROCEDURE_TYPES.REPLACE_COMPONENT then
        return ADS_Maintenance.getComponentReplacementQuote(vehicle, part.targetId, partType, ctx)
    end
    return ADS_Maintenance.calculateConsumableProcedure(vehicle, part.type, part.targetId,
        ADS_PartsShop.getConsumableQuality(tier), ctx, nil, part.grade)
end

local function newQuote(partPrice)
    return {price = partPrice, materialPrice = 0, partPrice = partPrice,
        laborPrice = 0, laborHours = 0, duration = 0}
end

local function addWork(quote, work)
    local materialPrice = work.materialPrice or 0
    quote.price = quote.price + (work.partPrice or 0) + materialPrice + work.laborPrice
    quote.materialPrice = quote.materialPrice + materialPrice
    quote.laborPrice = quote.laborPrice + work.laborPrice
    quote.laborHours = quote.laborHours + work.laborHours
    quote.duration = quote.duration + work.duration
end

-- Adds the labor of engine parts whose price is part of the unit; laborShare
-- is the share of a replacement that removing or fitting alone takes.
local function addEngineLabor(quote, vehicle, partIds, partType, ctx, laborShare)
    for _, id in ipairs(partIds) do
        addWork(quote, ADS_Maintenance.getComponentReplacementQuote(vehicle, id, partType, ctx,
            {partMultiplier = 0, laborMultiplier = laborShare}))
    end
end

--- Price of the swap: the engine unit (partPrice, waived for a unit from
--- storage), the required parts and the labor of both. materialPrice holds
--- only what shop supplies are charged on, as in an order for that part.
function M.getSwapQuote(vehicle, kitId, partType, ctx)
    local option, reference = M.getKitOption(vehicle, kitId)
    local modelTarget = option ~= nil and ADS_PartsShop.getModelTarget(vehicle) or nil
    local tier = ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, partType)
    if modelTarget == nil or tier == nil then
        return nil, "engineSwapUnavailable"
    end
    local partIds = M.getSwapPartIds(vehicle, option)
    local partPrice = M.getKitPrice(modelTarget, partIds, option, reference, tier)
        * ADS_Workshop.getPartMultiplier(ctx, ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT)
    local quote = newQuote(partPrice)
    addEngineLabor(quote, vehicle, partIds, partType, ctx)
    for _, part in ipairs(M.getRequiredParts(vehicle, option)) do
        addWork(quote, getRequiredPartQuote(vehicle, part, partType, tier, ctx))
    end
    return quote
end

-- Installs the parts of the new engine: all new, or as recorded in a used
-- unit. A part the used unit lacks is missing afterwards.
local function installEngineParts(vehicle, option, partType, unit, defectMultiplier)
    local records = {}
    for _, record in ipairs(unit ~= nil and unit.engineParts or {}) do
        records[record.componentId] = record
    end
    local fitted = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle, option)) do
        fitted[id] = true
        ADS_Components.setComponentPresent(vehicle, id, true)
        local record = records[id]
        if record ~= nil then
            local installed = vehicle:replaceADSComponent(id, AdvancedDamageSystem.PART_TYPES[record.tier], {
                partState = {
                    resource = record.resource,
                    stress = record.stress,
                    isUsed = unit.isUsed,
                    defect = record.defect,
                    defectRevealed = record.defectRevealed,
                    breakdowns = record.breakdowns
                },
                defectMultiplier = defectMultiplier
            })
            if not installed then
                return false
            end
        elseif unit ~= nil and unit.isUsed then
            ADS_Components.dismantleComponent(vehicle, id)
        elseif not vehicle:replaceADSComponent(id, partType, {defectMultiplier = defectMultiplier}) then
            return false
        end
    end
    for _, id in ipairs(M.getSwapPartIds(vehicle)) do
        if not fitted[id] then
            ADS_Components.dismantleComponent(vehicle, id)
            ADS_Components.setComponentPresent(vehicle, id, false)
        end
    end
    return true
end

-- Replaces a required part as a procedure of its own would: the old part is
-- returned or sold, the step is logged and starts its warranty. A replaced
-- pump is the size of the new engine. returnPosition: where the player finds
-- the old part, as no box or stock item of theirs marks a place for it.
local function replaceRequiredPart(vehicle, workOrder, ctx, part, partType, defectMultiplier, returnPosition)
    local isComponent = part.type == ADS_Maintenance.PROCEDURE_TYPES.REPLACE_COMPONENT
    local step = {type = part.type, targetId = part.targetId, returnPosition = returnPosition}
    if isComponent then
        step.partType = partType
    else
        step.consumableQuality = ADS_PartsShop.getConsumableQuality(
            ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, partType))
    end
    local removed = ADS_PlayerWorkshop.getRemovedProcedurePart(ctx, vehicle, workOrder, step)
    ADS_Maintenance.collectResolvedBreakdownIds(vehicle, step)
    local isReplaced
    if isComponent then
        isReplaced = vehicle:replaceADSComponent(part.targetId, partType, {defectMultiplier = defectMultiplier})
    else
        isReplaced = vehicle:replaceADSConsumable(part.targetId, step.consumableQuality)
    end
    if not isReplaced then
        Logging.warning("ADS: The engine swap of '%s' could not replace '%s'.",
            tostring(vehicle.configFileName), tostring(part.targetId))
        return
    end
    if part.targetId == ADS_Hydraulic.PUMP_COMPONENT_ID then
        vehicle.spec_AdvancedDamageSystem.hydraulicHp = nil
    end
    if removed ~= nil and not ADS_OwnWorkshop.sellRemovedPartServer(ctx, vehicle, step, removed) then
        ADS_PlayerWorkshop.returnRemovedProcedurePart(vehicle, step, removed)
    end
    ADS_Maintenance.addProcedureLogEntry(vehicle, workOrder, step)
    ADS_Workshop.emit(ADS_Workshop.EVENTS.PROCEDURE_COMPLETED, ctx, vehicle, workOrder, step)
end

local function drainEngineFluids(vehicle, ctx)
    for _, fluidKey in ipairs(ENGINE_FLUIDS) do
        local _, capacity, level = ADS_Consumables.getFluidRoomLiters(vehicle, fluidKey)
        if ADS_Consumables.drainFluid(vehicle, fluidKey, nil, false) then
            ADS_UsedFluids.disposeServiceFluidServer(vehicle, fluidKey, capacity * level, ctx)
        end
    end
end

-- Puts a removed engine down as a used unit, by default beside the vehicle.
local function spawnRemovedEngine(vehicle, engine, parts, position)
    local spawned, message = ADS_SparePartsBox.spawnEngineBox(vehicle, engine, parts[1].tier, parts,
        {isUsed = true, position = position})
    if not spawned then
        Logging.error("ADS: The removed engine of '%s' could not be placed: %s",
            tostring(vehicle.configFileName), tostring(message))
    end
    return spawned == true
end

-- The old engine is sold by the storekeeper when the workshop does so with
-- removed parts, else it lies where the fitted unit was or beside the vehicle.
local function returnOldEngine(vehicle, procedure, ctx, engine, parts, position)
    local resource = 0
    for _, part in ipairs(parts) do
        resource = resource + part.resource / #parts
    end
    if ADS_OwnWorkshop.sellRemovedPartServer(ctx, vehicle, procedure, {
        boxed = true, tier = parts[1].tier, state = {resource = resource}, engineParts = parts}) then
        return
    end
    spawnRemovedEngine(vehicle, engine, parts, position)
end

-- Fits the engine of a swap order or, by hand, of an engine unit; an engine
-- removed before leaves no old one to return.
local function applySwap(vehicle, workOrder, procedure, ctx)
    local option = M.getKitOption(vehicle, procedure.targetId)
    if option == nil then
        return false
    end
    local unit, partCost, position
    if ADS_PlayerWorkshop.procedureUsesPhysicalPart(ctx, vehicle, procedure) then
        local tier
        unit, tier, partCost = ADS_PlayerWorkshop.getProcedurePartState(vehicle, workOrder, procedure)
        if unit == nil then
            return false
        end
        procedure.partType = AdvancedDamageSystem.PART_TYPES[tier] or procedure.partType
        local box = ADS_PlayerWorkshop.getProcedureBox(vehicle, workOrder, procedure)
        position = {getWorldTranslation(box.rootNode)}
    end

    local oldEngine, oldParts
    if ADS_PlayerWorkshop.returnsRemovedParts(ctx, vehicle) then
        oldEngine, oldParts = M.getFittedEngineUnit(vehicle)
    end
    ADS_Maintenance.collectResolvedBreakdownIds(vehicle, procedure)
    local requiredParts = M.getRequiredParts(vehicle, option)
    local defectMultiplier = ADS_Workshop.getInstallDefectMultiplier(
        ctx, ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT)
    if not installEngineParts(vehicle, option, procedure.partType, unit, defectMultiplier) then
        return false
    end
    drainEngineFluids(vehicle, ctx)
    if oldEngine ~= nil then
        returnOldEngine(vehicle, procedure, ctx, oldEngine, oldParts, position)
    end
    if (tonumber(partCost) or 0) > 0 then
        procedure.stockCost = math.max(tonumber(procedure.stockCost) or 0, 0) + partCost
    end
    if not option.isFitted then
        local hydraulicHp = ADS_Hydraulic.getMachineHorsepower(vehicle)
        vehicle.spec_AdvancedDamageSystem.hydraulicHp = hydraulicHp > 0 and hydraulicHp or nil
        for i, part in ipairs(requiredParts) do
            -- By hand the old parts take the place of the used up pallet.
            local returnPosition = position ~= nil and ADS_PlayerWorkshop.isSelfService(ctx)
                and {position[1] + (i - (#requiredParts + 1) * 0.5) * REPLACED_PART_SPACING,
                    position[2] + REPLACED_PART_DROP_HEIGHT, position[3]} or nil
            replaceRequiredPart(vehicle, workOrder, ctx, part, procedure.partType, defectMultiplier, returnPosition)
        end
        setPendingEngine(vehicle, M.getEngineIdentity(option).saveId)
    end
    return true
end

-- An engine comes in the sold makes only; a used unit keeps the make it had.
local function isEngineMake(partType)
    local tier = ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, partType)
    return tier ~= nil and tier ~= "USED"
end

-- The same for every work on the whole engine, in a workshop and by hand.
local function getEngineRequirements(vehicle, procedure)
    return {
        category = ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT,
        tools = {ADS_Workshop.TOOLS.HEAVY_CRANE, ADS_Workshop.TOOLS.SCANNER},
        serviceClass = "shop",
        operation = "replacement",
        parts = ADS_Maintenance.getProcedurePartRequirement(procedure),
        trade = ADS_Workshop.TRADES.MECHANICAL,
        features = {}
    }
end

ADS_Maintenance.registerProcedureType(SWAP_ENGINE, {
    -- Before every other work of the order: a fluid replacement or an
    -- inspection in it then finds the new engine.
    priority = 5,
    getCategory = function(procedure)
        return ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT
    end,
    normalize = function(procedure)
        procedure.partType = procedure.partType or AdvancedDamageSystem.PART_TYPES.OEM
    end,
    validate = function(vehicle, procedure, ctx)
        if ADS_PlayerWorkshop.isSelfService(ctx) then
            return false, "engineSwapWorkshopOnly"
        end
        if not isKitAvailable(vehicle, procedure.targetId) then
            return false, "engineSwapUnavailable"
        end
        if not isEngineMake(procedure.partType) then
            return false, "invalidPartType"
        end
        local refusal = getVehicleRefusal(vehicle)
        return refusal == nil, refusal
    end,
    getRequirements = getEngineRequirements,
    quote = function(vehicle, procedure, ctx)
        return M.getSwapQuote(vehicle, procedure.targetId, procedure.partType, ctx)
    end,
    apply = applySwap,
    getLogServiceType = function(procedure)
        return AdvancedDamageSystem.STATUS.REPAIR
    end
})

-- ==========================================================
--                       WORK BY HAND
-- ==========================================================

local REMOVE_ENGINE = ADS_Maintenance.PROCEDURE_TYPES.REMOVE_ENGINE
local INSTALL_ENGINE = ADS_Maintenance.PROCEDURE_TYPES.INSTALL_ENGINE

--- The engine of the vehicle as the impact wrench works on it (both sides):
--- {kitId, name, isInstalled}, isInstalled while any of its parts is on the
--- vehicle. Nil for a vehicle without a choice of engines.
function M.getHandEngine(vehicle)
    if not M.isEnabled() or not M.hasEngineOptions(vehicle) or #M.getSwapPartIds(vehicle) == 0 then
        return nil
    end
    for _, option in ipairs(M.getSwapTargets(vehicle)) do
        if option.isFitted then
            local kitId = M.getKitId(option)
            return {kitId = kitId, name = M.getKitEngineName(vehicle, kitId),
                isInstalled = #M.getInstalledPartIds(vehicle) > 0}
        end
    end
    return nil
end

local function hasEngineFluids(vehicle)
    for _, fluidKey in ipairs(ENGINE_FLUIDS) do
        local _, capacity, level = ADS_Consumables.getFluidRoomLiters(vehicle, fluidKey)
        if capacity * level >= FLUID_RESIDUE_LITERS then
            return true
        end
    end
    return false
end

-- After the tool and part rules: nobody drains an engine in the field only to
-- learn that the crane is missing.
ADS_Workshop.registerRule("engineFluids", {priority = 35, check = function(ctx, vehicle, procedure)
    if (procedure.type == REMOVE_ENGINE or procedure.type == INSTALL_ENGINE) and hasEngineFluids(vehicle) then
        return false, "engineFluidsNotDrained"
    end
    return true
end})

--- Time of fitting a unit by hand and the parts the vehicle needs in a larger
--- size for that engine. The work brings those parts itself, so they are in
--- the price (list price, in the make of the engine), not in partPrice, which
--- a part from a box waives.
local function getInstallQuote(vehicle, kitId, partType, ctx)
    local option = M.getKitOption(vehicle, kitId)
    local modelTarget = option ~= nil and ADS_PartsShop.getModelTarget(vehicle) or nil
    local tier = ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, partType)
    if modelTarget == nil or tier == nil then
        return nil, "engineSwapUnavailable"
    end
    local quote = newQuote(0)
    addEngineLabor(quote, vehicle, M.getSwapPartIds(vehicle, option), partType, ctx,
        ADS_PlayerWorkshop.getInstallTimeShare())
    for _, part in ipairs(M.getRequiredParts(vehicle, option)) do
        local price = ADS_PartsShop.getUnitPrice(modelTarget, part.targetId, tier, part.grade)
        local work = getRequiredPartQuote(vehicle, part, partType, tier, ctx)
        if price == nil or work == nil then
            return nil, "calculationFailed"
        end
        addWork(quote, {laborPrice = work.laborPrice, laborHours = work.laborHours, duration = work.duration})
        quote.price = quote.price + price
    end
    return quote
end

-- A free spot beside the vehicle for a pallet; without one the default place.
local function getRemovedEnginePosition(vehicle)
    local spots = ADS_PartsShop.findDeliverySpots({kind = ADS_PartsShop.DELIVERY.VEHICLE}, vehicle,
        vehicle:getOwnerFarmId(), 1, true)
    return spots ~= nil and spots[1] or nil
end

local function applyRemoval(vehicle, workOrder, procedure, ctx)
    local engine, parts = M.getFittedEngineUnit(vehicle)
    if engine == nil then
        return false
    end
    ADS_Maintenance.collectResolvedBreakdownIds(vehicle, procedure)
    -- The pallet first: an engine that cannot be put down stays in the vehicle.
    if not spawnRemovedEngine(vehicle, engine, parts, getRemovedEnginePosition(vehicle)) then
        return false
    end
    for _, part in ipairs(parts) do
        ADS_Components.dismantleComponent(vehicle, part.componentId)
    end
    drainEngineFluids(vehicle, ctx)
    return true
end

ADS_Maintenance.registerProcedureType(REMOVE_ENGINE, {
    priority = 15,
    getCategory = function(procedure)
        return ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT
    end,
    validate = function(vehicle, procedure, ctx)
        if not ADS_PlayerWorkshop.isSelfService(ctx) then
            return false, "selfServiceOnly"
        end
        local engine = M.getHandEngine(vehicle)
        if engine == nil or engine.kitId ~= procedure.targetId then
            return false, "engineSwapUnavailable"
        end
        if not engine.isInstalled then
            return false, "engineAlreadyRemoved"
        end
        local refusal = getEngineRefusal(vehicle)
        if refusal ~= nil then
            return false, refusal
        end
        if ADS_Maintenance.isServiceTargetRunning(vehicle) then
            return false, "engineRunning"
        end
        return true
    end,
    getRequirements = getEngineRequirements,
    quote = function(vehicle, procedure, ctx)
        local quote = newQuote(0)
        addEngineLabor(quote, vehicle, M.getInstalledPartIds(vehicle), AdvancedDamageSystem.PART_TYPES.OEM, ctx,
            ADS_PlayerWorkshop.getDismantleTimeShare())
        return quote
    end,
    apply = applyRemoval,
    getLogServiceType = function(procedure)
        return AdvancedDamageSystem.STATUS.REPAIR
    end
})

ADS_Maintenance.registerProcedureType(INSTALL_ENGINE, {
    priority = 12,
    getCategory = function(procedure)
        return ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT
    end,
    normalize = function(procedure)
        procedure.partType = procedure.partType or AdvancedDamageSystem.PART_TYPES.OEM
    end,
    validate = function(vehicle, procedure, ctx)
        if not ADS_PlayerWorkshop.isSelfService(ctx) then
            return false, "selfServiceOnly"
        end
        if not isKitAvailable(vehicle, procedure.targetId) then
            return false, "engineSwapUnavailable"
        end
        if not isEngineMake(procedure.partType) then
            return false, "invalidPartType"
        end
        if #M.getInstalledPartIds(vehicle) > 0 then
            return false, "engineStillInstalled"
        end
        local refusal = getVehicleRefusal(vehicle)
        if refusal ~= nil then
            return false, refusal
        end
        if ADS_Maintenance.isServiceTargetRunning(vehicle) then
            return false, "engineRunning"
        end
        return true
    end,
    getRequirements = getEngineRequirements,
    quote = function(vehicle, procedure, ctx)
        return getInstallQuote(vehicle, procedure.targetId, procedure.partType, ctx)
    end,
    apply = applySwap,
    getLogServiceType = function(procedure)
        return AdvancedDamageSystem.STATUS.REPAIR
    end
})

-- ==========================================================
--                   SAVEGAME AND NETWORK
-- ==========================================================

function M.registerSavegameSchema(schema, baseKey)
    schema:register(XMLValueType.FLOAT, baseKey .. "#hydraulicHp",
        "Power [hp] the hydraulic pump was built for, once an engine swap kept it")
    schema:register(XMLValueType.STRING, baseKey .. "#pendingEngine",
        "Save id of the engine option a finished engine swap still has to load")
end

function M.initializeState(vehicle)
    local spec = vehicle.spec_AdvancedDamageSystem
    spec.hydraulicHp = nil
    spec.pendingEngine = nil
end

function M.saveState(vehicle, xmlFile, key)
    local spec = vehicle.spec_AdvancedDamageSystem
    if spec.hydraulicHp ~= nil then
        xmlFile:setValue(key .. "#hydraulicHp", spec.hydraulicHp)
    end
    if spec.pendingEngine ~= nil then
        xmlFile:setValue(key .. "#pendingEngine", spec.pendingEngine)
    end
end

function M.loadState(vehicle, xmlFile, key)
    local hydraulicHp = tonumber(xmlFile:getValue(key .. "#hydraulicHp"))
    vehicle.spec_AdvancedDamageSystem.hydraulicHp = hydraulicHp ~= nil and hydraulicHp > 0 and hydraulicHp or nil
    local pendingEngine = xmlFile:getValue(key .. "#pendingEngine")
    if vehicle.isServer and pendingEngine ~= nil and pendingEngine ~= "" then
        setPendingEngine(vehicle, pendingEngine)
    end
end

-- A swap changes hydraulicHp only together with the engine option, so the
-- reload brings it to the clients; the pending option stays on the server.
function M.writeStream(vehicle, streamId)
    streamWriteFloat32(streamId, vehicle.spec_AdvancedDamageSystem.hydraulicHp or 0)
end

function M.readStream(vehicle, streamId)
    local hydraulicHp = streamReadFloat32(streamId)
    vehicle.spec_AdvancedDamageSystem.hydraulicHp = hydraulicHp > 0 and hydraulicHp or nil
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
