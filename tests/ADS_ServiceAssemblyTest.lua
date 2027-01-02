-- Service assemblies: one body that holds several independently serviced machines.
-- The registry, then the choice that bare hands make at the body.
g_currentModDirectory, g_currentModName, g_time, g_screenAspectRatio = "", "ADS_TEST", 0, 16/9
local function noop() end
local warnings = 0
Logging = {warning = function() warnings = warnings + 1 end}
dofile("scripts/ADS_Config.lua")
dofile("scripts/ADS_Utils.lua")
dofile("scripts/core/ADS_ServicePoints.lua")
dofile("scripts/items/ADS_VehicleToolBox.lua")
ADS_Workshop = {SITE_TYPE_MODULE = "siteType", SERVICE_PARTNERS_MODULE = "servicePartners",
    invalidateContexts = noop, hasServicePartner = function() return false end}
dofile("scripts/core/workshop/ADS_WorkshopState.lua")
dofile("gui/hud/ADS_ServicePointHud.lua")
local S, hud, config = ADS_ServicePoints, ADS_ServicePointHud, ADS_Config.SERVICE_POINTS

-- ----------------------------------------------------------
--                         WORLD
-- ----------------------------------------------------------
-- Nodes are not rotated. Both engines of a twin share one position and size, and
-- only the housing (the host's node) has a body to hit.

local nodes, objects, fleet = {}, {}, {}
local function newNode(x, y, z)
    nodes[#nodes + 1] = {x, y, z}
    return #nodes
end
local function newVehicle(name, x, markerX)
    local vehicle = {
        name = name, rootNode = newNode(x, 0, 0), markerX = markerX or 0, farmId = 1, isServer = true,
        size = {width = 6, length = 2.4, height = 2.9}, spec_AdvancedDamageSystem = {}, spec_motorized = {},
        getIsADSExcluded = function(self) return self.excluded == true end,
        getOwnerFarmId = function(self) return self.farmId end,
        getAttacherVehicle = function(self) return self.attacher end,
        getRootVehicle = function(self)
            local attacher = self.attacher
            return attacher ~= nil and (attacher.getRootVehicle ~= nil and attacher:getRootVehicle() or attacher) or self
        end,
        getFullName = function(self) return self.name end
    }
    objects[vehicle.rootNode] = vehicle
    fleet[#fleet + 1] = vehicle
    return vehicle
end
local function newTwin(name, x)
    local first, second = newVehicle(name .. "1", x, -2), newVehicle(name .. "2", x, 2)
    second.attacher = first
    return first, second
end

local aim, hit, occluders = {0, 1.5, 0}, nil, {}
getWorldTranslation = function(node)
    if node == "camera" then return 0, 1.5, 9 end
    return unpack(nodes[node])
end
localToWorld = function(node, x, y, z)
    local n = nodes[node]
    return n[1] + x, n[2] + y, n[3] + z
end
worldToLocal = function(node, x, y, z)
    if node == "camera" then return x, y, -1 end
    local n = nodes[node]
    return x - n[1], y - n[2], z - n[3]
end
project = function(x, y) return 0.5 + (x - aim[1]) * 0.1, 0.5 + (y - aim[2]) * 0.1, 0.5 end
getParent = function() return 0 end
getNearClip = function() return 0.1 end
CollisionFlag = {STATIC_OBJECT = 1, BUILDING = 2, TERRAIN = 4, TREE = 8, VEHICLE = 16}
RaycastUtil = {raycastClosest = function()
    if hit ~= nil then return hit, aim[1], aim[2], aim[3] end
end}
raycastAll = function(_, _, _, _, _, _, _, callback, target)
    for _, node in ipairs(occluders) do target[callback](target, node) end
end
g_currentMission = {vehicleSystem = {vehicles = fleet}, getFarmId = function() return 1 end,
    getNodeObject = function(_, node) return objects[node] end}
g_cameraManager = {getActiveCamera = function() return "camera" end}
g_gui = {getIsGuiVisible = function() return false end}
g_i18n = {getText = function(_, key) return key end}
ADS_VehicleProfile = {getCatalogValue = function(vehicle, key)
    if key == "servicePoints.inspectionMarker" then return {vehicle.markerX, 1.5, 0} end
end}
ADS_Consumables = {}
ADS_ToolCase = {getAimedCase = noop, getMarker = noop, isCase = function() return false end}
local inspectionProgress
ADS_PlayerInput = {getInspectionProgress = function() return inspectionProgress end}

local function newPlayer(x)
    return {rootNode = newNode(x, 0, 3), farmId = 1, isControlled = true,
        getHeldHandTool = noop,
        getAreHandsHoldingObject = function() return false end,
        getIsInVehicle = function() return false end,
        getPosition = function(self) return unpack(nodes[self.rootNode]) end,
        getLookRay = function(self) return nodes[self.rootNode][1], 1.5, 3, 0, 0, -1 end}
end
local player = newPlayer(3)
g_localPlayer = player

-- The nearest engine by the player's side, with some hysteresis at the middle.
local calls, seen = 0, {}
local function bySide(second)
    return function(host, who, context)
        calls = calls + 1
        seen = {purpose = context.purpose, current = context.current, node = context.node, x = context.x}
        local side = nodes[who.rootNode][1] - nodes[host.rootNode][1]
        if context.current == second then side = side + 0.5
        elseif context.current == host then side = side - 0.5 end
        return side > 0 and second or host
    end
end
local function equal(actual, expected, message)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", message, tostring(type(expected) == "table" and expected.name or expected),
            tostring(type(actual) == "table" and actual.name or actual)), 2)
    end
end

-- ----------------------------------------------------------
--                        REGISTRY
-- ----------------------------------------------------------

local one, two = newTwin("twin", 0)
local tractor = newVehicle("tractor", 40)
local function register(host, targets, electrical, resolve)
    return S.registerServiceAssembly(host, {targets = targets, electricalTargets = electrical, resolve = resolve or bySide(two)})
end
local function refused(reason, ...)
    local ok, actual = register(...)
    equal(ok, false, "refused registration")
    equal(actual, reason, "refusal reason")
end
local resolved, isAssembly = S.resolveServiceTarget(one, player, {})
assert(resolved == one and isAssembly == false, "without a registration the hit object is the target")
resolved, isAssembly = S.resolveServiceTarget(nil, player, {})
assert(resolved == nil and isAssembly == false)
assert(not S.isServiceTarget(one) and S.getServiceAssemblyHost(one) == nil and not S.unregisterServiceAssembly(one))

refused("invalidHost", nil, {one})
refused("invalidHost", {rootNode = 0}, {one})
refused("invalidHost", {isDeleted = true, rootNode = 1}, {one})
refused("invalidDefinition", one, {})
refused("invalidTarget", one, {one, {rootNode = 1}})
refused("invalidTarget", one, {one, {rootNode = 1, isDeleting = true, spec_AdvancedDamageSystem = {}}})
refused("invalidElectricalTarget", one, {one}, {two})
local implement = newVehicle("implement", 0)
implement.attacher, implement.spec_AdvancedDamageSystem, implement.spec_AdvancedDamageSystemImplement = one, nil, {}
refused("invalidElectricalTarget", one, {one, implement}, {implement})
equal((S.registerServiceAssembly(one)), false, "missing definition")
equal((S.registerServiceAssembly(one, {targets = {one}})), false, "missing callback")
local before = warnings
refused("invalidDefinition", one, {})
equal(warnings, before, "each reason is reported once")

assert(register(one, {one, two, implement}, {one, two}))
assert(S.isServiceTarget(one) and S.isServiceTarget(two, "electrical"))
assert(S.isServiceTarget(implement) and not S.isServiceTarget(implement, "electrical"), "an implement has no battery")
assert(S.getServiceAssemblyHost(two) == one and not S.isServiceTarget(tractor))
local otherOne, otherTwo = newTwin("other", 8)
refused("alreadyRegistered", otherOne, {otherOne, two}, nil, bySide(otherTwo))
refused("alreadyRegistered", two, {two})
assert(S.isServiceTarget(two), "a refused registration leaves the existing one in place")
assert(register(one, {one, two}, {one, two}) and not S.isServiceTarget(implement), "the same host replaces its targets")

local context = {purpose = "service", node = 7, x = 1}
equal(S.resolveServiceTarget(one, player, context), two, "the callback chooses")
assert(seen.purpose == "service" and seen.node == 7 and seen.x == 1 and seen.current == nil)
calls = 0
equal(S.resolveServiceTarget(two, player, {}), two, "a target with its own body names itself")
equal(calls, 0, "no choice is needed for a target's own body")
equal(S.resolveServiceTarget(one, player, {isRetained = true, current = one}), one, "a retained target stays")
equal(calls, 0, "a retained target is not chosen again")
S.resolveServiceTarget(one, player, {current = tractor})
assert(seen.current == nil, "a target of another machine is not offered as the current one")

for _, bad in ipairs({function() error("broken") end, function() return tractor end, noop}) do
    assert(register(one, {one, two}, {one, two}, bad))
    resolved, isAssembly = S.resolveServiceTarget(one, player, {})
    assert(resolved == nil and isAssembly, "a failed choice never becomes another engine")
end

-- Attachment decides: no registration is needed after a detach and reattach.
assert(register(one, {one, two}, {one, two}))
two.attacher = nil
assert(not S.isServiceTarget(two) and S.getServiceAssemblyHost(two) == nil, "a detached engine is on its own")
equal(S.resolveServiceTarget(two, player, {}), two, "the detached engine is an ordinary machine")
equal(S.resolveServiceTarget(one, player, {}), nil, "the housing cannot name an engine that left")
two.attacher = one
assert(S.isServiceTarget(two), "reattaching restores the target")

-- Only an attachment to the host counts, not a place in the same vehicle train.
local train = newVehicle("train", 0)
one.attacher, two.attacher = train, train
assert(one:getRootVehicle() == two:getRootVehicle() and not S.isServiceTarget(two), "two attachments of one tractor are not an assembly")
equal(S.resolveServiceTarget(one, player, {}), nil, "the neighbour in the train cannot be chosen")
two.attacher = one
assert(S.isServiceTarget(two), "a towed machine keeps its engines")
local adapter = newVehicle("adapter", 0)
two.attacher, adapter.attacher = adapter, one
assert(S.isServiceTarget(two), "an attachment in between is accepted")
one.attacher, two.attacher = nil, one

-- Connected leads leave before ADS stops addressing the attached engine.
local released = {}
ADS_Electrical = {disconnectVehiclePower = function(vehicle) released[#released + 1] = vehicle end}
assert(register(one, {one, two}, {one, two}) and #released == 0, "an unchanged replacement keeps the leads")
assert(register(one, {one, two}, {one}) and #released == 1 and released[1] == two)
assert(register(one, {one, two}, {one, two}) and S.unregisterServiceAssembly(one))
assert(#released == 2 and released[2] == two and not S.isServiceTarget(two))
ADS_Electrical = nil

-- Deletion, in either order, and the end of the mission.
released = {}
ADS_Electrical = {disconnectVehiclePower = function(vehicle) released[#released + 1] = vehicle end}
assert(register(one, {one, two}, {one, two}))
one.isDeleting = true
assert(not S.isServiceTarget(two) and #released == 0)
two.attacher = nil
S.onVehicleDelete(one)
assert(#released == 1 and released[1] == two, "a lookup during the deletion does not lose the leads to release")
one.isDeleting, two.attacher, ADS_Electrical = nil, one, nil
assert(register(one, {one, two}))
S.onVehicleDelete(tractor)
S.onVehicleDelete(two)
assert(not S.isServiceTarget(two) and S.isServiceTarget(one), "only the deleted target leaves")
assert(register(one, {one, two}))
S.onVehicleDelete(one)
assert(not S.isServiceTarget(two), "the host's deletion ends its assembly")
local shell, engine = {rootNode = 1}, newVehicle("engine", 0)
engine.attacher = shell
assert(register(shell, {engine}) and S.isServiceTarget(engine), "the host itself need not be an ADS vehicle")
shell.isDeleted = true
assert(not S.isServiceTarget(engine))
engine.attacher = one
assert(register(one, {one, engine}), "a deleted host does not block its targets")
S.resetServiceAssemblies()
assert(not S.isServiceTarget(one))

-- ----------------------------------------------------------
--              MAINTENANCE FOR ADDITIONAL EQUIPMENT
-- ----------------------------------------------------------

local CHOICE, maintenance = ADS_Config.ADDITIONAL_EQUIPMENT, ADS_Config.MAINTENANCE
local function optional(mainTarget, targets, host)
    return S.registerServiceAssembly(host or one, {targets = targets or {one, two}, resolve = bySide(two),
        optionalMaintenance = true, mainTarget = mainTarget})
end
local function atHousing(x, current)
    nodes[player.rootNode][1] = x
    return (S.resolveServiceTarget(one, player, {current = current}))
end
local ok, reason = optional(tractor)
assert(not ok and reason == "invalidMainTarget" and not S.isServiceTarget(one))
assert(optional())
assert(atHousing(-3) == one and atHousing(3) == two, "all equipment: the callback chooses")
maintenance.ADDITIONAL_EQUIPMENT = CHOICE.MAIN
calls = 0
assert(atHousing(3, two) == one and atHousing(-3) == one and calls == 0, "main only: the housing is the host's engine")
assert(S.resolveServiceTarget(two, player, {isRetained = true, current = two}) == nil, "the other engine is not kept")
assert(S.isMaintenanceDisabled(two) and not S.isMaintenanceDisabled(one) and not S.isMaintenanceDisabled(tractor))
assert(optional(two) and atHousing(-3) == two and S.isMaintenanceDisabled(one), "the mod names the main engine")
two.attacher = nil
assert(atHousing(3) == nil and not S.isMaintenanceDisabled(two), "no other engine replaces a detached main one")
two.attacher = one
assert(optional(nil, {two}) and atHousing(-3) == two, "the first target, when the host is none")
maintenance.ADDITIONAL_EQUIPMENT = CHOICE.NONE
local target, handled = S.resolveServiceTarget(one, player, {})
assert(target == nil and handled and S.isMaintenanceDisabled(two) and not S.isMaintenanceDisabled(one))
assert(register(one, {one, two}) and atHousing(3) == two and not S.isMaintenanceDisabled(two),
    "a mod that did not opt in ignores the setting")
maintenance.ADDITIONAL_EQUIPMENT = CHOICE.ALL
S.resetServiceAssemblies()

-- ----------------------------------------------------------
--                    BARE-HAND TARGETING
-- ----------------------------------------------------------

-- Looks at a marker, or past every marker at the middle of the housing.
local function look(target, node)
    aim = {target ~= nil and nodes[target.rootNode][1] + target.markerX or nodes[one.rootNode][1], 1.5, 0}
    hit = node
    g_time = g_time + config.NEARBY_LOOK_INTERVAL_MS
    hud.update(player, nil, true)
    return (hud.getFocus())
end
local NEAR, FAR = 2, 3
local function moveTo(x, z)
    nodes[player.rootNode][1], nodes[player.rootNode][3] = x, z or NEAR
end
occluders = {one.rootNode}

-- What happens today: the housing means the first engine from every side.
moveTo(3)
look(two, one.rootNode)
equal(look(one, one.rootNode), one, "unregistered: the housing is the first engine")
equal(look(two, one.rootNode), nil, "unregistered: the second engine cannot be reached at the housing")

local function approach(target, x)
    hud.clear()
    moveTo(x, FAR)
    look(target, nil)
    moveTo(x)
    equal(look(target, one.rootNode), target, "the engine whose marker was seen from afar stays up close")
    look(nil, one.rootNode)
    equal(look(target, one.rootNode), target, "also after a look at the bare housing")
end
assert(register(one, {one, two}, {one, two}))
assert(register(otherOne, {otherOne, otherTwo}, nil, bySide(otherTwo)))
approach(two, 3)
assert(seen.current == two and seen.node == one.rootNode and seen.x ~= nil, "the callback knows the player's current engine")
approach(one, -3)

-- Walking around the machine changes the engine, without flicker at the middle.
moveTo(0.3)
look(nil, one.rootNode)
equal(seen.current, one, "the first engine is still current")
equal(look(one, one.rootNode), one, "a step over the middle keeps it")
look(nil, one.rootNode)
moveTo(3)
look(nil, one.rootNode)
equal(look(two, one.rootNode), two, "the second side means the second engine")
equal(look(one, one.rootNode), nil, "and no longer the first")

-- The other twin stands next to it; the body that is hit decides.
moveTo(4.5)
occluders = {otherOne.rootNode}
equal(look(otherOne, otherOne.rootNode), otherOne, "the neighbouring twin is hit")
moveTo(3)
occluders = {one.rootNode}
equal(look(two, one.rootNode), two, "back at the first twin")
hud.clear()
occluders = {one.rootNode, otherOne.rootNode}
equal(look(two, nil), nil, "another machine in front still hides the markers")
occluders = {one.rootNode}
equal(look(two, nil), two, "the shared housing does not")

-- The chosen engine is refused by the ordinary rules: no other one replaces it.
two.excluded = true
equal(look(two, one.rootNode), nil, "an excluded engine is not selected")
equal(look(one, one.rootNode), nil, "its neighbour does not replace it, even at the neighbour's marker")
two.excluded = nil

-- A choice out of reach is not offered, and its neighbour does not replace it.
local far = newVehicle("far", 28.5, 2)
far.attacher = one
assert(register(one, {one, two, far}, nil, function() return far end))
equal(look(two, one.rootNode), nil, "a distant target cannot be selected at the housing")
equal(hud.resolveServiceTarget(one, player), nil, "nor by the input at the housing")
assert(register(one, {one, two}, {one, two}))

-- An unavailable choice leaves the markers in charge.
assert(register(one, {one, two}, nil, noop))
hud.clear()
equal(look(two, one.rootNode), two, "a visible marker names its own engine")
assert(register(one, {one, two}, {one, two}))

-- An open wheel and a running inspection belong to the engine they were opened at.
hud.clear()
look(nil, one.rootNode)
equal(look(two, one.rootNode), two, "the wheel opens at the second engine")
moveTo(-3)
calls = 0
equal(look(two, one.rootNode), two, "the open wheel keeps it")
inspectionProgress = 0.5
look(nil, one.rootNode)
equal(hud.resolveServiceTarget(one, player), two, "a running inspection keeps it too, for input as well")
equal(calls, 0, "the callback is not asked meanwhile")
inspectionProgress = nil
look(nil, one.rootNode)
equal(look(one, one.rootNode), one, "afterwards the side counts again")
equal(hud.resolveServiceTarget(tractor, player), tractor, "input at other machines is unchanged")

-- Players choose independently; nothing is kept on the machine.
local guest = newPlayer(3)
equal(S.resolveServiceTarget(one, guest, {}), two, "the second player's side")
equal(S.resolveServiceTarget(one, player, {}), one, "the first player's side")

-- ----------------------------------------------------------
--                      ORDINARY FLEET
-- ----------------------------------------------------------

-- 300 ordinary machines: no callback, no root query and nothing kept for them.
S.resetServiceAssemblies()
calls = 0
local rootQueries = 0
for i = 1, 300 do
    local vehicle = {rootNode = 1, getRootVehicle = function(self) rootQueries = rootQueries + 1; return self end}
    for _ = 1, 20 do
        assert(S.resolveServiceTarget(vehicle, player, context) == vehicle)
        assert(not S.isServiceTarget(vehicle, "electrical") and S.getServiceAssemblyHost(vehicle) == nil)
    end
end
assert(calls == 0 and rootQueries == 0)

print("ADS_ServiceAssemblyTest passed")
