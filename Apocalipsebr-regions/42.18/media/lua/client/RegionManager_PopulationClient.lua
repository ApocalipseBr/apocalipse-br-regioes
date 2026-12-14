if not isClient() then return end

local function withoutHatFlag(outfit)
    -- The per-client hat loss flag can differ while the outfit stays the same.
    return outfit - (math.floor(outfit/32768) % 2)*32768
end

local function onServerCommand(module, command, args)
    if module ~= "RegionManager" or command ~= "PopulationZombieRemoved" or not args
        or type(args.id) ~= "number" or type(args.outfit) ~= "number" then return end
    local cell = getCell()
    if not cell then return end
    -- The client may have moved this zombie since the server's last position update.
    local zombies = cell:getZombieList()
    local outfit = withoutHatFlag(args.outfit)
    for i = 0, zombies:size()-1 do
        local zombie = zombies:get(i)
        if zombie:getOnlineID() == args.id and withoutHatFlag(zombie:getPersistentOutfitID()) == outfit then
            VirtualZombieManager.instance:removeZombieFromWorld(zombie)
            return
        end
    end
end

Events.OnServerCommand.Add(onServerCommand)
