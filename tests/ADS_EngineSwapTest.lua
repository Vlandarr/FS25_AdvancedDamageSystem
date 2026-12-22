-- ADS_EngineSwap: engine options and the reload-based engine change.

local function equal(actual, expected, message)
    assert(actual == expected, message .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end

Logging = { error = function() end, warning = function() end, info = function() end }
Utils = {
    overwrittenFunction = function(oldFunc, newFunc)
        return function(self, ...) return newFunc(self, oldFunc, ...) end
    end,
    appendedFunction = function(oldFunc, newFunc)
        return function(...) oldFunc(...); newFunc(...) end
    end
}
-- Focus rules as in the game's FocusManager and MultiTextOptionElement.
MultiTextOptionElement, SliderElement = {}, {}
local function makeElement(class, name, texts)
    return {
        typeName = name, texts = texts, elements = {},
        isa = function(_, other) return other == class end,
        canReceiveFocus = function(self) return self.texts == nil or #self.texts > 1 end,
        getIsFocused = function(self) return FocusManager.focused == self end
    }
end
FocusManager = {
    getFocusedElement = function(self) return self.focused end,
    setFocus = function(self, element)
        if not element:canReceiveFocus() then return false end
        self.focused = element
        return true
    end
}
-- The game's configure screen builds one row per configuration in each set.
ShopConfigScreen = {
    processStoreItemConfigurations = function(screen, item, vehicle)
        screen.configurations = { motor = 1, baseColor = 2 }
        screen.configSelection = {
            options = { {
                { name = "baseColor", options = { { index = 1 }, { index = 2 } }, texts = { "red", "blue" } },
                { name = "motor", options = { { index = 1 }, { index = 2 }, { index = 3 } },
                    texts = { "90", "100", "120" }, prices = { 0, 3500, 11000 }, defaultIndex = 1 }
            } }
        }
        return "built"
    end,
    setStoreItem = function() end,
    onFinishedLoading = function() end
}
local appliedConfigurations = nil
ChangeVehicleConfigEvent = {
    run = function(event)
        appliedConfigurations = event.vehicleBuyData.configurations
    end
}
g_server = {}
Vehicle = { xmlSchemaSavegame = {} }
VehicleLoadingState = { OK = 1, ERROR = 2 }

local storeItem = {
    configurations = {
        motor = {
            { saveId = "1", name = "Farmall 90 C", power = 90, price = 0, vehicleName = "Farmall 90 C" },
            { saveId = "2", name = "Farmall 100 C", power = 100, price = 3500 },
            { saveId = "3", name = "Farmall 120 C", power = 117, price = 11000 }
        }
    }
}
g_storeManager = { getItemByXMLFilename = function() return storeItem end }

local tasks = {}
g_asyncTaskManager = { addTask = function(_, task) tasks[#tasks + 1] = task end }

local createdXml = nil
XMLFile = {
    create = function()
        createdXml = { deleted = false, delete = function(self) self.deleted = true end }
        return createdXml
    end
}

local nextLoadState = VehicleLoadingState.OK
local loadedVehicles = {}
local savedState = nil
local vehicleSystem = {
    isReloadRunning = false,
    vehicleByUniqueId = {},
    saveToXML = function(_, vehicles, xmlFile)
        local root = vehicles[1]
        savedState = {
            count = #vehicles,
            motor = root.configurations.motor,
            bought = root.boughtConfigurations.motor,
            xml = xmlFile
        }
    end,
    loadFromXMLFile = function(_, xmlFile, callback, target, arguments, resetVehicles, keepPosition)
        equal(xmlFile, createdXml, "loads the saved XML")
        equal(resetVehicles, false, "keeps vehicles in place")
        equal(keepPosition, true, "keeps position")
        callback(target, loadedVehicles, nextLoadState, arguments)
    end
}
g_currentMission = { vehicleSystem = vehicleSystem }

local function makeVehicle(uniqueId, options)
    options = options or {}
    local vehicle = {
        uniqueId = uniqueId,
        isServer = true,
        isVehicleSaved = options.saved ~= false,
        configFileName = "farmall120C.xml",
        configurations = { motor = 1 },
        boughtConfigurations = { motor = { [1] = true } },
        implements = options.implements or {},
        inPhysics = true,
        isDeleted = false,
        aiActive = false
    }
    function vehicle:getUniqueId() return self.uniqueId end
    function vehicle:getAttachedImplements() return self.implements end
    function vehicle:removeFromPhysics() self.inPhysics = false end
    function vehicle:addToPhysics() self.inPhysics = true end
    function vehicle:delete() self.isDeleted = true end
    function vehicle:getIsAIActive() return self.aiActive end
    vehicle.rootVehicle = vehicle
    return vehicle
end

ADS_Maintenance = {PROCEDURE_TYPES = {}, registerProcedureType = function() end}
ADS_Workshop = {registerRule = function() end}
dofile("scripts/core/ADS_EngineSwap.lua")
local M = ADS_EngineSwap

-- Engine options -------------------------------------------------------------
local tractor = makeVehicle("tractor")
local options = M.getEngineOptions(tractor)
equal(#options, 3, "option count")
equal(options[1].isFitted, true, "fitted option")
equal(options[3].hp, 117, "hp from the motor configuration")
equal(options[3].price, 11000, "option price")
local allItems = storeItem.configurations.motor
storeItem.name = "Pathfinder"
storeItem.configurations.motor = {{saveId = "1", name = "1", hasDefaultName = true, power = 90, price = 0}}
equal(#M.getEngineOptions(tractor), 1, "a model with one engine has one option")
equal(M.getEngineOptions(tractor)[1].name, "Pathfinder", "an unnamed only engine is named after the model")
storeItem.configurations.motor[2] = {saveId = "2", name = "2", hasDefaultName = true, vehicleName = "Pathfinder XL"}
equal(M.getEngineOptions(tractor)[1].name, "1", "one of several keeps its number")
equal(M.getEngineOptions(tractor)[2].name, "Pathfinder XL", "unless it names the vehicle")
storeItem.configurations.motor = allItems

equal(options[3].labelHp, 117, "store label kept")

-- Torque curve power ------------------------------------------------------------
local function mockXml(values)
    return {
        getValue = function(_, key) return values[key] end,
        hasProperty = function(_, key)
            for valueKey in pairs(values) do
                if string.sub(valueKey, 1, #key) == key then
                    return true
                end
            end
            return false
        end
    }
end
local function near(actual, expected, label)
    if actual == nil or math.abs(actual - expected) > 0.5 then
        error(string.format("%s: %s ~= %s", label, tostring(actual), tostring(expected)), 2)
    end
end
local motorKey = "vehicle.motorized.motorConfigurations.motorConfiguration(%d).motor"
-- Farmall C: normRpm curve on the first option; later options only scale it.
local farmallXml = {}
farmallXml[string.format(motorKey, 0) .. "#torqueScale"] = 0.364
farmallXml[string.format(motorKey, 0) .. "#maxRpm"] = 2300
for i, point in ipairs({ { 0.45, 0.9 }, { 0.5, 0.97 }, { 0.59, 1 }, { 0.72, 1 }, { 0.86, 0.88 }, { 1, 0.72 } }) do
    local pointKey = string.format(motorKey, 0) .. string.format(".torque(%d)", i - 1)
    farmallXml[pointKey .. "#normRpm"] = point[1]
    farmallXml[pointKey .. "#torque"] = point[2]
end
farmallXml[string.format(motorKey, 2) .. "#torqueScale"] = 0.474
local curveTractor = makeVehicle("curveTractor")
curveTractor.xmlFile = mockXml(farmallXml)
local curveOptions = M.getEngineOptions(curveTractor)
near(curveOptions[1].hp, 90.2, "first option curve power")
near(curveOptions[2].hp, 90.2, "option without motor values inherits the first")
near(curveOptions[3].hp, 117.5, "scaled curve power")
equal(curveOptions[3].labelHp, 117, "label beside curve power")

-- Massey 397 (mod): rpm curve, labelled 87 hp, produces about 151 hp.
local masseyXml = {}
masseyXml[string.format(motorKey, 0) .. "#torqueScale"] = 0.635
masseyXml[string.format(motorKey, 0) .. "#maxRpm"] = 2500
for i, point in ipairs({ { 850, 0.85 }, { 1100, 0.97 }, { 1298, 1 }, { 1584, 1 }, { 1892, 0.88 }, { 2200, 0.72 }, { 2500, 0.35 } }) do
    local pointKey = string.format(motorKey, 0) .. string.format(".torque(%d)", i - 1)
    masseyXml[pointKey .. "#rpm"] = point[1]
    masseyXml[pointKey .. "#torque"] = point[2]
end
local massey = makeVehicle("massey")
massey.xmlFile = mockXml(masseyXml)
near(M.getEngineOptions(massey)[1].hp, 150.6, "curve power instead of the store label")

equal(options[1].isSwapTarget and options[3].isSwapTarget, true, "one group without transmission names")
equal(options[1].isReference, true, "cheapest option is the price reference")

-- Top speed variants (Fendt 800 mod: each engine at 40 and 50 km/h) ------
local function addFendtOption(values, index, maxForwardSpeed, topGear)
    local motor = string.format(motorKey, index)
    local transmission = string.format("vehicle.motorized.motorConfigurations.motorConfiguration(%d).transmission", index)
    values[motor .. "#maxForwardSpeed"] = maxForwardSpeed
    values[transmission .. ".forwardGear(0)#maxSpeed"] = 22.19
    values[transmission .. ".forwardGear(1)#maxSpeed"] = topGear
    values[transmission .. ".groups.group(0)#ratio"] = 0.581
    values[transmission .. ".groups.group(1)#ratio"] = 1
end
local fendtXml = {}
addFendtOption(fendtXml, 0, 43, 43)
addFendtOption(fendtXml, 1, 53, 53)
-- A mislabelled "50 km/h" option whose drivetrain still stops at 43.
addFendtOption(fendtXml, 2, 53, 43)
local fendt = makeVehicle("fendt")
fendt.xmlFile = mockXml(fendtXml)
local fendtOptions = M.getEngineOptions(fendt)
near(fendtOptions[1].topSpeed, 43, "top speed from motor and gears")
near(fendtOptions[2].topSpeed, 53, "faster variant")
near(fendtOptions[3].topSpeed, 43, "gears cap the motor speed")
equal(fendtOptions[2].isSwapTarget, false, "another top speed is no swap target")
equal(fendtOptions[3].isSwapTarget, true, "same actual top speed is a swap target")
equal(select(2, M.canChangeEngine(fendt, 2)), "otherTopSpeed", "top speed change refused")
equal(M.canChangeEngine(fendt, 3), true, "label-only speed difference allowed")
equal(M.canChangeEngine(fendt, 2, true), true, "a powertrain brings its top speed")
local fendtOptions = M.getEngineOptions(fendt)
equal(fendtOptions[1].isSpeedVariant and fendtOptions[2].isSpeedVariant, true, "options that differ by top speed")
equal(M.getEngineIdentity(fendtOptions[1], true).name, "Farmall 90 C 43 km/h", "a powertrain names its speed")
equal(M.getEngineIdentity(fendtOptions[2], true).name, "Farmall 100 C 53 km/h", "and the other one")
equal(M.getEngineIdentity(fendtOptions[2]).name, "Farmall 100 C", "an engine alone does not")
equal(options[1].isSpeedVariant, false, "one speed for all options")

-- Engine options that bundle the transmission ---------------------------------
local farmallConfigurations = storeItem.configurations
local farmallSpecs = storeItem.specs
storeItem.configurations = {
    motor = {
        { saveId = "1", name = "T195 Active", power = 210, price = 0 },
        { saveId = "2", name = "T195 Versu", power = 210, price = 20000 },
        { saveId = "3", name = "T255 Active", power = 271, price = 28000 },
        { saveId = "4", name = "T255 Versu", power = 271, price = 47000 }
    }
}
storeItem.specs = { transmission = { "Active", "Versu", "Active", "Versu" } }
local valtra = makeVehicle("valtra")
valtra.configurations.motor = 4
local valtraOptions = M.getEngineOptions(valtra)
equal(valtraOptions[2].isSwapTarget, true, "same transmission is a target")
equal(valtraOptions[1].isSwapTarget, false, "other transmission is not a target")
equal(valtraOptions[3].isSwapTarget, false, "other transmission at more hp is not a target")
equal(valtraOptions[2].isReference, true, "cheapest option of the fitted transmission is the reference")
equal(valtraOptions[1].isReference, false, "cheaper option of another transmission is no reference")
equal(select(2, M.canChangeEngine(valtra, 3)), "otherTransmission", "transmission change refused")
equal(M.canChangeEngine(valtra, 3, true), true, "but not of a powertrain")
equal(M.canChangeEngine(valtra, 2), true, "same transmission allowed")
equal(M.canChangeEngine(valtra, 4), true, "same-engine swap allowed")
storeItem.configurations = farmallConfigurations
storeItem.specs = farmallSpecs

-- Refusals -------------------------------------------------------------------
equal(select(2, M.canChangeEngine(tractor, 4)), "unknownEngineOption", "unknown option")
tractor.aiActive = true
equal(select(2, M.canChangeEngine(tractor, 3)), "aiActive", "AI worker active")
tractor.aiActive = false
local unsavedTool = makeVehicle("tool", { saved = false })
tractor.implements = { { object = unsavedTool } }
equal(select(2, M.canChangeEngine(tractor, 3)), "attachedNotSaved", "unsaved implement")
local implement = makeVehicle("implement")
implement.rootVehicle = tractor
equal(select(2, M.canChangeEngine(implement, 1)), "notRootVehicle", "attached vehicle")
tractor.implements = { { object = implement } }
vehicleSystem.isReloadRunning = true
equal(select(2, M.canChangeEngine(tractor, 3)), "reloadRunning", "reload in progress")
vehicleSystem.isReloadRunning = false
equal(M.canChangeEngine(tractor, 3), true, "change allowed")

-- Successful change ----------------------------------------------------------
vehicleSystem.vehicleByUniqueId = { tractor = tractor, implement = implement }
local enterRequests = {}
g_localPlayer = {
    getCurrentVehicle = function() return tractor end,
    requestToEnterVehicle = function(_, vehicle) enterRequests[#enterRequests + 1] = vehicle end
}
local newTractor = makeVehicle("tractor")
local newImplement = makeVehicle("implement")
loadedVehicles = { newTractor, newImplement }
local result = nil
local started = M.changeEngine(tractor, 3, function(success, newRoot, reason)
    result = { success = success, newRoot = newRoot, reason = reason }
end)
equal(started, true, "change started")
equal(savedState.count, 2, "vehicle and implement saved")
equal(savedState.motor, 3, "saved with the new engine")
equal(savedState.bought[3], true, "new engine bought")
equal(savedState.bought[1], nil, "old engine no longer bought")
equal(tractor.configurations.motor, 1, "live vehicle keeps its engine until reloaded")
equal(tractor.boughtConfigurations.motor[1], true, "live vehicle keeps its bought engine")
equal(tractor.inPhysics, false, "old vehicle leaves physics")
equal(implement.inPhysics, false, "old implement leaves physics")
equal(vehicleSystem.vehicleByUniqueId.tractor, nil, "unique id released")
equal(vehicleSystem.isReloadRunning, true, "reload marked running")
equal(#tasks, 1, "load queued")
tasks[1]()
equal(result.success, true, "reload succeeded")
equal(result.newRoot, newTractor, "new root vehicle")
equal(tractor.isDeleted, true, "old vehicle deleted")
equal(implement.isDeleted, true, "old implement deleted")
equal(enterRequests[1], newTractor, "local player re-enters")
equal(createdXml.deleted, true, "temporary XML released")
equal(vehicleSystem.isReloadRunning, false, "reload finished")

-- Failed load restores the old objects ---------------------------------------
tasks = {}
local tractor2 = makeVehicle("tractor2")
vehicleSystem.vehicleByUniqueId = { tractor2 = tractor2 }
g_localPlayer = nil
local failedNew = makeVehicle("tractor2")
loadedVehicles = { failedNew }
nextLoadState = VehicleLoadingState.ERROR
result = nil
equal(M.changeEngine(tractor2, 2, function(success, newRoot, reason)
    result = { success = success, newRoot = newRoot, reason = reason }
end), true, "second change started")
tasks[1]()
equal(result.success, false, "failed reload reported")
equal(result.reason, "loadFailed", "failure reason")
equal(failedNew.isDeleted, true, "partial load deleted")
equal(tractor2.isDeleted, false, "old vehicle kept")
equal(tractor2.inPhysics, true, "old vehicle back in physics")
equal(tractor2.isReconfigurating, false, "old vehicle no longer reconfigurating")
equal(vehicleSystem.vehicleByUniqueId.tractor2, tractor2, "unique id restored")
equal(vehicleSystem.isReloadRunning, false, "reload flag cleared after failure")

-- Shop lock -------------------------------------------------------------------
local owned = makeVehicle("owned")
owned.configurations.motor = 2
local screen = {}
equal(ShopConfigScreen.processStoreItemConfigurations(screen, storeItem, owned), "built", "native result kept")
local lockedRows = screen.configSelection.options[1]
local motorRow = lockedRows[2]
equal(motorRow.name, "motor", "locked engine row keeps its place")
equal(#motorRow.options, 1, "owned engine row cut to one option")
equal(motorRow.options[1].index, 2, "fitted option shown")
equal(motorRow.texts[1], "100", "fitted option text kept")
equal(motorRow.prices[1], 3500, "fitted option price kept")
equal(motorRow.isDisabled, nil, "engine row not disabled")
equal(screen.configurations.motor, 2, "selection follows the fitted engine")
equal(#screen.configSelection.options[1][1].options, 2, "other rows untouched")

local firstRowScreen = { configSelection = { options = { {
    { name = "motor", options = { { index = 1 }, { index = 2 } } },
    { name = "baseColor", options = { { index = 1 }, { index = 2 } } },
    { name = "wheel", options = { { index = 1 }, { index = 2 } } }
} } } }
equal(M.lockShopEngineRows(firstRowScreen, owned), 1, "one engine row locked")
local movedRows = firstRowScreen.configSelection.options[1]
equal(#movedRows, 3, "no row lost")
equal(movedRows[1].name, "motor", "engine row stays on top")
equal(#movedRows[1].options, 1, "with the fitted engine only")
equal(movedRows[2].name, "baseColor", "row order kept")
equal(movedRows[3].name, "wheel", "down to the last row")

local slider = makeElement(SliderElement, "slider")
local single = makeElement(MultiTextOptionElement, "engine", { "100" })
local usable = makeElement(MultiTextOptionElement, "color", { "red", "blue" })
local other = makeElement(MultiTextOptionElement, "wheel", { "a", "b" })
local focusScreen = { name = "shop", elements = { slider, { elements = { single, usable, other } } } }
FocusManager.currentGui, FocusManager.focused = "menu", slider
ShopConfigScreen.setStoreItem(focusScreen, storeItem, owned)
equal(FocusManager.focused, slider, "waits until the screen is the open GUI")
FocusManager.currentGui = "shop"
ShopConfigScreen.onFinishedLoading(focusScreen)
equal(FocusManager.focused, usable, "focus leaves the scroll bar for the first usable option")
FocusManager.focused = slider
ShopConfigScreen.onFinishedLoading(focusScreen)
equal(FocusManager.focused, slider, "later preview reloads leave the focus alone")
FocusManager.focused = other
ShopConfigScreen.setStoreItem(focusScreen, storeItem, owned)
equal(FocusManager.focused, other, "a usable start focus is kept")
FocusManager.focused = slider
ShopConfigScreen.setStoreItem(focusScreen, storeItem, nil)
equal(FocusManager.focused, slider, "new purchase focus untouched")

local fittedName = storeItem.configurations.motor[2].name
local previousI18n = g_i18n
g_i18n = { getText = function(_, key)
    equal(key, "ads_engine_swap_shop_locked", "text of the locked row")
    return "%s (engine swap only)"
end }
single.texts = { fittedName }
single.setTexts = function(self, texts) self.texts = texts end
focusScreen.adsLockedEngineVehicle = owned
ShopConfigScreen.onFinishedLoading(focusScreen)
equal(single.texts[1], fittedName .. " (engine swap only)", "the locked row says how the engine changes")
ShopConfigScreen.onFinishedLoading(focusScreen)
equal(single.texts[1], fittedName .. " (engine swap only)", "only once")
equal(#usable.texts, 2, "other rows keep their texts")
single.texts = { fittedName }
local twin = makeElement(MultiTextOptionElement, "design", { fittedName })
focusScreen.elements[2].elements[4] = twin
equal(M.labelLockedEngineRow(focusScreen), false, "two rows of that name: neither is touched")
equal(single.texts[1], fittedName, "nor written")
focusScreen.elements[2].elements[4] = nil
focusScreen.adsLockedEngineVehicle = nil
equal(M.labelLockedEngineRow(focusScreen), false, "no text without a lock")
g_i18n = previousI18n

local newScreen = {}
ShopConfigScreen.processStoreItemConfigurations(newScreen, storeItem, nil)
equal(#newScreen.configSelection.options[1][2].options, 3, "new purchase keeps every engine option")

local modes = { OFF = 1, ON = 2, ADS_ONLY = 3 }
for name, mode in pairs(modes) do
    ADS_Config = { ENGINE_SWAP = { MODES = modes, MODE = mode } }
    local isLocked = name == "ADS_ONLY"
    local modeScreen = {}
    ShopConfigScreen.processStoreItemConfigurations(modeScreen, storeItem, owned)
    local rows = modeScreen.configSelection.options[1]
    equal(#rows[2].options, isLocked and 1 or 3, "shop engine options, " .. name)
    ChangeVehicleConfigEvent.run({ vehicle = owned, vehicleBuyData = { configurations = { motor = 3 } } })
    equal(appliedConfigurations.motor, isLocked and 2 or 3, "engine bought in the shop, " .. name)
    equal(M.isEnabled(), name ~= "OFF", "swaps offered, " .. name)
end
ADS_Config = nil

ChangeVehicleConfigEvent.run({ vehicle = owned, vehicleBuyData = { configurations = { motor = 3, baseColor = 1 } } })
equal(appliedConfigurations.motor, 2, "server keeps the fitted engine")
equal(appliedConfigurations.baseColor, 1, "other changes go through")
ChangeVehicleConfigEvent.run({ vehicle = owned, vehicleBuyData = { configurations = { baseColor = 2 } } })
equal(appliedConfigurations.motor, nil, "request without a motor untouched")

print("ADS_EngineSwapTest passed")
