-- Clean and tall vaults adapted from Relentless Sprinters Tweaked (Workshop 3800859173).
local Vault = {}

local FENCE_BRANCH = "RegionManagerFenceVault"
local WINDOW_VAULT = "RegionManagerWindowVault"
local OBSTACLE_CHECK_INTERVAL_TICKS = 10
local START_TIMEOUT_MS = 900
local RETRY_MS = 1200
local EDGE_REACH = 0.45

local canStart = { idle = true, lunge = true, ["lunge-network"] = true,
    pathfind = true, ["walktoward-network"] = true }
local moving = { lunge = true, ["lunge-network"] = true, pathfind = true,
    walktoward = true, ["walktoward-network"] = true }
local wireMaterials = { MetalWire = true, MetalBars = true, MetalPlates = true }
local sessions = setmetatable({}, { __mode = "k" })

local function edgeAhead(zombie)
    local origin = zombie:getSquare()
    if not origin then return end

    local dir = zombie:getCardinalDirection()
    local north = dir == IsoDirections.N or dir == IsoDirections.S
    local reverse = dir == IsoDirections.S or dir == IsoDirections.E
    local gap
    if dir == IsoDirections.N then
        gap = zombie:getY() - origin:getY()
    elseif dir == IsoDirections.S then
        gap = origin:getY() + 1 - zombie:getY()
    elseif dir == IsoDirections.W then
        gap = zombie:getX() - origin:getX()
    elseif dir == IsoDirections.E then
        gap = origin:getX() + 1 - zombie:getX()
    else
        return
    end
    if gap > EDGE_REACH then return end

    local destination = origin:getAdjacentSquare(dir)
    if not destination or not destination:TreatAsSolidFloor() or destination:isSolid()
        or destination:isSolidTrans() or not origin:isOutside() or not destination:isOutside() then
        return
    end

    -- The west and north edge flags live on the tile east or south of the boundary.
    local edge = reverse and destination or origin
    local tall = north and IsoFlagType.TallHoppableN or IsoFlagType.TallHoppableW
    local low = north and IsoFlagType.HoppableN or IsoFlagType.HoppableW
    local window = north and IsoFlagType.WindowN or IsoFlagType.WindowW
    local transparent = north and IsoFlagType.WallNTrans or IsoFlagType.WallWTrans
    local collision = north and IsoFlagType.collideN or IsoFlagType.collideW
    local above = getCell():getGridSquare(edge:getX(), edge:getY(), edge:getZ() + 1)
    if above and above:has(collision) then return end

    local objects = edge:getObjects()
    local fence
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        local props = object:getProperties()
        if props and (props:has(window) or (props:has(low) and not props:has(tall))) then
            return
        end
        if props and (props:has(tall)
            or (props:has(transparent) and wireMaterials[props:get("Material")])) then
            fence = object
        end
    end
    if fence then return { origin = origin, fence = fence, dir = dir } end
end

local function breachWindow(zombie, session, window)
    if window:getObjectIndex() < 0 or not window:getSquare()
        or window:IsOpen() or window:isSmashed() or window:isInvincible() or window:isBarricaded() then
        return
    end
    session.window = window
    if isClient() then
        window:smashWindow()
    else
        window:Damage(window:getHealth())
    end
    if window:isSmashed() then window:addBrokenGlass(zombie) end
    return true
end

local function obstacleCheckDue(session, tick)
    if tick < (session.nextObstacleTick or 0) then return false end
    session.nextObstacleTick = tick + OBSTACLE_CHECK_INTERVAL_TICKS
    return true
end

function Vault.forget(zombie)
    if not zombie or not sessions[zombie] then return end
    sessions[zombie] = nil
    zombie:clearVariable(FENCE_BRANCH)
    zombie:clearVariable(WINDOW_VAULT)
end

local function startTall(zombie, session, action, now)
    local edge = session.edge
    if now >= session.startBy or not edge or edge.origin ~= zombie:getSquare()
        or edge.fence:getObjectIndex() < 0 then
        session.startBy = nil
        session.retryAt = now + RETRY_MS
        zombie:setVariable(FENCE_BRANCH, "clean")
        return false
    end

    if canStart[action] and not session.issued then
        session.issued = true
        zombie:faceDirection(edge.dir)
        zombie:setVariable(FENCE_BRANCH, "tall")
        ClimbOverFenceState.instance():setParams(zombie, edge.dir)
        zombie:reportEvent("EventClimbFence")
    end
    return true
end

function Vault.update(zombie, tick)
    local session = sessions[zombie]
    local sprinter = zombie:getSpeedType() == 1
    if not session and not sprinter then return false end

    local action = zombie:getActionStateName()
    local crossing = action == "climbfence" or action == "climbwindow"
    if zombie:isDead() or zombie:isCrawling() or zombie:isRagdoll() or zombie:isKnockedDown()
        or zombie:getVariableBoolean("Bandit")
        or not (sprinter or crossing) then
        Vault.forget(zombie)
        return false
    end

    if not session then
        session = {}
        sessions[zombie] = session
        zombie:setVariable(WINDOW_VAULT, true)
    end

    local options = SandboxVars and SandboxVars.RegionManager
    local fenceVaults = not options or options.SprinterFenceVaults ~= false
    -- Let a fence animation already in progress finish on its original branch.
    if session.fenceVaults ~= fenceVaults and not (action == "climbfence" and session.fenceVaults) then
        session.fenceVaults = fenceVaults
        session.startBy, session.edge, session.remotePlayed = nil, nil, nil
        if fenceVaults then
            zombie:setVariable(FENCE_BRANCH, "clean")
        else
            zombie:clearVariable(FENCE_BRANCH)
        end
    end

    local localOwner = zombie:isLocal()
    if session.localOwner ~= localOwner then
        -- A handoff invalidates a queued decision. An animation already playing can finish.
        session.localOwner = localOwner
        session.startBy, session.edge, session.window, session.remotePlayed = nil, nil, nil, nil
        if session.fenceVaults and not crossing then zombie:setVariable(FENCE_BRANCH, "clean") end
    end

    if crossing then
        if session.fenceVaults and action == "climbfence" then
            if zombie:getVariableString(FENCE_BRANCH) ~= "tall" then
                local outcome = zombie:getVariableString("ClimbFenceOutcome")
                if not zombie:getVariableBoolean("ClimbFenceStarted")
                    and not localOwner and outcome == "" then
                    zombie:setVariable("ClimbFenceOutcome", "success")
                end
            end
        end
        session.crossed = true
        session.startBy = nil
        return true
    end

    if session.crossed then
        if session.fenceVaults then zombie:setVariable(FENCE_BRANCH, "clean") end
        session.crossed, session.edge = nil, nil
        session.retryAt = getTimestampMs() + RETRY_MS
    end

    local thumping = action == "thump"
    local target = thumping and zombie:getThumpTarget()
    if target and instanceof(target, "IsoWindow") then
        session.edge = nil
        if localOwner and session.window ~= target and obstacleCheckDue(session, tick) then
            return breachWindow(zombie, session, target) == true
        end
        return false
    end
    session.window = nil
    if not session.fenceVaults then return false end

    local ownerCrossing = not localOwner and zombie:getRealState() == "climbfence"
    if not ownerCrossing then session.remotePlayed = nil end
    if not session.startBy and not thumping and not moving[action] and not ownerCrossing then return false end

    local now = getTimestampMs()
    if session.startBy then
        if not localOwner and not ownerCrossing then
            session.startBy = nil
            zombie:setVariable(FENCE_BRANCH, "clean")
            return false
        end
        return startTall(zombie, session, action, now)
    end
    if now < (session.retryAt or 0) then return false end

    if localOwner or (ownerCrossing and not session.edge) or obstacleCheckDue(session, tick) then
        session.edge = edgeAhead(zombie)
    end
    local edge = session.edge
    if not edge or edge.origin ~= zombie:getSquare() or (target and target ~= edge.fence) then return false end
    if not localOwner and (not ownerCrossing or session.remotePlayed) then return false end

    session.remotePlayed = not localOwner
    session.startBy = now + START_TIMEOUT_MS
    session.issued = false
    if thumping then
        -- The thump graph exits to idle when it loses its target.
        zombie:setThumpTarget(nil)
    elseif action == "walktoward" then
        zombie:setVariable("bMoving", false)
        zombie:changeState(ZombieIdleState.instance())
    end
    return startTall(zombie, session, action, now)
end

return Vault
