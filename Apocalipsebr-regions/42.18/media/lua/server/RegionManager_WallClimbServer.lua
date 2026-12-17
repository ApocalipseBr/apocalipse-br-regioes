local Wall = require "RegionManager_WallClimbShared"
local ZombieHelper = require "RegionManager_ZombieServerHelper"

local routes, pending, attempts, reservations = {}, {}, {}, {}
local sequence = 0

local function relay(command, payload, edge)
    ZombieHelper.SendToPlayersNear(Wall.module, command, payload, edge.x, edge.y, Wall.radius)
end

local function observedLanding(player, edge)
    -- A running player can leave the exact ledge tile before the next native position packet.
    return math.abs(player:getZ() - edge.z - 1) < 0.1
        and Wall.near(player, edge.x + edge.dx + 0.5, edge.y + edge.dy + 0.5, 1.25)
end

local function publish(player, edge, now)
    local top, reason = Wall.geometry(edge)
    if not top then
        Wall.log("Server rejected ledge " .. Wall.edgeKey(edge) .. " (" .. reason .. ")")
        return
    end
    sequence = sequence + 1
    edge.id, edge.player = sequence, player:getOnlineID()
    edge.expires = now + Wall.routeMs
    local entrances = { [0] = Wall.sideEdge(edge, 0) }
    for _, offset in ipairs({-1, 1}) do
        local candidate = Wall.sideEdge(edge, offset)
        if Wall.entranceGeometry(candidate, edge) then entrances[offset] = candidate end
    end
    edge.left, edge.right = entrances[-1] ~= nil, entrances[1] ~= nil
    routes[edge.player] = { edge = edge, entrances = entrances, player = player }
    relay("Route", edge, edge)
    Wall.log("Published ledge " .. Wall.edgeKey(edge) .. " for player " .. edge.player)
end

local function endAttempt(attempt, reason, landed)
    attempts[attempt.zombie] = nil
    reservations[attempt.key] = nil
    if reason then
        Wall.log("Server ended zombie " .. attempt.zombie .. " climb at " .. attempt.key .. " (" .. reason .. ")")
    end
    relay("End", { zombie = attempt.zombie, id = attempt.id, key = attempt.key,
        reason = reason, landed = landed == true }, attempt.edge)
end

local function rejectStart(route, edgeKey, zombieID, reason)
    route.rejections = route.rejections or {}
    local rejection = edgeKey .. " " .. reason
    if route.rejections[rejection] then return end
    route.rejections[rejection] = true
    Wall.log("Server rejected zombie " .. zombieID .. " at ledge " .. edgeKey .. " (" .. reason .. ")")
end

local function onCommand(module, command, player, args)
    if module ~= Wall.module or not player or player:isDead() or type(args) ~= "table" then return end
    local now = getTimestampMs()
    local playerID = player:getOnlineID()
    if command == "LedgeUp" then
        local edge = Wall.edge(args)
        if not edge or not Wall.near(player, edge.x + 0.5, edge.y + 0.5, 3) then return end
        local previous = routes[playerID]
        if pending[player] or (previous and previous.edge.expires - now > Wall.routeMs - 750) then return end
        if observedLanding(player, edge) then
            publish(player, edge, now)
        elseif math.abs(player:getZ() - edge.z) <= 1.1 then
            -- The command can precede the vanilla position update for the landing.
            pending[player] = { edge = edge, expires = now + 1800 }
        end
        return
    end

    if not Wall.integer(args.zombie, 0, 32767) then return end
    local attempt = attempts[args.zombie]
    if command == "End" then
        if attempt and attempt.owner == player and attempt.id == args.id then
            local landed = args.landed == true and attempt.actor:getOwnerPlayer() == player
            local reason = not landed and args.reason == "owner aborted climb" and args.reason or nil
            endAttempt(attempt, reason, landed)
        end
        return
    end
    if command ~= "Start" or attempt or not Wall.integer(args.token, 1, 2147483647)
        or not Wall.integer(args.player, 0, 32767) then return end

    local route = routes[args.player]
    local primary = route and route.edge
    if not primary or primary.id ~= args.route or primary.expires <= now then return end
    local offset = args.offset
    if offset == nil then offset = 0 end
    if not Wall.integer(offset, -1, 1) then return end
    local edge = route.entrances[offset]
    if not edge then return end
    local key = Wall.edgeKey(edge)
    local pursued = getPlayerByOnlineID(edge.player)
    if pursued ~= route.player or pursued:isDead() or math.floor(pursued:getZ()) ~= edge.z + 1 then
        return rejectStart(route, key, args.zombie, "player left upper floor")
    end
    local top, reason = Wall.entranceGeometry(edge, primary)
    if not top then return rejectStart(route, key, args.zombie, reason) end

    local zombie = ZombieHelper.FindZombieByOnlineID(args.zombie)
    if not zombie or zombie:getOwnerPlayer() ~= player then
        return rejectStart(route, key, args.zombie, "simulation owner mismatch")
    end
    local x, y = Wall.approach(edge)
    -- The owner rechecks exact takeoff geometry on approval. Its movement packets may lag the request.
    if not Wall.upright(zombie) or math.abs(zombie:getZ() - edge.z) >= 0.1
        or not Wall.near(zombie, x, y, 1.45) then
        return rejectStart(route, key, args.zombie, "zombie is not upright near the base")
    end
    local target = zombie:getTarget()
    if target and target ~= pursued then return rejectStart(route, key, args.zombie, "zombie changed targets") end
    local busy = reservations[key]
    if busy then
        sendServerCommand(player, Wall.module, "Busy", {
            zombie = args.zombie, token = args.token, id = busy.id, key = key,
        })
        return
    end

    sequence = sequence + 1
    attempt = { id = sequence, zombie = args.zombie, edge = edge, key = key, owner = player,
        actor = zombie, expires = now + Wall.climbMs }
    attempts[args.zombie], reservations[key] = attempt, attempt
    Wall.log("Approved zombie " .. args.zombie .. " at ledge " .. key)
    local payload = { id = attempt.id, zombie = args.zombie, token = args.token,
        route = primary.id, owner = playerID, player = edge.player, offset = offset,
        x = edge.x, y = edge.y, z = edge.z, dx = edge.dx, dy = edge.dy }
    sendServerCommand(player, Wall.module, "Start", payload)
    local players = getOnlinePlayers()
    if not players then return end
    for i = 0, players:size() - 1 do
        local observer = players:get(i)
        if observer ~= player and Wall.near(observer, edge.x + 0.5, edge.y + 0.5, Wall.radius) then
            sendServerCommand(observer, Wall.module, "Start", payload)
        end
    end
end

local function onTick()
    local now = getTimestampMs()
    for player, request in pairs(pending) do
        if now >= request.expires or player:isDead() then
            pending[player] = nil
            Wall.log("Server did not observe the upper landing at " .. Wall.edgeKey(request.edge))
        elseif observedLanding(player, request.edge) then
            pending[player] = nil
            publish(player, request.edge, now)
        end
    end
    for id, route in pairs(routes) do
        if now >= route.edge.expires then routes[id] = nil end
    end
    for _, attempt in pairs(attempts) do
        if now >= attempt.expires then
            endAttempt(attempt, "attempt timed out")
        elseif attempt.actor:getOnlineID() ~= attempt.zombie or attempt.actor:getOwnerPlayer() ~= attempt.owner then
            endAttempt(attempt, "simulation owner or zombie changed")
        elseif not Wall.upright(attempt.actor) then
            endAttempt(attempt, "zombie no longer upright")
        end
    end
end

Events.OnClientCommand.Add(onCommand)
Events.OnTick.Add(onTick)
