if not isClient() then return end

require "RegionManager_MapPicker"

RegionManager.AdminPanel = RegionManager.AdminPanel or {}
RegionManager.AdminPanel.Open = RegionManager.MapPicker.Open

function RegionManager.OnFillWorldObjectContextMenu(playerNum, context, worldobjects, test)
    if test then return end
    context:addOption(getText("UI_Regions_Panel"), getSpecificPlayer(playerNum), RegionManager.AdminPanel.Open)
end

Events.OnFillWorldObjectContextMenu.Add(RegionManager.OnFillWorldObjectContextMenu)

return RegionManager.AdminPanel
