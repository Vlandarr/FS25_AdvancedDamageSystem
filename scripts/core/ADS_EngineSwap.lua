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
-- each hp level as Active, Versu and Direct). An engine swap changes the
-- engine only: its targets are the options with the fitted option's
-- transmission name, and the pricing reference is the cheapest option of
-- that group. Another transmission comes with the powertrain (see below).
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
-- Mode (ENGINE_SWAP.MODE, a setting): OFF leaves engines to the shop, as in the
-- base game, ON offers swaps besides the shop, ADS_ONLY (default) locks the
-- shop. Switched off, no kit is sold and no engine is taken out or ordered,
-- but a vehicle whose engine is out still takes one by hand, and a pending
-- engine change still finishes.
--
-- Shop lock (ADS_ONLY): engine options are chosen only on the new-purchase store
-- page. When the shop customizes an owned vehicle (new or used alike), its engine
-- row stays in its place, offers only the fitted option and says that an engine
-- swap changes it. A row with a single option may refuse the controller focus
-- (MultiTextOptionElement:canReceiveFocus), and as the first row it leaves the
-- focus on the scroll bar; the focus then moves to the first usable option,
-- once per opened vehicle. The server keeps
-- the fitted motor in any configuration change it receives, so the engine of
-- an owned vehicle changes only through an engine swap.
--
-- Swap kits: the parts menu of every owned vehicle with a combustion engine
-- sells one kit per swap target; a vehicle with a single engine option gets
-- its own engine new (ADS_PartsShop takes the entries from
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
--      drained (a new engine comes empty), and its firmware is the factory
--      one again, whatever was installed (isTuningReset);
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
-- battery, which are replaced when they are too small. The hydraulic pump is
-- part of the engine unit, so its type and flow always suit the engine.
--
-- Powertrain: engine and transmission as one unit, which changes to an option
-- with another transmission or top speed. A kit id with POWERTRAIN_ID_PREFIX
-- instead of KIT_ID_PREFIX names it everywhere an engine's kit id is used
-- (parts menu, orders, log), and all the work above and below is the same
-- code. What differs:
--   - the unit also holds the gearbox parts of its option's transmission type
--     (ENGINE_SWAP.TRANSMISSION_PARTS); a vehicle whose type is unknown has
--     none and gets no powertrain. PTO and axles stay;
--   - it fits every vehicle of the model, but only as the very option it came
--     from (save id), and its price reference is the cheapest option of all;
--   - sold new are the options an engine swap cannot reach and the fitted one;
--   - the transmission oil is drained and its tuning is reset too;
--   - it takes the place of both: with the engine out and gearbox parts still
--     in, the vehicle takes an engine, or a powertrain once they are out.
--
-- By hand: the player's own work with the impact wrench takes an engine out
-- and puts one in as two orders, with the crane and scanner of a swap
-- (ADS_PlayerWorkshop offers them, ADS_ServicePointHud shows them):
--   - REMOVE_ENGINE puts the old engine down beside the vehicle as a used
--     unit and dismantles every part of it. The transmission stays, unless
--     the player takes both out as a powertrain.
--   - INSTALL_ENGINE fits a unit that lies nearby, for its time share of the
--     swap's labor, and is a swap from there on. The unit is used up; the
--     required parts are bought with the work at list price, in the make of
--     the engine, and the old ones lie where the pallet was.
-- Engine oil and coolant are drained by hand before both (rule engineFluids)
-- and filled by hand afterwards. A removed engine leaves the workshops the
-- swap order: it fits an engine all the same and has no old one to return.
--
-- Console: ads_engineChange changes the option and leaves the parts alone;
-- ads_engineBox makes a unit of the fitted engine ("transmission": of both).

ADS_EngineSwap = ADS_EngineSwap or {}

local M = ADS_EngineSwap

-- ==========================================================
--                        CONSTANTS
-- ==========================================================

M.MOTOR_CONFIG_NAME = "motor"
-- Order id of a kit in the parts menu: the prefix and the option's save id.
M.KIT_ID_PREFIX = "engineSwap:"
-- The same for engine and transmission as one unit.
M.POWERTRAIN_ID_PREFIX = "powertrainSwap:"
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
-- The gearbox oil; tractors with a shared circuit use it in the hydraulics too.
local POWERTRAIN_FLUIDS = {"motorOil", "coolant", "transmissionHydraulicOil"}
local FLUID_RESIDUE_LITERS = 0.05
-- Additional works that bring the factory state back: tuning belongs to the
-- unit it was installed on and leaves with it.
local ENGINE_RESET_WORKS = {"engineFactoryFirmware"}
local POWERTRAIN_RESET_WORKS = {"engineFactoryFirmware", "transmissionFactoryReset"}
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

-- Name of an option. The game numbers options without a name: the only one of
-- a vehicle is then named after the model.
local function getItemName(item, storeItem, itemCount)
    if item.hasDefaultName then
        return item.vehicleName or (itemCount == 1 and storeItem.name) or item.name
    end
    return item.name
end

--- The engine options of a vehicle in shop order: {index, saveId, name,
--- hp, labelHp, price, vehicleName, transmission, topSpeed, isFitted,
--- isSwapTarget, isReference, isSpeedVariant (another option has the same
--- transmission with a different top speed)}. Empty for a vehicle without
--- motor configurations. hp is the torque curve's power, else the store
--- label (labelHp); nil when the vehicle file has neither. Swap targets
--- share the fitted option's transmission and top speed (the fitted option
--- included: a same-engine swap); the reference is the cheapest swap target,
--- lowest index first.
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
            name = getItemName(item, storeItem, #items),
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
    local speeds, speedVariants = {}, {}
    for _, option in ipairs(options) do
        local transmission = option.transmission or ""
        speeds[transmission] = speeds[transmission] or option.topSpeed
        speedVariants[transmission] = speedVariants[transmission]
            or not isSameTopSpeed(option.topSpeed, speeds[transmission])
        option.isSwapTarget = fitted == nil or (option.transmission == fitted.transmission
            and isSameTopSpeed(option.topSpeed, fitted.topSpeed))
        if option.isSwapTarget and (reference == nil or option.price < reference.price) then
            reference = option
        end
    end
    if reference ~= nil then
        reference.isReference = true
    end
    for _, option in ipairs(options) do
        option.isSpeedVariant = speedVariants[option.transmission or ""] == true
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

-- Transmission type an engine option brings, by the rules of the vehicle.
local function getOptionTransmissionType(vehicle, option)
    return ADS_VehicleProfile.getTransmissionTypeWithMotor(vehicle, option.index, option.transmission)
end

-- Gearbox parts of a transmission type, nil when it has none.
local function getTransmissionPartIds(transmissionType)
    local ids = (ADS_Config.ENGINE_SWAP.TRANSMISSION_PARTS or {})[transmissionType]
    return ids ~= nil and #ids > 0 and ids or nil
end

--- The options engine and transmission can be changed to as one unit, in shop
--- order, and the pricing reference (the cheapest option of the vehicle).
--- Empty when the transmission type of the vehicle is not known.
function M.getPowertrainOptions(vehicle)
    local targets, reference = {}, nil
    if getTransmissionPartIds(ADS_VehicleProfile.getTransmissionType(vehicle)) == nil then
        return targets, reference
    end
    for _, option in ipairs(M.getEngineOptions(vehicle)) do
        if reference == nil or option.price < reference.price then
            reference = option
        end
        if getTransmissionPartIds(getOptionTransmissionType(vehicle, option)) ~= nil then
            targets[#targets + 1] = option
        end
    end
    return targets, reference
end

--- The powertrains offered for a vehicle: those sold new, which are the options
--- an engine swap does not reach and the fitted one, and those of the units
--- among boxes (optional, world objects). Also returns the reference.
function M.getPowertrainOffers(vehicle, boxes)
    local options, reference = M.getPowertrainOptions(vehicle)
    local offers = {}
    for _, option in ipairs(options) do
        local isOffered = option.isFitted or not option.isSwapTarget
        for _, box in ipairs(not isOffered and boxes or {}) do
            isOffered = isOffered or ADS_SparePartsBox.isCompatible(box, vehicle, M.getKitId(option, true))
        end
        if isOffered then
            offers[#offers + 1] = option
        end
    end
    return offers, reference
end

-- ==========================================================
--                         SWAP KITS
-- ==========================================================

local function getConfig()
    return ADS_Config ~= nil and ADS_Config.ENGINE_SWAP or {}
end

local function isMode(name)
    local config = getConfig()
    return config.MODE ~= nil and config.MODE == config.MODES[name]
end

function M.isEnabled()
    return not isMode("OFF")
end

local function hasCombustionEngine(vehicle)
    return getMotorConfigItems(vehicle) ~= nil and #M.getSwapPartIds(vehicle) > 0
end

--- Whether the engine of the vehicle can be swapped at all, if only for the
--- same one new: every combustion engine (both sides).
function M.isAvailable(vehicle)
    return M.isEnabled() and hasCombustionEngine(vehicle)
end

--- Whether an engine swap of the vehicle also replaces the part; false while
--- swaps are off.
function M.isEnginePart(vehicle, componentId)
    if not M.isAvailable(vehicle) then
        return false
    end
    for _, partId in ipairs(M.getSwapPartIds(vehicle)) do
        if partId == componentId then
            return true
        end
    end
    return false
end

--- Whether a kit id stands for engine and transmission as one unit.
function M.isPowertrainKit(kitId)
    return string.sub(tostring(kitId or ""), 1, #M.POWERTRAIN_ID_PREFIX) == M.POWERTRAIN_ID_PREFIX
end

-- Part ids of any powertrain, collected once.
local powertrainPartIds

--- Ids of every part a unit can hold, whatever the vehicle and its option.
--- Shared lists, not to be changed.
function M.getUnitPartIds(kitId)
    local engineParts = getConfig().PARTS or {}
    if not M.isPowertrainKit(kitId) then
        return engineParts
    end
    if powertrainPartIds == nil then
        powertrainPartIds = {unpack(engineParts)}
        local isListed = {}
        for _, transmissionParts in pairs(getConfig().TRANSMISSION_PARTS or {}) do
            for _, id in ipairs(transmissionParts) do
                if not isListed[id] then
                    isListed[id] = true
                    powertrainPartIds[#powertrainPartIds + 1] = id
                end
            end
        end
    end
    return powertrainPartIds
end

-- Gearbox parts of the unit with an engine option (default: the fitted one).
-- Of the vehicle's own transmission type only the parts it has.
local function appendTransmissionParts(vehicle, option, applicable, ids)
    local fittedType = ADS_VehicleProfile.getTransmissionType(vehicle)
    local optionType = option ~= nil and getOptionTransmissionType(vehicle, option) or fittedType
    for _, id in ipairs(getTransmissionPartIds(optionType) or {}) do
        if applicable[id] or optionType ~= fittedType then
            ids[#ids + 1] = id
        end
    end
end

--- Ids of the engine unit's parts the vehicle has, in ENGINE_SWAP.PARTS
--- order; empty for a vehicle without a combustion engine. With an engine
--- option: the parts it has with that engine, which only differ by the
--- turbocharger. isPowertrain: the gearbox parts follow.
function M.getSwapPartIds(vehicle, option, isPowertrain)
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
        if isPowertrain then
            appendTransmissionParts(vehicle, option, applicable, ids)
        end
    end
    return ids
end

--- Ids of the unit's parts that are on the vehicle (both sides).
function M.getInstalledPartIds(vehicle, isPowertrain)
    local ids = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle, nil, isPowertrain)) do
        if ADS_Components.isComponentInstalled(vehicle, id) then
            ids[#ids + 1] = id
        end
    end
    return ids
end

-- Whether a gearbox part of the powertrain is on the vehicle.
local function isTransmissionInstalled(vehicle)
    return #M.getInstalledPartIds(vehicle, true) > #M.getInstalledPartIds(vehicle)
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

--- Item name of an engine unit, or of one with its transmission.
function M.getUnitName(name, hp, hasTransmission)
    return string.format(g_i18n:getText(hasTransmission and "ads_powertrain_swap_unit" or "ads_engine_swap_unit"),
        M.formatEngine(name, hp))
end

-- Name of an option; as a powertrain with the transmission and, where options
-- differ in nothing else, the top speed, unless the name states them.
local function getOptionName(option, isPowertrain)
    local name = tostring(option.name or option.vehicleName or option.index)
    if not isPowertrain then
        return name
    end
    if option.transmission ~= nil
        and string.find(string.lower(name), string.lower(option.transmission), 1, true) == nil then
        name = name .. " " .. option.transmission
    end
    if option.isSpeedVariant and option.topSpeed ~= nil and string.find(name, "km/h", 1, true) == nil then
        name = string.format("%s %.0f km/h", name, option.topSpeed)
    end
    return name
end

--- Name of an option with its power, as formatEngine writes it.
function M.getOptionText(option, isPowertrain)
    return M.formatEngine(getOptionName(option, isPowertrain), option.hp, option.labelHp)
end

--- Identity an engine box keeps of an option: {saveId, name, hp,
--- hasTransmission (a powertrain)}.
function M.getEngineIdentity(option, isPowertrain)
    return {
        saveId = tostring(option.saveId or option.index),
        name = getOptionName(option, isPowertrain),
        hp = option.hp,
        hasTransmission = isPowertrain == true
    }
end

--- Id of the kit that fits an engine option, such as "engineSwap:3", or
--- "powertrainSwap:3" with its transmission.
function M.getKitId(option, isPowertrain)
    return (isPowertrain and M.POWERTRAIN_ID_PREFIX or M.KIT_ID_PREFIX) .. tostring(option.saveId or option.index)
end

--- Parts menu entries of the kits sold for a vehicle, one per swap target
--- (the fitted engine included), then one per powertrain sold. Same shape as
--- the other ADS_PartsShop catalog entries, plus name, iconId, engine
--- (identity), partIds and isInstalled for the fitted option. Both kinds have
--- the same name: the menu marks a powertrain (engine.hasTransmission).
function M.getKitEntries(vehicle, modelTarget, tiers)
    local entries = {}
    if modelTarget == nil or not M.isAvailable(vehicle) then
        return entries
    end
    local function addEntries(options, reference, isPowertrain)
        local nameKey = "ads_engine_swap_kit"
        for _, option in ipairs(reference ~= nil and options or {}) do
            local partIds = M.getSwapPartIds(vehicle, option, isPowertrain)
            local entry = {
                componentId = M.getKitId(option, isPowertrain),
                nameKey = nameKey,
                name = string.format(g_i18n:getText(nameKey), M.getOptionText(option, isPowertrain)),
                iconId = ADS_SparePartsBox.ENGINE_ID,
                engine = M.getEngineIdentity(option, isPowertrain),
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
    local targets, reference = M.getSwapTargets(vehicle)
    addEntries(targets, reference, false)
    targets, reference = M.getPowertrainOffers(vehicle)
    addEntries(targets, reference, true)
    return entries
end

--- Server: identity of the fitted engine and a record per installed part of
--- it, as an engine box stores them (ADS_SparePartsBox.spawnEngineBox). The
--- vehicle is not changed. Nil without a fitted option or installed parts.
--- isPowertrain: with the gearbox parts; a vehicle that has none left gives
--- a plain engine.
function M.getFittedEngineUnit(vehicle, isPowertrain)
    local fitted = nil
    for _, option in ipairs(M.getEngineOptions(vehicle)) do
        if option.isFitted then
            fitted = option
        end
    end
    if fitted == nil then
        return nil
    end
    isPowertrain = isPowertrain == true and isTransmissionInstalled(vehicle)
    local records = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle, nil, isPowertrain)) do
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
    return M.getEngineIdentity(fitted, isPowertrain), records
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

-- Save id of the option a kit id names, nil when it is no kit id.
local function getKitSaveId(kitId)
    kitId = tostring(kitId or "")
    for _, prefix in ipairs({M.KIT_ID_PREFIX, M.POWERTRAIN_ID_PREFIX}) do
        if string.sub(kitId, 1, #prefix) == prefix then
            return string.sub(kitId, #prefix + 1)
        end
    end
    return nil
end

--- The option a kit id names and the pricing reference, or nil when the
--- vehicle does not take it.
function M.getKitOption(vehicle, kitId)
    local saveId = getKitSaveId(kitId)
    if saveId == nil then
        return nil
    end
    local targets, reference
    if M.isPowertrainKit(kitId) then
        targets, reference = M.getPowertrainOptions(vehicle)
    else
        targets, reference = M.getSwapTargets(vehicle)
    end
    return findOption(targets, saveId), reference
end

--- The option an engine unit (box state) fits: its own option, or for an
--- engine alone the option with the same engine on the fitted transmission.
function M.getUnitOption(vehicle, state)
    if state.hasTransmission then
        return findOption(M.getPowertrainOptions(vehicle), state.motorConfigSaveId)
    end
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

--- Whether an engine unit fits the vehicle as the unit a kit id names. An
--- engine is no powertrain and the other way round.
function M.isUnitForKit(vehicle, state, kitId)
    if getKitSaveId(kitId) == nil or M.isPowertrainKit(kitId) ~= (state.hasTransmission == true) then
        return false
    end
    local option = M.getUnitOption(vehicle, state)
    return option ~= nil and M.getKitId(option, state.hasTransmission) == kitId
end

--- Name of the engine a kit id stands for, such as "120 C, 117 hp"; the
--- option may have left the swap targets since it was logged.
function M.getKitEngineName(vehicle, kitId)
    local saveId = getKitSaveId(kitId) or ""
    local option = findOption(M.getEngineOptions(vehicle), saveId)
    return option ~= nil and M.getOptionText(option, M.isPowertrainKit(kitId)) or saveId
end

--- Name of the swap a kit id stands for, such as "Engine swap: 120 C, 117 hp".
function M.getKitName(vehicle, kitId)
    return string.format(g_i18n:getText(M.isPowertrainKit(kitId) and "ads_powertrain_swap_kit" or "ads_engine_swap_kit"),
        M.getKitEngineName(vehicle, kitId))
end

--- Name of the unit a kit id stands for, such as "Engine: 120 C, 117 hp".
function M.getKitUnitName(vehicle, kitId)
    return string.format(g_i18n:getText(M.isPowertrainKit(kitId) and "ads_powertrain_swap_unit" or "ads_engine_swap_unit"),
        M.getKitEngineName(vehicle, kitId))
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
--- now. Returns true, or false and a reason id. withTransmission: also to an
--- option with another transmission.
function M.canChangeEngine(vehicle, configId, withTransmission)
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
    if not target.isSwapTarget and not withTransmission then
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
--- reason when the change cannot start. withTransmission: see canChangeEngine.
function M.changeEngine(vehicle, configId, callback, withTransmission)
    local canChange, reason = M.canChangeEngine(vehicle, configId, withTransmission)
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
    end, true) -- the swap that left this option has checked its transmission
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
    return M.isAvailable(vehicle) and M.getKitOption(vehicle, kitId) ~= nil
end

-- Vehicles whose engine is not the farm's, or is just being changed.
local function getEngineRefusal(vehicle)
    if ADS_Leasing.isLeasedVehicle(vehicle) or ADS_RepairContracts.isContractVehicle(vehicle) then
        return "engineSwapNotOwned"
    end
    return M.getPendingEngine(vehicle) ~= nil and "engineSwapPending" or nil
end

-- A powertrain needs the room of both: gearbox parts left without an engine
-- are taken out one by one.
local function getRoomRefusal(vehicle, kitId)
    if M.isPowertrainKit(kitId) and #M.getInstalledPartIds(vehicle) == 0 and isTransmissionInstalled(vehicle) then
        return "transmissionStillInstalled"
    end
    return nil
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

--- Parts outside the engine unit that are too small for the engine option:
--- {type, targetId, grade} with the procedure type that replaces the part.
function M.getRequiredParts(vehicle, option)
    local parts = {}
    if option.isFitted then
        return parts
    end
    for _, id in ipairs(ADS_VehicleProfile.GRADED_CONSUMABLES) do
        local grade = ADS_VehicleProfile.getLargerConsumableGrade(vehicle, id, option.hp)
        if grade ~= nil and ADS_Consumables.isConsumableApplicable(vehicle, id) then
            parts[#parts + 1] = {type = ADS_Maintenance.PROCEDURE_TYPES.REPLACE_CONSUMABLE, targetId = id, grade = grade}
        end
    end
    return parts
end

--- Ids of every part a swap order replaces: the unit and the required parts.
function M.getReplacedPartIds(vehicle, targetId)
    local ids = {unpack(M.getUnitPartIds(targetId))}
    local option = M.getKitOption(vehicle, targetId)
    for _, part in ipairs(option ~= nil and M.getRequiredParts(vehicle, option) or {}) do
        ids[#ids + 1] = part.targetId
    end
    return ids
end

-- Price of a required part; the workshop always supplies it new, in the make
-- of the engine.
local function getRequiredPartQuote(vehicle, part, tier, ctx)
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
    local partIds = M.getSwapPartIds(vehicle, option, M.isPowertrainKit(kitId))
    local partPrice = M.getKitPrice(modelTarget, partIds, option, reference, tier)
        * ADS_Workshop.getPartMultiplier(ctx, ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT)
    local quote = newQuote(partPrice)
    addEngineLabor(quote, vehicle, partIds, partType, ctx)
    for _, part in ipairs(M.getRequiredParts(vehicle, option)) do
        addWork(quote, getRequiredPartQuote(vehicle, part, tier, ctx))
    end
    return quote
end

-- Installs the parts of the new unit: all new, or as recorded in a used one.
-- A part the used unit lacks is missing afterwards.
local function installEngineParts(vehicle, option, isPowertrain, partType, unit, defectMultiplier)
    local records = {}
    for _, record in ipairs(unit ~= nil and unit.engineParts or {}) do
        records[record.componentId] = record
    end
    local fitted = {}
    for _, id in ipairs(M.getSwapPartIds(vehicle, option, isPowertrain)) do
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
    for _, id in ipairs(M.getSwapPartIds(vehicle, nil, isPowertrain)) do
        if not fitted[id] then
            ADS_Components.dismantleComponent(vehicle, id)
            ADS_Components.setComponentPresent(vehicle, id, false)
        end
    end
    return true
end

-- Replaces a required part as a procedure of its own would: the old part is
-- returned or sold, the step is logged and starts its warranty.
-- returnPosition: where the player finds the old part, as no box or stock item
-- of theirs marks a place for it.
local function replaceRequiredPart(vehicle, workOrder, ctx, part, partType, returnPosition)
    local step = {type = part.type, targetId = part.targetId, returnPosition = returnPosition,
        consumableQuality = ADS_PartsShop.getConsumableQuality(
            ADS_Utils.getNameByValue(AdvancedDamageSystem.PART_TYPES, partType))}
    local removed = ADS_PlayerWorkshop.getRemovedProcedurePart(ctx, vehicle, workOrder, step)
    ADS_Maintenance.collectResolvedBreakdownIds(vehicle, step)
    if not vehicle:replaceADSConsumable(part.targetId, step.consumableQuality) then
        Logging.warning("ADS: The engine swap of '%s' could not replace '%s'.",
            tostring(vehicle.configFileName), tostring(part.targetId))
        return
    end
    if removed ~= nil and not ADS_OwnWorkshop.sellRemovedPartServer(ctx, vehicle, step, removed) then
        ADS_PlayerWorkshop.returnRemovedProcedurePart(vehicle, step, removed)
    end
    ADS_Maintenance.addProcedureLogEntry(vehicle, workOrder, step)
    ADS_Workshop.emit(ADS_Workshop.EVENTS.PROCEDURE_COMPLETED, ctx, vehicle, workOrder, step)
end

local function getUnitFluids(kitId)
    return M.isPowertrainKit(kitId) and POWERTRAIN_FLUIDS or ENGINE_FLUIDS
end

--- Whether a swap to a kit id drains the fluid (both sides).
function M.isDrainedFluid(kitId, fluidKey)
    for _, key in ipairs(getUnitFluids(kitId)) do
        if key == fluidKey then
            return true
        end
    end
    return false
end

local function drainEngineFluids(vehicle, ctx, kitId)
    for _, fluidKey in ipairs(getUnitFluids(kitId)) do
        local _, capacity, level = ADS_Consumables.getFluidRoomLiters(vehicle, fluidKey)
        if ADS_Consumables.drainFluid(vehicle, fluidKey, nil, false) then
            ADS_UsedFluids.disposeServiceFluidServer(vehicle, fluidKey, capacity * level, ctx)
        end
    end
end

-- Factory works that undo the tuning a unit of the kit id leaves behind.
local function getTuningResetWorks(vehicle, kitId)
    local works = {}
    for _, workId in ipairs(M.isPowertrainKit(kitId) and POWERTRAIN_RESET_WORKS or ENGINE_RESET_WORKS) do
        if vehicle.hasBreakdown ~= nil and not ADS_Maintenance.isAdditionalWorkActive(vehicle, workId) then
            works[#works + 1] = workId
        end
    end
    return works
end

--- Whether fitting the unit of a kit id ends a tuning of the vehicle (both
--- sides).
function M.isTuningReset(vehicle, kitId)
    return #getTuningResetWorks(vehicle, kitId) > 0
end

local function resetTuning(vehicle, ctx, kitId)
    for _, workId in ipairs(getTuningResetWorks(vehicle, kitId)) do
        local isReset, reason = ADS_Maintenance.applyAdditionalWork(vehicle, workId, ctx)
        if not isReset then
            Logging.warning("ADS: The engine swap of '%s' could not apply '%s': %s",
                tostring(vehicle.configFileName), workId, tostring(reason))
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
    local isPowertrain = M.isPowertrainKit(procedure.targetId)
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
        oldEngine, oldParts = M.getFittedEngineUnit(vehicle, isPowertrain)
    end
    ADS_Maintenance.collectResolvedBreakdownIds(vehicle, procedure)
    local requiredParts = M.getRequiredParts(vehicle, option)
    local defectMultiplier = ADS_Workshop.getInstallDefectMultiplier(
        ctx, ADS_Workshop.WORK_CATEGORIES.COMPONENT_REPLACEMENT)
    if not installEngineParts(vehicle, option, isPowertrain, procedure.partType, unit, defectMultiplier) then
        return false
    end
    drainEngineFluids(vehicle, ctx, procedure.targetId)
    resetTuning(vehicle, ctx, procedure.targetId)
    if oldEngine ~= nil then
        returnOldEngine(vehicle, procedure, ctx, oldEngine, oldParts, position)
    end
    if (tonumber(partCost) or 0) > 0 then
        procedure.stockCost = math.max(tonumber(procedure.stockCost) or 0, 0) + partCost
    end
    if not option.isFitted then
        for i, part in ipairs(requiredParts) do
            -- By hand the old parts take the place of the used up pallet.
            local returnPosition = position ~= nil and ADS_PlayerWorkshop.isSelfService(ctx)
                and {position[1] + (i - (#requiredParts + 1) * 0.5) * REPLACED_PART_SPACING,
                    position[2] + REPLACED_PART_DROP_HEIGHT, position[3]} or nil
            replaceRequiredPart(vehicle, workOrder, ctx, part, procedure.partType, returnPosition)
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
        local refusal = getVehicleRefusal(vehicle) or getRoomRefusal(vehicle, procedure.targetId)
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

-- With swaps switched off, a vehicle whose engine is out still takes one.
local function isHandWorkAvailable(vehicle)
    return hasCombustionEngine(vehicle) and (M.isEnabled() or #M.getInstalledPartIds(vehicle) == 0)
end

--- The engine of the vehicle as the impact wrench works on it (both sides):
--- {kitId, name, isInstalled, powertrainId}, isInstalled while any of its
--- parts is on the vehicle; powertrainId is the kit id with the transmission,
--- nil when that is no unit here. Nil for a vehicle without a combustion engine.
function M.getHandEngine(vehicle)
    if not isHandWorkAvailable(vehicle) then
        return nil
    end
    for _, option in ipairs(M.getSwapTargets(vehicle)) do
        if option.isFitted then
            local kitId, powertrainId = M.getKitId(option), M.getKitId(option, true)
            return {kitId = kitId, name = M.getKitEngineName(vehicle, kitId),
                isInstalled = #M.getInstalledPartIds(vehicle) > 0,
                powertrainId = M.getKitOption(vehicle, powertrainId) ~= nil and powertrainId or nil}
        end
    end
    return nil
end

local function hasEngineFluids(vehicle, kitId)
    for _, fluidKey in ipairs(getUnitFluids(kitId)) do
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
    if (procedure.type == REMOVE_ENGINE or procedure.type == INSTALL_ENGINE)
        and hasEngineFluids(vehicle, procedure.targetId) then
        return false, M.isPowertrainKit(procedure.targetId) and "powertrainFluidsNotDrained" or "engineFluidsNotDrained"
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
    addEngineLabor(quote, vehicle, M.getSwapPartIds(vehicle, option, M.isPowertrainKit(kitId)), partType, ctx,
        ADS_PlayerWorkshop.getInstallTimeShare())
    for _, part in ipairs(M.getRequiredParts(vehicle, option)) do
        local price = ADS_PartsShop.getUnitPrice(modelTarget, part.targetId, tier, part.grade)
        local work = getRequiredPartQuote(vehicle, part, tier, ctx)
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
    local engine, parts = M.getFittedEngineUnit(vehicle, M.isPowertrainKit(procedure.targetId))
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
    drainEngineFluids(vehicle, ctx, procedure.targetId)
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
        if engine == nil or (engine.kitId ~= procedure.targetId and engine.powertrainId ~= procedure.targetId) then
            return false, "engineSwapUnavailable"
        end
        if not engine.isInstalled then
            return false, "engineAlreadyRemoved"
        end
        if M.isPowertrainKit(procedure.targetId) and not isTransmissionInstalled(vehicle) then
            return false, "transmissionAlreadyRemoved"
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
        addEngineLabor(quote, vehicle,
            M.getInstalledPartIds(vehicle, M.isPowertrainKit(procedure.targetId)), AdvancedDamageSystem.PART_TYPES.OEM, ctx,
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
        if not isHandWorkAvailable(vehicle) or M.getKitOption(vehicle, procedure.targetId) == nil then
            return false, "engineSwapUnavailable"
        end
        if not isEngineMake(procedure.partType) then
            return false, "invalidPartType"
        end
        if #M.getInstalledPartIds(vehicle) > 0 then
            return false, "engineStillInstalled"
        end
        local refusal = getVehicleRefusal(vehicle) or getRoomRefusal(vehicle, procedure.targetId)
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
--                         SAVEGAME
-- ==========================================================

function M.registerSavegameSchema(schema, baseKey)
    schema:register(XMLValueType.STRING, baseKey .. "#pendingEngine",
        "Save id of the engine option a finished engine swap still has to load")
end

function M.initializeState(vehicle)
    vehicle.spec_AdvancedDamageSystem.pendingEngine = nil
end

function M.saveState(vehicle, xmlFile, key)
    local spec = vehicle.spec_AdvancedDamageSystem
    if spec.pendingEngine ~= nil then
        xmlFile:setValue(key .. "#pendingEngine", spec.pendingEngine)
    end
end

function M.loadState(vehicle, xmlFile, key)
    local pendingEngine = xmlFile:getValue(key .. "#pendingEngine")
    if vehicle.isServer and pendingEngine ~= nil and pendingEngine ~= "" then
        setPendingEngine(vehicle, pendingEngine)
    end
end

-- ==========================================================
--                        SHOP LOCK
-- ==========================================================

local function isOwnedEngineLocked()
    return M.isEnabled() and not isMode("ON")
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
--- rows, in their place; returns how many rows were locked. The rows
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
            for i, row in ipairs(rows) do
                if type(row) == "table" and row.name == M.MOTOR_CONFIG_NAME and type(row.options) == "table" then
                    local locked = lockEngineRow(row, fittedIndex)
                    if locked ~= nil then
                        rows[i] = locked
                        lockedCount = lockedCount + 1
                    end
                end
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
    screen.adsLockedEngineVehicle = vehicle ~= nil and isOwnedEngineLocked() and vehicle or nil
    local result = superFunc(screen, storeItem, vehicle, ...)
    if screen.adsLockedEngineVehicle ~= nil then
        local ok, err = pcall(M.lockShopEngineRows, screen, vehicle)
        if not ok then
            Logging.warning("ADS: Could not lock the engine option in the shop: %s", tostring(err))
        end
    end
    return result
end

local function isOption(element)
    return MultiTextOptionElement ~= nil and element.isa ~= nil and element:isa(MultiTextOptionElement)
end

local function isUsableOption(element)
    return isOption(element) and element:canReceiveFocus()
end

local function collectSingleOptions(element, text, found)
    for _, child in ipairs(element.elements or {}) do
        if isOption(child) and child.texts ~= nil and #child.texts == 1 and child.texts[1] == text then
            found[#found + 1] = child
        end
        collectSingleOptions(child, text, found)
    end
    return found
end

--- Adds to the locked engine row that an engine swap changes the engine. The
--- game writes the option's name there and does so again when it rebuilds the
--- rows. Without exactly one row of that name nothing is written.
function M.labelLockedEngineRow(screen)
    local vehicle = screen.adsLockedEngineVehicle
    local items = getMotorConfigItems(vehicle)
    local item = items ~= nil and items[vehicle.configurations[M.MOTOR_CONFIG_NAME]] or nil
    if item == nil or item.name == nil then
        return false
    end
    local rows = collectSingleOptions(screen.configurationLayout or screen.configurationsLayout or screen, item.name, {})
    if #rows ~= 1 then
        return false
    end
    rows[1]:setTexts({string.format(g_i18n:getText("ads_engine_swap_shop_locked"), item.name)})
    return true
end

local function tryLabelLockedEngineRow(screen)
    local ok, err = pcall(M.labelLockedEngineRow, screen)
    if not ok then
        Logging.warning("ADS: Could not label the locked engine in the shop: %s", tostring(err))
    end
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
    tryLabelLockedEngineRow(screen)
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
        if ShopConfigScreen.updateConfigOptionsDisplay ~= nil then
            ShopConfigScreen.updateConfigOptionsDisplay = Utils.appendedFunction(
                ShopConfigScreen.updateConfigOptionsDisplay, tryLabelLockedEngineRow)
        end
        -- The preview vehicle loads asynchronously, with the screen open.
        if ShopConfigScreen.onFinishedLoading ~= nil then
            ShopConfigScreen.onFinishedLoading = Utils.appendedFunction(
                ShopConfigScreen.onFinishedLoading, function(screen)
                    tryLabelLockedEngineRow(screen)
                    trySettleShopFocus(screen)
                end)
        end
    end
    if ChangeVehicleConfigEvent ~= nil and ChangeVehicleConfigEvent.run ~= nil then
        ChangeVehicleConfigEvent.run = Utils.overwrittenFunction(
            ChangeVehicleConfigEvent.run, runChangeVehicleConfigEvent)
    end
end

M.installShopLock()
