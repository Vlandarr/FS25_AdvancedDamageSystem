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
        ads_engine_swap_hp = "%d hp", ads_engine_swap_hp_listed = "(listed %d hp)"})[key] or key
end}
AdvancedDamageSystem = {PART_TYPES = {OEM = "oem", USED = "used", AFTERMARKET = "aftermarket", PREMIUM = "premium"}}

dofile("scripts/ADS_Config.lua")
local config = ADS_Config.ENGINE_SWAP

-- List prices at the model's default options; the engine lacks a turbo and
-- glow plugs, and the alternator is no engine part.
local LIST_PRICES = {cylinderPistonCranktrain = 10000, cylinderHeadValveTrain = 6000, injectorSet = 3000,
    engineOilPump = 1000, alternator = 900}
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
ADS_Maintenance = {getPartPrice = function(_, id, partType) return LIST_PRICES[id] * MULTIPLIERS[partType] end}
ADS_Consumables = {isConsumableApplicable = function() return false end}
ADS_VehicleProfile = {getBrandReliability = function() return 1, 1 end, getConsumableGrade = function() return "M" end,
    normalizeConsumableGrade = function(grade) return grade end}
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
ADS_Workshop = {changeFarmBalance = function(_, amount)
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
config.ENABLED = false
equal(hasKits(tractor), false, "no kits when switched off")
equal(select(2, S.quoteOrder(tractor, {{componentId = "engineSwap:3", tier = "OEM", count = 1}})),
    S.ERRORS.INVALID, "nor orders for them")
config.ENABLED = true
table.remove(applicable)
equal(hasKits(tractor), false, "no kits without a combustion engine")
applicable[#applicable + 1] = "cylinderPistonCranktrain"
local allEngines = storeItem.configurations.motor
storeItem.configurations.motor = {allEngines[1]}
equal(hasKits(tractor), false, "no kits with a single engine option")
storeItem.configurations.motor = allEngines

-- ==========================================================
--                     ORDER AND DELIVERY
-- ==========================================================

local kitOrder = {{componentId = "engineSwap:3", tier = "PREMIUM", count = 1}}
local mixedOrder = {{componentId = "alternator", tier = "OEM", count = 2}, {componentId = "engineSwap:1", tier = "OEM", count = 2}}
local kitPrice = kits[3].prices.PREMIUM
local mixedPrice = 2 * 900 + 2 * parts
local _, _, mixedUnits, engineUnits = S.quoteOrder(tractor, mixedOrder)
equal(mixedUnits, 4, "all items counted")
equal(engineUnits, 2, "engine units counted apart")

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

-- Packed pickup: the parts share a pallet, each engine unit stands beside it.
local packed, reservedPallets
ADS_TriWallPallet = {
    getStorageSlotCount = function() return 24 end,
    reserveDeliveryPlaces = function(count)
        reservedPallets = count
        local spots = {}
        for i = 1, count do spots[i] = {100 + i, 0, 0, 0} end
        return spots, function() end
    end,
    deliverPartsServer = function(_, partList, spots, onPallet)
        packed = {parts = partList, spots = spots}
        onPallet(true)
        for _, part in ipairs(partList) do part.spawn(spots[1]) end
        return true
    end
}
local delivery = {kind = S.DELIVERY.STORE, packaged = true}
local fee = ADS_Config.TRIWALL_PALLET.PACKAGED_FEE
equal(select(2, S.getOrderFees(delivery, tractor, 1, 1, 1)), 0, "an engine unit needs no packaging")
equal(select(2, S.getOrderFees(delivery, tractor, 1, mixedUnits, engineUnits)), fee, "only the parts are packed")
equal(S.getPackagedFee(26, 2), fee, "engine units take no room in a parts pallet")
equal(S.getPackagedFee(25), 2 * fee, "plain orders as before")
local report
spawned, charges = {}, {}
equal(S.purchase(tractor, mixedOrder, 1, mixedPrice + fee, nil, delivery, function(count, failed, refund)
    report = {count = count, failed = failed, refund = refund}
end), true, "packed order bought")
equal(reservedPallets, 3, "a place for the parts pallet and one per engine unit")
equal(#packed.parts, 2, "only the parts go into the pallet")
local engineSpots = {}
for _, item in ipairs(spawned) do
    if item.engine ~= nil then engineSpots[#engineSpots + 1] = item.options.position[1] end
end
equal(table.concat(engineSpots, ","), "102,103", "engine units on places of their own")
-- One engine unit fails to load: its price comes back, nothing else.
local failedOne = false
for _, item in ipairs(spawned) do
    local fails = item.engine ~= nil and not failedOne
    failedOne = failedOne or fails
    item.options.callback(not fails and {} or nil)
end
equal(report.failed, 1, "one unit reported missing")
equal(report.refund, parts, "its price refunded")
equal(charges[2], parts, "to the farm")

-- An order of engine units alone makes no parts pallet at all.
packed, report, spawned, charges = nil, nil, {}, {}
equal(S.purchase(tractor, kitOrder, 1, kitPrice, nil, delivery, function(count, failed) report = {count, failed} end),
    true, "packed kit bought")
equal(packed, nil, "no empty parts pallet")
equal(reservedPallets, 1, "one place")
spawned[1].options.callback({})
equal(report[2], 0, "delivered")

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

print("ADS_EngineSwapKit: price, parts menu, delivery and resale passed")
