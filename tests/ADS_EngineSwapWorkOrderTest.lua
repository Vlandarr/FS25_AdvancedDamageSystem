-- Engine swap work order: quote, refusals, exchange of the engine parts, the
-- engine unit from storage, the old engine, warranty and the pending reload,
-- and the same work by hand (remove and fit an engine, the wrench wheel), then
-- all of it for engine and transmission as one unit, on the real maintenance,
-- component, workshop and parts box modules.
-- Run with: python tests/run_tests.py ADS_EngineSwapWorkOrderTest.lua

local function equal(actual, expected, message)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)), 2)
    end
end
local function near(actual, expected, message)
    if type(actual) ~= "number" or math.abs(actual - expected) > 0.01 then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)), 2)
    end
end
local function noop() end

unpack = unpack or table.unpack
math.log10 = math.log10 or function(value) return math.log(value) / math.log(10) end
math.clamp = function(value, minimum, maximum) return math.min(math.max(value, minimum), maximum) end

-- ==========================================================
--                        ENVIRONMENT
-- ==========================================================

AdvancedDamageSystem = {
    STATUS = {READY = "ready", INSPECTION = "inspection", MAINTENANCE = "maintenance",
        REPAIR = "repair", BROKEN = "broken"},
    STATES = {TERRIBLE = "terrible", BAD = "bad", NORMAL = "normal", GOOD = "good", EXCELLENT = "excellent"},
    INSPECTION_TYPES = {STANDARD = "standard", VISUAL = "visual", COMPLETE = "complete"},
    sanitizeNumber = function(value, fallback, minimum, maximum)
        local result = tonumber(value) or tonumber(fallback) or 0
        if minimum ~= nil then result = math.max(result, minimum) end
        if maximum ~= nil then result = math.min(result, maximum) end
        return result
    end,
    getVehicleCapability = function() return false end,
    getIsElectricVehicle = function() return false end,
    getVehicleCapabilities = function() return {} end
}
ADS_Factors = {get = function() return 0 end, getEventCount = function() return 0 end}
ADS_VehiclePerformance = {
    ConditionRegistry = {}, CONDITION_KINDS = {COMPONENT = "component"},
    beginEffectUpdateBatch = noop, endEffectUpdateBatch = noop, invalidateResolvedEffects = noop,
    resolveEffectForComponent = function() return 1 end,
    didCrossEffectThreshold = function() return false end,
    didResolvedEffectBucketChange = function() return false end,
    raiseDirty = noop, markDirty = noop, createEffectSnapshot = function() return {} end,
    restoreComponentBreakdowns = function(vehicle, componentId, breakdowns)
        for id, breakdown in pairs(breakdowns) do
            breakdown.componentId = componentId
            vehicle.spec_AdvancedDamageSystem.activeBreakdowns[id] = breakdown
        end
    end
}
Utils = {overwrittenFunction = function(original) return original end, appendedFunction = function(original) return original end}
ShopConfigScreen = {processStoreItemConfigurations = noop, setStoreItem = noop, onFinishedLoading = noop}
ChangeVehicleConfigEvent = {run = noop}
Vehicle = {xmlSchemaSavegame = {}}
XMLValueType = {FLOAT = "float", STRING = "string"}
ToolType = {UNDEFINED = 0}
local logged = {}
Logging = {warning = noop, info = function(text) logged[#logged + 1] = text end, error = function(text) logged[#logged + 1] = text end}
g_i18n = {getText = function(_, key)
    return ({ads_engine_swap_kit = "Engine swap: %s", ads_engine_swap_hp = "%d hp",
        ads_powertrain_swap_unit = "Powertrain: %s"})[key] or key
end}
g_time = 0
g_server = {}
g_currentModName, g_currentModDirectory = "ADS_TEST", ""
addModEventListener = noop
FarmManager = {SPECTATOR_FARM_ID = 0}
local farm = {getBalance = function() return 10000000 end, changeBalance = noop}
g_farmManager = {getFarmById = function() return farm end}
g_currentMission = {
    environment = {dayTime = 10 * 3600000, currentDay = 5, currentPeriod = 3, currentYear = 2027},
    missionInfo = {timeScale = 1}, getIsServer = function() return true end,
    vehicleSystem = {vehicles = {}}, addMoney = noop
}
function getWorldTranslation(node) return node.x, node.y, node.z end

dofile("scripts/ADS_Config.lua")
dofile("scripts/ADS_Utils.lua")
dofile("scripts/core/workshop/ADS_Workshop.lua")
dofile("scripts/core/ADS_Components.lua")
dofile("scripts/core/workshop/ADS_WorkshopState.lua")
dofile("scripts/core/ADS_Maintenance.lua")
dofile("scripts/items/ADS_SparePartsBox.lua")
dofile("scripts/core/ADS_PartsShop.lua")
dofile("scripts/core/ADS_EngineSwap.lua")
dofile("scripts/core/workshop/ADS_OwnWorkshop.lua")
dofile("scripts/core/workshop/ADS_PlayerWorkshop.lua")

-- Engine oil and coolant only; the real consumables need a full vehicle.
local disposed = {}
ADS_Consumables = {
    getMaintenanceComponentHours = function() return 0 end,
    getMaintenanceRecord = function() return {badMs = {}} end,
    getFluidRoomLiters = function(vehicle, key) return 0, 10, vehicle.fluids[key] end,
    drainFluid = function(vehicle, key)
        if vehicle.fluids[key] <= 0 then return false end
        vehicle.fluids[key] = 0
        return true
    end,
    getConsumableState = function(vehicle, key) return vehicle.consumables[key] end,
    isUsedAirFilter = function() return false end,
    isConsumableApplicable = function(vehicle, key) return vehicle.consumables[key] ~= nil end
}
ADS_UsedFluids = {disposeServiceFluidServer = function(_, key, liters) disposed[key] = (disposed[key] or 0) + liters end}
local leased, contract = false, false
ADS_Leasing = {isLeasedVehicle = function() return leased end}
ADS_RepairContracts = {isContractVehicle = function() return contract end}
-- A turbocharger from 110 hp on, a larger battery and air filter from 150 hp on.
local grades = {battery = "S", airFilter = "S"}
ADS_VehicleProfile = {
    GRADED_CONSUMABLES = {"airFilter", "battery"},
    getConsumableGrade = function(_, key) return grades[key] end,
    getLargerConsumableGrade = function(_, key, horsepower)
        return grades[key] ~= nil and horsepower >= 150 and "M" or nil
    end,
    getBrandReliability = function() return 1, 1 end,
    getHasTurbochargerAtPower = function(_, horsepower) return horsepower ~= nil and horsepower >= 110 end,
    -- The Farmall names no transmission, so it has no powertrain to swap.
    getTransmissionType = function(vehicle) return vehicle.transmissionType or "unknown" end,
    getTransmissionTypeWithMotor = function(_, _, name)
        return ({Active = "powershift", Direct = "variable"})[name] or "unknown"
    end
}
dofile("scripts/core/workshop/ADS_DealerWorkshop.lua")

local E, M, C, W, P = ADS_EngineSwap, ADS_Maintenance, ADS_Components, ADS_Workshop, ADS_PlayerWorkshop
local TYPES, PART_TYPES = AdvancedDamageSystem.WORKSHOP, AdvancedDamageSystem.PART_TYPES
local types = M.PROCEDURE_TYPES
W.canProgressWorkOrder = function() return true end
W.isOpen = function() return true end
C.getConfiguredVehiclePrice = function() return 100000 end

local storeItem = {xmlFilename = "farmall.xml", name = "Farmall", defaultConfigurationIds = {motor = 1}, price = 100000,
    configurations = {motor = {
        {saveId = "1", name = "Farmall 90 C", power = 90, price = 0},
        {saveId = "2", name = "Farmall 100 C", power = 100, price = 3500},
        {saveId = "3", name = "Farmall 120 C", power = 120, price = 11000},
        {saveId = "4", name = "Farmall 160 C", power = 160, price = 20000}
    }}}
g_storeManager = {getItemByXMLFilename = function(_, filename) return filename == "farmall.xml" and storeItem or nil end}

-- The vehicle has these parts; the turbocharger comes with the engine.
local ENGINE_IDS = {"cylinderPistonCranktrain", "cylinderHeadValveTrain", "engineOilPump", "injectorSet", "starterMotor",
    "mainHydraulicPump"}
local function applicableIds(vehicle)
    local ids = {"radiator", "alternator", unpack(ENGINE_IDS)}
    if vehicle.hasTurbo then ids[#ids + 1] = "turbocharger" end
    for _, id in ipairs(vehicle.gearboxIds or {}) do ids[#ids + 1] = id end
    return ids
end
C.getApplicableComponents = function(vehicle)
    local list = {}
    for _, id in ipairs(applicableIds(vehicle)) do
        list[#list + 1] = C.getComponentDefinition(id)
    end
    return list
end
C.recalculateSystemResources = noop

local nextId = 0
local function newVehicle(motor)
    nextId = nextId + 1
    local vehicle = {
        isServer = true, isClient = true, isVehicleSaved = true, uniqueId = "tractor" .. nextId, age = 60,
        configFileName = "farmall.xml", configurations = {motor = motor or 2}, propertyState = 2,
        fluids = {motorOil = 0.5, coolant = 1}, consumables = {battery = {quality = 1}, airFilter = {quality = 1}}, rootNode = {x = 0, y = 0, z = 0},
        spec_AdvancedDamageSystem = {
            reliability = 1, maintainability = 1, currentState = "ready", workshopType = TYPES.DEALER,
            nextWorkOrderId = 1, maintenanceLog = {}, activeBreakdowns = {}, components = {}
        }
    }
    vehicle.hasTurbo = vehicle.configurations.motor >= 3
    local spec = vehicle.spec_AdvancedDamageSystem
    function vehicle:getIsADSExcluded() return false end
    function vehicle:getPrice() return 100000 end
    function vehicle:getOperatingTime() return 100 * 3600000 end
    function vehicle:getOwnerFarmId() return 1 end
    function vehicle:getActiveBreakdowns() return spec.activeBreakdowns end
    function vehicle:getConditionLevel() return 1 end
    function vehicle:getFullName() return "Farmall" end
    function vehicle:getUniqueId() return self.uniqueId end
    function vehicle:removeBreakdown(...)
        for _, id in ipairs({...}) do spec.activeBreakdowns[id] = nil end
    end
    function vehicle:hasBreakdown(id) return spec.activeBreakdowns[id] ~= nil end
    function vehicle:addBreakdown(id) spec.activeBreakdowns[id] = {stage = 1}; return true end
    function vehicle:replaceADSComponent(...) return C.replaceComponent(self, ...) end
    function vehicle:replaceADSConsumable(key, quality)
        self.consumables[key] = {quality = quality, isNew = true}
        return true
    end
    for _, name in ipairs({"updateConditionLevel", "reconcileEffectLifecycle", "raiseDirtyFlags"}) do
        vehicle[name] = noop
    end
    for _, id in ipairs(applicableIds(vehicle)) do
        spec.components[id] = {installed = true, resource = 0.4, stress = 0.2, partType = PART_TYPES.OEM}
    end
    return vehicle
end

local spawned = {}
ADS_SparePartsBox.spawnEngineBox = function(_, engine, tier, parts, options)
    spawned[#spawned + 1] = {engine = engine, tier = tier, parts = parts, options = options}
    return true
end

local function swap(saveId, partType)
    return {type = types.SWAP_ENGINE, targetId = "engineSwap:" .. saveId, partType = partType or PART_TYPES.OEM}
end
local function quote(vehicle, descriptor, workshopType)
    return M.quoteProcedure(vehicle, descriptor, workshopType or TYPES.DEALER)
end

-- ==========================================================
--                     OPTIONS AND QUOTE
-- ==========================================================

local vehicle = newVehicle(2)
local option, reference = E.getKitOption(vehicle, "engineSwap:3")
equal(option.name, "Farmall 120 C", "kit id finds its option")
equal(reference.name, "Farmall 90 C", "and the pricing reference")
equal(E.getKitOption(vehicle, "engineSwap:9"), nil, "unknown engine")
equal(E.getKitOption(vehicle, "radiator"), nil, "a part is no kit")
equal(E.getKitName(vehicle, "engineSwap:3"), "Engine swap: Farmall 120 C, 120 hp", "kit name")
local function partList(kitOption) return table.concat(E.getSwapPartIds(vehicle, kitOption), ",") end
equal(partList():find("turbocharger"), nil, "the fitted engine has no turbocharger")
equal(partList(option):find("turbocharger") ~= nil, true, "the bigger engine comes with one")
equal(partList(option):find("starterMotor") ~= nil, true, "the starter motor goes with the engine")
equal(partList(option):find("mainHydraulicPump") ~= nil, true, "and so does the hydraulic pump, whatever the engine size")
equal(partList(option):find("alternator"), nil, "the alternator stays in the vehicle")

local offer = quote(vehicle, swap("3"))
equal(offer.allowed, true, "the dealer swaps engines: " .. tostring(offer.reason))
local target = ADS_PartsShop.getModelTarget(vehicle)
near(offer.partPrice, E.getKitPrice(target, E.getSwapPartIds(vehicle, option), option, reference, "OEM"), "kit price")
local labor, hours = 0, 0
for _, id in ipairs(E.getSwapPartIds(vehicle, option)) do
    local part = quote(vehicle, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM})
    labor, hours = labor + part.laborPrice, hours + part.laborHours
end
near(offer.laborPrice, labor, "labor of every engine part")
near(offer.laborHours, hours, "hours of every engine part")
near(offer.price, offer.partPrice + labor, "price is kit plus labor")
equal(quote(vehicle, swap("3", PART_TYPES.AFTERMARKET)).partPrice < offer.partPrice, true, "a cheaper make costs less")
equal(quote(vehicle, swap("2")).allowed, true, "the same engine again")

local function refused(descriptor, reason, message, workshopType)
    local result = quote(vehicle, descriptor, workshopType)
    equal(result.allowed, false, message)
    equal(result.reason, reason, message)
end
refused(swap("9"), "engineSwapUnavailable", "unknown engine is refused")
refused(swap("3", PART_TYPES.USED), "invalidPartType", "used kits are not sold")
refused(swap("3"), "engineSwapWorkshopOnly", "not by hand", TYPES.PLAYER)
equal(quote(vehicle, swap("3"), TYPES.MOBILE).allowed, false, "the mobile workshop has no crane")
leased = true
refused(swap("3"), "engineSwapNotOwned", "a leased vehicle keeps its engine")
leased, contract = false, true
refused(swap("3"), "engineSwapNotOwned", "a customer's vehicle too")
contract = false
vehicle.getIsAIActive = function() return true end
refused(swap("3"), "engineSwapHelperActive", "a helper drives")
vehicle.getIsAIActive = nil
vehicle.getAttachedImplements = function() return {{object = {isVehicleSaved = false}}} end
refused(swap("3"), "engineSwapAttachments", "an attachment that is never saved")
vehicle.getAttachedImplements = nil

-- Parts outside the engine are added only when the new size needs them.
local function requiredIds(kitOption)
    local ids = {}
    for _, part in ipairs(E.getRequiredParts(vehicle, kitOption)) do ids[#ids + 1] = part.targetId end
    return table.concat(ids, ",")
end
local large = E.getKitOption(vehicle, "engineSwap:4")
equal(requiredIds(option), "", "a similar engine needs no other part")
equal(offer.materialPrice, 0, "and pays for none")
equal(requiredIds(large), "airFilter,battery", "a large one needs a battery and an air filter")
local largeOffer = quote(vehicle, swap("4"))
labor = 0
for _, id in ipairs(E.getSwapPartIds(vehicle, large)) do
    labor = labor + quote(vehicle, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM}).laborPrice
end
local originalQuality = ADS_PartsShop.getConsumableQuality("OEM")
local dealer = W.getContext(TYPES.DEALER, vehicle, {noCache = true})
local batteryOffer = M.calculateConsumableProcedure(vehicle, types.REPLACE_CONSUMABLE, "battery", originalQuality, dealer, nil, "M")
local filterOffer = M.calculateConsumableProcedure(vehicle, types.REPLACE_CONSUMABLE, "airFilter", originalQuality, dealer, nil, "M")
local smallBattery = M.calculateConsumableProcedure(vehicle, types.REPLACE_CONSUMABLE, "battery", originalQuality, dealer)
equal(batteryOffer.materialPrice > smallBattery.materialPrice, true, "the battery is priced in the new size")
near(largeOffer.price, largeOffer.partPrice + filterOffer.materialPrice + batteryOffer.materialPrice + largeOffer.laborPrice,
    "their price is part of the swap")
near(largeOffer.materialPrice, filterOffer.materialPrice + batteryOffer.materialPrice, "shop supplies are charged on them alone")
near(largeOffer.laborPrice, labor + filterOffer.laborPrice + batteryOffer.laborPrice, "so is their labor")

-- One order cannot also work on a part the swap replaces.
local batteryWork = {type = types.REPLACE_CONSUMABLE, targetId = "battery"}
equal(M.isComponentWorkConflict(vehicle, swap("4"), batteryWork), true, "the battery comes with the large engine")
equal(M.isComponentWorkConflict(vehicle, swap("3"), batteryWork), false, "and is free with another one")
equal(M.isComponentWorkConflict(vehicle, swap("3"), {type = types.REPAIR_COMPONENT, targetId = "injectorSet"}), true, "repair of an engine part")
equal(M.isComponentWorkConflict(vehicle, {type = types.REPLACE_COMPONENT, targetId = "injectorSet"}, swap("3")), true, "replacement of one")
equal(M.isComponentWorkConflict(vehicle, swap("3"), swap("2")), true, "two swaps")
equal(M.isComponentWorkConflict(vehicle, swap("3"), {type = types.REPAIR_COMPONENT, targetId = "radiator"}), false, "the radiator is free")
equal(M.isEngineSwapTopUp({type = types.TOP_UP_FLUID, targetId = "coolant"}, swap("3")), true, "coolant is drained")
equal(M.isEngineSwapTopUp({type = types.REPLACE_FLUID, targetId = "coolant"}, swap("3")), false, "a refill is welcome")
print("ADS_EngineSwapWorkOrder: options, quote and refusals passed")

-- ==========================================================
--                     DEALER SWAP ORDER
-- ==========================================================

math.random = function() return 1 end
local function runOrder(target, workshopType, descriptors)
    local ok, result = M.submitWorkOrder(target, workshopType, descriptors)
    equal(ok, true, "order starts: " .. tostring(result))
    for _ = 1, 20 do
        if result.status ~= M.WORK_ORDER_STATUS.RUNNING then break end
        result.hold = nil
        M.processWorkOrder(target, 1000 * 3600000, {ignoreSchedule = true})
    end
    equal(result.status, M.WORK_ORDER_STATUS.COMPLETED, "order completes")
    return result
end

local spec = vehicle.spec_AdvancedDamageSystem
spec.activeBreakdowns = {
    INJECTOR_SET_FAILURE = {componentId = "injectorSet", stage = 1},
    RADIATOR_FAILURE = {componentId = "radiator", stage = 1},
    FIELD_TRANSMISSION_TUNING = {stage = 1}
}
equal(E.isTuningReset(vehicle, "engineSwap:3"), false, "transmission tuning does not go with an engine")
equal(E.isTuningReset(vehicle, "powertrainSwap:3"), true, "but with a powertrain")
spec.activeBreakdowns.ENGINE_POWER_FIRMWARE = {stage = 1}
equal(E.isTuningReset(vehicle, "engineSwap:3"), true, "engine firmware goes with the engine")
runOrder(vehicle, TYPES.DEALER, {swap("3", PART_TYPES.PREMIUM)})
equal(spec.activeBreakdowns.ENGINE_POWER_FIRMWARE, nil, "the new engine has the factory firmware")
equal(spec.activeBreakdowns.FIELD_TRANSMISSION_TUNING ~= nil, true, "the transmission keeps its tuning")
equal(E.isTuningReset(vehicle, "engineSwap:3"), false, "nothing is left to reset")
for _, id in ipairs(E.getSwapPartIds(vehicle, option)) do
    local state = spec.components[id]
    equal(state ~= nil and state.resource, 1, id .. " is new")
    equal(state.partType, PART_TYPES.PREMIUM, id .. " has the ordered make")
end
equal(spec.components.radiator.resource, 0.4, "the radiator stays")
equal(spec.components.alternator.resource, 0.4, "the alternator stays")
equal(spec.activeBreakdowns.INJECTOR_SET_FAILURE, nil, "faults leave with the old engine")
equal(spec.activeBreakdowns.RADIATOR_FAILURE ~= nil, true, "other faults stay")
equal(vehicle.fluids.motorOil, 0, "new engine has no oil")
equal(vehicle.fluids.coolant, 0, "nor coolant")
near(disposed.motorOil, 5, "old oil is disposed of")
equal(#spawned, 0, "the dealer keeps the old engine, as any replaced part")
equal(spec.pendingEngine, "3", "the engine option waits for the reload")
equal(vehicle.consumables.battery.isNew, nil, "the battery stays")
local entry = spec.maintenanceLog[#spec.maintenanceLog]
equal(entry.procedureType, types.SWAP_ENGINE, "the swap is logged")
equal(entry.targetId, "engineSwap:3", "with its engine")
local now = ADS_Warranty.getActiveCoverage(vehicle, "turbocharger")
equal(now ~= nil, true, "the turbocharger is under warranty")
equal(ADS_Warranty.getActiveCoverage(vehicle, "cylinderHeadValveTrain") ~= nil, true, "so is the cylinder head")
equal(ADS_Warranty.getActiveCoverage(vehicle, "radiator"), nil, "the radiator is not")
refused(swap("2"), "engineSwapPending", "no second swap before the reload")

-- A large engine: the parts it needs are replaced, logged and guaranteed.
local grown = newVehicle(2)
local grownSpec = grown.spec_AdvancedDamageSystem
grownSpec.activeBreakdowns = {MAIN_HYDRAULIC_PUMP_FAILURE = {componentId = "mainHydraulicPump", stage = 1}}
runOrder(grown, TYPES.DEALER, {swap("4", PART_TYPES.PREMIUM)})
equal(grownSpec.components.mainHydraulicPump.resource, 1, "the pump is new")
equal(grownSpec.components.mainHydraulicPump.partType, PART_TYPES.PREMIUM, "in the ordered make")
equal(grownSpec.activeBreakdowns.MAIN_HYDRAULIC_PUMP_FAILURE, nil, "its fault is gone")
equal(grown.consumables.battery.quality, ADS_PartsShop.getConsumableQuality("PREMIUM"), "the battery is new")
equal(grown.consumables.airFilter.isNew, true, "and the air filter")
local log = grownSpec.maintenanceLog
equal(#log, 3, "each part has its log entry")
equal(log[1].targetId .. "," .. log[2].targetId .. "," .. log[3].targetId,
    "airFilter,battery,engineSwap:4", "in the order of the work")
equal(log[1].price + log[2].price, 0, "the swap carries the cost")
equal(ADS_Warranty.getActiveCoverage(grown, "mainHydraulicPump") ~= nil, true, "the pump is under warranty")
grownSpec.pendingEngine = nil
print("ADS_EngineSwapWorkOrder: dealer order passed")

-- ==========================================================
--                       PENDING RELOAD
-- ==========================================================

local changes, started, reason, finish = {}, true, nil, nil
local changeEngine = E.changeEngine
E.changeEngine = function(changed, index, callback, withTransmission)
    changes[#changes + 1] = {vehicle = changed, index = index, pending = changed.spec_AdvancedDamageSystem.pendingEngine,
        withTransmission = withTransmission}
    finish = callback
    return started, reason
end
spec.currentState = "repair"
E.updatePendingChanges(16)
equal(#changes, 0, "no reload while the workshop works on it")
spec.currentState = "ready"
E.updatePendingChanges(16)
equal(#changes, 0, "tried again after a pause only")
started, reason = false, "aiActive"
E.updatePendingChanges(2000)
E.updatePendingChanges(2000)
equal(#changes, 2, "a blocked reload is tried again")
equal(changes[1].index, 3, "with the ordered engine")
equal(changes[1].pending, nil, "the saved vehicle no longer waits for it")
equal(changes[1].withTransmission, true, "whatever its transmission: the swap has checked that")
equal(spec.pendingEngine, "3", "the old one still does")
started, reason = true, nil
for failure = 1, 3 do
    E.updatePendingChanges(120000)
    equal(#changes, 2 + failure, "reload " .. failure)
    E.updatePendingChanges(120000)
    equal(#changes, 2 + failure, "one reload at a time")
    finish(false)
end
E.updatePendingChanges(120000)
equal(#changes, 5, "given up after three failures")

-- The pending option survives a save, and the next load continues with it.
local values = {}
local xmlFile = {setValue = function(_, key, value) values[key] = value end, getValue = function(_, key) return values[key] end}
E.saveState(vehicle, xmlFile, "ads")
local loaded = newVehicle(2)
E.initializeState(loaded)
E.loadState(loaded, xmlFile, "ads")
E.updatePendingChanges(16)
equal(changes[#changes].vehicle, loaded, "the loaded vehicle gets its engine")
finish(true)
local plain = {}
E.saveState(newVehicle(2), {setValue = function(_, key) plain[#plain + 1] = key end}, "ads")
equal(#plain, 0, "an untouched vehicle saves nothing")

-- Loaded with the right engine already: nothing left to do.
values["ads#pendingEngine"] = "2"
local count = #changes
E.loadState(newVehicle(2), xmlFile, "ads")
E.updatePendingChanges(16)
equal(#changes, count, "the fitted engine needs no reload")
print("ADS_EngineSwapWorkOrder: pending reload passed")

-- ==========================================================
--                   OWN WORKSHOP AND UNITS
-- ==========================================================

local SPEC = "spec_ADS_TEST.adsSparePartsBox"
local function unitBox(id, saveId, hp, overrides)
    local parts = {}
    for i, partId in ipairs(overrides.partIds or ENGINE_IDS) do
        parts[i] = {componentId = partId, tier = overrides.tiers ~= nil and overrides.tiers[i] or "OEM",
            resource = overrides.resource or 1, stress = overrides.stress or 0, defect = false, breakdowns = "", defectRevealed = false}
    end
    parts[1].breakdowns = overrides.breakdowns or ""
    local box = {uniqueId = id, rootNode = {x = 4, y = 1, z = 2}, isServer = true, raiseDirtyFlags = noop,
        [SPEC] = {dirtyFlag = 1, reservation = {vehicleId = "", workOrderId = 0}, state = {componentId = ADS_SparePartsBox.ENGINE_ID,
            isEngine = true, tier = parts[1].tier, vehicleModel = "farmall.xml", motorConfigSaveId = saveId, engineHp = hp,
            isUsed = overrides.isUsed == true, resource = overrides.resource or 1, stress = overrides.stress or 0, engineParts = parts}}}
    function box:getOwnerFarmId() return 1 end
    function box:delete() self.isDeleted = true end
    return box
end
local used = unitBox("used", "1", 90, {isUsed = true, resource = 0.7, stress = 0.1,
    partIds = {"cylinderPistonCranktrain", "cylinderHeadValveTrain", "injectorSet"}, tiers = {"OEM", "PREMIUM", "OEM"}})
equal(ADS_SparePartsBox.isCompatible(used, vehicle, "engineSwap:1", "OEM"), true, "the unit is its engine")
equal(ADS_SparePartsBox.isCompatible(used, vehicle, "engineSwap:2", "OEM"), false, "and no other")
local sibling = unitBox("sibling", "77", 119.5, {})
equal(ADS_SparePartsBox.isCompatible(sibling, vehicle, "engineSwap:3", "OEM"), true, "same engine of another transmission")
equal(ADS_SparePartsBox.isCompatible(unitBox("other", "78", 150, {}), vehicle, "engineSwap:3", "OEM"), false, "another engine")

-- Swapping back to a used engine from storage: the turbocharger goes with
-- the old engine, the part the unit lacks is missing.
local original = {usesPhysicalParts = P.usesPhysicalParts, canBuyMissingParts = P.canBuyMissingParts,
    needsPhysicalParts = ADS_OwnWorkshop.needsPhysicalParts, sellRemovedPart = ADS_OwnWorkshop.sellRemovedPartServer}
P.usesPhysicalParts = function(ctx) return ctx.type == TYPES.OWN end
P.canBuyMissingParts = function() return false end
ADS_OwnWorkshop.needsPhysicalParts = P.usesPhysicalParts
local ctx = W.getContext(TYPES.OWN, vehicle, {noCache = true})
g_currentMission.vehicleSystem.vehicles = {used}
local rebuilt = newVehicle(3)
local procedure = swap("1")
procedure.partBoxId = "used"
used[SPEC].reservation = {vehicleId = rebuilt.uniqueId, workOrderId = 1}
spawned = {}
local handler = M.getProcedureTypeHandler(types.SWAP_ENGINE)
local rebuiltSpec = rebuilt.spec_AdvancedDamageSystem
equal(handler.apply(rebuilt, {id = 1, procedures = {procedure}}, procedure, ctx, rebuilt), true, "the unit is installed")
near(rebuiltSpec.components.cylinderPistonCranktrain.resource, 0.7, "with its own wear")
equal(rebuiltSpec.components.cylinderHeadValveTrain.partType, PART_TYPES.PREMIUM, "and its own makes")
equal(rebuiltSpec.components.engineOilPump.installed, false, "a part it lacks is missing")
equal(rebuiltSpec.components.turbocharger, nil, "no turbocharger on the smaller engine")
equal(rebuiltSpec.components.radiator.resource, 0.4, "the radiator stays")
equal(#spawned[1].parts, #ENGINE_IDS + 1, "the turbocharger leaves with the old engine")
equal(table.concat(spawned[1].options.position, ","), "4,1,2", "which takes the place of the unit")
equal(procedure.stockCost, nil, "a used unit has no purchase cost")
equal(rebuiltSpec.pendingEngine, "1", "its engine option waits")
g_currentMission.vehicleSystem.vehicles = {}
procedure.partBoxId = "gone"
local before = rebuiltSpec.components.cylinderPistonCranktrain.resource
equal(handler.apply(rebuilt, {id = 1, procedures = {procedure}}, procedure, ctx, rebuilt), false, "no unit, no swap")
equal(rebuiltSpec.components.cylinderPistonCranktrain.resource, before, "and nothing changed")

-- The same engine again: new parts, no reload.
local same = newVehicle(2)
runOrder(same, TYPES.DEALER, {swap("2")})
equal(same.spec_AdvancedDamageSystem.pendingEngine, nil, "the same engine needs no reload")
equal(same.spec_AdvancedDamageSystem.components.mainHydraulicPump.resource, 1, "but has a new pump")
equal(same.spec_AdvancedDamageSystem.components.injectorSet.resource, 1, "its parts are new")

-- An own workshop that buys the kit returns the old engine.
P.canBuyMissingParts = function() return true end
spawned = {}
local bought = newVehicle(2)
local kit = swap("3")
ADS_Utils.getDropPositionBesideVehicle = function() return 1, 2, 3 end
equal(handler.apply(bought, {id = 1, procedures = {kit}}, kit, ctx, bought), true, "the kit is installed")
equal(#spawned, 1, "the old engine comes back")
equal(spawned[1].engine.saveId, "2", "it is the old engine")
equal(spawned[1].options.isUsed, true, "as a used unit")
equal(#spawned[1].parts, #ENGINE_IDS, "with its parts")
near(spawned[1].parts[1].resource, 0.4, "in their old condition")

-- A storekeeper who sells removed parts sells the engine too.
local sold
ADS_OwnWorkshop.sellRemovedPartServer = function(_, _, _, removed) sold = removed; return true end
spawned = {}
kit, bought = swap("3"), newVehicle(2)
equal(handler.apply(bought, {id = 1, procedures = {kit}}, kit, ctx, bought), true, "the kit is installed again")
equal(#sold.engineParts, #ENGINE_IDS, "the whole engine is sold")
near(sold.state.resource, 0.4, "at its mean condition")
equal(#spawned, 0, "and not returned")
print("ADS_EngineSwapWorkOrder: own workshop and units passed")

-- ==========================================================
--                        WORK BY HAND
-- ==========================================================

P.usesPhysicalParts, P.canBuyMissingParts = original.usesPhysicalParts, original.canBuyMissingParts
ADS_OwnWorkshop.needsPhysicalParts, ADS_OwnWorkshop.sellRemovedPartServer = original.needsPhysicalParts, original.sellRemovedPart

function worldToLocal(node, x, y, z) return x - node.x, y - node.y, z - node.z end
local hasTools = false
W.getMissingToolsReason = function() return not hasTools and "workshopToolMissing" or nil end
local spots = {{7, 0, 8}}
ADS_PartsShop.findDeliverySpots = function(target, _, farmId, spotCount)
    equal(target.kind, ADS_PartsShop.DELIVERY.VEHICLE, "a spot beside the vehicle")
    equal(farmId .. "," .. spotCount, "1,1", "for one pallet of the farm")
    return spots
end
local worker = {userId = 1, isDeleted = false, getPosition = function() return 1, 0, 1 end,
    getIsInVehicle = function() return false end}
g_localPlayer = worker
g_currentMission.getFarmId = function() return 1 end
P.requestSession = noop

local byHand = newVehicle(2)
local handSpec = byHand.spec_AdvancedDamageSystem
handSpec.workshopType = TYPES.PLAYER
byHand.size = {width = 3, length = 6, widthOffset = 0, lengthOffset = 0}
local function removal(saveId) return {type = types.REMOVE_ENGINE, targetId = "engineSwap:" .. (saveId or "2")} end
local function fitting(saveId, box, partType)
    return {type = types.INSTALL_ENGINE, targetId = "engineSwap:" .. saveId, partType = partType or PART_TYPES.OEM,
        partBox = box, partBoxId = box ~= nil and box.uniqueId or nil}
end
local function handRefused(descriptor, reason, message, workshopType)
    local result = quote(byHand, descriptor, workshopType or TYPES.PLAYER)
    equal(result.allowed, false, message)
    equal(result.reason, reason, message)
end

local engine = E.getHandEngine(byHand)
equal(engine.kitId, "engineSwap:2", "the wheel works on the fitted engine")
equal(engine.name, "Farmall 100 C, 100 hp", "and names it")
equal(engine.isInstalled, true, "it is in the vehicle")
local swapConfig = ADS_Config.ENGINE_SWAP
swapConfig.MODE = swapConfig.MODES.OFF
equal(E.getHandEngine(byHand), nil, "no engine work when swaps are off")
swapConfig.MODE = swapConfig.MODES.ADS_ONLY

handRefused(removal(), "workshopToolMissing", "no crane, before anyone drains the engine")
hasTools = true
handRefused(removal(), "engineFluidsNotDrained", "oil and coolant are drained first")
byHand.fluids = {motorOil = 0.004, coolant = 0}
handRefused(removal("3"), "engineSwapUnavailable", "another engine is not in there")
handRefused(removal(), "selfServiceOnly", "not in a workshop", TYPES.DEALER)
handRefused(fitting("3"), "selfServiceOnly", "nor its counterpart", TYPES.DEALER)
handRefused(fitting("3"), "engineStillInstalled", "one engine at a time")
leased = true
handRefused(removal(), "engineSwapNotOwned", "a leased vehicle keeps its engine")
leased = false
local isRunning = M.isServiceTargetRunning
M.isServiceTargetRunning = function() return true end
handRefused(removal(), "engineRunning", "the engine is off")
M.isServiceTargetRunning = isRunning

ADS_UsedVehicles = {isVehicleForSale = function() return true end}
handRefused(removal(), "vehicleForSale", "a listed vehicle keeps its engine")
handRefused(fitting("3"), "vehicleForSale", "and gets no other")
handRefused(swap("3"), "vehicleForSale", "not at the dealer either", TYPES.DEALER)
ADS_UsedVehicles = nil

local installedIds = E.getInstalledPartIds(byHand)
equal(#installedIds, #ENGINE_IDS, "every engine part is on the vehicle")
local fullHours = 0
for _, id in ipairs(ENGINE_IDS) do
    fullHours = fullHours + quote(byHand, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM}).laborHours
end
offer = quote(byHand, removal(), TYPES.PLAYER)
equal(offer.allowed, true, "the engine can be removed: " .. tostring(offer.reason))
equal(offer.price, 0, "which costs nothing")
near(offer.laborHours, fullHours * P.getDismantleTimeShare(), "and takes the share of the swap's hours")

-- The pallet of the old engine comes first: without one nothing is removed.
local spawnEngineBox = ADS_SparePartsBox.spawnEngineBox
ADS_SparePartsBox.spawnEngineBox = function() return false, "no room" end
local removeHandler = M.getProcedureTypeHandler(types.REMOVE_ENGINE)
local player = W.getContext(TYPES.PLAYER, byHand, {noCache = true})
equal(removeHandler.apply(byHand, {id = 1}, removal(), player, byHand), false, "no pallet, no removal")
equal(#E.getInstalledPartIds(byHand), #ENGINE_IDS, "and the engine stays")
ADS_SparePartsBox.spawnEngineBox = spawnEngineBox

handSpec.activeBreakdowns = {
    INJECTOR_SET_FAILURE = {componentId = "injectorSet", stage = 1, breakdownProgress = 0.3},
    RADIATOR_FAILURE = {componentId = "radiator", stage = 1}
}
handSpec.components.injectorSet.resource = 0.8
spawned = {}
runOrder(byHand, TYPES.PLAYER, {removal()})
equal(#spawned, 1, "the engine stands beside the vehicle")
equal(spawned[1].engine.saveId, "2", "as the engine it was")
equal(spawned[1].options.isUsed, true, "used")
equal(table.concat(spawned[1].options.position, ","), "7,0,8", "on the free spot")
equal(#spawned[1].parts, #ENGINE_IDS, "with every part")
local removedInjectors
for _, part in ipairs(spawned[1].parts) do
    if part.componentId == "injectorSet" then removedInjectors = part end
end
near(removedInjectors.resource, 0.8, "in its own condition")
equal(removedInjectors.breakdowns ~= "", true, "and with its fault")
for _, id in ipairs(ENGINE_IDS) do
    equal(C.isComponentInstalled(byHand, id), false, id .. " is off the vehicle")
end
equal(C.isComponentInstalled(byHand, "radiator"), true, "the radiator is not")
equal(C.isComponentInstalled(byHand, "alternator"), true, "nor the alternator")
equal(C.hasDismantledComponent(byHand), true, "so the vehicle does not start")
equal(handSpec.activeBreakdowns.INJECTOR_SET_FAILURE, nil, "the fault left with the engine")
equal(handSpec.activeBreakdowns.RADIATOR_FAILURE ~= nil, true, "other faults stay")
equal(byHand.fluids.motorOil, 0, "the rest of the oil is gone")
equal(handSpec.pendingEngine, nil, "nothing to reload yet")
entry = handSpec.maintenanceLog[#handSpec.maintenanceLog]
equal(entry.procedureType, types.REMOVE_ENGINE, "the removal is logged")
equal(entry.targetId, "engineSwap:2", "with its engine")
equal(E.getHandEngine(byHand).isInstalled, false, "the wheel offers to fit an engine")
handRefused(removal(), "engineAlreadyRemoved", "it is removed once")
spots, spawned = nil, {}
local crowded = newVehicle(2)
equal(removeHandler.apply(crowded, {id = 1}, removal(), player, crowded), true, "no free spot nearby")
equal(spawned[1].options.position, nil, "falls back to the place beside the vehicle")
print("ADS_EngineSwapWorkOrder: removal by hand passed")

-- Fitting: only the parts that a larger engine needs are paid.
ADS_Canisters = {getGradedPartPrice = function(...) return M.getGradedConsumablePrice(...) end}
local small, big, foreign = unitBox("small", "3", 120, {}), unitBox("big", "4", 160, {}), unitBox("foreign", "78", 150, {})
g_currentMission.vehicleSystem.vehicles = {byHand, small, big, foreign}
offer = quote(byHand, fitting("3", small), TYPES.PLAYER)
equal(offer.allowed, true, "the engine fits: " .. tostring(offer.reason))
equal(offer.price, 0, "an engine from a pallet costs nothing")
local fittingHours = 0
for _, id in ipairs(E.getSwapPartIds(byHand, E.getKitOption(byHand, "engineSwap:3"))) do
    fittingHours = fittingHours + quote(byHand, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM}).laborHours
end
near(offer.laborHours, fittingHours * P.getInstallTimeShare(), "and takes the rest of the swap's hours")
offer = quote(byHand, fitting("4", big), TYPES.PLAYER)
local model = ADS_PartsShop.getModelTarget(byHand)
local batteryPrice = ADS_PartsShop.getUnitPrice(model, "battery", "OEM", "M")
local filterPrice = ADS_PartsShop.getUnitPrice(model, "airFilter", "OEM", "M")
equal(batteryPrice > ADS_PartsShop.getUnitPrice(model, "battery", "OEM", "S"), true, "the larger battery costs more")
near(offer.price, batteryPrice + filterPrice, "the larger engine brings a battery and an air filter")
equal(offer.laborHours > fittingHours * P.getInstallTimeShare(), true, "which take time as well")
byHand.fluids.coolant = 1
handRefused(fitting("3", small), "engineFluidsNotDrained", "nobody fills an empty engine bay")
byHand.fluids.coolant = 0
byHand.getIsAIActive = function() return true end
handRefused(fitting("3", small), "engineSwapHelperActive", "the vehicle must be able to reload")
byHand.getIsAIActive = nil
handRefused(fitting("3", small, PART_TYPES.USED), "invalidPartType", "used is no make")

local candidates = P.getInstallCandidates(byHand, ADS_SparePartsBox.ENGINE_ID, nil, worker)
equal(#candidates, 2, "both engines are offered, the foreign one is not")
swapConfig.MODE = swapConfig.MODES.OFF
equal(E.getHandEngine(byHand).isInstalled, false, "an engine that is out can be fitted with swaps off")
equal(quote(byHand, fitting("3", small), TYPES.PLAYER).allowed, true, "and its order is accepted")
equal(#P.getInstallCandidates(byHand, ADS_SparePartsBox.ENGINE_ID, nil, worker), 2, "from the same pallets")
equal(E.isAvailable(byHand), false, "but no workshop offers a swap")
equal(E.isEnginePart(byHand, "injectorSet"), false, "and no tooltip mentions one")
swapConfig.MODE = swapConfig.MODES.ADS_ONLY
equal(E.isEnginePart(byHand, "injectorSet"), true, "tooltip of an engine part")
equal(E.isEnginePart(byHand, "alternator"), false, "the alternator stays")
equal(candidates[1].targetId .. "," .. candidates[2].targetId ~= "engineSwap:3,engineSwap:3", true, "each as its engine")
equal(#P.getInstallCandidates(byHand, "injectorSet", nil, worker), 0, "an engine is no spare injector set")

local paid = 0
W.changeFarmBalance = function(_, amount) paid = paid + amount; return true end
local returned = {}
ADS_SparePartsBox.spawnBox = function(_, id, tier, options)
    returned[#returned + 1] = {id = id, tier = tier, options = options}
    return true
end
ADS_ConsumablePack = {isPack = function() return false end, spawnRemovedPartServer = function(_, id, state, position)
    returned[#returned + 1] = {id = id, state = state, options = {position = position}}
end}
ADS_Consumables.extractPartState = function(owner, key) return {quality = owner.consumables[key].quality} end
local _, unfinished = M.submitWorkOrder(byHand, TYPES.PLAYER, {fitting("4", big)})
near(paid, -(batteryPrice + filterPrice), "the parts are paid at the start")
equal(ADS_SparePartsBox.getReservation(big), byHand.uniqueId, "and the pallet is reserved")
equal(M.cancelWorkOrder(byHand), true, "until the player gives up: " .. unfinished.status)
equal(paid, 0, "which returns the money")
equal(ADS_SparePartsBox.getReservation(big), nil, "and frees the pallet")
equal(E.getHandEngine(byHand).isInstalled, false, "nothing was fitted")

spawned = {}
runOrder(byHand, TYPES.PLAYER, {fitting("4", big)})
equal(big.isDeleted, true, "the pallet is used up")
equal(small.isDeleted, nil, "the other one stays")
for _, id in ipairs(E.getSwapPartIds(byHand, E.getKitOption(byHand, "engineSwap:4"))) do
    equal(C.isComponentInstalled(byHand, id), true, id .. " is on the vehicle")
    equal(handSpec.components[id].resource, 1, id .. " is new")
end
equal(#spawned, 0, "there is no old engine left to return")
equal(handSpec.pendingEngine, "4", "the vehicle reloads with its engine")
equal(byHand.consumables.battery.isNew, true, "the battery is new")
equal(byHand.consumables.airFilter.isNew, true, "so is the air filter")
equal(#returned, 2, "the parts they replace come back")
equal(returned[1].id .. "," .. returned[2].id, "airFilter,battery", "both of them")
equal(table.concat(returned[1].options.position, ","), "3.7,1.15,2", "where the pallet was")
equal(table.concat(returned[2].options.position, ","), "4.3,1.15,2", "side by side")
near(paid, -(batteryPrice + filterPrice), "the two new parts are paid once")
entry = handSpec.maintenanceLog[#handSpec.maintenanceLog]
equal(entry.procedureType, types.INSTALL_ENGINE, "the work is logged")
equal(entry.targetId, "engineSwap:4", "with its engine")
near(entry.price, batteryPrice + filterPrice, "and its price")
equal(#handSpec.maintenanceLog, 4, "next to the removal and the two parts")
equal(ADS_Warranty.getActiveCoverage(byHand, "cylinderHeadValveTrain"), nil, "own work has no dealer warranty")
handRefused(removal("4"), "engineSwapUnavailable", "the new engine is not known before the reload")
handSpec.pendingEngine = nil

-- The old engine goes back in as it came out, and needs no reload.
local undecided = newVehicle(2)
undecided.size, undecided.fluids = byHand.size, {motorOil = 0, coolant = 0}
undecided.spec_AdvancedDamageSystem.workshopType = TYPES.PLAYER
undecided.spec_AdvancedDamageSystem.components.injectorSet.resource = 0.8
undecided.spec_AdvancedDamageSystem.activeBreakdowns.ENGINE_ECONOMY_FIRMWARE = {stage = 1}
spawned, returned, paid = {}, {}, 0
runOrder(undecided, TYPES.PLAYER, {removal()})
equal(E.isTuningReset(undecided, "engineSwap:2"), true, "fitting it ends the tuning")
local old = unitBox("old", spawned[1].engine.saveId, 100, {isUsed = true})
old[SPEC].state.engineParts = spawned[1].parts
g_currentMission.vehicleSystem.vehicles = {undecided, old}
runOrder(undecided, TYPES.PLAYER, {fitting("2", old)})
near(undecided.spec_AdvancedDamageSystem.components.injectorSet.resource, 0.8, "every part has its old condition")
equal(#E.getInstalledPartIds(undecided), #ENGINE_IDS, "and is back")
equal(undecided.spec_AdvancedDamageSystem.pendingEngine, nil, "without a reload")
equal(#returned + paid, 0, "and without other parts")
equal(undecided:hasBreakdown("ENGINE_ECONOMY_FIRMWARE"), false, "but with the factory firmware")
equal(old.isDeleted, true, "the pallet is gone")

-- A workshop fits an engine into the vehicle all the same.
runOrder(undecided, TYPES.PLAYER, {removal()})
spawned = {}
undecided.fluids = {motorOil = 0, coolant = 0}
P.returnsRemovedParts = function() return true end
runOrder(undecided, TYPES.DEALER, {swap("3")})
equal(#E.getInstalledPartIds(undecided) >= #ENGINE_IDS, true, "the dealer fits the new engine")
equal(#spawned, 0, "and finds no old one")
equal(undecided.spec_AdvancedDamageSystem.pendingEngine, "3", "the vehicle reloads with it")

-- A used engine brings its own pump along, as every other part.
local pumped = newVehicle(2)
pumped.size, pumped.fluids = byHand.size, {motorOil = 0, coolant = 0}
local pumpedSpec = pumped.spec_AdvancedDamageSystem
pumpedSpec.workshopType = TYPES.PLAYER
runOrder(pumped, TYPES.PLAYER, {removal()})
local worn = unitBox("worn", "4", 160, {isUsed = true, resource = 0.3})
g_currentMission.vehicleSystem.vehicles = {pumped, worn}
runOrder(pumped, TYPES.PLAYER, {fitting("4", worn)})
near(pumpedSpec.components.injectorSet.resource, 0.3, "the used engine keeps its wear")
near(pumpedSpec.components.mainHydraulicPump.resource, 0.3, "and so does its pump")
print("ADS_EngineSwapWorkOrder: fitting by hand passed")

-- ==========================================================
--                  ENGINE ON THE WRENCH WHEEL
-- ==========================================================

g_currentModDirectory = ""
g_screenAspectRatio = 16 / 9
HandToolHands = {onDraw = noop}
g_i18n.formatMoney = function(_, amount) return "$" .. amount end
AdvancedDamageSystem.STATES.UNKNOWN = "unknown"
ADS_WorkshopDialog = {
    getComponentStatusView = function(_, _, id) return {text = "status " .. id, statusId = "ok"} end,
    getEngineSwapNotes = function(_, kitId) return kitId == "engineSwap:4" and {"resets", "needs more"} or {} end
}
dofile("gui/hud/ADS_ServicePointHud.lua")
local wheel
for index = 1, 60 do
    local name, value = debug.getupvalue(ADS_ServicePointHud.update, index)
    if name == "wrench" then wheel = value end
end
equal(wheel ~= nil, true, "the wrench wheel is there")

local machine = newVehicle(2)
machine.size, machine.fluids = byHand.size, {motorOil = 0, coolant = 0}
machine.spec_AdvancedDamageSystem.workshopType = TYPES.PLAYER
local block = {sections = {}, components = {{id = "injectorSet"}, {id = "cylinderPistonCranktrain"}}}
local function sections(point)
    return wheel.addEngineSection(machine, {}, point, #point.components)
end
wheel.repair = false
equal(sections(block), 2, "an inspection has no engine sector")
wheel.repair = true
equal(sections({sections = {}, components = {{id = "radiator"}}}), 1, "nor has another zone")
equal(sections(block), 3, "a repair has one beside the parts")
local sector = block.sections[3]
equal(sector.componentId, ADS_SparePartsBox.ENGINE_ID, "for the whole engine")
equal(sector.text, "Farmall 100 C, 100 hp", "which it names")
equal(wheel.getRootOptions(sector)[1].type, "REMOVE_ENGINE", "to take it out")
equal(P.getHandWorkSectionId(removal()), sector.componentId, "the running work belongs to it")
equal(P.getHandWorkSectionId(fitting("3")), sector.componentId, "both ways")
equal(P.getHandWorkSectionId({type = types.DISMANTLE_COMPONENT, targetId = "radiator"}), "radiator", "a part to its own")
equal(P.isMiniGameProcedure(removal()) and P.isMiniGameProcedure(fitting("3")), true, "with bolts to turn")
equal(P.getMiniGameBoltCount(removal()), 12, "all twelve of them")
g_currentMission.vehicleSystem.vehicles = {machine}
local work = P.getHandWorkOption(machine, sector.componentId, types.REMOVE_ENGINE, {})
equal(work.allowed, true, "the wheel offers the removal: " .. tostring(work.reason))
equal(work.descriptor.targetId, "engineSwap:2", "of the fitted engine")

runOrder(machine, TYPES.PLAYER, {work.descriptor})
equal(sections(block), 3, "the sector stays")
equal(block.sections[3], sector, "as the same one")
equal(sector.installed, false, "without an engine")
equal(sector.text, "status cylinderPistonCranktrain", "it reads as dismantled")
local root = wheel.getRootOptions(sector)
equal(root[1].type .. "," .. #root, "INSTALL_ENGINE,2", "and offers to fit one, but sells none")
work = P.getHandWorkOption(machine, sector.componentId, types.INSTALL_ENGINE, {})
equal(work.allowed, false, "without a pallet there is nothing to fit")
equal(work.reason, W.formatReason("enginePalletRequired"), "and the wheel says so")

-- Two pallets: each with its own name, power, price and refusal.
local first, second = unitBox("first", "3", 120, {}), unitBox("second", "4", 160, {})
g_currentMission.vehicleSystem.vehicles = {machine, first, second}
local function openInstall()
    local state = P.getHandWorkOption(machine, sector.componentId, types.INSTALL_ENGINE, {})
    return state, wheel.getInstallOptions(machine, sector, state, nil)
end
local state, options = openInstall()
equal(state.allowed, true, "the engines can be fitted: " .. tostring(state.reason))
local byTarget = {}
for _, installOption in ipairs(options) do
    if installOption.installOption then byTarget[installOption.targetId] = installOption end
end
local plain, needy = byTarget["engineSwap:3"], byTarget["engineSwap:4"]
equal(plain.text, "Farmall 120 C, 120 hp", "the smaller one by name")
equal(plain.sectorText, "120 hp", "and by power")
equal(plain.price, 0, "it costs nothing")
equal(#plain.notes, 0, "and changes nothing else")
near(needy.price, batteryPrice + filterPrice, "the larger one costs its parts")
equal(needy.reason, nil, "it can be paid")
equal(needy.realSeconds > plain.realSeconds, true, "and takes longer")
equal(wheel.getWorkText("Fit", needy):find("$" .. (batteryPrice + filterPrice) .. "  ·  resets  ·  needs more", 1, true) ~= nil,
    true, "the card shows the price and says what for")
farm.getBalance = function() return 10 end
state, options = openInstall()
equal(state.allowed, true, "a farm without money can still fit the smaller one")
for _, installOption in ipairs(options) do
    if installOption.installOption then
        equal(installOption.reason ~= nil, installOption.targetId == "engineSwap:4", "only the larger is refused")
        equal(wheel.getBoxWork(machine, sector, installOption).allowed, installOption.targetId == "engineSwap:3",
            "as the click finds it")
    end
end
work = wheel.getBoxWork(machine, sector, plain)
equal(work.descriptor.partBoxId, "first", "the click fits the chosen pallet")
runOrder(machine, TYPES.PLAYER, {work.descriptor})
equal(first.isDeleted, true, "which is used up")
equal(second.isDeleted, nil, "the other is not")
equal(machine.spec_AdvancedDamageSystem.pendingEngine, "3", "and the vehicle gets that engine")
print("ADS_EngineSwapWorkOrder: wrench wheel passed")

-- ==========================================================
--                   ENGINE AND TRANSMISSION
-- ==========================================================

local ACTIVE_IDS = {"powershiftClutchPack", "powershiftGearSet", "transmissionHydraulicControl"}
local valtraItem = {xmlFilename = "valtra.xml", name = "T", defaultConfigurationIds = {motor = 1}, price = 100000,
    configurations = {motor = {
        {saveId = "a1", name = "T105 Active", power = 105, price = 0},
        {saveId = "a2", name = "T145 Active", power = 145, price = 9000},
        {saveId = "d1", name = "T105 Direct", power = 105, price = 11000},
        {saveId = "d2", name = "T145 Direct", power = 145, price = 20000}
    }}, specs = {transmission = {"Active", "Active", "Direct", "Direct"}}}
g_storeManager.getItemByXMLFilename = function(_, filename)
    return filename == "farmall.xml" and storeItem or filename == "valtra.xml" and valtraItem or nil
end
farm.getBalance = function() return 10000000 end
local function newValtra(workshopType, overrides)
    local valtra = newVehicle(1)
    for key, value in pairs(overrides or {}) do valtra[key] = value end
    valtra.configFileName, valtra.transmissionType, valtra.gearboxIds = "valtra.xml", "powershift", ACTIVE_IDS
    valtra.fluids.transmissionHydraulicOil = valtra.fluids.transmissionHydraulicOil or 0.6
    valtra.size = byHand.size
    local valtraSpec = valtra.spec_AdvancedDamageSystem
    valtraSpec.workshopType = workshopType or TYPES.DEALER
    for _, id in ipairs(ACTIVE_IDS) do
        valtraSpec.components[id] = {installed = true, resource = 0.4, stress = 0.2, partType = PART_TYPES.OEM}
    end
    return valtra, valtraSpec
end
local function powertrain(type, saveId, box)
    return {type = type, targetId = "powertrainSwap:" .. saveId, partType = PART_TYPES.OEM,
        partBox = box, partBoxId = box ~= nil and box.uniqueId or nil}
end
P.returnsRemovedParts = function() return false end

-- Quote and conflicts.
local dealerValtra, valtraSpec = newValtra()
local direct, cheapest = E.getKitOption(dealerValtra, "powertrainSwap:d2")
local directIds = E.getSwapPartIds(dealerValtra, direct, true)
offer = quote(dealerValtra, powertrain(types.SWAP_ENGINE, "d2"))
equal(offer.allowed, true, "the dealer swaps engine and transmission: " .. tostring(offer.reason))
near(offer.partPrice, E.getKitPrice(ADS_PartsShop.getModelTarget(dealerValtra), directIds, direct, cheapest, "OEM"),
    "at the kit price")
labor = 0
for _, id in ipairs(directIds) do
    labor = labor + quote(dealerValtra, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM}).laborPrice
end
near(offer.laborPrice, labor, "with the labor of the gearbox parts")
local whole, alone = powertrain(types.SWAP_ENGINE, "d2"), {type = types.SWAP_ENGINE, targetId = "engineSwap:a2"}
equal(quote(dealerValtra, {type = types.SWAP_ENGINE, targetId = "engineSwap:d2", partType = PART_TYPES.OEM}).reason,
    "engineSwapUnavailable", "an engine swap keeps the transmission")
for _, id in ipairs({"powershiftClutchPack", "transmissionHydraulicControl", "injectorSet"}) do
    local repair = {type = types.REPAIR_COMPONENT, targetId = id}
    equal(M.isComponentWorkConflict(dealerValtra, whole, repair), true, id .. " goes with the powertrain")
    equal(M.isComponentWorkConflict(dealerValtra, alone, repair), id == "injectorSet", id .. " and the engine alone")
end
equal(M.isComponentWorkConflict(dealerValtra, whole, alone), true, "one of both per order")
local oilTopUp = {type = types.TOP_UP_FLUID, targetId = "transmissionHydraulicOil"}
equal(M.isEngineSwapTopUp(oilTopUp, whole), true, "the transmission oil is drained")
equal(M.isEngineSwapTopUp(alone, oilTopUp), false, "but not for an engine alone")

-- The dealer's order: other gearbox parts, every fluid out.
valtraSpec.activeBreakdowns = {
    POWERSHIFT_GEAR_SET_FAILURE = {componentId = "powershiftGearSet", stage = 1},
    RADIATOR_FAILURE = {componentId = "radiator", stage = 1},
    ENGINE_ECONOMY_FIRMWARE = {stage = 1}, TRANSPORT_TRANSMISSION_TUNING = {stage = 1}
}
disposed = {}
runOrder(dealerValtra, TYPES.DEALER, {whole})
equal(valtraSpec.components.cvtVariator.resource, 1, "the vehicle has a variator")
equal(valtraSpec.components.transmissionHydraulicControl.resource, 1, "new controls")
equal(valtraSpec.components.powershiftClutchPack, nil, "and no powershift clutches")
equal(valtraSpec.components.powershiftGearSet, nil, "nor gears")
equal(valtraSpec.components.turbocharger.resource, 1, "the larger engine has a turbocharger")
equal(valtraSpec.components.mainHydraulicPump.resource, 1, "the hydraulic pump is new")
equal(valtraSpec.activeBreakdowns.POWERSHIFT_GEAR_SET_FAILURE, nil, "gearbox faults leave with it")
equal(valtraSpec.activeBreakdowns.RADIATOR_FAILURE ~= nil, true, "others stay")
equal(valtraSpec.activeBreakdowns.ENGINE_ECONOMY_FIRMWARE, nil, "the engine is untuned")
equal(valtraSpec.activeBreakdowns.TRANSPORT_TRANSMISSION_TUNING, nil, "and so is the transmission")
for _, key in ipairs({"motorOil", "coolant", "transmissionHydraulicOil"}) do
    equal(dealerValtra.fluids[key], 0, key .. " is drained")
end
equal(valtraSpec.pendingEngine, "d2", "the option waits for the reload")
equal(valtraSpec.maintenanceLog[#valtraSpec.maintenanceLog].targetId, "powertrainSwap:d2", "the log names the powertrain")
equal(ADS_Warranty.getActiveCoverage(dealerValtra, "cvtVariator") ~= nil, true, "the variator is under warranty")

-- Saved before the reload: the parts of the new transmission survive.
values = {}
E.saveState(dealerValtra, xmlFile, "ads")
C.saveState(dealerValtra, xmlFile, "ads")
local function loadComponents()
    local again, againSpec = newValtra()
    againSpec.components = {}
    E.loadState(again, xmlFile, "ads")
    C.loadState(again, xmlFile, "ads")
    C.finalizeLoadedState(again)
    againSpec.pendingEngine = nil
    return againSpec.components
end
local kept = loadComponents()
equal(kept.cvtVariator ~= nil and kept.cvtVariator.resource, 1, "the new variator is loaded")
equal(kept.powershiftClutchPack, nil, "the old clutches are not made up again")
values["ads#pendingEngine"] = nil
kept = loadComponents()
equal(kept.cvtVariator, nil, "without a pending swap the fitted option decides")
equal(kept.powershiftClutchPack ~= nil, true, "which parts there are")
print("ADS_EngineSwapWorkOrder: powertrain order passed")

-- By hand: the transmission oil has to go too, and only for both.
local field, fieldSpec = newValtra(TYPES.PLAYER, {fluids = {motorOil = 0, coolant = 0}})
local function fieldRefused(descriptor, reason, message, workshopType)
    local result = quote(field, descriptor, workshopType or TYPES.PLAYER)
    equal(result.allowed, false, message)
    equal(result.reason, reason, message)
end
local hand = E.getHandEngine(field)
equal(hand.kitId .. "," .. hand.powertrainId, "engineSwap:a1,powertrainSwap:a1", "both can be taken out")
equal(E.getHandEngine(newVehicle(2)).powertrainId, nil, "where the transmission is known")
fieldRefused(powertrain(types.REMOVE_ENGINE, "a1"), "powertrainFluidsNotDrained", "the transmission oil is still in")
equal(quote(field, {type = types.REMOVE_ENGINE, targetId = "engineSwap:a1"}, TYPES.PLAYER).allowed, true,
    "which does not matter for the engine alone")
field.fluids.transmissionHydraulicOil = 0
fieldRefused(powertrain(types.REMOVE_ENGINE, "d1"), "engineSwapUnavailable", "another powertrain is not in there")

-- The wheel: one sector, two ways to remove.
block = {sections = {}, components = {{id = "cylinderPistonCranktrain"}}}
equal(wheel.addEngineSection(field, {}, block, 1), 2, "one sector for both")
sector = block.sections[2]
root = wheel.getRootOptions(sector)
equal(#root, 3, "two ways to remove, and back")
equal(root[1].label .. "," .. root[2].label, "ads_wrench_remove_engine,ads_wrench_remove_powertrain", "the engine, or both")
g_currentMission.vehicleSystem.vehicles = {field}
work = P.getHandWorkOption(field, sector.componentId, types.REMOVE_ENGINE, {}, nil, root[1].withTransmission and root[1] or nil)
equal(work.descriptor.targetId, "engineSwap:a1", "the first takes the engine")
local engineHours = work.hours
work = P.getHandWorkOption(field, sector.componentId, types.REMOVE_ENGINE, {}, nil, root[2])
equal(work.allowed, true, "the second both: " .. tostring(work.reason))
equal(work.descriptor.targetId, "powertrainSwap:a1", "as one unit")
equal(work.hours > engineHours, true, "which takes longer")

spawned = {}
fieldSpec.components.powershiftGearSet.resource = 0.9
runOrder(field, TYPES.PLAYER, {work.descriptor})
equal(#spawned, 1, "one pallet stands beside the vehicle")
equal(spawned[1].engine.hasTransmission, true, "with both")
equal(#spawned[1].parts, #ENGINE_IDS + #ACTIVE_IDS, "and all their parts")
for _, id in ipairs(ACTIVE_IDS) do
    equal(C.isComponentInstalled(field, id), false, id .. " is off the vehicle")
end
equal(C.isComponentInstalled(field, "alternator"), true, "the alternator is not")

-- An engine pallet or a powertrain fits now, each as what it is.
local function powertrainBox(id, saveId, hp, partIds)
    local box = unitBox(id, saveId, hp, {partIds = partIds})
    box[SPEC].state.vehicleModel, box[SPEC].state.hasTransmission = "valtra.xml", true
    return box
end
local removedBox = powertrainBox("removed", "a1", 105, ENGINE_IDS)
removedBox[SPEC].state.engineParts = spawned[1].parts
local directBox = powertrainBox("direct", "d2", 145, directIds)
local engineBox = unitBox("engine", "d2", 145, {})
engineBox[SPEC].state.vehicleModel = "valtra.xml"
g_currentMission.vehicleSystem.vehicles = {field, removedBox, directBox, engineBox}
wheel.addEngineSection(field, {}, block, 1)
state = P.getHandWorkOption(field, sector.componentId, types.INSTALL_ENGINE, {})
byTarget = {}
for _, installOption in ipairs(wheel.getInstallOptions(field, sector, state, nil)) do
    if installOption.installOption then byTarget[installOption.targetId] = installOption end
end
equal(byTarget["powertrainSwap:d2"].text, "Powertrain: T145 Direct, 145 hp", "a powertrain by its full name")
equal(byTarget["powertrainSwap:d2"].workLabel, "ads_wrench_install_powertrain", "and its own job")
equal(byTarget["powertrainSwap:d2"].reason, nil, "it fits")
equal(byTarget["engineSwap:a2"].text, "T145 Active, 145 hp", "an engine of the same power joins the fitted transmission")
equal(byTarget["engineSwap:a2"].reason, nil, "although its gearbox is out")
equal(byTarget["powertrainSwap:a1"] ~= nil, true, "the old one can go back")

-- Back in as it came out, without a reload.
runOrder(field, TYPES.PLAYER, {powertrain(types.INSTALL_ENGINE, "a1", removedBox)})
near(fieldSpec.components.powershiftGearSet.resource, 0.9, "with its own wear")
equal(#E.getInstalledPartIds(field, true), #ENGINE_IDS + #ACTIVE_IDS, "every part is back")
equal(fieldSpec.pendingEngine, nil, "and the option is the same")

-- Engine out, gearbox in: a powertrain waits until its parts are out as well.
runOrder(field, TYPES.PLAYER, {{type = types.REMOVE_ENGINE, targetId = "engineSwap:a1"}})
equal(C.isComponentInstalled(field, "powershiftGearSet"), true, "the engine alone leaves the gearbox")
fieldRefused(powertrain(types.INSTALL_ENGINE, "d2", directBox), "transmissionStillInstalled", "no room for a powertrain")
fieldRefused(powertrain(types.SWAP_ENGINE, "d2"), "transmissionStillInstalled", "not in a workshop either", TYPES.DEALER)
equal(quote(field, {type = types.INSTALL_ENGINE, targetId = "engineSwap:a2", partType = PART_TYPES.OEM,
    partBox = engineBox, partBoxId = "engine"}, TYPES.PLAYER).allowed, true, "but an engine fits")
for _, id in ipairs(ACTIVE_IDS) do C.dismantleComponent(field, id) end
runOrder(field, TYPES.PLAYER, {powertrain(types.INSTALL_ENGINE, "d2", directBox)})
equal(directBox.isDeleted, true, "the pallet is used up")
equal(engineBox.isDeleted, nil, "the engine stays")
equal(fieldSpec.components.cvtVariator.resource, 1, "the vehicle is stepless")
equal(fieldSpec.components.powershiftGearSet, nil, "and has no powershift")
equal(fieldSpec.pendingEngine, "d2", "after the reload")

-- Gearbox out, engine in.
local bare = newValtra(TYPES.PLAYER, {fluids = {motorOil = 0, coolant = 0, transmissionHydraulicOil = 0}})
for _, id in ipairs(ACTIVE_IDS) do C.dismantleComponent(bare, id) end
equal(quote(bare, powertrain(types.REMOVE_ENGINE, "a1"), TYPES.PLAYER).reason, "transmissionAlreadyRemoved",
    "there is no transmission to take out")
equal(quote(bare, {type = types.REMOVE_ENGINE, targetId = "engineSwap:a1"}, TYPES.PLAYER).allowed, true, "the engine is")
equal(quote(bare, powertrain(types.SWAP_ENGINE, "d1"), TYPES.DEALER).allowed, true, "a workshop fits both")
print("ADS_EngineSwapWorkOrder: powertrain by hand passed")

-- ==========================================================
--                     ONLY ONE ENGINE
-- ==========================================================

-- The game numbers an option without a name.
local soloItem = {xmlFilename = "solo.xml", name = "Pathfinder", defaultConfigurationIds = {motor = 1}, price = 100000,
    configurations = {motor = {{saveId = "1", name = "1", hasDefaultName = true, power = 105, price = 0}}},
    specs = {transmission = {"Active"}}}
local getOtherItem = g_storeManager.getItemByXMLFilename
g_storeManager.getItemByXMLFilename = function(self, filename)
    return filename == "solo.xml" and soloItem or getOtherItem(self, filename)
end
local function newSolo(workshopType, overrides)
    local solo, soloSpec = newValtra(workshopType, overrides)
    solo.configFileName = "solo.xml"
    return solo, soloSpec
end
local solo, soloSpec = newSolo()
equal(E.getKitName(solo, "engineSwap:1"), "Engine swap: Pathfinder, 105 hp", "the engine is named after the model")
runOrder(solo, TYPES.DEALER, {{type = types.SWAP_ENGINE, targetId = "engineSwap:1", partType = PART_TYPES.PREMIUM}})
for _, id in ipairs(ENGINE_IDS) do
    equal(soloSpec.components[id].resource, 1, id .. " is new")
    equal(soloSpec.components[id].partType, PART_TYPES.PREMIUM, id .. " has the ordered make")
end
equal(soloSpec.components.powershiftGearSet.resource, 0.4, "the transmission stays")
equal(soloSpec.pendingEngine, nil, "no reload for the same engine")
runOrder(solo, TYPES.DEALER, {powertrain(types.SWAP_ENGINE, "1")})
for _, id in ipairs(ACTIVE_IDS) do equal(soloSpec.components[id].resource, 1, id .. " is new as well") end
equal(soloSpec.pendingEngine, nil, "again without a reload")

-- By hand: out as either unit and back in.
local soloHand, soloHandSpec = newSolo(TYPES.PLAYER, {fluids = {motorOil = 0, coolant = 0, transmissionHydraulicOil = 0}})
local soloBlock = {sections = {}, components = {{id = "cylinderPistonCranktrain"}}}
equal(wheel.addEngineSection(soloHand, {}, soloBlock, 1), 2, "the wheel has an engine sector")
equal(soloBlock.sections[2].text, "Pathfinder, 105 hp", "with its name")
spawned = {}
runOrder(soloHand, TYPES.PLAYER, {powertrain(types.REMOVE_ENGINE, "1")})
equal(#spawned, 1, "one pallet")
equal(C.isComponentInstalled(soloHand, "mainHydraulicPump"), false, "the pump is off with it")
local soloPallet = unitBox("solo", "1", 105, {partIds = ENGINE_IDS})
local soloState = soloPallet[SPEC].state
soloState.vehicleModel, soloState.hasTransmission, soloState.engineParts = "solo.xml", true, spawned[1].parts
g_currentMission.vehicleSystem.vehicles = {soloHand, soloPallet}
runOrder(soloHand, TYPES.PLAYER, {powertrain(types.INSTALL_ENGINE, "1", soloPallet)})
near(soloHandSpec.components.mainHydraulicPump.resource, 0.4, "and back on with its wear")
equal(#E.getInstalledPartIds(soloHand, true), #ENGINE_IDS + #ACTIVE_IDS, "every part is back")
equal(soloHandSpec.pendingEngine, nil, "without a reload")

-- An electric vehicle has no engine to swap.
local electric = newSolo()
local getComponents = C.getApplicableComponents
C.getApplicableComponents = function(target)
    if target ~= electric then return getComponents(target) end
    return {C.getComponentDefinition("radiator"), C.getComponentDefinition("mainHydraulicPump")}
end
equal(E.isAvailable(electric), false, "none in an electric vehicle")
equal(E.getHandEngine(electric), nil, "not by hand either")
equal(quote(electric, {type = types.SWAP_ENGINE, targetId = "engineSwap:1", partType = PART_TYPES.OEM}).allowed, false,
    "and no workshop swaps it")
C.getApplicableComponents = getComponents
print("ADS_EngineSwapWorkOrder: single engine passed")
