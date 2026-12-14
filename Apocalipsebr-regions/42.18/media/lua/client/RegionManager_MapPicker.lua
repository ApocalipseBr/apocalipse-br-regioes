-- ============================================================================
-- File: media/lua/client/RegionManager_MapPicker.lua
-- Region browser and admin editor sharing one embedded world map
-- ============================================================================
if not isClient() then
    return
end

require "RegionManager_Config"
require "ISUI/Maps/ISWorldMap"
require "ISUI/ISPanel"
require "ISUI/ISContextMenu"
require "ISUI/ISButton"
require "ISUI/ISLabel"
require "ISUI/ISTextEntryBox"
require "ISUI/ISComboBox"
require "ISUI/ISScrollBar"
require "ISUI/ISScrollingListBox"

RegionManager.MapPicker = RegionManager.MapPicker or {}

local FONT_HGT_SMALL = getTextManager():getFontHeight(UIFont.Small)
local FONT_HGT_MEDIUM = getTextManager():getFontHeight(UIFont.Medium)

local function T(key)
    return getText("UI_RMMP_" .. key)
end

local function toInt(value)
    value = tonumber(value)
    if value == nil then
        return nil
    end
    return math.floor(value)
end

local population = RegionManager.Config.Population
local populationFields = {
    {key="zombiePopulationTarget", label="PopulationTarget", min=0, max=population.MaxTarget, integer=true},
    {key="zombiePopulationBudget", label="PopulationBudget", min=0, max=population.MaxLifetimeBudget, integer=true},
    {key="zombiePopulationInterval", label="PopulationInterval", min=1, max=86400}
}

-- ============================================================================
-- Main Map Picker Panel
-- ============================================================================
ISRegionMapPicker = ISPanel:derive("ISRegionMapPicker")

ISRegionMapFormPanel = ISPanel:derive("ISRegionMapFormPanel")

function ISRegionMapFormPanel:prerender()
    ISPanel.prerender(self)
    -- Hard clip all child widgets to this panel's viewport while scrolling.
    self:setStencilRect(0, 0, self.width, self.height)
end

function ISRegionMapFormPanel:render()
    ISPanel.render(self)
    self:clearStencilRect()
end

local ISRegionDetailsPanel = ISRegionMapFormPanel:derive("ISRegionDetailsPanel")
local DETAILS_PAD = 8
local DETAILS_LINE_HEIGHT = FONT_HGT_SMALL + 2
local propertyLabels = {
    announceEntry = "FlagAnnounceEntry",
    announceExit = "FlagAnnounceExit",
    message = "LblMessage",
    sprinterChance = "LblSprinter",
    shamblerChance = "LblShambler",
    toughnessChance = "LblTough",
    resistantChance = "LblResistant",
    navigationChance = "LblDoorOpening",
    hawkVisionChance = "LblHawkVision",
    normalVisionChance = "LblNormalVision",
    poorVisionChance = "LblPoorVision",
    badVisionChance = "LblBadVision",
    randomVisionChance = "LblRandomVision",
    pinpointHearingChance = "LblPinpointHearing",
    goodHearingChance = "LblGoodHearing",
    normalHearingChance = "LblNormalHearing",
    poorHearingChance = "LblPoorHearing",
    badHearingChance = "LblBadHearing",
    randomHearingChance = "LblRandomHearing",
    zombieRespawn = "PopulationRespawn"
}
for _, field in ipairs(populationFields) do
    propertyLabels[field.key] = field.label
end

local function appendWrapped(lines, text, width)
    local manager = getTextManager()
    for paragraph in (text .. "\n"):gmatch("([^\n]*)\n") do
        local line = ""
        for word in paragraph:gmatch("%S+") do
            local candidate = line == "" and word or line .. " " .. word
            if manager:MeasureStringX(UIFont.Small, candidate) <= width then
                line = candidate
            else
                if line ~= "" then lines[#lines + 1] = line end
                line = ""
                if manager:MeasureStringX(UIFont.Small, word) <= width then
                    line = word
                else
                    -- Split an overlong word using the same font metrics as the text renderer.
                    for character in word:gmatch(".") do
                        candidate = line .. character
                        if line ~= "" and manager:MeasureStringX(UIFont.Small, candidate) > width then
                            lines[#lines + 1] = line
                            candidate = character
                        end
                        line = candidate
                    end
                end
            end
        end
        lines[#lines + 1] = line
    end
end

function ISRegionDetailsPanel:setRegion(region)
    local regionId = region and region.id
    local lines = {}
    local width = self.width - DETAILS_PAD * 2 - self.vscroll:getWidth()
    local function add(text)
        appendWrapped(lines, text, width)
    end
    local function addProperty(label, value)
        if type(value) == "boolean" then value = getText(value and "UI_Yes" or "UI_No") end
        add(label .. ": " .. tostring(value))
    end

    add(region and (region.name or regionId) or T("DetailsTitle"))
    self.titleLineCount = #lines
    if region then
        local pvpMode = "DetailsNeutral"
        if region.pvpEnabled == false then
            pvpMode = "PVPSafe"
        elseif region.pvpEnabled then
            pvpMode = region.forcedPvP == false and "ForcedPVPNo" or "ForcedPVPYes"
        end
        addProperty(T("LblPVPMode"), T(pvpMode))
        if #region.categories > 0 then
            addProperty(T("DetailsCategories"), table.concat(region.categories, ", "))
        end

        local properties = region.properties
        local keys = {}
        for key, value in pairs(properties) do
            local kind = type(value)
            if type(key) == "string" and key ~= "name" and key ~= "pvpEnabled" and key ~= "forcedPvP"
                and (kind == "boolean" or kind == "number" or (kind == "string" and value:match("%S"))) then
                keys[#keys + 1] = key
            end
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local label = propertyLabels[key]
            if label then
                label = T(label)
            else
                label = key:gsub("(%l)(%u)", "%1 %2"):gsub("_", " "):gsub("^%l", string.upper)
            end
            addProperty(label, properties[key])
        end
    else
        add(T("DetailsSelectRegion"))
    end

    self.lines = lines
    self:setScrollHeight(DETAILS_PAD * 2 + #lines * DETAILS_LINE_HEIGHT)
    if self.regionId ~= regionId then self:setYScroll(0) end
    self.regionId = regionId
    self:updateScrollbars()
end

function ISRegionDetailsPanel:render()
    local scrollY = -self:getYScroll()
    for i, line in ipairs(self.lines) do
        local y = DETAILS_PAD + (i - 1) * DETAILS_LINE_HEIGHT
        if y + DETAILS_LINE_HEIGHT > scrollY and y < scrollY + self.height then
            local title = i <= self.titleLineCount
            self:drawText(line, DETAILS_PAD, y, 1, title and 0.85 or 1, title and 0.35 or 1, 1, UIFont.Small)
        end
    end
    ISRegionMapFormPanel.render(self)
end

-- Selection states
local STATE_PICK_FIRST = 0
local STATE_READY = 2

-- Embedded map, using the PvP Territory editor's input and map styling flow.
ISRegionMapWidget = ISPanel:derive("ISRegionMapWidget")

function ISRegionMapWidget:new(x, y, width, height, picker)
    local o = ISPanel:new(x, y, width, height)
    setmetatable(o, self)
    self.__index = self
    o.picker = picker
    return o
end

function ISRegionMapWidget:instantiate()
    self.javaObject = UIWorldMap.new(self)
    self.mapAPI = self.javaObject:getAPIv3()
    self.mapAPI:setMapItem(MapItem.getSingleton())
    self.javaObject:setX(self.x)
    self.javaObject:setY(self.y)
    self.javaObject:setWidth(self.width)
    self.javaObject:setHeight(self.height)
    self.javaObject:setDoStencil(true)
end

function ISRegionMapWidget:onMouseDown(x, y)
    if self.picker.drawingDrag and not self.picker.pending then
        self.picker.savedPoint1 = self.picker.point1
        self.picker.savedPoint2 = self.picker.point2
        self.picker.point1 = {x = toInt(self.mapAPI:uiToWorldX(x, y)), y = toInt(self.mapAPI:uiToWorldY(x, y))}
        self.picker.point2 = self.picker.point1
        self.drawing = true
        self.picker:updateSelection()
    else
        self.dragging = true
        self.dragStartX, self.dragStartY = x, y
        self.dragStartCX = self.mapAPI:getCenterWorldX()
        self.dragStartCY = self.mapAPI:getCenterWorldY()
        self.dragStartZoomF = self.mapAPI:getZoomF()
        self.dragStartWorldX = self.mapAPI:uiToWorldX(x, y)
        self.dragStartWorldY = self.mapAPI:uiToWorldY(x, y)
    end
    return true
end

function ISRegionMapWidget:onMouseMove(dx, dy)
    local x, y = self:getMouseX(), self:getMouseY()
    if self.drawing then
        -- Clamp outside drags to the map viewport.
        x, y = math.max(0, math.min(self.width, x)), math.max(0, math.min(self.height, y))
        self.picker.point2 = {x = toInt(self.mapAPI:uiToWorldX(x, y)), y = toInt(self.mapAPI:uiToWorldY(x, y))}
        self.picker:updateSelection()
    elseif self.dragging then
        if math.abs(x - self.dragStartX) > 4 or math.abs(y - self.dragStartY) > 4 then
            self.dragMoved = true
        end
        if self.dragMoved then
            local wx = self.mapAPI:uiToWorldX(x, y, self.dragStartZoomF, self.dragStartCX, self.dragStartCY)
            local wy = self.mapAPI:uiToWorldY(x, y, self.dragStartZoomF, self.dragStartCX, self.dragStartCY)
            self.mapAPI:centerOn(self.dragStartCX + self.dragStartWorldX - wx, self.dragStartCY + self.dragStartWorldY - wy)
        end
    end
    return true
end

function ISRegionMapWidget:onMouseMoveOutside(dx, dy)
    return self:onMouseMove(dx, dy)
end

function ISRegionMapWidget:onMouseUp(x, y)
    if self.drawing then
        self:onMouseMove(0, 0)
        self.drawing = false
        self.picker.drawingDrag = false
        self.picker.savedPoint1, self.picker.savedPoint2 = nil, nil
        self.picker:updateSelection()
    end
    self.dragging, self.dragMoved = false, false
    return true
end

function ISRegionMapWidget:onMouseUpOutside(x, y)
    return self:onMouseUp(x, y)
end

function ISRegionMapWidget:onMouseWheel(del)
    self.mapAPI:zoomAt(self:getMouseX(), self:getMouseY(), del)
    return true
end

function ISRegionMapWidget:onRightMouseDown(x, y)
    return true
end

function ISRegionMapWidget:onRightMouseUp(x, y)
    if self.picker.browsing or self.picker.pending then return true end
    if self.picker.drawingDrag then
        if self.drawing then
            self.picker.point1, self.picker.point2 = self.picker.savedPoint1, self.picker.savedPoint2
        end
        self.drawing, self.dragging, self.picker.drawingDrag = false, false, false
        self.picker.savedPoint1, self.picker.savedPoint2 = nil, nil
        self.picker:updateSelection()
        return true
    end
    local player = self.picker.player or getPlayer()
    if not player then return true end
    local point = {x = toInt(self.mapAPI:uiToWorldX(x, y)), y = toInt(self.mapAPI:uiToWorldY(x, y))}
    local context = ISContextMenu.get(player:getPlayerNum(), self:getAbsoluteX() + x, self:getAbsoluteY() + y)
    context:addOption(T("SetStart"), self.picker, function(picker)
        picker.point1 = point
        picker:updateSelection()
    end)
    context:addOption(T("SetEnd"), self.picker, function(picker)
        picker.point2 = point
        picker:updateSelection()
    end)
    return true
end

function ISRegionMapWidget:render()
    self:setStencilRect(0, 0, self.width, self.height)
    self.picker:renderMapOverlay()
    self:clearStencilRect()
end

function ISRegionMapPicker:initialise()
    ISPanel.initialise(self)
end

function ISRegionMapPicker:createChildren()
    ISPanel.createChildren(self)

    local pad = 10
    self.sidebarWidth = math.floor(self.width * 0.38)
    self.buttonHeight = math.max(25, FONT_HGT_SMALL + 6)
    self.buttonY = self.height - self.buttonHeight - pad
    self.mapX, self.mapY = self.sidebarWidth + pad * 2, pad + FONT_HGT_MEDIUM + pad
    self.mapW = self.width - self.sidebarWidth - pad * 3
    self.mapH = self.buttonY - self.mapY - FONT_HGT_SMALL * 2 - pad * 2

    self.titleLabel = ISLabel:new(pad, pad, FONT_HGT_MEDIUM, getText("UI_Regions_Panel"),
        1, 1, 1, 1, UIFont.Medium, true)
    self.titleLabel:initialise()
    self:addChild(self.titleLabel)

    self.mapWidget = ISRegionMapWidget:new(self.mapX, self.mapY, self.mapW, self.mapH, self)
    self.mapWidget:initialise()
    self.mapWidget:instantiate()
    self:addChild(self.mapWidget)
    self.worldMap = self.mapWidget.javaObject
    local api = self.mapWidget.mapAPI
    MapUtils.initDefaultMapData(self.mapWidget)
    api:setBoundsFromWorld()
    MapUtils.initDefaultStreetData(self.mapWidget)
    MapUtils.initDefaultStyleV3(self.mapWidget)
    api:getSymbolsAPIv2():initDefaultAnnotations()
    api:setBoolean("Isometric", false)
    api:setBoolean("HideUnvisited", false)
    api:setBoolean("ClampBaseZoomToPoint5", false)

    local statusY = self.mapY + self.mapH + 4
    self.statusLabel = ISLabel:new(self.mapX, statusY, FONT_HGT_SMALL, "", 1, 1, 0.5, 1, UIFont.Small, true)
    self.statusLabel:initialise()
    self:addChild(self.statusLabel)
    self.coordLabel = ISLabel:new(self.mapX, statusY + FONT_HGT_SMALL + 2, FONT_HGT_SMALL, T("CoordNone"),
        0.7, 0.7, 0.7, 1, UIFont.Small, true)
    self.coordLabel:initialise()
    self:addChild(self.coordLabel)

    local sidebarHeight = self.buttonY - self.mapY - pad * 2
    local listHeight = math.floor(sidebarHeight * 0.6)
    self.regionList = ISScrollingListBox:new(pad, self.mapY, self.sidebarWidth, listHeight)
    self.regionList:initialise()
    self.regionList:instantiate()
    self.regionList.drawBorder = true
    self.regionList:setOnMouseDownFunction(self, ISRegionMapPicker.onSelectRegion)
    self:addChild(self.regionList)

    self.regionDetails = ISRegionDetailsPanel:new(pad, self.mapY + listHeight + pad, self.sidebarWidth,
        sidebarHeight - listHeight)
    self.regionDetails:initialise()
    self.regionDetails:instantiate()
    self.regionDetails:addScrollBars(false)
    self:addChild(self.regionDetails)

    self.closeBtn = self:addAction(self.width - 130, 120, getText("UI_Region_Manager_Close"), self.close)
    if self.player:getAccessLevel() == "admin" then
        local width = math.floor((self.sidebarWidth - pad) / 2)
        self.newBtn = self:addAction(pad, width, getText("UI_Region_Manager_New_Region"), function(panel) panel:beginEdit() end)
        self.editBtn = self:addAction(pad * 2 + width, width, getText("UI_Region_Manager_Edit_Region"), function(panel)
            local item = panel.regionList.items[panel.regionList.selected]
            if item then panel:beginEdit(item.item) end
        end)
    end
    self:showBrowser()
    self:resetMapViewToFit()
    api:setZoom(17)
    api:centerOn(self.player:getX(), self.player:getY())
end

function ISRegionMapPicker:addAction(x, width, title, callback)
    local button = ISButton:new(x, self.buttonY, width, self.buttonHeight, title, self, callback)
    button:initialise()
    button:instantiate()
    self:addChild(button)
    return button
end

function ISRegionMapPicker:populateList()
    self.regionList:clear()
    local zones = RegionManager.Client and RegionManager.Client.zoneData or {}
    local regions = {}
    for _, zone in ipairs(zones) do
        local b = zone.bounds
        if b and not zone.isAutoGenerated then
            regions[#regions+1] = {id=zone.id, name=zone.name, x1=b.minX, y1=b.minY, x2=b.maxX, y2=b.maxY,
                z=zone.z or 0, enabled=zone.enabled ~= false, categories=zone.categories or {},
                customProperties=zone.customProperties or {}, properties=zone.properties or zone.customProperties or {},
                pvpEnabled=zone.pvpEnabled, forcedPvP=zone.forcedPvP}
        end
    end
    table.sort(regions, function(a,b)
        local nameA, nameB = a.name or a.id, b.name or b.id
        if nameA == nameB then return a.id < b.id end
        return nameA < nameB
    end)
    self.regionList.selected = 0
    for _, region in ipairs(regions) do
        self.regionList:addItem(region.name or region.id, region)
        if region.id == self.selectedRegionId then self.regionList.selected = #self.regionList.items end
    end
    local selected = self.regionList.items[self.regionList.selected]
    self.regionDetails:setRegion(selected and selected.item)
    if self.editBtn then self.editBtn:setEnable(self.regionList.selected > 0) end
end

function ISRegionMapPicker:onSelectRegion(region)
    self.selectedRegionId = region.id
    self.regionDetails:setRegion(region)
    self.mapWidget.mapAPI:centerOn((region.x1 + region.x2 + 1)/2, (region.y1 + region.y2 + 1)/2)
    if self.editBtn then self.editBtn:setEnable(true) end
end

function ISRegionMapPicker:setBrowserVisible(visible)
    self.browsing = visible
    self.regionList:setVisible(visible)
    self.regionDetails:setVisible(visible)
    self.closeBtn:setVisible(visible)
    if self.newBtn then self.newBtn:setVisible(visible) end
    if self.editBtn then self.editBtn:setVisible(visible) end
    self.statusLabel:setVisible(not visible)
    self.mapX = visible and self.sidebarWidth + 20 or 10
    self.mapWidget:setX(self.mapX)
    self.statusLabel:setX(self.mapX)
    self.coordLabel:setX(self.mapX)
end

function ISRegionMapPicker:showBrowser()
    for _, child in ipairs(self.editControls or {}) do self:removeChild(child) end
    self.editControls, self.formPanel = nil, nil
    self.point1, self.point2, self.savedPoint1, self.savedPoint2 = nil, nil, nil, nil
    self.editRegion, self.editOriginalId, self.isEditMode, self.drawingDrag = nil, nil, false, false
    self.mapWidget.drawing, self.mapWidget.dragging, self.mapWidget.dragMoved = false, false, false
    self.titleLabel:setName(getText("UI_Regions_Panel"))
    self.coordLabel:setName(T("CoordNone"))
    self:setBrowserVisible(true)
    self:populateList()
end

function ISRegionMapPicker:beginEdit(region)
    if not self.browsing or self.player:getAccessLevel() ~= "admin" then return end
    self.editRegion = region
    self.isEditMode = region ~= nil
    self.editOriginalId = region and region.id
    self:setBrowserVisible(false)
    self.titleLabel:setName(T(self.isEditMode and "EditTitle" or "Title"))
    self:createForm()
end

function ISRegionMapPicker:createForm()
    local pad = 10
    local btnY, formY, formW = self.buttonY, self.mapY, self.sidebarWidth
    local formH = btnY - formY - pad
    local fieldHgt = math.max(22, FONT_HGT_SMALL + 6)
    self.formPanel = ISRegionMapFormPanel:new(self.mapX + self.mapW + pad, formY, formW, formH)
    self.formPanel:initialise()
    self.formPanel:instantiate()
    self.formPanel.background = true
    self.formPanel.backgroundColor = {
        r = 0.06,
        g = 0.06,
        b = 0.06,
        a = 0.75
    }
    self.formPanel.borderColor = {
        r = 0.25,
        g = 0.25,
        b = 0.25,
        a = 1
    }
    self.formPanel:setScrollChildren(true)
    self.formPanel:addScrollBars(false)
    self.formPanel:setScrollHeight(formH)
    self:addChild(self.formPanel)

    local formPad = 8
    local rowY = formPad
    local entryW = self.formPanel.width - formPad * 2 - 18

    local function addSpacer(h)
        rowY = rowY + (h or 4)
    end

    local function addSection(title)
        local lbl = ISLabel:new(formPad, rowY, fieldHgt, title, 1, 0.85, 0.35, 1, UIFont.Small, true)
        lbl:initialise()
        self.formPanel:addChild(lbl)
        rowY = rowY + fieldHgt + 2
    end

    local function addLabel(text)
        local lbl = ISLabel:new(formPad, rowY, fieldHgt, text, 0.9, 0.9, 0.9, 1, UIFont.Small, true)
        lbl:initialise()
        self.formPanel:addChild(lbl)
        rowY = rowY + fieldHgt + 2
    end

    local function addTextEntry(defaultValue)
        local ent = ISTextEntryBox:new(defaultValue or "", formPad, rowY, entryW, fieldHgt)
        ent:initialise()
        ent:instantiate()
        self.formPanel:addChild(ent)
        rowY = rowY + fieldHgt + 6
        return ent
    end

    local function addNumericField(labelText)
        addLabel(labelText)
        return addTextEntry("0")
    end

    addSection(T("SecBasic"))
    addLabel(T("LblName"))
    self.nameEntry = addTextEntry("")

    addLabel(T("LblIDAuto"))
    self.idEntry = addTextEntry("")

    addSpacer(2)
    addSection(T("SecFlags"))
    addLabel(T("LblPVPMode"))
    self.pvpMode = ISComboBox:new(formPad, rowY, entryW, fieldHgt)
    self.pvpMode:initialise()
    self.pvpMode:instantiate()
    self.pvpMode:addOption(T("PVPInherit"))
    self.pvpMode:addOption(T("PVPSafe"))
    self.pvpMode:addOption(T("PVPEnabled"))
    self.formPanel:addChild(self.pvpMode)
    rowY = rowY + fieldHgt + 8
    addLabel(T("LblForcedPVP"))
    addLabel(T("ForcedPVPOnlyEnabled"))
    self.forcedPvpMode = ISComboBox:new(formPad, rowY, entryW, fieldHgt)
    self.forcedPvpMode:initialise()
    self.forcedPvpMode:instantiate()
    self.forcedPvpMode:addOption(T("ForcedPVPInherit"))
    self.forcedPvpMode:addOption(T("ForcedPVPYes"))
    self.forcedPvpMode:addOption(T("ForcedPVPNo"))
    self.forcedPvpMode.selected = 3 -- New regions opt out; editing below preserves nil.
    self.forcedPvpMode.tooltip = T("ForcedPVPHint")
    self.formPanel:addChild(self.forcedPvpMode)
    rowY = rowY + fieldHgt + 8
    addSection(T("SecPopulation"))
    self.populationEntries = {}
    for _, field in ipairs(populationFields) do
        addLabel(T(field.label))
        local entry = addTextEntry("")
        entry.tooltip = T(field.label .. "Hint")
        self.populationEntries[field.key] = entry
    end
    addLabel(T("PopulationRespawn"))
    self.populationRespawnMode = ISComboBox:new(formPad, rowY, entryW, fieldHgt)
    self.populationRespawnMode:initialise()
    self.populationRespawnMode:instantiate()
    self.populationRespawnMode:addOption(T("PopulationRespawnInherit"))
    self.populationRespawnMode:addOption(T("PopulationRespawnYes"))
    self.populationRespawnMode:addOption(T("PopulationRespawnNo"))
    self.populationRespawnMode.tooltip = T("PopulationRespawnHint")
    self.formPanel:addChild(self.populationRespawnMode)
    rowY = rowY + fieldHgt + 8
    self.chanceEntries = {}
    local function chance(key, label, optional)
        local entry = addNumericField(T(label))
        entry:setText(optional and "" or "0")
        entry.tooltip = T(optional and "TraitFieldHint" or "ChanceFieldHint")
        self.chanceEntries[key] = entry
        return entry
    end
    addSection(T("SecSpeed"))
    self.sprinterEntry = chance("sprinterChance", "LblSprinter")
    self.shamblerEntry = chance("shamblerChance", "LblShambler")
    addSection(T("SecToughness"))
    self.toughnessEntry = chance("toughnessChance", "LblTough")
    self.maxHitsEntry = addNumericField(T("LblMaxHits"))
    self.maxHitsEntry:setText("1")
    self.maxHitsEntry.tooltip = T("NoteMaxHitsOnlyTough") .. " " .. T("NoteMaxHitsDesc")

    addSection(T("SecCognition"))
    self.navigationEntry = chance("navigationChance", "LblDoorOpening", true)
    addSection(T("SecVision"))
    self.hawkVisionEntry = chance("hawkVisionChance", "LblHawkVision", true)
    self.normalVisionEntry = chance("normalVisionChance", "LblNormalVision", true)
    self.poorVisionEntry = chance("poorVisionChance", "LblPoorVision", true)
    self.badVisionEntry = chance("badVisionChance", "LblBadVision", true)
    self.randomVisionEntry = chance("randomVisionChance", "LblRandomVision", true)
    addSection(T("SecHearing"))
    self.pinpointHearingEntry = chance("pinpointHearingChance", "LblPinpointHearing", true)
    self.goodHearEntry = chance("goodHearingChance", "LblGoodHearing", true)
    self.normalHearingEntry = chance("normalHearingChance", "LblNormalHearing", true)
    self.poorHearingEntry = chance("poorHearingChance", "LblPoorHearing", true)
    self.badHearEntry = chance("badHearingChance", "LblBadHearing", true)
    self.randomHearingEntry = chance("randomHearingChance", "LblRandomHearing", true)
    addSection(T("SecBehaviorNotes"))
    local help = ISButton:new(formPad, rowY, entryW, fieldHgt, T("TraitHelp"), nil, nil)
    help.tooltip = T("TraitRules")
    help:initialise()
    self.formPanel:addChild(help)
    rowY = rowY + fieldHgt + 8

    addLabel(T("LblEntryMessage"))
    self.messageEntry = addTextEntry("")
    self.messageEntry.tooltip = T("EntryMessageHint")

    -- Allow the form to grow arbitrarily while remaining inside the window.
    self.formPanel:setScrollHeight(rowY + formPad)
    self.formPanel:updateScrollbars()

    local buttonWidth = math.min(120, math.floor((self.width - pad * 5) / 4))
    self.resetBtn = self:addAction(pad, buttonWidth, T("BtnDraw"), self.onReset)
    self.submitBtn = self:addAction(pad * 2 + buttonWidth, buttonWidth,
        T(self.isEditMode and "BtnSave" or "BtnSubmit"), self.onSubmit)
    self.cancelBtn = self:addAction(self.width - buttonWidth - pad, buttonWidth, T("BtnBack"), self.onCancel)
    self.editControls = {self.formPanel, self.resetBtn, self.submitBtn, self.cancelBtn}
    if self.isEditMode then
        self.deleteBtn = self:addAction(self.width - (buttonWidth + pad) * 2, buttonWidth, T("BtnDelete"), self.onDelete)
        self.editControls[#self.editControls+1] = self.deleteBtn
    else
        self.deleteBtn = nil
    end

    -- ========== Initialize state ==========
    self.selectionState = STATE_PICK_FIRST
    self.point1 = nil -- {x, y}
    self.point2 = nil -- {x, y}

    if self.isEditMode and self.editRegion then
        local r = self.editRegion
        self.nameEntry:setText(r.name or "")
        self.idEntry:setText(r.id or "")

        self.point1 = {
            x = r.x1 or 0,
            y = r.y1 or 0
        }
        self.point2 = {
            x = r.x2 or 0,
            y = r.y2 or 0
        }
        self.selectionState = STATE_READY
        self.statusLabel:setName(T("StatusReady"))
        self.statusLabel.r = 0.3
        self.statusLabel.g = 1
        self.statusLabel.b = 0.3

        local props = r.customProperties or {}
        self.pvpMode.selected = props.pvpEnabled == true and 3 or (props.pvpEnabled == false and 2 or 1)
        self.forcedPvpMode.selected = props.forcedPvP == true and 2 or (props.forcedPvP == false and 3 or 1)

        local function setNum(entry, value)
            if entry then
                entry:setText(value ~= nil and tostring(value) or "")
            end
        end

        for key, entry in pairs(self.chanceEntries) do setNum(entry, props[key]) end
        for key, entry in pairs(self.populationEntries) do setNum(entry, props[key]) end
        self.populationRespawnMode.selected = props.zombieRespawn == true and 2 or (props.zombieRespawn == false and 3 or 1)
        setNum(self.maxHitsEntry, props.maxHits)
        self.messageEntry:setText(props.message or "")
    end

    self.drawingDrag = not self.isEditMode
    self:updateSelection()
    if self.point1 and self.point2 then
        self:onSelectRegion(self.editRegion)
    end
end

function ISRegionMapPicker:resetMapViewToFit()
    local api = self.worldMap and self.worldMap:getAPIv1()
    if not api then
        return
    end

    -- resetView computes a zoom/center that fits current map bounds to widget size.
    local ok = pcall(function()
        api:resetView()
    end)
    if ok then
        return
    end

    -- Fallback if resetView is unavailable/fails in some builds.
    local okMinX, minX = pcall(function()
        return api:getMinXInSquares()
    end)
    local okMaxX, maxX = pcall(function()
        return api:getMaxXInSquares()
    end)
    local okMinY, minY = pcall(function()
        return api:getMinYInSquares()
    end)
    local okMaxY, maxY = pcall(function()
        return api:getMaxYInSquares()
    end)
    if okMinX and okMaxX and okMinY and okMaxY and minX and maxX and minY and maxY then
        local cx = (minX + maxX) / 2
        local cy = (minY + maxY) / 2
        pcall(function()
            api:centerOn(cx, cy)
        end)
    end
end

function ISRegionMapPicker:clipRectToMap(rx, ry, rw, rh)
    if rw <= 0 or rh <= 0 then
        return nil
    end

    local x1 = math.max(rx, self.mapX)
    local y1 = math.max(ry, self.mapY)
    local x2 = math.min(rx + rw, self.mapX + self.mapW)
    local y2 = math.min(ry + rh, self.mapY + self.mapH)

    local w = x2 - x1
    local h = y2 - y1
    if w <= 0 or h <= 0 then
        return nil
    end

    return x1, y1, w, h
end

function ISRegionMapPicker:drawMapClippedRect(rx, ry, rw, rh, a, r, g, b)
    local x, y, w, h = self:clipRectToMap(rx, ry, rw, rh)
    if x then
        self:drawRect(x, y, w, h, a, r, g, b)
    end
end

function ISRegionMapPicker:drawMapClippedRectBorder(rx, ry, rw, rh, a, r, g, b)
    local x, y, w, h = self:clipRectToMap(rx, ry, rw, rh)
    if x then
        self:drawRectBorder(x, y, w, h, a, r, g, b)
    end
end

-- ============================================================================
-- Rendering — map widget + selection overlay
-- ============================================================================
function ISRegionMapPicker:prerender()
    ISPanel.prerender(self)

    -- Draw the map background area
    self:drawRect(self.mapX, self.mapY, self.mapW, self.mapH, 1, 0.05, 0.05, 0.05)
end

function ISRegionMapPicker:renderMapOverlay()
    local api = self.worldMap:getAPIv1()

    -- Draw existing zones on map as semi-transparent overlays
    if RegionManager.Client and RegionManager.Client.zoneData then
        for _, zone in ipairs(RegionManager.Client.zoneData) do
            local b = zone.bounds
            local uiX1 = api:worldToUIX(b.minX, b.minY) + self.mapX
            local uiY1 = api:worldToUIY(b.minX, b.minY) + self.mapY
            local uiX2 = api:worldToUIX(b.maxX + 1, b.maxY + 1) + self.mapX
            local uiY2 = api:worldToUIY(b.maxX + 1, b.maxY + 1) + self.mapY

            local rx = math.min(uiX1, uiX2)
            local ry = math.min(uiY1, uiY2)
            local rw = math.abs(uiX2 - uiX1)
            local rh = math.abs(uiY2 - uiY1)

            local c = zone.color or {
                r = 0.5,
                g = 0.5,
                b = 0.5
            }
            local selected = self.browsing and zone.id == self.selectedRegionId
            self:drawMapClippedRect(rx, ry, rw, rh, selected and 0.28 or 0.15, c.r, c.g, c.b)
            self:drawMapClippedRectBorder(rx, ry, rw, rh, selected and 1 or 0.6, c.r, c.g, c.b)
        end
    end

    -- Draw selection markers and rectangle
    if self.point1 then
        local p1uiX = api:worldToUIX(self.point1.x, self.point1.y) + self.mapX
        local p1uiY = api:worldToUIY(self.point1.x, self.point1.y) + self.mapY
        if p1uiX >= self.mapX and p1uiX <= self.mapX + self.mapW and p1uiY >= self.mapY and p1uiY <= self.mapY +
            self.mapH then
            -- Draw crosshair marker at point 1
            self:drawMapClippedRect(p1uiX - 4, p1uiY - 1, 9, 3, 0.9, 0, 1, 0)
            self:drawMapClippedRect(p1uiX - 1, p1uiY - 4, 3, 9, 0.9, 0, 1, 0)
        end
    end

    if self.point2 then
        local p2uiX = api:worldToUIX(self.point2.x, self.point2.y) + self.mapX
        local p2uiY = api:worldToUIY(self.point2.x, self.point2.y) + self.mapY
        if p2uiX >= self.mapX and p2uiX <= self.mapX + self.mapW and p2uiY >= self.mapY and p2uiY <= self.mapY +
            self.mapH then
            -- Draw crosshair marker at point 2
            self:drawMapClippedRect(p2uiX - 4, p2uiY - 1, 9, 3, 0.9, 1, 0.3, 0)
            self:drawMapClippedRect(p2uiX - 1, p2uiY - 4, 3, 9, 0.9, 1, 0.3, 0)
        end
    end

    -- Draw selection rectangle between both points
    if self.point1 and self.point2 then
        local p1uiX = api:worldToUIX(self.point1.x, self.point1.y) + self.mapX
        local p1uiY = api:worldToUIY(self.point1.x, self.point1.y) + self.mapY
        local p2uiX = api:worldToUIX(self.point2.x, self.point2.y) + self.mapX
        local p2uiY = api:worldToUIY(self.point2.x, self.point2.y) + self.mapY

        local rx = math.min(p1uiX, p2uiX)
        local ry = math.min(p1uiY, p2uiY)
        local rw = math.abs(p2uiX - p1uiX)
        local rh = math.abs(p2uiY - p1uiY)

        -- Semi-transparent green fill
        self:drawMapClippedRect(rx, ry, rw, rh, 0.2, 0, 1, 0)
        -- Bright green border
        self:drawMapClippedRectBorder(rx, ry, rw, rh, 0.9, 0, 1, 0)
    elseif self.point1 and self:isMouseOverMap() then
        -- Live preview: draw rectangle from point1 to mouse cursor
        local api2 = self.worldMap:getAPIv1()
        local mouseWorldX = toInt(api2:mouseToWorldX())
        local mouseWorldY = toInt(api2:mouseToWorldY())

        if mouseWorldX and mouseWorldY then
            local p1uiX = api:worldToUIX(self.point1.x, self.point1.y) + self.mapX
            local p1uiY = api:worldToUIY(self.point1.x, self.point1.y) + self.mapY
            local mUiX = api:worldToUIX(mouseWorldX, mouseWorldY) + self.mapX
            local mUiY = api:worldToUIY(mouseWorldX, mouseWorldY) + self.mapY

            local rx = math.min(p1uiX, mUiX)
            local ry = math.min(p1uiY, mUiY)
            local rw = math.abs(mUiX - p1uiX)
            local rh = math.abs(mUiY - p1uiY)

            -- Semi-transparent yellow preview
            self:drawMapClippedRect(rx, ry, rw, rh, 0.12, 1, 1, 0)
            self:drawMapClippedRectBorder(rx, ry, rw, rh, 0.5, 1, 1, 0)
        end
    end

    local px = api:worldToUIX(self.player:getX(), self.player:getY()) + self.mapX
    local py = api:worldToUIY(self.player:getX(), self.player:getY()) + self.mapY
    self:drawMapClippedRect(px - 3, py - 3, 7, 7, 1, 0.1, 0.65, 1)

    -- Draw map border on top of everything
    self:drawRectBorder(self.mapX, self.mapY, self.mapW, self.mapH, 0.8, 0.4, 0.4, 0.4)

    -- Update coordinate label with mouse position
    if self:isMouseOverMap() then
        local api3 = self.worldMap:getAPIv1()
        local mwx = toInt(api3:mouseToWorldX())
        local mwy = toInt(api3:mouseToWorldY())
        if mwx and mwy then
            local coordText = getText("UI_RMMP_CoordMouse", mwx, mwy)
            if self.point1 and self.point2 then
                coordText = coordText .. " | " .. getText("UI_RMMP_SelectionSize",
                    math.abs(self.point2.x - self.point1.x) + 1, math.abs(self.point2.y - self.point1.y) + 1)
            end
            self.coordLabel:setName(coordText)
        end
    end
end

-- ============================================================================
-- Mouse handling
-- ============================================================================
function ISRegionMapPicker:isMouseOverMap()
    local mx = self:getMouseX()
    local my = self:getMouseY()
    return mx >= self.mapX and mx <= self.mapX + self.mapW and my >= self.mapY and my <= self.mapY + self.mapH
end

function ISRegionMapPicker:isMouseOverFormPanel()
    if not self.formPanel then
        return false
    end
    local mx = self:getMouseX()
    local my = self:getMouseY()
    local x1 = self.formPanel.x
    local y1 = self.formPanel.y
    local x2 = x1 + self.formPanel.width
    local y2 = y1 + self.formPanel.height
    return mx >= x1 and mx <= x2 and my >= y1 and my <= y2
end

function ISRegionMapPicker:scrollFormPanel(del)
    return self.formPanel and self.formPanel:onMouseWheel(del) or false
end

function ISRegionMapPicker:onMouseWheel(del)
    if self:isMouseOverFormPanel() then return self:scrollFormPanel(del) end
    return false
end

function ISRegionMapFormPanel:onMouseWheel(del)
    local current = self:getYScroll() or 0
    local minimum = math.min(0, self.height - self:getScrollHeight())
    self:setYScroll(math.max(minimum, math.min(0, current + del * 28)))
    self:updateScrollbars()
    return true
end

function ISRegionMapPicker:updateSelection()
    self.selectionState = self.point1 and self.point2 and STATE_READY or STATE_PICK_FIRST
    self.statusLabel:setName(T(self.drawingDrag and "DrawHint" or (self.selectionState == STATE_READY and "SelectionReady" or "MapHint")))
    self.statusLabel.r, self.statusLabel.g, self.statusLabel.b = 0.8, 1, 0.8
    self.coordLabel:setName(self.point1 and self.point2 and getText("UI_RMMP_SelectionSize",
        math.abs(self.point2.x - self.point1.x) + 1, math.abs(self.point2.y - self.point1.y) + 1) or T("CoordNone"))
end

-- ============================================================================
-- Form helpers
-- ============================================================================
function ISRegionMapPicker:updateIdFromName()
    local name = self.nameEntry:getText()
    if name and name ~= "" then
        -- Convert name to snake_case id
        local id = name:lower():gsub("%s+", "_"):gsub("[^%w_]", "")
        self.idEntry:setText(id)
    end
end

function ISRegionMapPicker:getPropertiesFromForm(baseProps)
    local props = {}
    if type(baseProps) == "table" then
        for k, v in pairs(baseProps) do
            props[k] = v
        end
    end

    props.zombieDensity, props.zombiePopulationMaxDensity = nil, nil

    local maxHits = math.floor(tonumber(self.maxHitsEntry:getText()) or 1)
    if maxHits < 1 then
        maxHits = 1
    end
    if maxHits > 99 then
        maxHits = 99
    end
    props.pvpEnabled = nil
    if self.pvpMode.selected == 2 then props.pvpEnabled = false end
    if self.pvpMode.selected == 3 then props.pvpEnabled = true end
    if self.forcedPvpMode then
        props.forcedPvP = nil
        if self.forcedPvpMode.selected == 2 then props.forcedPvP = true end
        if self.forcedPvpMode.selected == 3 then props.forcedPvP = false end
        if not self.isEditMode and props.forcedPvP == nil then props.forcedPvP = false end
    end
    for key, entry in pairs(self.populationEntries or {}) do
        props[key] = tonumber(entry:getText()) -- Blank removes only this override.
    end
    if self.populationRespawnMode then
        props.zombieRespawn = nil
        if self.populationRespawnMode.selected == 2 then props.zombieRespawn = true end
        if self.populationRespawnMode.selected == 3 then props.zombieRespawn = false end
    end
    for key, entry in pairs(self.chanceEntries or {}) do
        local value = tonumber(entry:getText())
        props[key] = value and math.max(0, math.min(100, value)) or nil
    end
    props.maxHits = maxHits
    props.message = (self.messageEntry:getText() or ""):match("^%s*(.-)%s*$")
    props.announceEntry = props.message ~= ""
    props.announceExit = false

    return props
end

-- ============================================================================
-- Button callbacks
-- ============================================================================
function ISRegionMapPicker:onReset()
    self.drawingDrag = true
    self.mapWidget.drawing, self.mapWidget.dragging = false, false
    self.savedPoint1, self.savedPoint2 = nil, nil
    self.selectionState = STATE_PICK_FIRST
    self.statusLabel:setName(T("DrawHint"))
    self.statusLabel.r = 1;
    self.statusLabel.g = 1;
    self.statusLabel.b = 0.5
    self.coordLabel:setName(T("CoordNone"))
end

function ISRegionMapPicker:onSubmit()
    local player = self.player or getPlayer()
    if not player or player:getAccessLevel() ~= "admin" or self.browsing or self.pending then return end

    if self.drawingDrag or not self.point1 or not self.point2 then
        player:Say(T("SaySelectBoth"), 1, 0.3, 0.3, UIFont.Small, 2, "radio")
        return
    end

    for _, field in ipairs(populationFields) do
        local entry = self.populationEntries and self.populationEntries[field.key]
        local text = entry and entry:getText() or ""
        local value = tonumber(text)
        if text:match("%S") and (not value or value ~= value or value < field.min or value > field.max
            or (field.integer and value ~= math.floor(value))) then
            player:Say(T("InvalidPopulation"), 1, 0.3, 0.3, UIFont.Small, 2, "radio")
            return
        end
    end
    for _, entry in pairs(self.chanceEntries or {}) do
        local text = entry:getText()
        local value = tonumber(text)
        if text:match("%S") and (not value or value ~= value or value < 0 or value > 100) then
            player:Say(T("InvalidChance"), 1, 0.3, 0.3, UIFont.Small, 2, "radio")
            return
        end
    end

    local name = self.nameEntry:getText()
    if not name or name == "" then
        player:Say(T("SayEnterName"), 1, 0.3, 0.3, UIFont.Small, 2, "radio")
        return
    end

    if self.idEntry:getText() == "" then self:updateIdFromName() end
    local id = self.idEntry:getText()
    if not id or id == "" then
        player:Say(T("SayEnterId"), 1, 0.3, 0.3, UIFont.Small, 2, "radio")
        return
    end

    local props = self:getPropertiesFromForm(self.isEditMode and self.editRegion and self.editRegion.customProperties or
                                                 nil)

    local regionDef = {
        id = id,
        name = name,
        x1 = math.floor(self.point1.x),
        y1 = math.floor(self.point1.y),
        x2 = math.floor(self.point2.x),
        y2 = math.floor(self.point2.y),
        z = self.isEditMode and self.editRegion.z or 0,
        enabled = not self.isEditMode or self.editRegion.enabled ~= false,
        categories = self.isEditMode and self.editRegion.categories or {},
        customProperties = props
    }

    if self.isEditMode then
        regionDef.originalId = self.editOriginalId or id
        self:setPending("RegionUpdate")
        sendClientCommand(player, "RegionManager", "UpdateRegion", regionDef)
        player:Say(getText("UI_RMMP_SayUpdating", name), 0.7, 0.7, 1, UIFont.Small, 2, "radio")
        RegionManager.Log("MapPicker", "Sent UpdateRegion: " .. tostring(regionDef.originalId) .. " -> " .. id)
    else
        self:setPending("RegionAdd")
        sendClientCommand(player, "RegionManager", "AddRegion", regionDef)
        player:Say(string.format(T("SaySubmitting"), name), 0.7, 0.7, 1, UIFont.Small, 2, "radio")
        RegionManager.Log("MapPicker", "Sent AddRegion: " .. id .. ", forcedPvP=" .. tostring(props.forcedPvP))
    end
end

function ISRegionMapPicker:onDelete()
    if not self.isEditMode then
        return
    end

    local player = self.player or getPlayer()
    local originalId = self.editOriginalId or (self.editRegion and self.editRegion.id)
    if not player or player:getAccessLevel() ~= "admin" or self.pending or not originalId or originalId == "" then
        return
    end

    self:setPending("RegionDelete")
    sendClientCommand(player, "RegionManager", "DeleteRegion", {
        originalId = originalId
    })
    player:Say(getText("UI_RMMP_SayDeleting", tostring(originalId)), 1, 0.6, 0.2, UIFont.Small, 2, "radio")
end

function ISRegionMapPicker:setPending(action)
    self.pending = action
    for _, button in ipairs({self.resetBtn, self.submitBtn, self.cancelBtn, self.deleteBtn}) do
        button:setEnable(action == nil)
    end
end

function ISRegionMapPicker:onCancel()
    if not self.pending then self:showBrowser() end
end

function RegionManager.MapPicker.OnServerCommand(command, args)
    local panel = RegionManager.MapPicker.instance
    if not panel then return end
    if command == "AllZoneBoundaries" then
        panel:populateList()
    elseif panel.pending then
        local action = panel.pending
        if command == action .. "Failed" then
            panel:setPending(nil)
        elseif command == (action == "RegionAdd" and "RegionAdded" or action .. "d") then
            panel:setPending(nil)
            panel.selectedRegionId = command ~= "RegionDeleted" and args.id or nil
            panel:showBrowser()
        end
    end
end

function ISRegionMapPicker:close()
    if RegionManager and RegionManager.MapPicker and RegionManager.MapPicker.instance == self then
        RegionManager.MapPicker.instance = nil
    end
    self:setVisible(false)
    self:removeFromUIManager()
end

-- ============================================================================
-- Constructor
-- ============================================================================
function ISRegionMapPicker:new(x, y, width, height)
    local o = ISPanel:new(x, y, width, height)
    setmetatable(o, self)
    self.__index = self
    o.borderColor = {
        r = 0.4,
        g = 0.4,
        b = 0.4,
        a = 1
    }
    o.backgroundColor = {
        r = 0,
        g = 0,
        b = 0,
        a = 0.95
    }
    o.moveWithMouse = true
    o.isEditMode = false
    o.editRegion = nil
    o.editOriginalId = nil
    return o
end

-- ============================================================================
-- Public API
-- ============================================================================
function RegionManager.MapPicker.Open(player)
    player = player or getPlayer()
    if not player then return end
    local current = RegionManager.MapPicker.instance
    if current then
        current:bringToTop()
        return current
    end

    local screenW, screenH = getCore():getScreenWidth(), getCore():getScreenHeight()
    local width, height = math.min(1280, screenW - 40), math.min(850, screenH - 40)
    local panel = ISRegionMapPicker:new((screenW-width)/2, (screenH-height)/2, width, height)
    panel.player = player
    RegionManager.MapPicker.instance = panel
    panel:initialise()
    panel:addToUIManager()
    panel:setVisible(true)
    if not (RegionManager.Client and RegionManager.Client.zoneData) then
        sendClientCommand(player, "RegionManager", "RequestAllBoundaries", {})
    end
    return panel
end

function RegionManager.MapPicker.OpenForEdit(region)
    if not region or not region.id or region.isAutoGenerated then return end
    local panel = RegionManager.MapPicker.Open()
    if panel then panel:beginEdit(region) end
end

return RegionManager.MapPicker
