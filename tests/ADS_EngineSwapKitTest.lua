-- Engine swap kits: price, parts menu entries, order, delivery and resale
-- (ADS_EngineSwap, ADS_PartsShop). The engine unit itself is covered by
-- tests/ADS_SparePartsBoxTest.lua, the engine options by ADS_EngineSwapTest.

local function equal(actual, expected, message)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)), 2)
    end
end

math.clamp = function(value, minimum, maximum)
    return math.min(math.max(value, minimum), maximum)
end
Logging = {error = function() end, warning = function() end, info = function() end}
Utils = {
    overwrittenFunction = function(old, new) return function(self, ...) return new(self, old, ...) end end,
    appendedFunction = function(old, new) return function(...) old(...); new(...) end end
}
ShopConfigScreen = {processStoreItemConfigurations = function() end, setStoreItem = function() end,
    onFinishedLoading = function() end}
ChangeVehicleConfigEvent = {run = function() end}
Vehicle = {xmlSchemaSavegame = {}}
g_i18n = {getText = function(_, key)
    return ({ads_engine_swap_kit = "Engine swap: %s", ads_engine_swap_unit = "Engine: %s",
        ads_powertrain_swap_kit = "Powertrain swap: %s", ads_powertrain_swap_unit = "Powertrain: %s",
        ads_engine_swap_hp = "%d hp", ads_engine_swap_hp_listed = "(listed %d hp)"})[key] or key
end}
AdvancedDamageSystem = {PART_TYPES = {OEM = "oem", USED = "used", AFTERMARKET = "aftermarket", PREMIUM = "premium"}}

dofile("scripts/ADS_Config.lua")
local config = ADS_Config.ENGINE_SWAP

-- List prices at the model's default options; the engine lacks a turbo and
-- glow plugs, and the alternator is no engine part.
local LIST_PRICES = {cylinderPistonCranktrain = 10000, cylinderHeadValveTrain = 6000, injectorSet = 3000,
    engineOilPump = 1000, alternator = 900, powershiftClutchPack = 4000, powershiftGearSet = 5000,
    transmissionHydraulicControl = 1500, cvtVariator = 8000, manualGearSet = 2000, dryClutchPack = 700}
local MULTIPLIERS = {oem = 1, aftermarket = 0.5, premium = 1.6}
local applicable = {"alternator", "injectorSet", "engineOilPump", "cylinderHeadValveTrain", "cylinderPistonCranktrain"}
ADS_Components = {
    getApplicableComponents = function()
        local list = {}
        for i, id in ipairs(applicable) do
            list[i] = {id = id, name = id, workshop = {priceRatio = 0.01}}
        end
        return list
    end,
    getComponentDefinition = function(id)
        return LIST_PRICES[id] ~= nil and {id = id, name = id, workshop = {priceRatio = 0.01}} or nil
    end,
    getConfiguredVehiclePrice = function() return 100000 end
}
ADS_Maintenance = {PROCEDURE_TYPES = {}, registerProcedureType = function() end,
    getPartPrice = function(_, id, partType) return LIST_PRICES[id] * MULTIPLIERS[partType] end}
ADS_Consumables = {isConsumableApplicable = function() return false end}
ADS_VehicleProfile = {getBrandReliability = function() return 1, 1 end, getConsumableGrade = function() return "M" end,
    normalizeConsumableGrade = function(grade) return grade end, getHasTurbochargerAtPower = function() end,
    -- The transmission name gives the type, as for the real vehicles; the
    -- first tractor names none.
    getTransmissionType = function(vehicle) return vehicle.transmissionType or "unknown" end,
    getTransmissionTypeWithMotor = function(_, _, name)
        return ({Active = "powershift", Direct = "variable", Manual = "manual"})[name] or "unknown"
    end}
ADS_ConsumablePack = {}
ADS_Utils = {getNameByValue = function(values, value)
    for name, candidate in pairs(values) do
        if candidate == value then return name end
    end
end}

local spawned, charges = {}, {}
local units = {}
ADS_SparePartsBox = {
    ENGINE_ID = "engineSwap",
    getSpawnFilename = function(id) return id == "engineSwap" and "enginePallet.xml" or "box.xml" end,
    spawnBox = function(_, id, tier, options)
        spawned[#spawned + 1] = {id = id, tier = tier, options = options}
        return true
    end,
    spawnEngineBox = function(_, engine, tier, parts, options)
        spawned[#spawned + 1] = {engine = engine, tier = tier, parts = parts, options = options}
        return true
    end,
    isBox = function(object) return units[object] ~= nil end,
    getState = function(object) return units[object] end,
    isReserved = function() return false end
}
ADS_Workshop = {registerRule = function() end, changeFarmBalance = function(_, amount)
    charges[#charges + 1] = amount
    return true
end}
g_farmManager = {getFarmById = function() return {getBalance = function() return 1000000 end} end}
g_server = {}

local storeItem = {xmlFilename = "farmall.xml", name = "Farmall", defaultConfigurationIds = {motor = 1},
    configurations = {motor = {
        {saveId = "1", name = "Farmall 90 C", power = 90, price = 0},
        {saveId = "2", name = "Farmall 100 C", power = 100, price = 3500},
        {saveId = "3", name = "Farmall 120 C", power = 117, price = 11000}
    }}}
g_storeManager = {getItemByXMLFilename = function(_, filename) return filename == "farmall.xml" and storeItem or nil end}

dofile("scripts/core/ADS_EngineSwap.lua")
dofile("scripts/core/ADS_PartsShop.lua")
local E, S = ADS_EngineSwap, ADS_PartsShop
local tractor = {spec_AdvancedDamageSystem = {}, configFileName = "farmall.xml", configurations = {motor = 2},
    isServer = true}

-- ==========================================================
--                           PRICE
-- ==========================================================

local target = S.getModelTarget(tractor)
local partIds = E.getSwapPartIds(tractor)
equal(table.concat(partIds, ","), "cylinderPistonCranktrain,cylinderHeadValveTrain,engineOilPump,injectorSet",
    "engine parts the vehicle has, in config order")
local parts = 20000 * config.PARTS_DISCOUNT
local function price(option, reference, tier) return E.getKitPrice(target, partIds, option, reference, tier or "OEM") end
local base = {hp = 90, price = 0}
equal(price(base, base), parts, "the reference engine costs its parts")
equal(price({hp = 100, price = 3500}, base), parts + 3500, "a smaller option price caps the hp price")
equal(price({hp = 100, price = 50000}, base), parts + 10 * config.HP_RATE, "the hp price caps an inflated option price")
equal(price({hp = 400, price = 500000}, base), 100000, "never more than the vehicle")
equal(price({price = 7000}, base), parts + 7000, "without hp the option price alone counts")
equal(price({hp = 80, price = -500}, base), parts, "less power is no discount")
equal(price(base, base, "PREMIUM"), parts * 1.6, "tier prices the parts")
equal(price({hp = 100, price = 50000}, base, "AFTERMARKET"), parts * 0.5 + 10 * config.HP_RATE,
    "tier leaves the hp price alone")

-- ==========================================================
--                         PARTS MENU
-- ==========================================================

local catalog = S.getCatalog(tractor)
local kits = {}
for index, entry in ipairs(catalog) do
    if entry.engine ~= nil then
        kits[#kits + 1] = entry
        equal(index > #catalog - 3, true, "kits come last")
    end
end
equal(#kits, 3, "one kit per swap target, the fitted engine included")
equal(kits[3].componentId, "engineSwap:3", "kit id names the engine option")
equal(kits[3].name, "Engine swap: Farmall 120 C, 117 hp", "kit name")
equal(kits[3].iconId, "engineSwap", "kit icon")
equal(kits[2].isInstalled, true, "the fitted engine is marked")
equal(kits[1].isInstalled or kits[3].isInstalled, false, "the others are not")
equal(kits[3].prices.OEM, parts + 27 * config.HP_RATE, "kit price against the cheapest engine, not the fitted one")
equal(kits[3].prices.USED, nil, "no used kits")
equal(E.formatEngine("397 Pumped", 150.6, 100), "397 Pumped, 151 hp (listed 100 hp)", "a differing label is shown")
equal(E.formatEngine("Farmall", 90.2, 90), "Farmall, 90 hp", "a matching label is not")
equal(E.formatEngine("Farmall", nil), "Farmall", "unknown power")

local function hasKits(vehicle, modelTarget)
    for _, entry in ipairs(S.getCatalog(vehicle, modelTarget)) do
        if entry.engine ~= nil then return true end
    end
    return false
end
equal(hasKits(tractor, target), false, "the vehicle shop sells no kits")
equal(select(2, S.quoteOrder(nil, {{componentId = "engineSwap:3", tier = "OEM", count = 1}}, target)),
    S.ERRORS.INVALID, "a kit order without a vehicle is refused")
config.MODE = config.MODES.OFF
equal(hasKits(tractor), false, "no kits when switched off")
equal(select(2, S.quoteOrder(tractor, {{componentId = "engineSwap:3", tier = "OEM", count = 1}})),
    S.ERRORS.INVALID, "nor orders for them")
config.MODE = config.MODES.ADS_ONLY
table.remove(applicable)
equal(hasKits(tractor), false, "no kits without a combustion engine")
applicable[#applicable + 1] = "cylinderPistonCranktrain"
local allEngines = storeItem.configurations.motor
storeItem.configurations.motor = {{saveId = "1", name = "1", hasDefaultName = true, power = 90, price = 0}}
tractor.configurations.motor = 1
local onlyKits = E.getKitEntries(tractor, target, {"AFTERMARKET", "OEM", "PREMIUM"})
equal(#onlyKits, 1, "a single engine option gives one kit")
equal(onlyKits[1].componentId, "engineSwap:1", "for the same engine")
equal(onlyKits[1].name, "Engine swap: Farmall, 90 hp", "named after the model")
equal(onlyKits[1].isInstalled, true, "marked as the fitted one")
equal(onlyKits[1].prices.OEM, parts, "at the price of its parts")
equal(select(4, S.quoteOrder(tractor, {{componentId = "engineSwap:1", tier = "OEM", count = 1}})), true, "it can be ordered")
tractor.configurations.motor = 2
storeItem.configurations.motor = allEngines

-- ==========================================================
--                     ORDER AND DELIVERY
-- ==========================================================

local kitOrder = {{componentId = "engineSwap:3", tier = "PREMIUM", count = 1}}
local partOrder = {{componentId = "alternator", tier = "OEM", count = 2}}
local kitPrice = kits[3].prices.PREMIUM
equal(select(4, S.quoteOrder(tractor, kitOrder)), true, "an engine order")
equal(select(4, S.quoteOrder(tractor, partOrder)), false, "a parts order")
for _, order in ipairs({{kitOrder[1], partOrder[1]}, {partOrder[1], kitOrder[1]}}) do
    equal(select(2, S.quoteOrder(tractor, order)), S.ERRORS.ENGINE_SEPARATE, "engines and parts are ordered apart")
    equal(select(2, S.purchase(tractor, order, 1)), S.ERRORS.ENGINE_SEPARATE, "the server refuses both together")
end
equal(#charges, 0, "nothing charged")
equal(S.quoteOrder(tractor, {{componentId = "engineSwap:1", tier = "OEM", count = 1},
    {componentId = "engineSwap:3", tier = "OEM", count = 1}}), kits[1].prices.OEM + kits[3].prices.OEM,
    "several engines share an order")

-- Loose pickup: each engine unit reserves a place for its own pallet.
local reservedSpecs
ADS_Utils.reserveStoreDeliveryPlaces = function(specs)
    reservedSpecs = specs
    local spots = {}
    for i = 1, #specs do spots[i] = {i, 0, 0, 0} end
    return spots, function() end
end
equal(S.purchase(tractor, kitOrder, 1, kitPrice), true, "kit bought")
equal(charges[1], -kitPrice, "charged its price")
equal(reservedSpecs[1].filename, "enginePallet.xml", "place for the pallet")
equal(spawned[1].engine.saveId, "3", "the unit keeps the engine option")
equal(spawned[1].tier, "PREMIUM", "and the make")
equal(#spawned[1].parts, 4, "and gets every engine part")
equal(spawned[1].options.cost, kitPrice, "and carries its purchase cost")

-- An engine unit is a pallet itself: a packed engine order is refused.
local packedDelivery = {kind = S.DELIVERY.STORE, packaged = true}
spawned, charges = {}, {}
equal(select(2, S.purchase(tractor, kitOrder, 1, kitPrice, nil, packedDelivery)), S.ERRORS.DELIVERY_INVALID,
    "no packed engines")
equal(#charges + #spawned, 0, "neither charged nor delivered")

-- Courier: a loose order with an engine unit looks for pallet-sized spots.
CollisionFlag = {STATIC_OBJECT = 1, VEHICLE = 2}
g_terrainNode = "terrain"
function getTerrainHeightAtWorldPos() return 0 end
function getWorldTranslation() return 0, 0, 0 end
function getWorldRotation() return 0, 0, 0 end
function localToWorld(_, x, y, z) return x, y, z end
local probed = 0
function overlapBox(_, _, _, _, _, _, halfWidth) probed = halfWidth end
tractor.components, tractor.size = {{node = 1}}, {width = 2, length = 4}
local courier = {kind = S.DELIVERY.VEHICLE}
local function courierTotal(items, count)
    return S.quoteOrder(tractor, items) + S.getDeliveryFee(courier, tractor, 1, count)
end
local boxOrder = {{componentId = "alternator", tier = "OEM", count = 1}}
equal(S.purchase(tractor, boxOrder, 1, courierTotal(boxOrder, 1), nil, courier), true, "box by courier")
equal(probed, 0.55, "a box needs a small spot")
equal(S.purchase(tractor, kitOrder, 1, courierTotal(kitOrder, 1), nil, courier), true, "kit by courier")
equal(probed, 0.65, "an engine unit needs a pallet spot")

-- ==========================================================
--                       REMOVED ENGINE
-- ==========================================================

ADS_Components.getInstalledPartSnapshot = function(_, id)
    if id == "injectorSet" then return nil end
    return {resource = 0.7, stress = 0.2, defect = id == "engineOilPump", breakdowns = "X;1",
        partType = id == "engineOilPump" and "used" or "premium"}
end
local identity, records = E.getFittedEngineUnit(tractor)
equal(identity.saveId, "2", "the fitted engine option")
equal(identity.name, "Farmall 100 C", "its name")
equal(#records, 3, "a dismantled part is missing from the unit")
equal(records[1].componentId, "cylinderPistonCranktrain", "records name their part")
equal(records[1].tier, "PREMIUM", "a part keeps its make")
equal(records[3].tier, "OEM", "a used part counts as an original one")
equal(records[3].defect, true, "a defect goes with the part")
equal(records[1].breakdowns, "X;1", "so do its faults")

-- ==========================================================
--                           RESALE
-- ==========================================================

local unit = {}
units[unit] = {componentId = "engineSwap", isEngine = true, tier = "PREMIUM", resource = 0.75, vehicleModel = "farmall.xml",
    engineParts = {
        {componentId = "cylinderPistonCranktrain", tier = "PREMIUM", resource = 0.5},
        {componentId = "injectorSet", tier = "OEM", resource = 1}
    }}
local info = S.getResaleInfo(unit)
equal(info.newPrice, 16000 + 3000, "new price of the parts at their own make")
equal(info.value, S.getResidualValue(16000, 0.5, 1) + S.getResidualValue(3000, 1, 1),
    "an engine unit sells for the sum of its parts")

-- ==========================================================
--                   ENGINE AND TRANSMISSION
-- ==========================================================

local function count(list) return #list end
equal(count(E.getPowertrainOptions(tractor)), 0, "no unit for a transmission of unknown type")

local valtraItem = {xmlFilename = "valtra.xml", name = "T", defaultConfigurationIds = {motor = 1},
    configurations = {motor = {
        {saveId = "a1", name = "T155 Active", power = 155, price = 2000},
        {saveId = "d1", name = "T155 Direct", power = 155, price = 12000},
        {saveId = "a2", name = "T195", power = 195, price = 9000},
        {saveId = "d2", name = "T195", power = 195, price = 21000},
        {saveId = "m1", name = "T145", power = 145, price = 0},
        {saveId = "x1", name = "T195 Test", power = 195, price = 100}
    }}, specs = {transmission = {"Active", "Direct", "Active", "Direct", "Manual", "Prototype"}}}
g_storeManager.getItemByXMLFilename = function(_, filename)
    return filename == "farmall.xml" and storeItem or filename == "valtra.xml" and valtraItem or nil
end
for _, id in ipairs({"powershiftClutchPack", "transmissionHydraulicControl"}) do
    applicable[#applicable + 1] = id
end
ADS_Components.isComponentInstalled = function(vehicle, id)
    if vehicle.missing ~= nil and vehicle.missing[id] then return false end
    for _, applicableId in ipairs(applicable) do
        if applicableId == id then return true end
    end
    return false
end
local valtra = {spec_AdvancedDamageSystem = {}, configFileName = "valtra.xml", configurations = {motor = 1},
    isServer = true, transmissionType = "powershift"}

local options, reference = E.getPowertrainOptions(valtra)
equal(#options, 5, "every option whose transmission type is known")
equal(reference.saveId, "m1", "priced against the cheapest option of the model, of any transmission")

local entries = {}
for _, entry in ipairs(S.getCatalog(valtra)) do
    if entry.engine ~= nil then entries[#entries + 1] = entry end
end
local ids = {}
for i, entry in ipairs(entries) do ids[i] = entry.componentId end
equal(table.concat(ids, ","), "engineSwap:a1,engineSwap:a2,powertrainSwap:a1,powertrainSwap:d1,powertrainSwap:d2,powertrainSwap:m1",
    "engines, then the powertrains: the fitted one and those an engine swap does not reach")
local fitted, direct, large = entries[3], entries[4], entries[5]
equal(fitted.isInstalled, true, "the fitted powertrain is marked")
equal(direct.isInstalled, false, "another is not")
equal(direct.name, "Engine swap: T155 Direct, 155 hp", "a name with its transmission stays")
equal(large.name, "Engine swap: T195 Direct, 195 hp", "a name without gets it")
equal(tostring(direct.engine.hasTransmission) .. "," .. tostring(entries[2].engine.hasTransmission), "true,false",
    "the menu tells them apart")
equal(entries[2].name, "Engine swap: T195, 195 hp", "an engine kit keeps the option name")
equal(direct.iconId, "engineSwap", "one icon for both")
local function gearbox(entry) return table.concat(entry.partIds, ",", #partIds + 1) end
equal(gearbox(direct), "cvtVariator,transmissionHydraulicControl", "a stepless transmission has a variator")
equal(gearbox(fitted), "powershiftClutchPack,transmissionHydraulicControl", "of the fitted type only the parts it has")
equal(gearbox(entries[6]), "dryClutchPack,manualGearSet", "a manual one has clutch and gears")
equal(#entries[2].partIds, #partIds, "an engine kit has no gearbox part")
local rate, discount = config.HP_RATE, config.PARTS_DISCOUNT
equal(fitted.prices.OEM, (20000 + 5500) * discount + 2000, "gearbox parts count in the price")
equal(direct.prices.OEM, (20000 + 9500) * discount + 10 * rate, "power counts from the cheapest option")
equal(large.prices.OEM, (20000 + 9500) * discount + 50 * rate, "for a larger engine too")
equal(E.getUnitPartIds("engineSwap:a1"), config.PARTS, "work on an engine is work on its parts")
local all = "," .. table.concat(E.getUnitPartIds("powertrainSwap:a1"), ",") .. ","
for _, list in pairs(config.TRANSMISSION_PARTS) do
    for _, id in ipairs(list) do equal(select(2, all:gsub("," .. id .. ",", "")), 1, id .. " once in a powertrain") end
end

-- Each kind of unit fits as what it is: an engine by its power, a powertrain
-- as the very option.
local function unitState(saveId, hp, hasTransmission)
    return {motorConfigSaveId = saveId, engineHp = hp, hasTransmission = hasTransmission}
end
equal(E.isUnitForKit(valtra, unitState("d2", 195, true), "powertrainSwap:d2"), true, "a powertrain of another transmission")
equal(E.isUnitForKit(valtra, unitState("d2", 195, true), "engineSwap:a2"), false, "is no engine")
equal(E.isUnitForKit(valtra, unitState("d2", 195), "engineSwap:a2"), true, "its engine alone is one")
equal(E.isUnitForKit(valtra, unitState("d2", 195), "powertrainSwap:d2"), false, "but no powertrain")
equal(E.isUnitForKit(valtra, unitState("zz", 195, true), "powertrainSwap:d2"), false, "an unknown option fits nothing")
equal(E.isUnitForKit(valtra, unitState("d2", 195, true), "cvtVariator"), false, "nor does it for a part")
equal(E.getKitOption(valtra, "powertrainSwap:x1"), nil, "an unknown transmission is no powertrain")
equal(E.getKitUnitName(valtra, "powertrainSwap:a2"), "Powertrain: T195 Active, 195 hp", "name of the unit")
equal(E.getKitName(valtra, "powertrainSwap:a2"), "Powertrain swap: T195 Active, 195 hp", "and of the work, in the log")

-- A used unit of the fitted transmission is offered where one lies.
ADS_SparePartsBox.isCompatible = function(box, vehicle, kitId) return E.isUnitForKit(vehicle, box, kitId) end
local function offers(boxes)
    local list = {}
    for i, option in ipairs((E.getPowertrainOffers(valtra, boxes))) do list[i] = option.saveId end
    return table.concat(list, ",")
end
equal(offers(), "a1,d1,d2,m1", "sold new")
equal(offers({unitState("a2", 195, true)}), "a1,d1,a2,d2,m1", "and the one that lies in the workshop")
equal(offers({unitState("a2", 195)}), "a1,d1,d2,m1", "an engine is none")

-- Order, delivery and the removed unit.
spawned, charges = {}, {}
local order = {{componentId = "powertrainSwap:d1", tier = "OEM", count = 1}}
equal(S.purchase(valtra, order, 1, direct.prices.OEM), true, "powertrain bought")
equal(spawned[1].engine.hasTransmission, true, "as one unit")
equal(spawned[1].engine.saveId .. " " .. spawned[1].engine.name, "d1 T155 Direct", "of its option")
equal(table.concat(spawned[1].parts, ","), table.concat(direct.partIds, ","), "with every part")
ADS_Components.getInstalledPartSnapshot = function(vehicle, id)
    if not ADS_Components.isComponentInstalled(vehicle, id) then return nil end
    return {resource = 0.7, stress = 0.2, defect = false, breakdowns = "", partType = "oem"}
end
identity, records = E.getFittedEngineUnit(valtra, true)
equal(identity.hasTransmission, true, "the removed unit has its transmission")
equal(#records, 6, "with the gearbox parts")
identity, records = E.getFittedEngineUnit(valtra)
equal(identity.hasTransmission, false, "an engine alone has not")
equal(#records, 4, "nor its parts")
valtra.missing = {powershiftClutchPack = true, transmissionHydraulicControl = true}
equal(E.getFittedEngineUnit(valtra, true).hasTransmission, false, "nor a vehicle whose gearbox is out")
equal(E.getHandEngine(valtra).powertrainId, "powertrainSwap:a1", "the wheel can name both units")
equal(E.getHandEngine(tractor).powertrainId, nil, "where the transmission is known")

print("ADS_EngineSwapKit: price, parts menu, delivery, resale and powertrains passed")
