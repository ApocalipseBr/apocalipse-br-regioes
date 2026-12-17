local Wall = require "RegionManager_WallClimbShared"
local Remote = {}
local actions, landings = {}, {}
local physicsHolds = {}
local nextScan = 0
local cueGraceMs = 750

local function remotePlayer(player)
    return player and not player:isLocalPlayer() and not player:isDead() and not player:getVehicle()
end

local function ledgeAction(player)
    return player:getVariableString("PerformingAction") == "KJLC_LedgeUp"
end

local function setFloorPosition(player, z)
    player:setZ(z)
    player:setLastZ(z)
    player:setbFalling(false)
    player:setFallTime(0)
    player:setLastFallSpeed(0)
    player:setCurrentSquareFromPosition()
    player:setMovingSquareNow()
end

local function place(player, x, y, z)
    player:setForceX(x)
    player:setForceY(y)
    setFloorPosition(player, z)
end

local function start(player, path, now)
    local ledge = KJLC.findLedge(player, 2.85, 0.5, false)
    if not ledge then return end
    local edge = Wall.edge({ x = ledge.sq:getX(), y = ledge.sq:getY(),
        z = ledge.z, dx = ledge.d.dx, dy = ledge.d.dy })
    if not edge or not Wall.geometry(edge) then return end
    local speed = player:getVariableFloat("KJLC_Speed", Wall.clipSpeed)
    if speed <= 0 then speed = Wall.clipSpeed end
    Wall.log("Reconstructing remote player's climb at ledge " .. Wall.edgeKey(edge)
        .. " (player " .. player:getOnlineID() .. ")")
    return { player = player, ledge = ledge, edge = edge, path = path, started = now, lastCue = now,
        duration = path.dur * 1000 / speed, shift = ledge.dist - path.a[1] }
end

local function advance(action, now)
    local player, ledge, edge, path = action.player, action.ledge, action.edge, action.path
    local progress = math.min((now - action.started) / action.duration, 1)
    local distance, height = KJLCClimbAction.pathAt(action, progress)
    distance = distance + action.shift * math.max(0, 1 - progress / path.takeoff)
    -- A remote animation is a prediction. Keep it on the outside of the wall
    -- until the server confirms the landing or native movement reaches the roof.
    local along = ledge.wall - ledge.d.s * math.max(distance, 0.02)
    local x = ledge.d.axis == "x" and along or ledge.lateral
    local y = ledge.d.axis == "y" and along or ledge.lateral
    if action.lastZ and math.abs(player:getZ() - action.lastZ) > 0.04 then
        action.overwrites = (action.overwrites or 0) + 1
    end
    action.progress = progress
    action.lastX, action.lastY, action.lastZ = x, y, edge.z + math.min(height, 0.99)
    place(player, x, y, action.lastZ)
end

local function releasePrediction(action)
    local player, edge = action.player, action.edge
    if action.lastZ and player:getZ() > edge.z and player:getZ() < edge.z + 1
        and math.abs(player:getZ() - action.lastZ) < 0.01
        and Wall.near(player, action.lastX, action.lastY, 0.2) then
        setFloorPosition(player, edge.z)
    end
end

local function logEnd(id, action, reason, z)
    Wall.log(string.format("Remote player %d climb at %s: %s (progress %.0f%%, Z %.2f, %d native Z corrections, state %s, %d physics holds)",
        id, Wall.edgeKey(action.edge), reason, (action.progress or 0) * 100, z, action.overwrites or 0,
        action.player and action.player:getActionStateName() or "unknown", action.holds or 0))
end

local function interruption(action, cue, now)
    local player, edge = action.player, action.edge
    if player:getZ() >= edge.z + 1 then return "native movement reached the roof" end
    if player:isKnockedDown() or player:isRagdoll() then return "player was knocked down" end
    if cue ~= "" and cue ~= "KJLC_LedgeUp" then return "another action took over" end
    if now - action.started > action.duration + 500 then return "prediction timed out" end
    -- Once airborne, an empty cue can also be an observer-side transition.
    if not action.airborne and now - action.lastCue > cueGraceMs then return "animation cue did not return" end
    if not Wall.near(player, edge.x + 0.5, edge.y + 0.5, 4) then return "player left the ledge" end
end

function Remote.releasePhysics()
    for player in pairs(physicsHolds) do
        player:setbClimbing(false)
        physicsHolds[player] = nil
    end
end

local function holdPhysics(player)
    if player:isClimbing() then return end
    -- Vanilla skips gravity while climbing. Restore this flag before rendering.
    player:setbClimbing(true)
    physicsHolds[player] = true
end

function Remote.beforePhysics(now)
    Remote.releasePhysics()
    if isGamePaused() or not isClient() or not KJLC then return end
    for id, action in pairs(actions) do
        local player = action.player
        if not action.finished and getPlayerByOnlineID(id) == player and remotePlayer(player) then
            local cue = player:getVariableString("PerformingAction") or ""
            if cue == "KJLC_LedgeUp" then action.lastCue = now end
            if not interruption(action, cue, now) then
                holdPhysics(player)
                action.holds = (action.holds or 0) + 1
            end
        end
    end
    for id, landing in pairs(landings) do
        local player, edge = landing.player, landing.edge
        if now < landing.expires and not landing.corrected and getPlayerByOnlineID(id) == player
            and remotePlayer(player) and not player:isKnockedDown() and not player:isRagdoll()
            and player:getZ() < edge.z + 1 and Wall.near(player, edge.x + edge.dx + 0.5, edge.y + edge.dy + 0.5, 2)
            and Wall.geometry(edge) then
            holdPhysics(player)
        end
    end
end

function Remote.confirm(edge, now)
    if not isClient() or not KJLC then return end
    local player = getPlayerByOnlineID(edge.player)
    if not remotePlayer(player) then return end
    local action = actions[edge.player]
    local z = player:getZ()
    local from = { x = player:getX(), y = player:getY(), z = z }
    if action and not action.finished and Wall.edgeKey(edge) == Wall.edgeKey(action.edge) and action.lastZ then
        logEnd(edge.player, action, "server confirmed landing", z)
        from = { x = action.lastX, y = action.lastY, z = action.lastZ }
    else
        logEnd(edge.player, { edge = edge }, "server confirmed landing without active prediction", z)
    end
    actions[edge.player] = { player = player, finished = true, lastCue = now }
    if z < edge.z + 1 or not Wall.atTop(player, edge) then
        landings[edge.player] = { player = player, edge = edge, from = from, started = now, expires = now + 500 }
    end
end

function Remote.update(now)
    Remote.releasePhysics()
    if not isClient() or not KJLC then return end
    for id, landing in pairs(landings) do
        local player, edge = landing.player, landing.edge
        local x, y = edge.x + edge.dx + 0.5, edge.y + edge.dy + 0.5
        local z = player:getZ()
        if now >= landing.expires or getPlayerByOnlineID(id) ~= player or not remotePlayer(player)
            or player:isKnockedDown() or player:isRagdoll()
            or not Wall.near(player, x, y, 2) or z < edge.z - 0.1 or z > edge.z + 1.1 then
            landings[id] = nil
        elseif not landing.corrected and z >= edge.z + 1 then
            landings[id] = nil
        elseif z < edge.z + 1 and Wall.geometry(edge) then
            local progress = math.min((now - landing.started) / Wall.observerSettleMs, 1)
            place(player, Wall.blendPosition(landing.from, x, y, edge.z + 1, progress))
            if progress == 1 and not landing.corrected then
                landing.corrected = true
                Wall.log("Corrected remote player's landing at ledge " .. Wall.edgeKey(edge) .. " (player " .. id .. ")")
            end
        end
    end

    local path = KJLC.PATHS and KJLC.PATHS.KJLC_LedgeUp
    if not path or not KJLC.findLedge or not KJLCClimbAction or not KJLCClimbAction.pathAt then return end

    for id, action in pairs(actions) do
        local player = action.player
        if getPlayerByOnlineID(id) ~= player or not remotePlayer(player) then
            actions[id] = nil
        else
            local cue = player:getVariableString("PerformingAction") or ""
            if cue == "KJLC_LedgeUp" then action.lastCue = now end
            local cueExpired = now - action.lastCue > cueGraceMs
            if action.finished then
                if cueExpired then actions[id] = nil end
            else
                local reason = interruption(action, cue, now)
                if reason then
                    logEnd(id, action, reason, player:getZ())
                    releasePrediction(action)
                    action.finished = true
                else
                    advance(action, now)
                    action.airborne = action.airborne or action.lastZ > action.edge.z + 0.01
                end
            end
        end
    end

    if now < nextScan then return end
    nextScan = now + 100
    local players = getOnlinePlayers()
    if not players then return end
    for index = 0, players:size() - 1 do
        local player = players:get(index)
        if remotePlayer(player) and ledgeAction(player) then
            local id = player:getOnlineID()
            if id >= 0 and not actions[id] and not landings[id] then
                actions[id] = start(player, path, now)
            end
        end
    end
end

function Remote.reset()
    Remote.releasePhysics()
    actions, landings, nextScan = {}, {}, 0
end

return Remote
