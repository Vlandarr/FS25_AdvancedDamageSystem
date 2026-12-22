-- Engine swap work order: quote, refusals, exchange of the engine parts, the
-- engine unit from storage, the old engine, warranty and the pending reload,
-- on the real maintenance, component, workshop and parts box modules.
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
    return ({ads_engine_swap_kit = "Engine swap: %s", ads_engine_swap_hp = "%d hp"})[key] or key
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
-- A turbocharger from 110 hp on, a larger battery and pump from 150 hp on.
local grades = {battery = "S", airFilter = "S"}
ADS_VehicleProfile = {
    GRADED_CONSUMABLES = {"airFilter", "battery"},
    getConsumableGrade = function(_, key) return grades[key] end,
    getLargerConsumableGrade = function(_, key, horsepower)
        return key == "battery" and horsepower >= 150 and "M" or nil
    end,
    getBrandReliability = function() return 1, 1 end,
    getHasTurbochargerAtPower = function(_, horsepower) return horsepower ~= nil and horsepower >= 110 end
}
ADS_Hydraulic = {
    PUMP_COMPONENT_ID = "mainHydraulicPump",
    getMachineHorsepower = function(vehicle) return vehicle.spec_AdvancedDamageSystem.hydraulicHp or 100 end,
    needsLargerPump = function(_, horsepower) return horsepower >= 150 end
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
local ENGINE_IDS = {"cylinderPistonCranktrain", "cylinderHeadValveTrain", "engineOilPump", "injectorSet"}
local function applicableIds(vehicle)
    local ids = {"radiator", "alternator", "mainHydraulicPump", unpack(ENGINE_IDS)}
    if vehicle.hasTurbo then ids[#ids + 1] = "turbocharger" end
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
equal(requiredIds(large), "battery,mainHydraulicPump", "a large one needs a battery and a pump")
local largeOffer = quote(vehicle, swap("4"))
labor = 0
for _, id in ipairs(E.getSwapPartIds(vehicle, large)) do
    labor = labor + quote(vehicle, {type = types.REPLACE_COMPONENT, targetId = id, partType = PART_TYPES.OEM}).laborPrice
end
local pumpOffer = quote(vehicle, {type = types.REPLACE_COMPONENT, targetId = "mainHydraulicPump", partType = PART_TYPES.OEM})
local originalQuality = ADS_PartsShop.getConsumableQuality("OEM")
local dealer = W.getContext(TYPES.DEALER, vehicle, {noCache = true})
local batteryOffer = M.calculateConsumableProcedure(vehicle, types.REPLACE_CONSUMABLE, "battery", originalQuality, dealer, nil, "M")
local smallBattery = M.calculateConsumableProcedure(vehicle, types.REPLACE_CONSUMABLE, "battery", originalQuality, dealer)
equal(batteryOffer.materialPrice > smallBattery.materialPrice, true, "the battery is priced in the new size")
near(largeOffer.price, largeOffer.partPrice + pumpOffer.partPrice + batteryOffer.materialPrice + largeOffer.laborPrice,
    "their price is part of the swap")
near(largeOffer.materialPrice, batteryOffer.materialPrice, "shop supplies are charged on the battery alone")
near(largeOffer.laborPrice, labor + pumpOffer.laborPrice + batteryOffer.laborPrice, "so is their labor")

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
    RADIATOR_FAILURE = {componentId = "radiator", stage = 1}
}
runOrder(vehicle, TYPES.DEALER, {swap("3", PART_TYPES.PREMIUM)})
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
equal(spec.hydraulicHp, 100, "the pump keeps the power it was built for")
equal(spec.components.mainHydraulicPump.resource, 0.4, "and stays")
equal(vehicle.consumables.battery.isNew, nil, "so does the battery")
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
grownSpec.activeBreakdowns = {PUMP_FAILURE = {componentId = "mainHydraulicPump", stage = 1}}
runOrder(grown, TYPES.DEALER, {swap("4", PART_TYPES.PREMIUM)})
equal(grownSpec.components.mainHydraulicPump.resource, 1, "the pump is new")
equal(grownSpec.components.mainHydraulicPump.partType, PART_TYPES.PREMIUM, "in the ordered make")
equal(grownSpec.hydraulicHp, nil, "and follows the new engine")
equal(grownSpec.activeBreakdowns.PUMP_FAILURE, nil, "its fault is gone")
equal(grown.consumables.battery.quality, ADS_PartsShop.getConsumableQuality("PREMIUM"), "the battery is new")
equal(grown.consumables.airFilter.isNew, nil, "the air filter stays")
local log = grownSpec.maintenanceLog
equal(#log, 3, "each part has its log entry")
equal(log[1].targetId .. "," .. log[2].targetId .. "," .. log[3].targetId,
    "battery,mainHydraulicPump,engineSwap:4", "in the order of the work")
equal(log[1].price + log[2].price, 0, "the swap carries the cost")
equal(ADS_Warranty.getActiveCoverage(grown, "mainHydraulicPump") ~= nil, true, "the pump is under warranty")
grownSpec.pendingEngine = nil
print("ADS_EngineSwapWorkOrder: dealer order passed")

-- ==========================================================
--                       PENDING RELOAD
-- ==========================================================

local changes, started, reason, finish = {}, true, nil, nil
local changeEngine = E.changeEngine
E.changeEngine = function(changed, index, callback)
    changes[#changes + 1] = {vehicle = changed, index = index, pending = changed.spec_AdvancedDamageSystem.pendingEngine}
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
equal(loaded.spec_AdvancedDamageSystem.hydraulicHp, 100, "pump power is saved")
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

local stream, cursor = {}, 0
streamWriteFloat32 = function(_, value) stream[#stream + 1] = value end
streamReadFloat32 = function() cursor = cursor + 1; return stream[cursor] end
E.writeStream(vehicle, 1)
E.writeStream(newVehicle(2), 1)
local client, plainClient = newVehicle(3), newVehicle(2)
E.readStream(client, 1)
E.readStream(plainClient, 1)
equal(cursor, #stream, "stream is symmetric")
equal(client.spec_AdvancedDamageSystem.hydraulicHp, 100, "clients know the pump power")
equal(plainClient.spec_AdvancedDamageSystem.hydraulicHp, nil, "an untouched vehicle has none")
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
equal(same.spec_AdvancedDamageSystem.hydraulicHp, nil, "and changes no power")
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
