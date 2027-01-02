-- Electrical tools at a service assembly: the attached engine keeps its own battery,
-- while every other attached machine still uses the battery of its root vehicle.
-- Real solver, registry, tool requests and aim callbacks; only the engine is mocked.
math.clamp = function(value, minimum, maximum) return math.min(math.max(value, minimum), maximum) end
math.random = function() return 0.5 end
source = dofile
addModEventListener = function() end
addConsoleCommand = function() end
g_currentModDirectory, g_currentModName = "", "FS25_AdvancedDamageSystem"
g_modsDirectory, g_baseDirectory = "C:/Mods/", "C:/Game/"
g_sleepManager = {isSleeping = false}
FillType = {ELECTRICCHARGE = 777}
VehicleMotor = {TRANSMISSION_TYPE = {POWERSHIFT = 1}}
AttacherJoints = {JOINTTYPE_IMPLEMENT = 1}
MotorState = {OFF = 1, IGNITION = 2, STARTING = 3, ON = 4}
Logging = {warning = function() end}
g_i18n = {getText = function(_, key) return key end}
MathUtil = {vector3Length = function(x, y, z) return math.sqrt(x * x + y * y + z * z) end}

local nodes = {}
local function newNode(x, y, z)
    nodes[#nodes + 1] = {x, y or 0, z or 0}
    return #nodes
end
entityExists = function(node) return nodes[node] ~= nil end
getWorldTranslation = function(node) return unpack(nodes[node]) end
localToWorld = function(node, x, y, z)
    local n = nodes[node]
    return n[1] + x, n[2] + y, n[3] + z
end
worldToLocal = function(node, x, y, z)
    local n = nodes[node]
    return x - n[1], y - n[2], z - n[3]
end
worldDirectionToLocal = function(_, x, y, z) return x, y, z end
localDirectionToWorld = function(_, x, y, z) return x, y, z end
getParent = function() return 0 end

local objects = {}
local env = {dayTime = 0, currentPeriod = 1, daysPerPeriod = 1,
    weather = {forecast = {getCurrentWeather = function() return {temperature = 25} end}}}
g_currentMission = {time = 0, missionInfo = {timeScale = 1}, environment = env, nodeToObject = objects,
    connectionsToPlayer = {}, showBlinkingWarning = function() end,
    accessHandler = {canPlayerAccess = function(_, vehicle) return vehicle.locked ~= true end},
    getNodeObject = function(_, node) return objects[node] end}
dofile("scripts/ADS_Config.lua")
dofile("scripts/ADS_Utils.lua")
dofile("scripts/core/ADS_ServicePoints.lua")
dofile("scripts/core/ADS_Specialization.lua")
local A, E, P, S = AdvancedDamageSystem, ADS_Electrical, ADS_VehiclePerformance, ADS_ServicePoints
SpecializationUtil = {registerOverwrittenFunction = function() end}
P.registerOverwrittenFunctions({})

local function newMachine(soc, x, attacher)
    local vehicle = {
        isServer = true, mode = MotorState.OFF, rootNode = newNode(x), attacher = attacher,
        size = {width = 6, length = 2.4, height = 2.9},
        getAttacherVehicle = function(self) return self.attacher end,
        getRootVehicle = function(self) return self.attacher ~= nil and self.attacher:getRootVehicle() or self end,
        -- Nobody can enter these machines, which the base game reports as out of reach.
        getDistanceToNode = function() return math.huge end,
        getFullName = function() return "Engine" end,
        getIsADSExcluded = A.getIsADSExcluded,
        reconcileEffectLifecycle = function() end,
        getMotorState = function(self) return self.mode end,
        getIsMotorStarted = function(self) return self.mode == MotorState.ON end,
        getMotor = function()
            return {maxRpm = 2000, getLastModulatedMotorRpm = function() return 2000 end}
        end,
        getLastSpeed = function() return 0 end,
        getActiveBreakdowns = P.getActiveBreakdowns,
        raiseDirtyFlags = function() end,
        updateBatteryChargingModel = E.updateBatteryChargingModel,
        establishExternalPowerConnection = E.establishExternalPowerConnection,
        clearExternalPowerConnection = E.clearExternalPowerConnection,
        updateBatteryConsumable = function() end,
        adsUpdate = function(self, dt, options)
            E.updateBatterySystems(self, dt, options and options.inactive, options and options.batteryMonths,
                options and options.batteryCalendarTime)
        end,
        spec_AdvancedDamageSystem = {
            adsVehicleCapabilities = {}, isExcludedByPlayer = false,
            adsDirtyFlag_electrical = 1, vehicleProfile = {electronicEngineControl = false, hasCabTerminal = false},
            components = {alternator = {resource = 1}},
            consumables = {battery = {installed = true, health = 1, tier = "ORIGINAL"}}
        }
    }
    E.initializeState(vehicle)
    P.initializeState(vehicle)
    local spec = vehicle.spec_AdvancedDamageSystem
    spec.batterySoc, spec.batteryCapacityAh = soc, 150
    spec.batteryTempC, spec.rawEngineTemperature = 25, 25
    E.rescaleBatteryChargeFromSoc(vehicle)
    objects[vehicle.rootNode] = vehicle
    return vehicle, spec
end
local function connectionOf(vehicle) return vehicle.spec_AdvancedDamageSystem.externalPowerConnection end

local one, oneSpec = newMachine(0.9, 0)
local two, twoSpec = newMachine(0.2, 0, one)
local trailer = newMachine(0.5, 0, one)
local tractor, tractorSpec = newMachine(0.9, 6)
local player = {rootNode = newNode(3.5, 0, 1), farmId = 1, isControlled = true}
local calls, purpose = 0, nil
local function bySide(host, who, context)
    calls, purpose = calls + 1, context.purpose
    return nodes[who.rootNode][1] > nodes[host.rootNode][1] and two or host
end
local function register(electrical)
    assert(S.registerServiceAssembly(one, {targets = {one, two}, electricalTargets = electrical, resolve = bySide}))
end

-- ----------------------------------------------------------
--                    ENDPOINTS AND SOLVER
-- ----------------------------------------------------------

assert(E.getElectricalTarget(two) == one and E.getElectricalTarget(nil) == nil, "attached machines use the root's battery")
assert(not E.isValidPowerPair(one, two), "both ends would be the same battery")
assert(E.establishExternalPowerConnection(tractor, two))
assert(connectionOf(tractor) == one and connectionOf(two) == nil, "unregistered: the lead ends at the root vehicle")
assert(E.clearExternalPowerConnection(tractor, two) and connectionOf(tractor) == nil and connectionOf(one) == nil)

register({one})
assert(E.getElectricalTarget(two) == one, "a target without its own battery still uses the root's")
register({one, two})
assert(E.getElectricalTarget(two) == two and E.getElectricalTarget(trailer) == one)
assert(E.getBatteryTesterReadout(two) ~= E.getBatteryTesterReadout(one), "the tester reads each battery")

local function run(first, second)
    for i = 1, 240 do
        g_currentMission.time = g_currentMission.time + 250
        env.dayTime = g_currentMission.time
        A.updateScheduledSimulation(first, 250)
        A.updateScheduledSimulation(second, 250)
    end
end
local oneBefore, twoBefore, tractorBefore = oneSpec.batterySoc, twoSpec.batterySoc, tractorSpec.batterySoc
assert(E.establishExternalPowerConnection(tractor, two))
assert(connectionOf(tractor) == two and connectionOf(two) == tractor and connectionOf(one) == nil)
run(tractor, two)
assert(tractorSpec.batterySoc < tractorBefore and twoSpec.batterySoc > twoBefore, "the leads charge the second engine")
assert(oneSpec.batterySoc == oneBefore, "the first engine's battery is not involved")
assert(E.clearExternalPowerConnection(two, tractor) and connectionOf(tractor) == nil and connectionOf(two) == nil)

-- One engine can start the other, by the same rules as two separate machines.
twoBefore = twoSpec.batterySoc
assert(E.isValidPowerPair(one, two) and not E.isValidPowerPair(two, two))
assert(E.establishExternalPowerConnection(one, two))
run(one, two)
assert(oneSpec.batterySoc < oneBefore and twoSpec.batterySoc > twoBefore, "engine 1 charges engine 2")
assert(E.clearExternalPowerConnection(one, two))
two.getIsADSExcluded = function() return true end
assert(not E.isValidPowerPair(tractor, two), "an excluded engine is refused, not replaced by the root")
two.getIsADSExcluded = A.getIsADSExcluded

-- The end of a registration releases the leads instead of stranding them.
assert(E.establishExternalPowerConnection(tractor, two) and S.unregisterServiceAssembly(one))
assert(connectionOf(tractor) == nil and connectionOf(two) == nil)
register({one, two})
assert(E.establishExternalPowerConnection(tractor, two))
two.attacher = nil
assert(E.getElectricalTarget(two) == two and E.isValidPowerPair(tractor, two), "a detached engine keeps its leads")
two.attacher = one
assert(E.clearExternalPowerConnection(tractor, two) and connectionOf(two) == nil)

-- Attaching and detaching as the game does it, with its event for a new root vehicle.
local listeners = {}
SpecializationUtil.registerEventListener = function(_, name, class) listeners[name] = class[name] end
A.registerEventListeners({name = "machine"})
assert(listeners.onRootVehicleChanged == A.onRootVehicleChanged and listeners.onDelete == A.onDelete)
local hauler = newMachine(0.6, 3)
local function attach(vehicle, attacher)
    vehicle.attacher = attacher
    A.onRootVehicleChanged(vehicle, vehicle:getRootVehicle())
end
local function assertFree(message)
    for name, vehicle in pairs({one = one, two = two, tractor = tractor, hauler = hauler}) do
        assert(connectionOf(vehicle) == nil, message .. ": " .. name .. " is still connected")
    end
end
local function connect()
    assert(E.establishExternalPowerConnection(tractor, two))
    assert(connectionOf(tractor) == two and connectionOf(two) == tractor)
end

-- Each way out of the assembly, then a disconnection that finds the engine elsewhere.
local ways = {
    ["removed eligibility"] = function() register({one}) end,
    ["host deletion"] = function()
        one.isDeleting = true
        S.onVehicleDelete(one)
    end,
    ["host deletion after a lookup"] = function()
        one.isDeleting = true
        assert(E.getElectricalTarget(two) == one)
        S.onVehicleDelete(one)
    end,
    ["host deletion after its detachments"] = function()
        one.isDeleting = true
        attach(two, nil)
        S.onVehicleDelete(one)
    end,
    ["reattachment elsewhere"] = function()
        attach(two, nil)
        assert(connectionOf(two) == tractor and connectionOf(tractor) == two, "an engine on its own keeps its leads")
        attach(two, hauler)
    end
}
local function restore()
    one.isDeleting, two.attacher = nil, one
    register({one, two})
end
for name, leave in pairs(ways) do
    connect()
    leave()
    assertFree(name)
    restore()
end
for name, clear in pairs({
    first = function() E.clearExternalPowerConnection(tractor, two) end,
    second = function() E.clearExternalPowerConnection(two, tractor) end,
    vehicle = function() E.disconnectVehiclePower(two) end,
    partner = function() E.disconnectVehiclePower(tractor) end
}) do
    connect()
    two.attacher = hauler
    clear()
    assertFree("the stored ends are cleared, " .. name)
    restore()
end

-- ----------------------------------------------------------
--                    CHARGER CLAMPS AND LEADS
-- ----------------------------------------------------------

local H, handKey = adsHandTools, "spec_" .. g_currentModName .. ".adsHandTools"
if H == nil then
    dofile("scripts/items/ADS_HandTools.lua")
    H = adsHandTools
end
local charger = {rootNode = newNode(4), isServer = true, getFullName = function() return "Charger" end}
local hit = one.rootNode
raycastAll = function(x, y, z, _, _, _, _, callback, target)
    target[callback](target, hit, x, y, z, 1, 1, 0, 0, 0, hit)
end
local function newLeads(isCharger)
    return {isServer = true, isClient = false, rootNode = newNode(0),
        [handKey] = {toolKind = "jumperCables", isMobileChargerCables = isCharger, isActive = true, raycastNode = player.rootNode},
        spec_tethered = isCharger and {attachedHolder = {parent = charger, getHandTool = function() end}} or nil,
        getCarryingPlayer = function() return player end, raiseActive = function() end,
        applyJumperCablesState = H.applyJumperCablesState, handToolRaycastCallback = H.handToolRaycastCallback}
end
g_server = nil
local function aimLeads(tool)
    local spec = tool[handKey]
    spec.previousRaycastVehicle, spec.raycastVehicle, spec.raycastVehicleDistance = spec.raycastVehicle, nil, math.huge
    raycastAll(0, 1, 0, 0, 0, 0, 0, "handToolRaycastCallback", tool)
    return spec.raycastVehicle
end
local clamps = newLeads(true)
assert(aimLeads(clamps) == two and purpose == "electrical", "the clamps mean the engine at the player's side")
nodes[player.rootNode][1] = -3.5
assert(aimLeads(clamps) == one, "and the other one from the other side")
nodes[player.rootNode][1] = 3.5
register({one})
assert(aimLeads(clamps) == one, "a chosen target without a battery leads to the root's")
register({one, two})
hit = tractor.rootNode
calls = 0
assert(aimLeads(clamps) == tractor and calls == 0, "an ordinary machine is aimed at as before")
hit = one.rootNode

assert(E.isValidMobileChargerTarget(two))
assert(H.handleJumperCablesActionServer(clamps, "jumperInteract", two), "the server connects the engine in the request")
assert(clamps[handKey].connectedVehicleA == two and E.isMobileChargerConnection(connectionOf(two), charger))
assert(connectionOf(one) == nil)

-- Empty hands at the housing take off the clamps of the engine at the player's side.
if ADS_MobileCharger == nil then dofile("scripts/items/ADS_MobileCharger.lua") end
local tether = clamps.spec_tethered.attachedHolder
tether.getHandTool = function() return clamps end
ADS_MobileCharger.onCableStateChanged(clamps)
local function no() return false end
player.getIsInVehicle, player.getAreHandsHoldingObject, player.getIsHoldingHandTool = no, no, no
player.targeter = {getClosestTargetedNodeFromType = function() return hit end}
local tool, target = ADS_MobileCharger.getDisconnectTarget(player)
assert(tool == clamps and target == two, "a connected engine that nobody can enter is within reach")
nodes[player.rootNode][1] = -3.5
assert(ADS_MobileCharger.getDisconnectTarget(player) == nil, "the other engine has no clamps to take off")
nodes[player.rootNode][1] = 3.5
tether.getHandTool = function() end
assert(H.handleJumperCablesActionServer(clamps, "jumperInteract", two))
assert(clamps[handKey].connectedVehicleA == nil and connectionOf(two) == nil, "the same request takes the clamp off")

local leads = newLeads(false)
assert(H.handleJumperCablesActionServer(leads, "jumperInteract", tractor))
assert(H.handleJumperCablesActionServer(leads, "jumperInteract", two))
assert(connectionOf(tractor) == two and connectionOf(two) == tractor and connectionOf(one) == nil)
H.disconnectVehiclePower(two)
assert(connectionOf(tractor) == nil and connectionOf(two) == nil and leads[handKey].connectedVehicleA == nil)

-- The tools let go together with the connection, also of a clamp that waits for its partner.
for name, leave in pairs(ways) do
    if name == "reattachment elsewhere" then leave = function() attach(two, nil); attach(two, hauler) end end
    assert(H.handleJumperCablesActionServer(clamps, "jumperInteract", two))
    assert(clamps[handKey].connectedVehicleA == two)
    leave()
    assert(clamps[handKey].connectedVehicleA == nil, name .. " takes the charger off")
    assertFree(name .. " with the charger")
    restore()
    assert(H.handleJumperCablesActionServer(leads, "jumperInteract", two))
    leave()
    assert(leads[handKey].connectedVehicleA == nil, name .. " takes a single clamp off")
    restore()
    assert(H.handleJumperCablesActionServer(leads, "jumperInteract", tractor))
    assert(H.handleJumperCablesActionServer(leads, "jumperInteract", two))
    leave()
    assert(leads[handKey].connectedVehicleA == nil and leads[handKey].connectedVehicleB == nil)
    assertFree(name .. " with the leads")
    restore()
end

-- An ordinary machine that is hitched up while connected can be disconnected as well.
tractor.getDistanceToNode = function() return 1 end
assert(H.handleJumperCablesActionServer(clamps, "jumperInteract", tractor))
attach(tractor, hauler)
assert(E.isMobileChargerConnection(connectionOf(tractor), charger), "hitching an ordinary machine changes nothing")
tether.getHandTool = function() return clamps end
hit = tractor.rootNode
ADS_MobileCharger.onCableStateChanged(clamps)
tool, target = ADS_MobileCharger.getDisconnectTarget(player)
assert(tool == clamps and target == tractor, "empty hands find the clamps on the hitched machine")
local canStore, storeTarget = H.canStoreMobileCharger, nil
H.canStoreMobileCharger = function() return true end
clamps.handleJumperCablesActionServer = function(_, state, vehicle) storeTarget = state == "jumperStore" and vehicle or nil end
H.requestParkedChargerAction(clamps, "jumperStore", tractor)
assert(storeTarget == tractor, "the charger takes its clamps back from the hitched machine")
H.canStoreMobileCharger, clamps.handleJumperCablesActionServer = canStore, nil
tether.getHandTool = function() end
hit = one.rootNode
assert(H.handleJumperCablesActionServer(clamps, "jumperInteract", tractor))
assert(clamps[handKey].connectedVehicleA == nil)
assertFree("the hitched machine")
attach(tractor, nil)

-- A target far from the player is not aimed at through the housing.
nodes[two.rootNode][1] = 28.5
assert(aimLeads(clamps) == nil)
nodes[two.rootNode][1] = 0

-- The lead hangs from the housing, since the engine has no body of its own.
if ADS_Cables == nil then dofile("scripts/items/ADS_Cables.lua") end
CollisionFlag = {VEHICLE = 1}
local rayHit = raycastAll
raycastAll = function(x, _, z, _, _, _, _, callback, target)
    target[callback](target, one.rootNode, x, 0.8, z, 1)
end
local clip = ADS_Config.HAND_TOOLS.MOBILE_CHARGER
assert(math.abs(ADS_Cables.getVehicleClipPoint(two, nil, clip).y - (0.8 - clip.CLIP_CLEARANCE)) < 1e-6)
assert(ADS_Cables.getVehicleClipPoint(trailer, nil, clip).y == clip.FALLBACK_CLIP_HEIGHT, "other machines keep their own body")
raycastAll = rayHit

-- ----------------------------------------------------------
--                    PARTS AND POURING NOTICE
-- ----------------------------------------------------------

if ADS_Canisters == nil then dofile("scripts/items/ADS_Canisters.lua") end
if ADS_ConsumablePack == nil then dofile("scripts/items/ADS_ConsumablePack.lua") end
local consumables, canTake, simplified = ADS_Consumables, ADS_Canisters.canTakeIntoHands, ADS_Config.isSimplifiedServiceEnabled
ADS_Consumables = setmetatable({getPartRemoveBlockReason = function() end,
    isConsumableApplicable = function(vehicle, key) return (key == "hydraulicOil") == (vehicle == one) end}, {__index = consumables})
ADS_Canisters.canTakeIntoHands = function() return true end
ADS_Config.isSimplifiedServiceEnabled = function() return true end
assert(ADS_ConsumablePack.getDismantleBlockFeedback(player, two, "battery") == nil, "the engine is within the dialog's reach")
assert(ADS_ConsumablePack.getDismantleBlockFeedback(player, trailer, "battery") == ADS_Canisters.FEEDBACK.PART_UNAVAILABLE)

two.spec_AdvancedDamageSystem.adsVehicleCapabilities.hydraulicsEnabled = true
player.targeter.getLastLookRay = function() return 3.5, 1, 1, 0, 0, -1 end
local canister = {getCarryingPlayer = function() return player end}
local heldKey, heldFluid, fluidInfo = ADS_Canisters.getHeldPourKey, ADS_Canisters.getHeldPourFluid, ADS_Canisters.getFluidInfo
ADS_Canisters.getHeldPourKey = function() return "hydraulicOil" end
ADS_Canisters.getHeldPourFluid = function() return 1, 1 end
ADS_Canisters.getFluidInfo = function() return {consumableKey = "hydraulicOil"} end
assert(ADS_Canisters.getMissingPourTargetReason(canister) == ADS_Canisters.FEEDBACK.POUR_SHARED_HYDRAULIC,
    "the notice names the oil of the engine at the player's side")
nodes[player.rootNode][1] = -3.5
assert(ADS_Canisters.getMissingPourTargetReason(canister) == ADS_Canisters.FEEDBACK.POUR_NO_VEHICLE)
nodes[player.rootNode][1] = 3.5
ADS_Canisters.getHeldPourKey, ADS_Canisters.getHeldPourFluid, ADS_Canisters.getFluidInfo = heldKey, heldFluid, fluidInfo
ADS_Consumables, ADS_Canisters.canTakeIntoHands, ADS_Config.isSimplifiedServiceEnabled = consumables, canTake, simplified

-- ----------------------------------------------------------
--                       BATTERY TESTER
-- ----------------------------------------------------------

ADS_Workshop = ADS_Workshop or {}
ADS_Workshop.canUseServiceTools = function(vehicle) return vehicle.locked ~= true end
dofile("scripts/items/ADS_BatteryTester.lua")
local testerKey = "spec_" .. g_currentModName .. ".adsBatteryTester"
local tester = {[testerKey] = {}, isServer = true, isClient = false, i3dMappings = {},
    getCarryingPlayer = function() return player end, getIsHeld = function() return true end,
    getNextDirtyFlag = function() return 1 end, raiseActive = function() end, raiseDirtyFlags = function() end}
ADS_BatteryTester.onLoad(tester)
local testerSpec = tester[testerKey]
g_localPlayer = player
player.targeter = {}
player.targeter.getLastLookRay = function() return 3.5, 1, 1, 0, 0, -1 end
raycastAll = function(_, _, _, _, _, _, _, callback, target)
    target[callback](target, hit, 3, 1, 0, 1, 1, 0, 0, 0, hit)
end
local function press() ADS_BatteryTester.onProbeAction(tester, nil, 1) end
press()
assert(testerSpec.target == two, "the probes on the housing measure the engine at the player's side")
press()
assert(testerSpec.target == nil)
nodes[player.rootNode][1] = 2.9
two.locked = true
press()
assert(testerSpec.target == nil, "a refused engine is not replaced by the first one")
two.locked = nil

-- The probes touch the housing, which can be larger than the engine inside it.
two.size = {width = 0.5, length = 0.5, height = 1}
press()
assert(testerSpec.target == two, "contact on the housing is accepted")
press()
two.attacher = nil
ADS_BatteryTester.requestServer(tester, player, two, {3, 1, 0, 1, 0, 0})
assert(testerSpec.target == nil, "but not once the engine has left it")

print("ADS_ServiceAssemblyElectricalTest passed")
