-- Self-service purchase requests must seed the actual PARTS order, with
-- catalog validation, quantities and the existing order cap.
local function equal(actual, expected, message)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
    end
end
Class = function() return {} end
MessageDialog = {}
g_currentModDirectory = ""
local catalog = {
    {componentId = "radiator", prices = {OEM = 100, AFTERMARKET = 80, PREMIUM = 150}},
    {componentId = "oilFilter", prices = {OEM = 20, AFTERMARKET = 10, PREMIUM = 30}}
}
ADS_PartsShop = {TIERS = {"AFTERMARKET", "OEM", "PREMIUM"},
    supportsVehicle = function(vehicle) return vehicle.spec_AdvancedDamageSystem ~= nil end,
    getMaxOrderUnits = function() return 5 end,
    getLooseOrderLimit = function(delivery)
        if not delivery.packaged then return delivery.kind == 1 and 20 or 6 end
    end,
    DELIVERY = {STORE = 1, VEHICLE = 2, WORKSHOP = 3}, DELIVERY_MAX_UNITS = 6,
    ERRORS = {DELIVERY_TOO_LARGE = "deliveryTooLarge", STORE_NO_SPACE = "storeNoSpace"},
    getOrderFees = function(delivery) return 0, delivery.packaged and 10 or 0 end,
    getDeliveryOptions = function() return {{kind = 1}} end,
    isEngineEntry = function(entry) return entry.engine ~= nil end,
    getCatalog = function() return catalog end}
g_gui = {showDialog = function(_, name) equal(name, "ADS_PartsDialog", "opens parts menu") end}
dofile("gui/dialogs/ADS_PartsDialog.lua")
local list = {setDataSource = function() end, setDelegate = function() end}
local refreshed = 0
local dialog = setmetatable({catalog = catalog, order = {}, selectedTier = {},
    catalogList = list, orderList = list,
    vehicleNameText = {setText = function() end},
    refresh = function() refreshed = refreshed + 1 end}, {__index = ADS_PartsDialog})
rawset(ADS_PartsDialog, "INSTANCE", dialog)
local vehicle = {spec_AdvancedDamageSystem = {}, getFullName = function() return "Tractor" end}
ADS_PartsDialog.show(vehicle, {
    {componentId = "radiator", tier = "PREMIUM", count = 2},
    {componentId = "oilFilter", tier = "AFTERMARKET", count = 1},
    {componentId = "unknown", tier = "OEM", count = 1},
    {componentId = "radiator", tier = "USED", count = 1}
})
equal(refreshed, 1, "prefill happens before initial refresh")
equal(dialog.order.radiator.tier, "PREMIUM", "component requested quality")
equal(dialog.order.radiator.count, 2, "component requested count")
equal(dialog.order.oilFilter.tier, "AFTERMARKET", "filter box tier retained")
equal(dialog.selectedTier.oilFilter, "AFTERMARKET", "catalog selection matches order")
equal(#dialog:getOrderItems(), 2, "only valid requested parts are ordered")
dialog:prefillOrder({{componentId = "oilFilter", tier = "AFTERMARKET", count = 20}})
equal(dialog:getOrderUnits(), 5, "prefill respects the purchase cap")
equal(dialog.order.oilFilter.count, 3, "same-tier requests accumulate within cap")
ADS_PartsDialog.show(vehicle)
equal(dialog:getOrderUnits(), 0, "ordinary parts opening starts empty")
equal(dialog.requestPending, false, "prefill never sends a purchase")
print("ADS_PartsDialog: prefill, quality, counts and cap passed")

-- Server replies, rather than sending a request, determine when to close.
local closes, messages, lastInfoText = 0, 0, nil
g_i18n = {getText = function(_, key)
    if key == "ads_parts_delivered" then return "Delivered %d" end
    if key == "ads_parts_error_storeNoSpace" then return "No room at shop." end
    return key
end}
InfoDialog = {show = function(text) messages = messages + 1; lastInfoText = text end}
dialog.close = function(self) closes = closes + 1; self.vehicle = nil end
dialog.order.radiator = {tier = "OEM", count = 1}
dialog.repairCart = {order = {radiator = {tier = "OEM", count = 1}}}
dialog.pendingRepairCart = dialog.repairCart
dialog.requestPending = true
local refreshBeforeReply = refreshed
ADS_PartsDialog.onPurchaseResult(false, "insufficientFunds", 0)
equal(closes, 0, "failed purchase keeps parts menu open")
equal(dialog.order.radiator.count, 1, "failed purchase keeps selected order")
equal(dialog.requestPending, false, "failed reply unlocks controls")
equal(refreshed, refreshBeforeReply + 1, "failed reply refreshes menu")
dialog.pendingRepairCart = dialog.repairCart
dialog.requestPending = true
ADS_PartsDialog.onPurchaseResult(false, ADS_PartsShop.ERRORS.STORE_NO_SPACE, 0)
equal(closes, 0, "storeNoSpace keeps parts menu open")
equal(dialog.requestPending, false, "storeNoSpace unlocks controls")
equal(dialog.order.radiator.count, 1, "storeNoSpace keeps selected order")
equal(dialog.repairCart.order.radiator.count, 1, "storeNoSpace keeps repair cart order")
equal(lastInfoText, "No room at shop.", "storeNoSpace formats error text cleanly")
dialog.pendingRepairCart = dialog.repairCart
dialog.requestPending = true
ADS_PartsDialog.onPurchaseResult(true, nil, 1)
equal(closes, 1, "successful purchase closes parts menu")
equal(dialog:getOrderUnits(), 0, "successful reply clears purchased order")
equal(dialog.requestPending, false, "successful reply ends pending state")
equal(messages, 3, "result notifications preserved")
ADS_PartsDialog.onPurchaseResult(true, nil, 1)
equal(closes, 1, "late reply cannot close another dialog")
print("ADS_PartsDialog: successful reply closes; failed reply preserves menu passed")

-- A packaged pickup names what was delivered: packed, partly or fully
-- unpacked with the refunded packaging fee, or parts that could not be
-- delivered with the refund.
do
    local shown
    InfoDialog = {show = function(text) shown = text end}
    local formats = {ads_parts_delivered_packaged = " %d", ads_parts_delivered_packaged_loose = " %d|%s",
        ads_parts_delivered_packaged_partial = " %d|%d|%d|%s", ads_parts_delivered_packaged_failed = " %d|%d|%s",
        ads_parts_error_storeNoSpacePackaged = " packaged", ads_parts_error_storeNoSpace = " plain"}
    g_i18n = {getText = function(_, key) return key .. (formats[key] or "") end,
        formatMoney = function(_, value) return "$" .. tostring(value) end}
    local function reply(units, failedUnits, refund, unpackedUnits)
        dialog.pendingDelivery = {kind = 1, packaged = true}
        ADS_PartsDialog.onPurchaseResult(true, nil, units, failedUnits, refund, unpackedUnits)
        return shown
    end
    equal(reply(3, 0, 0, 0):find("ads_parts_delivered_packaged ", 1, true) ~= nil, true, "all packed")
    equal(reply(3, nil, nil, nil):find("ads_parts_delivered_packaged ", 1, true) ~= nil, true, "no counts: packed")
    local loose = reply(3, 0, 50, 3)
    equal(loose:find("ads_parts_delivered_packaged_loose", 1, true) ~= nil, true, "all unpacked")
    equal(loose:find("$50", 1, true) ~= nil, true, "names the refund")
    local partial = reply(30, 0, 50, 6)
    equal(partial:find("ads_parts_delivered_packaged_partial 30|24|6|$50", 1, true) ~= nil, true,
        "partly unpacked names packed, unpacked and refund")
    local failed = reply(30, 6, 5450, 0)
    equal(failed:find("ads_parts_delivered_packaged_failed 6|30|$5450", 1, true) ~= nil, true,
        "failed parts name the refund")
    -- A full shop refuses a packaged pickup with its own wording.
    dialog.pendingDelivery = {kind = 1, packaged = true}
    ADS_PartsDialog.onPurchaseResult(false, ADS_PartsShop.ERRORS.STORE_NO_SPACE, 0)
    equal(shown, "ads_parts_error_storeNoSpacePackaged packaged", "packaged pickup names its own no-space text")
    dialog.pendingDelivery = {kind = ADS_PartsShop.DELIVERY.STORE}
    ADS_PartsDialog.onPurchaseResult(false, ADS_PartsShop.ERRORS.STORE_NO_SPACE, 0)
    equal(shown, "ads_parts_error_storeNoSpace plain", "plain pickup keeps id577's text")
    print("ADS_PartsDialog: packaged result message passed")
end

-- Layout: the catalog keeps five rows; the options and order blocks only
-- with a part in the order, the order block grows up to five rows; the
-- summary takes a delivery fee row; the window follows its content.
;(function()
    GuiUtils = {getNormalizedScreenValues = function(text)
        local a, b = text:match("(-?%d+)px (-?%d+)px")
        return {tonumber(a), tonumber(b)}
    end}
    local function element()
        local e = {visible = true, size = {900, 745}}
        function e:setPosition(x, y) self.x, self.y = x, y end
        function e:setSize(w, h) self.w, self.h = w, h; self.size = {w, h} end
        function e:setVisible(v) self.visible = v end
        return e
    end
    local d = setmetatable({deliveryOptions = {{kind = 1}, {kind = 2}}, deliveryIndex = 1, order = {}, catalog = {1, 2, 3, 4, 5}},
        {__index = ADS_PartsDialog})
    for _, name in ipairs({"optionsSection", "orderSection", "orderSurface", "orderTitle", "orderDivider",
        "orderList", "orderSliderBox", "orderSlider", "catalogSection", "catalogSliderBox",
        "summarySurface", "totalRow", "unitsRow", "deliveryFeeRow", "packagingFeeRow",
        "headerIcon", "titleText", "vehicleNameText", "dialogElement"}) do
        d[name] = element()
    end
    d.orderLines = {}
    d:layoutSections()
    equal(d.optionsSection.visible, false, "no options without an order")
    equal(d.orderSection.visible, false, "no order block without an order")
    equal(d.catalogSliderBox.visible, false, "no catalog scrollbar for five or fewer parts")
    equal(d.catalogSection.y, 102, "catalog right above the summary")
    equal(d.dialogElement.h, 102 + 272 + 13 + 54 + 110, "window as high as its content")
    d.catalog = {1, 2, 3, 4, 5, 6}
    d.orderLines = {1, 2, 3}
    d:layoutSections()
    equal(d.catalogSliderBox.visible, true, "catalog scrollbar shown above five parts")
    equal(d.orderSection.visible, true, "order block shown")
    equal(d.orderList.h, 3 * 40 + 2 * 4, "order list fits three lines")
    equal(d.orderSliderBox.visible, false, "no order scrollbar for five or fewer lines")
    equal(d.catalogSection.y, d.orderSection.y + d.orderSection.h + 10, "catalog above the order")
    equal(d.deliveryFeeRow.visible, false, "no fee row for pickup")
    d.deliveryIndex = 2
    d.orderLines = {1, 2, 3, 4, 5, 6, 7}
    d:layoutSections()
    equal(d.deliveryFeeRow.visible, true, "fee row with a delivery")
    equal(d.summarySurface.h, 3 * 31 + 8, "summary grows by the fee row")
    equal(d.orderList.h, 5 * 40 + 4 * 4, "at most five rows, then it scrolls")
    equal(d.orderSliderBox.visible, true, "order scrollbar shown above five lines")
    equal(d.orderSliderBox.h, d.orderList.h - 8, "order scrollbar stays within list bounds")
    equal(d.headerIcon.y, d.catalogSection.y + 272 + 13, "header above the catalog")
    d.packaged = true
    d:layoutSections()
    equal(d.packagingFeeRow.visible, true, "packing shown with courier")
    equal(d.summarySurface.h, 4 * 31 + 8, "four summary rows")
    d.deliveryIndex = 1
    d:layoutSections()
    equal(d.deliveryFeeRow.visible, false, "packing does not charge delivery")
    equal(d.packagingFeeRow.visible, true, "packing retained for pickup")
    print("ADS_PartsDialog: dynamic layout passed")
end)()

-- The repair wheel builds a vehicle-specific draft. The normal order can
-- edit it, and a purchase result may arrive after the player closes it.
;(function()
    local otherVehicle = {spec_AdvancedDamageSystem = {}}
    local confirmed, requests = true, 0
    local messages = 0
    g_i18n = {
        getText = function(_, key)
            if key == "ads_parts_confirm" then return "Buy %d parts for %s" end
            if key == "ads_parts_delivered" then return "Delivered %d" end
            return key
        end,
        formatMoney = function(_, value) return "$" .. tostring(value) end
    }
    ADS_PartsDialog.superClass = function() return {onClose = function() end} end
    dialog.close = ADS_PartsDialog.onClose
    dialog.updateSummary = function() end
    YesNoDialog = {show = function(callback, target) callback(target, confirmed) end}
    InfoDialog = {show = function() messages = messages + 1 end}
    ADS_PartsShop.quoteOrder = function() return 250, nil, 4 end
    ADS_PartsPurchaseEvent = {send = function(target, items, total)
        equal(target, vehicle, "checkout uses the repair vehicle")
        equal(total, 250, "checkout uses the usual quote")
        equal(items[1].tier, "AFTERMARKET", "checkout retains quality")
        equal(items[1].count, 3, "checkout retains edited quantity")
        equal(items[2].tier, "PREMIUM", "checkout retains second component")
        requests = requests + 1
    end}

    local options = ADS_PartsDialog.getRepairPurchaseOptions(vehicle, "radiator")
    equal(#options, 3, "repair wheel exposes the sold qualities")
    equal(options[1].tier, "AFTERMARKET", "repair wheel follows shop order")
    equal(options[1].price, 80, "repair wheel uses shop price")
    equal(#ADS_PartsDialog.getRepairPurchaseOptions(vehicle, "unknown"), 0, "unlisted parts have no qualities")
    assert(not ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "USED"))
    local added, _, changed = ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "OEM")
    assert(added and changed == false, "adding a new line reports an addition")
    assert(ADS_PartsDialog.addToRepairCart(vehicle, "oilFilter", "PREMIUM"))
    added, _, changed = ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "OEM")
    assert(added and changed == false, "adding a unit of the same tier reports an addition")
    added, _, changed = ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "AFTERMARKET")
    assert(added and changed == true, "changing the tier reports the change")
    equal(requests, 0, "radial selection never charges the farm")

    assert(ADS_PartsDialog.showRepairCart(otherVehicle))
    equal(dialog:getOrderUnits(), 0, "draft belongs to the repair vehicle")
    dialog:close()
    assert(ADS_PartsDialog.showRepairCart(vehicle))
    equal(dialog:getOrderUnits(), 3, "reselecting the same tier adds one, changing tier retains quantity")
    equal(dialog.order.radiator.tier, "AFTERMARKET", "cart prefills the chosen tier")
    equal(dialog.order.oilFilter.tier, "PREMIUM", "cart prefills the second component")
    dialog:onClickCount(3, {adsPartId = "radiator"})
    dialog:close()
    ADS_PartsDialog.show(vehicle)
    equal(dialog.order.radiator.count, 3, "quantity edit survives closing and reopening")
    confirmed = false
    dialog:onClickBuy()
    equal(requests, 0, "declining confirmation keeps the draft")
    confirmed = true
    dialog:onClickBuy()
    equal(requests, 1, "confirmation sends one request")
    ADS_PartsDialog.onPurchaseResult(false, "insufficientFunds", 0)
    equal(dialog.order.radiator.count, 3, "failed purchase retains the draft")
    dialog:onClickBuy()
    dialog:close()
    assert(not ADS_PartsDialog.showRepairCart(vehicle), "a pending order cannot be reopened and sent again")
    assert(not ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "OEM"), "sent cart cannot be edited")
    ADS_PartsDialog.onPurchaseResult(true, nil, 4)
    assert(ADS_PartsDialog.showRepairCart(vehicle))
    equal(dialog:getOrderUnits(), 0, "success clears the draft even while the dialog is closed")
    dialog:close()
    equal(requests, 2, "retry sends one additional request")
    equal(messages, 2, "purchase results retain the shop messages")

    for _ = 1, 5 do assert(ADS_PartsDialog.addToRepairCart(vehicle, "radiator", "OEM")) end
    assert(not ADS_PartsDialog.addToRepairCart(vehicle, "oilFilter", "PREMIUM"), "draft respects shop limit")
    ADS_PartsDialog.show(vehicle, {{componentId = "oilFilter", tier = "OEM", count = 1}})
    equal(dialog:getOrderUnits(), 1, "explicit workshop request opens its own order")
    equal(dialog.order.oilFilter.count, 1, "workshop request is prefilled")
    dialog:close()
    ADS_PartsDialog.show(vehicle)
    equal(dialog.order.radiator.count, 5, "normal parts menu opens the same repair draft")
    dialog:onClickClear()
    dialog:close()
    assert(ADS_PartsDialog.showRepairCart(vehicle))
    equal(dialog:getOrderUnits(), 0, "clearing the shop order clears the repair draft")
    dialog:close()
    print("ADS_PartsDialog: repair cart isolation, edits, cap and purchase results passed")
end)()

-- Purchase confirmation text follows the selected delivery destination.
;(function()
    local shownText = nil
    YesNoDialog = {show = function(_, _, text) shownText = text end}
    g_i18n = {
        getText = function(_, key)
            local map = {
                ads_parts_title = "Spare parts",
                ads_parts_confirm = "Shop %d %s",
                ads_parts_confirm_vehicle = "Vehicle %d %s",
                ads_parts_confirm_workshop = "Workshop %d %s %s"
            }
            return map[key] or key
        end,
        formatMoney = function(_, value) return "$" .. tostring(value) end
    }
    ADS_PartsShop.quoteOrder = function() return 100, nil, 1 end
    local d = setmetatable({
        vehicle = vehicle,
        catalog = catalog,
        order = {radiator = {tier = "OEM", count = 1}},
        deliveryOptions = {
            {kind = ADS_PartsShop.DELIVERY.STORE},
            {kind = ADS_PartsShop.DELIVERY.VEHICLE},
            {kind = ADS_PartsShop.DELIVERY.WORKSHOP, name = "Main Yard"}
        },
        deliveryIndex = 1,
        requestPending = false
    }, {__index = ADS_PartsDialog})
    d:onClickBuy()
    equal(shownText, "Shop 1 $100", "store confirmation names shop")
    d.deliveryIndex = 2
    d:onClickBuy()
    equal(shownText, "Vehicle 1 $100", "vehicle confirmation names vehicle")
    d.deliveryIndex = 3
    d:onClickBuy()
    equal(shownText, "Workshop 1 $100 Main Yard", "workshop confirmation names workshop")
    d.packaged = true
    d:onClickBuy()
    equal(shownText, "Workshop 1 $110 Main Yard\nads_parts_packaging +$10", "packing included in total")
    print("ADS_PartsDialog: delivery-specific confirmation text passed")
end)()

-- Changing packaging clears the warning and restores purchase without
-- losing the quantity, including when switching back to loose delivery.
do
    local function field()
        return {setText = function(self, text) self.text = text end, setTextColor = function() end,
            setDisabled = function(self, disabled) self.disabled = disabled end}
    end
    g_i18n.getText = function(_, key) return key .. " %d" end
    local d = setmetatable({catalog = catalog, order = {radiator = {count = 7}}, deliveryOptions = {{kind = 2}, {kind = 1}},
        deliveryIndex = 1, unitsText = field(), deliveryHintText = field(), totalText = field(),
        buyButton = field(), requestPending = false, layoutSections = function() end,
        getOrderTotal = function() return 100 end}, {__index = ADS_PartsDialog})
    equal(d:isOverDeliveryLimit(6), false, "six loose parts allowed")
    d:onClickPackaging(1)
    equal(d.deliveryHintText.text, "ads_parts_delivery_limit 6", "warning names loose limit")
    equal(d.buyButton.disabled, true, "loose courier blocked")
    d:onClickPackaging(2)
    equal(d.deliveryHintText.text, "", "packing removes warning")
    equal(d.buyButton.disabled, false, "packing restores purchase")
    d:onClickPackaging(1)
    equal(d:getOrderUnits(), 7, "quantity preserved")
    equal(d.buyButton.disabled, true, "limit reapplied")
    d:onClickDelivery(2)
    equal(d.deliveryHintText.text, "", "pickup has no six-part warning")
end

-- Engines and other parts are ordered apart, and an engine order cannot be
-- packed.
;(function()
    local oldCatalog, oldGetText = catalog, g_i18n.getText
    g_i18n.getText = function(_, key) return key .. (key == "ads_parts_engine_limit" and " %d" or "") end
    catalog = {{componentId = "radiator", prices = {OEM = 100}},
        {componentId = "engineSwap:1", engine = {}, isInstalled = true, name = "Engine 1", prices = {OEM = 900}},
        {componentId = "engineSwap:2", engine = {}, name = "Engine 2", prices = {OEM = 950}},
        {componentId = "powertrainSwap:1", engine = {hasTransmission = true}, isInstalled = true, name = "Engine 1", prices = {OEM = 1200}},
        {componentId = "powertrainSwap:2", engine = {hasTransmission = true}, name = "Engine 2", prices = {OEM = 1300}}}
    local shown
    InfoDialog = {show = function(text) shown = text end}
    local function field()
        return {setText = function(self, text) self.text = text end, setTextColor = function() end,
            setVisible = function(self, visible) self.visible = visible end,
            setState = function(self, state) self.state = state end,
            setDisabled = function(self, disabled) self.disabled = disabled end}
    end
    local d = setmetatable({catalog = catalog, order = {}, selectedTier = {}, deliveryOptions = {{kind = 2}},
        deliveryIndex = 1, packaged = true, packagingOption = field(), deliveryHintText = field()},
        {__index = ADS_PartsDialog})
    d.refresh = d.updatePackagingOption
    local function hint()
        d:updateDeliveryHint(false)
        return d.deliveryHintText.text
    end
    d:prefillOrder({{componentId = "radiator", tier = "OEM", count = 1},
        {componentId = "engineSwap:1", tier = "OEM", count = 1}})
    equal(d.order.radiator ~= nil, true, "first kind stays")
    equal(d.order["engineSwap:1"], nil, "an engine does not join parts")
    d:updatePackagingOption()
    equal(d.packagingOption.disabled, false, "parts may be packed")
    equal(d:getDelivery().packaged, true, "and are")
    equal(hint(), "ads_parts_error_engineSeparate", "the hint explains the rows that are off")

    d.order = {["engineSwap:2"] = {tier = "OEM", count = 1}}
    d:updatePackagingOption()
    equal(d.packagingOption.disabled, true, "no packing for an engine order")
    equal(d.packagingOption.state, 1, "the switch reads No")
    equal(d:getDelivery().packaged, false, "the order goes unpacked")
    d:prefillOrder({{componentId = "radiator", tier = "OEM", count = 1},
        {componentId = "engineSwap:1", tier = "OEM", count = 1}})
    equal(d.order.radiator, nil, "parts do not join an engine")
    equal(d.order["engineSwap:1"] ~= nil, true, "another engine does")
    d:updateDeliveryHint(true, 6)
    equal(d.deliveryHintText.text, "ads_parts_engine_limit 6", "the limit text offers no packing")

    d.order = {}
    d:updatePackagingOption()
    equal(d.packagingOption.disabled, false, "the switch is free again")
    equal(d.packagingOption.state, 2, "with the earlier choice")
    equal(hint(), "", "no hint without an order")

    -- The repair cart keeps the same rule.
    local tractor = {spec_AdvancedDamageSystem = {}}
    equal(ADS_PartsDialog.addToRepairCart(tractor, "radiator", "OEM"), true, "part in the cart")
    local added, message = ADS_PartsDialog.addToRepairCart(tractor, "engineSwap:1", "OEM")
    equal(added, false, "no engine beside it")
    equal(message, "ads_parts_error_engineSeparate", "with the reason")

    -- Catalog rows: Add is off for the other kind and free again on reuse of
    -- the cell; the fitted engine carries the Installed chip, an engine with
    -- its transmission says so before it.
    local oldUtils, oldParts, badge = ADS_Utils, AdvancedDamageSystem, nil
    local badgeTexts
    ADS_Utils = {CONSUMABLE_SIZE_BADGES = {}, getTierBadge = function() return {text = "OEM"} end, centerBadges = function() end,
        applyNameBadges = function(_, badges)
            badge = badges[1].badge
            badgeTexts = (badge ~= nil and badge.text or "-") .. "," .. (badges[2].badge ~= nil and badges[2].badge.text or "-")
        end}
    AdvancedDamageSystem = {PART_TYPES = {OEM = "oem"}}
    local cellElements = {}
    local cell = {getAttribute = function(_, name)
        if name == "rowSurface" or name == "partIcon" then return nil end
        cellElements[name] = cellElements[name] or field()
        local e = cellElements[name]
        e.setTexts, e.getDescendantByName, e.setImageFilename = function() end, function() end, function() end
        return e
    end}
    d.order = {radiator = {tier = "OEM", count = 1}}
    d:populateCatalogCell(catalog[2], cell)
    equal(cellElements.addButton.disabled, true, "Add is off for an engine beside parts")
    equal(badge.text, "Installed", "the fitted engine is marked")
    d:onClickAdd({adsPartId = "engineSwap:1"})
    equal(d.order["engineSwap:1"], nil, "a click adds nothing")
    equal(shown, "ads_parts_error_engineSeparate", "but tells why")
    d.order = {}
    d:populateCatalogCell(catalog[3], cell)
    equal(cellElements.addButton.disabled, false, "a reused row is free again")
    equal(badge, nil, "and drops the mark")
    d:populateCatalogCell(catalog[4], cell)
    equal(badgeTexts, "+ Transmission,Installed", "the fitted engine and transmission")
    d:populateCatalogCell(catalog[5], cell)
    equal(badgeTexts, "+ Transmission,-", "another one")
    d.order = {["powertrainSwap:1"] = {tier = "OEM", count = 1}, ["engineSwap:1"] = {tier = "OEM", count = 1}}
    d:populateOrderCell(catalog[4], cell)
    equal(badgeTexts, "+ Transmission,OEM", "in the order the quality takes the second place")
    d:populateOrderCell(catalog[2], cell)
    equal(badgeTexts, "Installed,OEM", "an engine alone shows both")
    catalog, g_i18n.getText, ADS_Utils, AdvancedDamageSystem = oldCatalog, oldGetText, oldUtils, oldParts
    print("ADS_PartsDialog: separate engine orders passed")
end)()

-- The name gives way to the chips behind it, on the real badge layout. One
-- pixel is 0.001 of the screen here and a character is 5 pixels wide.
;(function()
    local oldUtils, oldGuiUtils = ADS_Utils, GuiUtils
    GuiUtils = {getNormalizedScreenValues = function(text)
        local x, y = text:match("([%d%.%-]+)px ([%d%.%-]+)px")
        return {x * 0.001, y * 0.001}
    end}
    dofile("scripts/ADS_Utils.lua")
    local function element()
        return {position = {0, 0}, size = {0, 0}, setText = function(self, text) self.text = text end,
            getTextWidth = function(self) return #self.text * 0.005 end,
            setPosition = function(self, x, y) self.position = {x, y} end,
            setSize = function(self, x, y) self.size = {x or self.size[1], y or self.size[2]} end,
            setVisible = function(self, visible) self.visible = visible end}
    end
    local function pixels(value) return math.floor(value * 1000 + 0.5) end
    local name, first, second = element(), {element = element(), textElement = element()}, {element = element(), textElement = element()}
    local layout = {NAME_X = 52, NAME_WIDTH = 270, MAX_RIGHT = 330, HEIGHT = 12, PADDING = 4, GAP = 6, MIN_WIDTH = 18}
    name.size = {0.27, 0.04}
    name:setText(string.rep("n", 60))
    first.badge, second.badge = {text = string.rep("a", 14), color = {0, 0, 0, 1}}, {text = string.rep("b", 9), color = {0, 0, 0, 1}}
    ADS_Utils.applyNameBadges(name, {first, second}, layout)
    equal(pixels(second.element.position[1] + second.element.size[1]), 330, "the chips end at the column")
    equal(pixels(first.element.position[1]), 193, "one behind the other")
    equal(pixels(name.size[1]), 135, "and a long name ends before them")
    equal(pixels(name.size[2]), 40, "with its height")
    name:setText("short")
    ADS_Utils.applyNameBadges(name, {first, second}, layout)
    equal(pixels(first.element.position[1]), 83, "chips follow a short name")
    first.badge, second.badge = nil, nil
    ADS_Utils.applyNameBadges(name, {first, second}, layout)
    equal(pixels(name.size[1]), 270, "a reused row without chips has the whole width")
    name.size, layout.NAME_WIDTH, first.badge = {0.3, 0.04}, nil, {text = "M", color = {0, 0, 0, 1}}
    ADS_Utils.applyNameBadges(name, {first, second}, layout)
    equal(pixels(name.size[1]), 300, "other dialogs keep their names as they are")
    ADS_Utils, GuiUtils = oldUtils, oldGuiUtils
    print("ADS_PartsDialog: chips behind the name passed")
end)()

-- The original one-byte delivery field carries both choices. Only a
-- workshop destination is followed by a placeable reference.
;(function()
    Class = function(class) return {__index = class} end
    Event = {new = function(mt) return setmetatable({}, mt) end}
    InitEventClass = function() end
    local function write(stream, value) table.insert(stream, value) end
    local function read(stream) return table.remove(stream, 1) end
    streamWriteBool, streamWriteString, streamWriteUInt8, streamWriteUInt16, streamWriteFloat32 =
        write, write, write, write, write
    streamReadBool, streamReadString, streamReadUInt8, streamReadUInt16, streamReadFloat32 =
        read, read, read, read, read
    NetworkUtil = {writeNodeObject = write, readNodeObject = read}
    dofile("scripts/events/ADS_PartsPurchaseEvent.lua")
    local workshop = {}
    for kind = 1, 3 do
        for _, packed in ipairs({false, true}) do
            local dest = {kind = kind, packaged = packed, placeable = kind == 3 and workshop or nil}
            local request = ADS_PartsPurchaseEvent.new(vehicle, {{componentId = "radiator", count = 1}}, 110, nil, dest)
            local stream = {}
            request:writeStream(stream)
            equal(stream[9], kind + (packed and 3 or 0), "delivery byte")
            local received = ADS_PartsPurchaseEvent.emptyNew()
            received.run = function() end
            received:readStream(stream)
            equal(received.deliveryKind, kind, "destination round trip")
            equal(received.packaged, packed, "packing round trip")
            equal(received.deliveryPlaceable, dest.placeable, "workshop round trip")
            equal(#stream, 0, "complete stream consumed")
        end
    end
end)()
