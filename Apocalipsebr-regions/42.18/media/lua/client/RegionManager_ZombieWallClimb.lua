local Wall = require "RegionManager_WallClimbShared"
local RemoteParkour = require "RegionManager_RemoteParkour"
local Climb = {}
local routes, remote, seen, occupied = {}, {}, {}, {}
local sessions = setmetatable({}, { __mode = "k" })
local pursuits = setmetatable({}, { __mode = "k" })
local pendingPursuit = setmetatable({}, { __mode = "k" })
local landedZombies = setmetatable({}, { __mode = "k" })
local reservations = setmetatable({}, { __mode = "v" })
local nextToken = 0
local hookedAction

-- Existing zombie action states select a climb node from the local animation variable.
local playable = { idle = true, pathfind = true, walktoward = true, lunge = true,
    ["walktoward-network"] = true, ["lunge-network"] = true, thump = true }

local function curve()
    return KJLC and KJLC.PATHS and KJLC.PATHS.KJLC_LedgeUp
end

local function playerKey(player)
    return isClient() and player:getOnlineID() or player
end

local function roofPlayer(edge)
    if isClient() then
        if edge.player ~= nil then return getPlayerByOnlineID(edge.player) end
        return
    end
    return edge.player
end

local function direction(edge)
    if edge.dx == 1 then return IsoDirections.E end
    if edge.dx == -1 then return IsoDirections.W end
    if edge.dy == 1 then return IsoDirections.S end
    return IsoDirections.N
end

local function restoreReveal(zombie, session)
    local reveal = session.reveal
    if not reveal then return end
    local index = reveal.index
    if zombie:getAlpha(index) == 1 then zombie:setAlpha(index, reveal.alpha) end
    if zombie:getTargetAlpha(index) == 1 then zombie:setTargetAlpha(index, reveal.targetAlpha) end
    if reveal.outline then zombie:setOutlineHighlight(index, false) end
    session.reveal = nil
end

local function revealClimber(zombie, session)
    local edge = session.edge
    local player = roofPlayer(edge)
    if not player or not player:isLocalPlayer() or player:isDead()
        or math.floor(player:getZ()) ~= edge.z + 1 or zombie:getZ() >= edge.z + 1
        or not Wall.near(player, edge.x + 0.5, edge.y + 0.5, Wall.revealRadius) then
        restoreReveal(zombie, session)
        return
    end
    local index = player:getPlayerNum()
    local alpha, targetAlpha = zombie:getAlpha(index), zombie:getTargetAlpha(index)
    local reveal = session.reveal
    if not reveal then
        reveal = { index = index, alpha = alpha, targetAlpha = targetAlpha }
        session.reveal = reveal
    end
    if alpha ~= 1 then reveal.alpha = alpha end
    if targetAlpha ~= 1 then reveal.targetAlpha = targetAlpha end
    -- Bypass character alpha for this viewer. The native model outline is composited
    -- over the world so the pose is readable even where wall pixels cover the model.
    zombie:setAlphaAndTarget(index, 1)
    if not zombie:isOutlineHighlight(index) then
        zombie:setOutlineHighlight(index, true)
        reveal.outline = true
    end
end

local function stop(zombie, session, resume, outcome)
    sessions[zombie] = nil
    if session.key and reservations[session.key] == zombie then reservations[session.key] = nil end
    if session.started then
        restoreReveal(zombie, session)
        zombie:clearVariable(Wall.active)
        zombie:clearVariable(Wall.progress)
        if outcome == "landed" and isClient() then
            landedZombies[zombie] = { id = session.onlineID, roofZ = session.edge.z + 1,
                z = zombie:getZ(), observer = session.observer == true, expires = getTimestampMs() + 20000 }
        end
        if session.observer then
            local endZ = session.settle and session.settle.beforeZ or zombie:getZ()
            if not zombie:isLocal() and session.last and outcome ~= "landed"
                and zombie:getZ() > session.edge.z and zombie:getZ() < session.edge.z + 1
                and math.abs(zombie:getZ() - session.last.z) < 0.01 then
                zombie:setZ(session.edge.z)
                zombie:setLastZ(session.edge.z)
                zombie:setCurrentSquareFromPosition()
                zombie:setMovingSquareNow()
            end
            Wall.log(string.format("Observer ended zombie %d climb at %s (%s, progress %.0f%%, Z %.2f -> %.2f, %d native Z corrections)",
                session.onlineID, session.key, outcome or "interrupted", session.frame or 0,
                endZ, zombie:getZ(), session.overwrites or 0)
                .. (session.settle and " via " .. session.settle.source or ""))
        else
            local action = outcome == "landed" and "landed" or "aborted"
            Wall.log("Zombie " .. session.onlineID .. " " .. action .. " at ledge " .. session.key
                .. " (" .. (outcome or "interrupted") .. ", progress " .. (session.frame or 0) .. "%)")
            zombie:setbClimbing(false)
            zombie:setCollidable(true)
            if isClient() and session.id and zombie:isLocal() then
                local owner = zombie:getOwnerPlayer()
                if owner then
                    sendClientCommand(owner, Wall.module, "End", { zombie = session.onlineID, id = session.id,
                        landed = outcome == "landed", reason = outcome ~= "landed" and "owner aborted climb" or nil })
                end
            end
        end
    end
    if resume and zombie:isLocal() and Wall.upright(zombie) then
        local action = zombie:getActionStateName()
        local target = zombie:getTarget()
        if outcome == "landed" and action == "turnalerted" then
            -- The vanilla turn exits by setting a sound path. Resume pursuit after that exit runs.
            if target and instanceof(target, "IsoPlayer") and not target:isDead() then
                pendingPursuit[zombie] = { target = target, onlineID = session.onlineID, expires = getTimestampMs() + 1500 }
            end
            zombie:reportEvent("ActiveAnimFinishing")
        elseif playable[action] and target and instanceof(target, "IsoPlayer") and not target:isDead() then
            zombie:pathToCharacter(target)
        end
    end
end

function Climb.forget(zombie)
    if sessions[zombie] then stop(zombie, sessions[zombie], false, "zombie removed or reset") end
    landedZombies[zombie] = nil
    pursuits[zombie] = nil
    pendingPursuit[zombie] = nil
end

local function animate(zombie, session, now)
    session.started = now
    zombie:clearVariable(Wall.progress)
    zombie:setVariable(Wall.active, true)
end

local function prepareMotion(session, path, x, y)
    local edge = session.edge
    local wallX, wallY = edge.x + math.max(0, edge.dx), edge.y + math.max(0, edge.dy)
    local distance = edge.dx * (wallX - x) + edge.dy * (wallY - y)
    session.path, session.wallX, session.wallY = path, wallX, wallY
    session.shift = distance - path.a[1]
    session.lateral = edge.dx ~= 0 and y or x
    session.direction = direction(edge)
end

local function begin(zombie, session, now)
    local edge, path = session.edge, curve()
    local takeoffX, takeoffY = Wall.approach(edge)
    if not path then return false, "missing movement curve" end
    if not Wall.atBase(zombie, edge) or not Wall.near(zombie, takeoffX, takeoffY, 0.52) then
        return false, "zombie left takeoff tile"
    end
    local top, reason = Wall.entranceGeometry(edge, session.route)
    if not top then return false, reason end
    local cell = getCell()
    if not cell:getGridSquare(edge.x, edge.y, edge.z + 1) then
        if not cell:getChunkForGridSquare(edge.x, edge.y, edge.z + 1) then return false, "takeoff chunk unloaded" end
        cell:createNewGridSquare(edge.x, edge.y, edge.z + 1, true)
    end

    prepareMotion(session, path, zombie:getX(), zombie:getY())
    zombie:getPathFindBehavior2():cancel()
    zombie:setPath2(nil)
    zombie:setThumpTarget(nil)
    zombie:setVariable("bPathfind", false)
    zombie:setVariable("bMoving", false)
    zombie:faceDirection(session.direction)
    animate(zombie, session, now)
    return true
end

local function positionAt(session, progress)
    local edge, path = session.edge, session.path
    local frame = 1 + progress * (#path.a - 1)
    local first = math.floor(frame)
    local last = math.min(first + 1, #path.a)
    local fraction = frame - first
    local a = path.a[first] + (path.a[last] - path.a[first]) * fraction
    local z = edge.z + path.z[first] + (path.z[last] - path.z[first]) * fraction
    a = a + session.shift * math.max(0, 1 - progress / path.takeoff)
    local x = edge.dx ~= 0 and session.wallX - edge.dx * a or session.lateral
    local y = edge.dy ~= 0 and session.wallY - edge.dy * a or session.lateral
    return x, y, z
end

local function place(zombie, x, y, z)
    zombie:setX(x)
    zombie:setY(y)
    zombie:setZ(z)
    zombie:setNextX(x)
    zombie:setNextY(y)
    zombie:setLastX(x)
    zombie:setLastY(y)
    zombie:setLastZ(z)
    zombie:setCurrentSquareFromPosition()
    zombie:setbFalling(false)
    zombie:setFallTime(0)
    zombie:setLastFallSpeed(0)
end

local function climbProgress(session, marker, now)
    if marker and (not session.marker or marker > session.marker) then
        session.marker = marker
        session.markerAt = now
    end
    if not session.marker then return end
    local progress = session.marker
    if session.airborne and now - session.markerAt >= 200 then
        -- A state change can restart the visual clip. Continue movement from the last
        -- confirmed marker at the authored clip rate while the markers catch up.
        progress = progress + (now - session.markerAt) * Wall.clipSpeed / (session.path.dur * 10)
    end
    return math.max(session.frame or 0, math.min(progress, 100))
end

local function settleObserver(zombie, session, now, source)
    if session.settle then return end
    session.settle = { started = now, source = source, beforeZ = zombie:getZ(), from = session.last or
        { x = zombie:getX(), y = zombie:getY(), z = zombie:getZ() } }
    zombie:clearVariable(Wall.active)
end

local function updateObserver(zombie, session, now)
    local edge = session.edge
    if session.last and math.abs(zombie:getZ() - session.last.z) > 0.04 then
        session.overwrites = (session.overwrites or 0) + 1
    end
    if zombie:getZ() >= edge.z + 1 and Wall.atTop(zombie, edge) then
        return false, "landed"
    end
    if session.settle then
        if not Wall.geometry(edge) then return false, "observer landing geometry unavailable" end
        local progress = math.min((now - session.settle.started) / Wall.observerSettleMs, 1)
        local topX, topY, topZ = positionAt(session, 1)
        local x, y, z = Wall.blendPosition(session.settle.from, topX, topY, topZ, progress)
        place(zombie, x, y, z)
        session.last = { x = x, y = y, z = z }
        zombie:setMovingSquareNow()
        return progress < 1, "landed"
    end
    if now - session.started >= Wall.climbMs then return false, "observer timed out" end
    if not Wall.near(zombie, edge.x + 0.5, edge.y + 0.5, 3) then return false, "observer left ledge" end

    local marker = tonumber(zombie:getVariableString(Wall.progress)) or 0
    local elapsed = (now - session.started) * Wall.clipSpeed / (session.path.dur * 10)
    session.frame = math.min(100, math.max(session.frame or 0, marker, elapsed))
    local x, y, z = positionAt(session, session.frame / 100)
    if z >= edge.z + 1 and Wall.atTopPosition(x, y, z, edge) then
        if not Wall.geometry(edge) then return false, "observer landing geometry unavailable" end
        settleObserver(zombie, session, now, "climb path")
        return true
    end
    if edge.dx ~= 0 then
        x = session.wallX - edge.dx * math.max(edge.dx * (session.wallX - x), 0.02)
    else
        y = session.wallY - edge.dy * math.max(edge.dy * (session.wallY - y), 0.02)
    end
    z = math.min(z, edge.z + 0.99)
    session.airborne = session.airborne or z > edge.z + 0.01
    session.last = session.last or {}
    session.last.x, session.last.y, session.last.z = x, y, z
    zombie:faceDirection(session.direction)
    place(zombie, x, y, z)
    zombie:setMovingSquareNow()
    return true
end

local function updateClimb(zombie, session, now)
    local marker = tonumber(zombie:getVariableString(Wall.progress))
    local edge = session.edge
    local alreadyOnRoof = zombie:getZ() >= edge.z + 1 and Wall.atTop(zombie, edge)
    if alreadyOnRoof then
        local top, reason = Wall.entranceGeometry(edge, session.route)
        return false, top and "landed" or reason
    end
    if now - session.started >= Wall.climbMs then return false, "climb timed out" end
    local frame = climbProgress(session, marker, now)
    if frame == nil then
        if now - session.started < 950 then return true end
        return false, "no animation progress in " .. zombie:getActionStateName()
    end
    local x, y, z = positionAt(session, frame / 100)
    local landed = z >= edge.z + 1 and Wall.atTopPosition(x, y, z, edge)
    if landed or frame >= 100 or now >= (session.checkAt or 0) then
        local top, reason = Wall.entranceGeometry(edge, session.route)
        if not top then return false, reason end
        session.checkAt = now + 150
    end
    session.frame = frame
    session.airborne = session.airborne or z > edge.z + 0.01
    zombie:setbClimbing(true)
    zombie:setCollidable(false)
    zombie:faceDirection(session.direction)
    local pathfinding = zombie:getPathFindBehavior2()
    if pathfinding:isGoalSound() then
        pathfinding:cancel()
        zombie:setPath2(nil)
    end
    zombie:setVariable("bPathfind", false)
    zombie:setVariable("bMoving", false)
    if landed then
        -- Settle inside the tile, away from the lip, before restoring movement.
        place(zombie, positionAt(session, 1))
        return false, "landed"
    end
    if frame < 100 then
        place(zombie, x, y, z)
        return true
    end
    return false, "animation ended outside the landing tile"
end

local function pursuedPlayer(zombie, now)
    local target = zombie:getTarget()
    local memory = pursuits[zombie]
    if target then
        if not instanceof(target, "IsoPlayer") or target:isDead() then
            pursuits[zombie] = nil
            return
        end
        if not memory or memory.player ~= target then
            memory = { player = target }
            pursuits[zombie] = memory
        end
        memory.expires = now + 7000
        return target
    end
    if memory and memory.expires > now and not memory.player:isDead() then return memory.player end
    pursuits[zombie] = nil
end

local function hasRoofPlayer(edge, now)
    if not edge or edge.expires <= now then return false end
    local player = roofPlayer(edge)
    return player and not player:isDead() and math.floor(player:getZ()) == edge.z + 1
end

local function chooseRoute(zombie, session, now)
    local player = pursuedPlayer(zombie, now)
    if player then return routes[playerKey(player)] end
    if zombie:getTarget() then return end
    -- A zombie already walking to the wall stays in the queue after losing sight.
    if session and hasRoofPlayer(session.route, now) then return session.route end

    local nearest, nearestDistance
    local x, y, z = zombie:getX(), zombie:getY(), zombie:getZ()
    for _, edge in pairs(routes) do
        local dx, dy = x - edge.x - 0.5, y - edge.y - 0.5
        local distance = dx * dx + dy * dy
        if distance <= Wall.recruitRadius * Wall.recruitRadius
            and (not nearestDistance or distance < nearestDistance)
            and math.abs(z - edge.z) < 0.1 and hasRoofPlayer(edge, now) then
            nearest, nearestDistance = edge, distance
        end
    end
    return nearest
end

local function addEntrances(route, left, right)
    route.entrances = { Wall.sideEdge(route, 0) }
    for _, offset in ipairs({-1, 1}) do
        local edge = Wall.sideEdge(route, offset)
        local enabled = offset == -1 and left or offset == 1 and right
        if enabled then route.entrances[#route.entrances + 1] = edge end
    end
    for _, edge in ipairs(route.entrances) do edge.key = Wall.edgeKey(edge) end
end

local function isBusy(edge, zombie, now)
    local claim = reservations[edge.key]
    local network = occupied[edge.key]
    return (claim and claim ~= zombie) or (network and network.expires > now)
end

local function chooseEntrance(route, zombie, session, now)
    local previous = session.edge
    if previous and not isBusy(previous, zombie, now) then
        if now < (session.edgeCheckAt or 0) then return previous end
        if Wall.entranceGeometry(previous, route) then
            session.edgeCheckAt = now + 500
            return previous
        end
    end
    local best, distance
    for _, edge in ipairs(route.entrances) do
        if not isBusy(edge, zombie, now) and Wall.entranceGeometry(edge, route) then
            local x, y = Wall.approach(edge)
            local dx, dy = zombie:getX() - x, zombie:getY() - y
            local candidate = dx * dx + dy * dy
            if not distance or candidate < distance then best, distance = edge, candidate end
        end
    end
    if best then session.edgeCheckAt = now + 500 end
    return best
end

function Climb.update(zombie)
    if not curve() then return false end
    local session = sessions[zombie]
    local onlineID, owner = zombie:getOnlineID(), zombie:isLocal()
    local action = zombie:getActionStateName()
    local now = getTimestampMs()
    local pursuit = pendingPursuit[zombie]
    if pursuit then
        if not owner or onlineID ~= pursuit.onlineID or now >= pursuit.expires
            or not Wall.upright(zombie) or zombie:getTarget() ~= pursuit.target then
            pendingPursuit[zombie] = nil
        elseif playable[action] then
            pendingPursuit[zombie] = nil
            if not pursuit.target:isDead() then zombie:pathToCharacter(pursuit.target) end
        end
    end
    local soundTurn = action == "turnalerted" and session and session.started and session.airborne
    local settlingObserver = session and session.observer and (session.settle or session.finishPending)
        and (action == "face-target" or action == "attack-network")
    if not Wall.upright(zombie) or (not playable[action] and not soundTurn and not settlingObserver) then
        if session then stop(zombie, session, false, "zombie interrupted in " .. action) end
        return false
    end

    if session and (session.onlineID ~= onlineID or session.observer == owner) then
        stop(zombie, session, false, "simulation owner or zombie changed")
        pursuits[zombie] = nil
        return false
    end
    if session then session.updated = now end
    if session and session.started then
        if session.observer then return true end
        local running, outcome = updateClimb(zombie, session, now)
        if running then return true end
        stop(zombie, session, not session.observer, outcome)
        return false
    end
    if not owner then
        local attempt = remote[onlineID]
        if attempt and now < attempt.expires and Wall.near(zombie, attempt.edge.x + 0.5, attempt.edge.y + 0.5, 2) then
            remote[onlineID] = nil
            sessions[zombie] = attempt
            local x, y = Wall.approach(attempt.edge)
            if Wall.atBase(zombie, attempt.edge) then x, y = zombie:getX(), zombie:getY() end
            prepareMotion(attempt, curve(), x, y)
            animate(zombie, attempt, now)
            Wall.log("Observer playing zombie " .. onlineID .. " climb at ledge " .. Wall.edgeKey(attempt.edge))
            return true
        end
        return false
    end

    local route = chooseRoute(zombie, session, now)
    if not hasRoofPlayer(route, now)
        or math.abs(zombie:getZ() - route.z) >= 0.1
        or not Wall.near(zombie, route.x + 0.5, route.y + 0.5, Wall.radius) then
        if session then stop(zombie, session, true) end
        return false
    end
    if session and session.route ~= route then
        stop(zombie, session, false)
        session = nil
    end
    if not session then
        session = { route = route, onlineID = onlineID, observer = false, updated = now }
        sessions[zombie] = session
    end
    if session.token then
        if now < session.waitUntil then return true end
        if not route.startTimedOut then
            route.startTimedOut = true
            Wall.log("No server approval for zombie " .. onlineID .. " at ledge " .. session.key)
        end
        session.token = nil
        session.retryAt = now + 1200
        if reservations[session.key] == zombie then reservations[session.key] = nil end
        return false
    end
    if now < (session.retryAt or 0) then return false end

    local edge = chooseEntrance(route, zombie, session, now)
    if not edge then return true end
    if edge ~= session.edge then
        session.edge, session.key, session.repathAt = edge, edge.key, nil
    end
    if not route.hasPursuer then
        route.hasPursuer = true
        Wall.log("Local zombie " .. onlineID .. " following ledge " .. session.key)
    end

    local x, y = Wall.approach(edge)
    if not Wall.atBase(zombie, edge) or not Wall.near(zombie, x, y, 0.42) then
        if now >= (session.repathAt or 0) then
            session.repathAt = now + 1000
            zombie:pathToLocationF(x, y, edge.z)
        end
        return true
    end
    if not Wall.entranceGeometry(edge, route) then
        session.edgeCheckAt = nil
        return true
    end
    reservations[session.key] = zombie
    if not isClient() then
        if begin(zombie, session, now) then return true end
        stop(zombie, session, true)
        return false
    end

    local simulator = zombie:getOwnerPlayer()
    if not simulator or onlineID < 0 then
        stop(zombie, session, false)
        return false
    end
    nextToken = nextToken % 2147483647 + 1
    session.token, session.waitUntil = nextToken, now + 1500
    sendClientCommand(simulator, Wall.module, "Start",
        { zombie = onlineID, token = nextToken, route = route.id, player = route.player, offset = edge.offset })
    return true
end

function Climb.ledgeUp(player, x, y, z, dx, dy)
    local edge = Wall.edge({ x = x, y = y, z = z, dx = dx, dy = dy })
    if not edge then return end
    local key = Wall.edgeKey(edge)
    if not Wall.atTop(player, edge) then
        Wall.log("Ledge-up ended off the upper landing at " .. key)
        return
    end
    local top, reason = Wall.geometry(edge)
    if not top then
        Wall.log("Client rejected ledge " .. key .. " (" .. reason .. ")")
        return
    end
    if isClient() then
        Wall.log("Sending ledge " .. key .. " to the server")
        sendClientCommand(player, Wall.module, "LedgeUp", edge)
    else
        edge.expires = getTimestampMs() + Wall.routeMs
        edge.player = player
        local left = Wall.entranceGeometry(Wall.sideEdge(edge, -1), edge) ~= nil
        local right = Wall.entranceGeometry(Wall.sideEdge(edge, 1), edge) ~= nil
        addEntrances(edge, left, right)
        routes[player] = edge
    end
end

local function hookParkour()
    local action = KJLCClimbAction
    if not action or type(action.finish) ~= "function" or hookedAction == action then return end
    local finish = action.finish
    action.finish = function(self)
        local wasDone = self.phase == "done"
        local player, ledge = self.character, self.ledge
        finish(self)
        if wasDone or self.phase ~= "done" or not player or not ledge or ledge.anim ~= "KJLC_LedgeUp" then return end
        local ok, err = pcall(function()
            Climb.ledgeUp(player, ledge.sq:getX(), ledge.sq:getY(), ledge.z, ledge.d.dx, ledge.d.dy)
        end)
        if not ok then Wall.log("Ledge-up hook failed: " .. tostring(err)) end
    end
    hookedAction = action
    Wall.log("KineticsParkour ledge-up hook installed")
end

local function onCommand(module, command, args)
    if module ~= Wall.module or type(args) ~= "table" then return end
    local now = getTimestampMs()
    if command == "Route" then
        local edge = Wall.edge(args)
        if edge and Wall.integer(args.player, 0, 32767) and type(args.id) == "number" then
            local previous = routes[args.player]
            if not previous or args.id > previous.id then
                edge.player, edge.id, edge.expires = args.player, args.id, now + Wall.routeMs
                addEntrances(edge, args.left == true, args.right == true)
                routes[args.player] = edge
                RemoteParkour.confirm(edge, now)
                Wall.log("Received ledge " .. Wall.edgeKey(edge) .. " for player " .. edge.player)
            end
        end
        return
    end
    if not Wall.integer(args.zombie, 0, 32767) or type(args.id) ~= "number" then return end
    if command == "Busy" then
        for zombie, session in pairs(sessions) do
            if not session.started and session.onlineID == args.zombie and session.token == args.token
                and session.key == args.key and zombie:isLocal() then
                occupied[session.key] = { id = args.id, expires = now + Wall.climbMs }
                if reservations[session.key] == zombie then reservations[session.key] = nil end
                session.token = nil
                return
            end
        end
    elseif command == "End" then
        local busy = args.key and occupied[args.key]
        if busy and busy.id == args.id then occupied[args.key] = nil end
        local previous = seen[args.zombie]
        if not previous or args.id >= previous.id then
            seen[args.zombie] = { id = args.id, expires = now + Wall.climbMs }
        end
        if remote[args.zombie] and remote[args.zombie].id == args.id then remote[args.zombie] = nil end
        for zombie, session in pairs(sessions) do
            if session.onlineID == args.zombie and session.id == args.id then
                session.id = nil
                if session.observer and not zombie:isLocal() and Wall.upright(zombie)
                    and Wall.near(zombie, session.edge.x + 0.5, session.edge.y + 0.5, 3)
                    and (args.landed == true or not args.reason and session.last
                        and session.last.z >= session.edge.z + 0.95) then
                    if args.landed == true then
                        settleObserver(zombie, session, now, "confirmed End")
                    else
                        session.finishPending = true
                    end
                else
                    stop(zombie, session, true, args.reason or "server ended attempt")
                end
            end
        end
    elseif command == "Start" then
        local previous = seen[args.zombie]
        if previous and args.id <= previous.id then return end
        local edge = Wall.edge(args)
        if not edge then return end
        edge.player = args.player
        local key = Wall.edgeKey(edge)
        occupied[key] = { id = args.id, expires = now + Wall.climbMs }
        seen[args.zombie] = { id = args.id, expires = now + Wall.climbMs }
        for zombie, session in pairs(sessions) do
            if not session.observer and session.onlineID == args.zombie and session.token == args.token
                and session.route.id == args.route and session.key == key and zombie:isLocal() then
                session.id = args.id
                local began, reason
                if now >= session.waitUntil then
                    reason = "approval arrived after takeoff timeout"
                elseif not Wall.upright(zombie) or not playable[zombie:getActionStateName()] then
                    reason = "zombie interrupted before takeoff"
                else
                    began, reason = begin(zombie, session, now)
                end
                if not began then
                    Wall.log("Zombie " .. args.zombie .. " aborted at ledge " .. key
                        .. " (" .. reason .. ", progress 0%)")
                    local simulator = zombie:getOwnerPlayer()
                    if simulator then
                        sendClientCommand(simulator, Wall.module, "End", { zombie = args.zombie, id = args.id,
                            reason = "owner aborted climb" })
                    end
                    stop(zombie, session, true)
                else
                    Wall.log("Local zombie " .. args.zombie .. " started climbing at ledge " .. key)
                end
                return
            end
        end
        remote[args.zombie] = { edge = edge, key = key, onlineID = args.zombie, id = args.id,
            observer = true, expires = now + 1350 }
    end
end

Events.OnServerCommand.Add(onCommand)
Events.OnGameStart.Add(hookParkour)
hookParkour()
Events.OnTickEvenPaused.Add(function()
    RemoteParkour.beforePhysics(getTimestampMs())
end)
Events.OnTick.Add(function()
    local now = getTimestampMs()
    RemoteParkour.update(now)
    for zombie, landing in pairs(landedZombies) do
        if now >= landing.expires or zombie:getOnlineID() ~= landing.id or zombie:isDead() then
            landedZombies[zombie] = nil
        else
            local z = zombie:getZ()
            if z < landing.roofZ - 0.05 then
                local target = zombie:getTarget()
                Wall.log(string.format("Zombie %d left roof after %s climb (Z %.2f -> %.2f, state %s, local owner %s, target Z %s)",
                    landing.id, landing.observer and "observed" or "owned", landing.z, z, zombie:getActionStateName(),
                    tostring(zombie:isLocal()), target and string.format("%.2f", target:getZ()) or "none"))
                landedZombies[zombie] = nil
            else
                landing.z = z
            end
        end
    end
    for zombie, session in pairs(sessions) do
        if now - (session.updated or session.started) >= 1600 then
            stop(zombie, session, false, "zombie stopped updating")
        elseif session.started then
            if session.observer then
                if zombie:isLocal() or zombie:getOnlineID() ~= session.onlineID or not Wall.upright(zombie) then
                    stop(zombie, session, false, "observer lost zombie or ownership changed")
                else
                    local running, outcome = updateObserver(zombie, session, now)
                    if running then revealClimber(zombie, session) else stop(zombie, session, false, outcome) end
                end
            else
                -- The temporary physics flag must be off by render time.
                zombie:setbClimbing(false)
                if session.airborne and zombie:isLocal() and zombie:getActionStateName() == "turnalerted" then
                    zombie:faceDirection(session.direction)
                end
                revealClimber(zombie, session)
            end
        end
    end
    for id, edge in pairs(routes) do if now >= edge.expires then routes[id] = nil end end
    for id, attempt in pairs(remote) do if now >= attempt.expires then remote[id] = nil end end
    for id, attempt in pairs(seen) do if now >= attempt.expires then seen[id] = nil end end
    for key, attempt in pairs(occupied) do if now >= attempt.expires then occupied[key] = nil end end
end)
if Events.OnDisconnect then
    Events.OnDisconnect.Add(function()
        for zombie in pairs(sessions) do Climb.forget(zombie) end
        routes, remote, seen, occupied = {}, {}, {}, {}
        pursuits = setmetatable({}, { __mode = "k" })
        pendingPursuit = setmetatable({}, { __mode = "k" })
        landedZombies = setmetatable({}, { __mode = "k" })
        RemoteParkour.reset()
    end)
end

return Climb
