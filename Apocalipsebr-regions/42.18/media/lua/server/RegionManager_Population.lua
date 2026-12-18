-- Server-authoritative, bounded population control. No chunk loading requests.
if not isServer() then return end
require "RegionManager_Config"
require "RegionManager_ZombieModules"
require "RegionManager_PopulationObserver"

RegionManager.Population = {}
local Population = RegionManager.Population
local C = RegionManager.Config.Population
local Observer = RegionManager.PopulationObserver
local ZombieModules = RegionManager.ZombieModules
local jobs, registry = {}, nil
local active, background, turn
local saved, lastSpawn = nil, -math.huge
local pendingDespawn
-- Neither side of this reverse index keeps a zombie or region alive. In
-- particular, its values must never contain entries that point back to zombies.
local memberships = setmetatable({}, {__mode="k"})
local deaths, deathHead, deathTail, deathQueued = {}, 1, 0, {}
local function resetRuntime()
    registry, jobs = nil, {}
    active, background, turn = {}, {}, 0
    pendingDespawn = nil
    memberships = setmetatable({}, {__mode="k"})
    deaths, deathHead, deathTail, deathQueued = {}, 1, 0, {}
end

local function enqueue(queue, job)
    if queue.tail then queue.tail.nextJob = job
    else queue.head = job end
    queue.tail = job
end

local function dequeue(queue)
    local job = queue.head
    queue.head, job.nextJob = job.nextJob, nil
    if not queue.head then queue.tail = nil end
    return job
end
local directions = {{1,0,0},{0,1,0},{-1,0,0},{0,-1,0},
    {0,-1,1},{-1,0,1},{0,1,-1},{1,0,-1}}

local function finite(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function number(value, fallback, low, high)
    if not finite(value) then return fallback end
    return math.max(low, math.min(high, value))
end

local function contains(b, x, y)
    return x >= b.minX and x <= b.maxX and y >= b.minY and y <= b.maxY
end

local function near(b, x, y, radius)
    local dx = math.max(b.minX - x, 0, x - b.maxX)
    local dy = math.max(b.minY - y, 0, y - b.maxY)
    return dx * dx + dy * dy <= radius * radius
end

local function key(x, y, z) return x .. ":" .. y .. ":" .. z end
local function now() return getTimestampMs() end

-- Only permanent negative terrain observations are persisted. Eight row masks
-- per 8x8 chunk/floor; no retained squares, eviction, or world-sized sweeps.
local function waterSlot(x, y, z)
    return key(math.floor(x / 8), math.floor(y / 8), z), y % 8 + 1, 2 ^ (x % 8)
end

local function knownWater(x, y, z)
    local chunk, row, bit = waterSlot(x,y,z)
    local rows = saved.water[chunk]
    return rows and math.floor((rows[row] or 0) / bit) % 2 == 1
end

local function squareAt(cell, x, y, z)
    if knownWater(x,y,z) then return nil end
    local square = cell:getGridSquare(x,y,z)
    if square and square:isWaterSquare() then
        local chunk, row, bit = waterSlot(x,y,z)
        local rows = saved.water[chunk]
        if not rows then rows = {}; saved.water[chunk] = rows end
        rows[row] = (rows[row] or 0) + bit
        saved.waterCount = saved.waterCount + 1
        return nil
    end
    return square
end

-- PZ's Kahlua provides pairs(), but does not provide Lua's global next().
-- Retain the iterator triple so each call visits only one table entry.
local function tableCursor(values)
    local iterator, state, control = pairs(values)
    return function()
        local id, value = iterator(state, control)
        control = id
        return id, value
    end
end

local function policy(zone)
    local p, b = zone.properties, zone.bounds
    if not p or not b or p.noZombies or not finite(p.zombiePopulationTarget)
        or p.zombiePopulationTarget <= 0 then return nil end
    for _, name in ipairs({"minX", "maxX", "minY", "maxY"}) do
        if not finite(b[name]) or b[name] < 0 or b[name] ~= math.floor(b[name]) then return nil end
    end
    if b.maxX < b.minX or b.maxY < b.minY then return nil end
    local target = math.floor(math.min(p.zombiePopulationTarget, C.MaxTarget))
    if target <= 0 then return nil end
    return {
        target = target, z = 0, bounds = b,
        budget = math.floor(number(p.zombiePopulationBudget, target, 0, C.MaxLifetimeBudget)),
        respawn = p.zombieRespawn == true,
        interval = number(p.zombiePopulationInterval, C.IntervalSeconds, 1, 86400) * 1000
    }
end

local function suspend(job, time, reason)
    if job.lastLoggedReason ~= reason then
        RegionManager.Log("Population", job.id .. ": paused (" .. reason .. ")")
        job.lastLoggedReason = reason
    end
    job.phase, job.nextAt, job.reason = "idle", time + C.RetryMs, reason
    job.search, job.path, job.validated, job.candidate = nil, nil, nil, nil
    job.playerId = nil
end

local function removeMember(job, zombie)
    local entry = job.positions[zombie]
    if not entry then return end
    local members, index = job.members, entry.index
    local last = members[#members]
    members[index] = last
    members[#members] = nil
    if index <= #members then last.index = index end
    job.positions[zombie] = nil
    local regions = memberships[zombie]
    if regions then regions[job] = nil end
    job.count = #members
end

local function remember(job, zombie)
    if not zombie or not instanceof(zombie,"IsoZombie") or zombie:isDead()
        or math.floor(zombie:getZ()) ~= job.policy.z
        or not contains(job.policy.bounds,math.floor(zombie:getX()),math.floor(zombie:getY())) then return end
    local entry = job.positions[zombie]
    if entry then
        entry.onlineId, entry.outfitId = zombie:getOnlineID(), zombie:getPersistentOutfitID()
    else
        entry = {zombie=zombie,index=#job.members+1,onlineId=zombie:getOnlineID(),outfitId=zombie:getPersistentOutfitID()}
        job.members[entry.index], job.positions[zombie] = entry, entry
    end
    local regions = memberships[zombie]
    if not regions then regions = setmetatable({}, {__mode="k"}); memberships[zombie] = regions end
    regions[job] = true
    job.count = #job.members
end

local function detachMemberships(zombie)
    local regions = memberships[zombie]
    if not regions then return end
    -- Detach the reverse set before traversing it: removals and later reuse of
    -- this zombie must not mutate a suspended Kahlua pairs iterator.
    memberships[zombie] = nil
    return {zombie=zombie,cursor=tableCursor(regions),
        onlineId=zombie:getOnlineID(),outfitId=zombie:getPersistentOutfitID()}
end

local function queueMembershipRemoval(zombie)
    if deathQueued[zombie] then return end
    local event = detachMemberships(zombie)
    if not event then return end
    deathTail = deathTail + 1
    deaths[deathTail] = event
    deathQueued[zombie] = true
end

Population.OnZombieDead = queueMembershipRemoval

local function removeNextMembership(event)
    local job = event.cursor()
    if not job then return false end
    local entry = job.positions[event.zombie]
    if entry and entry.onlineId == event.onlineId and entry.outfitId == event.outfitId then
        removeMember(job,event.zombie)
    end
    return true
end

local function drainDeaths()
    -- A death in many overlapping regions cannot cause an unbounded event loop.
    for _ = 1, C.DeathMembershipsPerTick do
        local event = deaths[deathHead]
        if not event then return end
        if not removeNextMembership(event) then
            deathQueued[event.zombie], deaths[deathHead] = nil, nil
            deathHead = deathHead + 1
            if deathHead > deathTail then deaths, deathHead, deathTail = {}, 1, 0 end
        end
    end
end

local function playerFor(job, id)
    id = id or job.playerId
    local p = id and getPlayerByOnlineID(id)
    if not p or p:isDead() or not p:getSquare() then return nil end
    if math.abs(math.floor(p:getZ()) - job.policy.z) > 2
        or not near(job.policy.bounds, p:getX(), p:getY(), C.ActivationDistance) then return nil end
    return p
end

local function chunkBounds(b, cx, cy)
    return {minX=math.max(b.minX,cx*8), maxX=math.min(b.maxX,cx*8+7),
        minY=math.max(b.minY,cy*8), maxY=math.min(b.maxY,cy*8+7)}
end

local chunkDirections = {{1,0},{0,1},{-1,0},{0,-1}}

local function enqueueChunk(w, cx, cy, playerId)
    local id = cx .. ":" .. cy
    if w.seen[id] then return end
    w.seen[id] = true
    w.queue[#w.queue+1] = {cx=cx,cy=cy,id=id,playerId=playerId}
end

-- Flood only from nearby players through loaded chunks. Individual routes
-- still need a live square-by-square check before placement.
local function coverage(job, cell)
    local w, b = job.watch, job.policy.bounds
    if not w then
        w = {playerIndex=0, index=1, queue={}, seen={}, tiles=0, chunks={}, loaded={},
            minX=job.cxMin-1, maxX=job.cxMax+1, minY=job.cyMin-1, maxY=job.cyMax+1}
        job.watch = w
    end
    if w.playerIndex then
        local players = getOnlinePlayers()
        for _ = 1, C.PlayersPerStep do
            if w.playerIndex >= players:size() then
                w.playerIndex = nil
                break
            end
            local p = players:get(w.playerIndex)
            w.playerIndex = w.playerIndex+1
            if p and not p:isDead() and near(b,p:getX(),p:getY(),C.ActivationDistance) then
                local cx, cy = math.floor(p:getX()/8), math.floor(p:getY()/8)
                w.minX, w.maxX = math.min(w.minX,cx-1), math.max(w.maxX,cx+1)
                w.minY, w.maxY = math.min(w.minY,cy-1), math.max(w.maxY,cy+1)
                enqueueChunk(w,cx,cy,p:getOnlineID())
            end
        end
        if w.playerIndex then return end
    end
    for _ = 1, C.ChunkProbesPerStep do
        local chunk = w.queue[w.index]
        if not chunk or w.tiles == job.area then
            job.loadedChunks, job.loadedTiles, job.loadedSet = w.chunks, w.tiles, w.loaded
            job.loadedTarget = math.floor(job.policy.target*w.tiles/job.area)
            job.hasNearbyPlayer = #w.queue > 0 or w.entered == true
            job.watch = nil
            return
        end
        w.index = w.index+1
        local cx, cy = chunk.cx, chunk.cy
        if cell:getChunkForGridSquare(cx*8,cy*8,job.policy.z) then
            if cx >= job.cxMin and cx <= job.cxMax and cy >= job.cyMin and cy <= job.cyMax then
                local part = chunkBounds(b,cx,cy)
                part.cx, part.cy, part.id = cx, cy, chunk.id
                w.tiles = w.tiles + (part.maxX-part.minX+1)*(part.maxY-part.minY+1)
                w.chunks[#w.chunks+1] = part
                w.loaded[chunk.id] = chunk.playerId
                if job.loadedSet and not job.loadedSet[chunk.id] then
                    w.expanded = true
                    local fresh = job.fresh
                    if not fresh.pending[chunk.id] then
                        fresh.pending[chunk.id] = true
                        enqueue(fresh,{chunk=part})
                    end
                end
            end
            for _, d in ipairs(chunkDirections) do
                local x, y = cx+d[1], cy+d[2]
                if x >= w.minX and x <= w.maxX and y >= w.minY and y <= w.maxY then enqueueChunk(w,x,y,chunk.playerId) end
            end
        end
    end
end

local function walkable(square, occupied)
    return square and (square:TreatAsSolidFloor() or square:HasStairs())
        and square:isFree(occupied) and not square:isVehicleIntersecting()
end

local function spawnable(square)
    return walkable(square,true) and not square:HasStairs()
end

local function edge(a, b)
    if not walkable(a,false) or not walkable(b,false) then return false end
    local dx,dy,dz = b:getX()-a:getX(), b:getY()-a:getY(), b:getZ()-a:getZ()
    if dz ~= 0 then
        -- Only actual top-stair/landing connections change floors. No falling,
        -- arbitrary vertical neighbors or shortcuts through ceilings.
        local lower, upper = a, b
        if dz < 0 then lower, upper = b, a end
        if not ((lower:HasStairTopNorth() and upper:getX() == lower:getX() and upper:getY() == lower:getY()-1)
            or (lower:HasStairTopWest() and upper:getX() == lower:getX()-1 and upper:getY() == lower:getY())) then return false end
    end
    -- Unlike physical collision, the engine path matrix permits windows and
    -- canPath door/low-fence edges. Both endpoints remain live and loaded.
    return not a:testPathFindAdjacent(nil,dx,dy,dz)
        and not b:testPathFindAdjacent(nil,-dx,-dy,-dz)
end

-- Greedy best-first: any route is sufficient. Each coordinate is enqueued
-- once, with a bounded heap instead of flooding an expanding BFS diamond.
local function push(search, node)
    local heap = search.heap
    local i = #heap + 1
    while i > 1 do
        local parent = math.floor(i / 2)
        if heap[parent].score <= node.score then break end
        heap[i], i = heap[parent], parent
    end
    heap[i] = node
end

local function pop(search)
    local heap = search.heap
    if #heap == 0 then return nil end
    local first, last = heap[1], table.remove(heap)
    if #heap > 0 then
        local i = 1
        while i * 2 <= #heap do
            local child = i * 2
            if child < #heap and heap[child+1].score < heap[child].score then child = child+1 end
            if last.score <= heap[child].score then break end
            heap[i], i = heap[child], child
        end
        heap[i] = last
    end
    return first
end

local function excluded(zone, x, y, z, ownId)
    if not zone.bounds or not contains(zone.bounds, x, y) then return false end
    if zone.properties and zone.properties.noZombies then
        return (zone.region and zone.region.z or 0) == z
    end
    -- One deterministic owner of overlapping spawn locations.
    local other = policy(zone)
    return other ~= nil and zone.region and tostring(zone.region.id) < ownId
end

local function nextCandidate(job, time)
    job.search, job.path, job.validated = nil, nil, nil
    job.safetyStart, job.safetyCount = nil, nil
    job.attempts = (job.attempts or 0) + 1
    if job.attempts > C.PlacementAttempts then
        suspend(job, time, "no valid placement")
        return
    end
    local b = job.policy.bounds
    if job.loadedTiles < job.area then
        b = job.loadedChunks[ZombRand(#job.loadedChunks)+1]
    end
    job.candidate = {x = ZombRand(b.minX, b.maxX + 1), y = ZombRand(b.minY, b.maxY + 1)}
    local id = math.floor(job.candidate.x/8) .. ":" .. math.floor(job.candidate.y/8)
    local coveragePlayer = job.loadedSet[id]
    if coveragePlayer and playerFor(job,coveragePlayer) then job.playerId = coveragePlayer end
    if knownWater(job.candidate.x,job.candidate.y,job.policy.z) then
        -- One random sample per scheduled step, even for all-water regions.
        -- Skip exclusion scans as well as engine queries for known water.
        job.phase = "candidate"
        return
    end
    job.exclusionCursor, job.phase = tableCursor(registry), "exclusions"
end

local function startSearch(job, p, time)
    local c = job.candidate
    local node = {x=c.x,y=c.y,z=job.policy.z,score=0}
    job.search = {heap={node},seen={[key(node.x,node.y,node.z)]=true},size=1,
        tx=math.floor(p:getX()),ty=math.floor(p:getY()),tz=math.floor(p:getZ()),expanded=0}
    job.phase = "search"
end

local function search(job, cell, p, time)
    local s = job.search
    if math.floor(p:getX()) ~= s.tx
        or math.floor(p:getY()) ~= s.ty or math.floor(p:getZ()) ~= s.tz then
        nextCandidate(job, time)
        return
    end
    local probes = 0
    for _ = 1, C.PathNodesPerStep do
        local node = s.active or pop(s)
        if not node then nextCandidate(job,time); return end
        local square = squareAt(cell,node.x,node.y,node.z)
        if walkable(square, false) then
            if node.x == s.tx and node.y == s.ty and node.z == s.tz then
                job.path, job.validated, job.phase = node, {}, "validatePath"
                return
            end
            s.active = node
            while (s.direction or 1) <= #directions do
                if probes >= C.PathProbesPerStep then return end
                local index = s.direction or 1
                local d = directions[index]
                s.direction = index + 1
                local x,y,z = node.x+d[1],node.y+d[2],node.z+d[3]
                local k = key(x,y,z)
                local b = job.policy.bounds
                if not s.seen[k] and x >= b.minX - C.ActivationDistance and x <= b.maxX + C.ActivationDistance
                    and y >= b.minY - C.ActivationDistance and y <= b.maxY + C.ActivationDistance
                    and math.abs(z-job.policy.z) <= 2
                    and (index ~= 5 or square:HasStairTopNorth())
                    and (index ~= 6 or square:HasStairTopWest()) then
                    probes = probes + 1
                    local adjacent = squareAt(cell,x,y,z)
                    if edge(square, adjacent) then
                        if s.size >= C.MaxPathNodes then nextCandidate(job, time); return end
                        local added = {x=x,y=y,z=z,parent=node,
                            score=math.abs(x-s.tx)+math.abs(y-s.ty)+4*math.abs(z-s.tz)}
                        s.size = s.size + 1
                        s.seen[k] = true
                        push(s,added)
                    end
                end
            end
        end
        s.active, s.direction = nil, nil
        s.expanded = s.expanded + 1
    end
end

local function validatePath(job, cell, time)
    for _ = 1, C.PathNodesPerStep do
        local node = job.path
        local square = squareAt(cell,node.x,node.y,node.z)
        if not walkable(square, false) then nextCandidate(job,time); return end
        if node.parent and not edge(square, squareAt(cell,node.parent.x,node.parent.y,node.parent.z)) then
            nextCandidate(job,time); return
        end
        job.validated[key(node.x,node.y,node.z)] = true
        job.path = node.parent
        if not job.path then
            job.search = nil
            job.safetyIndex, job.safetyCount, job.phase = 0, nil, "playerSafety"
            return
        end
    end
end

local function startCensus(job, time)
    local b = job.policy.bounds
    if not job.scanStarted then
        job.scanStarted = time
        job.lastCensusLogAt = time
        job.cxMin, job.cxMax = math.floor(b.minX/8), math.floor(b.maxX/8)
        job.cyMin, job.cyMax = math.floor(b.minY/8), math.floor(b.maxY/8)
        job.area = (b.maxX-b.minX+1)*(b.maxY-b.minY+1)
    end
    -- The rolling square cursor retains no squares or lists. Only the region's
    -- deduplicated members array retains live zombie references.
    job.census = {chunks=job.loadedChunks,chunkIndex=1,tiles=0,started=time}
    if not job.ready then
        job.lastLoggedReason = nil
        RegionManager.Log("Population", job.id .. ": starting initial population bookkeeping, target=" .. job.policy.target)
    end
end

local function pruneTarget(job)
    -- During discovery the configured target is an upper bound on the final
    -- loaded target. A partially discovered footprint can still grow.
    if not job.loadedTarget or (job.watch and job.watch.expanded) then return job.policy.target end
    return job.loadedTarget
end

local function logCensus(job, time, message)
    local scan = job.census
    local targetLabel = job.loadedTarget and not (job.watch and job.watch.expanded)
        and "loaded target" or "coverage pending"
    RegionManager.Log("Population", job.id .. ": " .. message .. ", tracked " .. #job.members
        .. "/" .. pruneTarget(job) .. " (" .. targetLabel .. "), configuredTarget=" .. job.policy.target
        .. ", loadedTiles=" .. (job.loadedTiles or job.watch.tiles) .. "/" .. job.area
        .. ", tiles=" .. scan.tiles .. ", elapsedMs=" .. (time-scan.started)
        .. ", despawned=" .. (job.despawned or 0))
    job.lastCensusLogAt = time
end

local function budgetSpent(started, budgetMs)
    local elapsed = now()-started
    return elapsed < 0 or elapsed >= budgetMs
end

local function covered(job, id)
    return (job.loadedSet and job.loadedSet[id]) or (job.watch and job.watch.loaded[id])
end

local function scanChunk(job, cell, scan, chunk, started)
    if covered(job,chunk.id) and cell:getChunkForGridSquare(chunk.cx*8,chunk.cy*8,job.policy.z) then
        scan.x, scan.y = scan.x or chunk.minX, scan.y or chunk.minY
        repeat
            local square = squareAt(cell,scan.x,scan.y,job.policy.z)
            local list = square and square:getMovingObjects()
            -- Work backward so despawning a scanned zombie between turns
            -- cannot shift an unscanned zombie past the cursor.
            if list then
                local last = list:size()-1
                scan.index = math.min(scan.index or last,last)
            end
            while list and scan.index >= 0 do
                remember(job,list:get(scan.index))
                scan.index = scan.index-1
                -- Always advance at least one entry after reopening a crowded square.
                if budgetSpent(started,C.CensusBudgetMs) then return false end
            end
            scan.index = nil
            job.census.tiles = job.census.tiles + 1
            scan.x = scan.x + 1
            if scan.x > chunk.maxX then
                scan.x, scan.y = chunk.minX, scan.y+1
                if scan.y > chunk.maxY then break end
            end
            if budgetSpent(started,C.CensusBudgetMs) then return false end
        until false
    end
    scan.x, scan.y, scan.index = nil, nil, nil
    return true
end

local function census(job, cell, time)
    local scan, fresh = job.census, job.fresh
    scan.chunks = scan.chunks or job.loadedChunks or (job.watch and job.watch.chunks)
    if time-job.lastCensusLogAt >= 5000 and (fresh.head or (scan.chunks and #scan.chunks > 0)) then
        logCensus(job,time,"population scan progress")
    end
    local started = now()
    -- Alternate when streaming adds work so the regular pass still completes.
    if fresh.head and not fresh.lastTurn then
        fresh.lastTurn = true
        repeat
            local chunk = fresh.head.chunk
            if not scanChunk(job,cell,fresh,chunk,started) then return end
            dequeue(fresh)
            fresh.pending[chunk.id] = nil
        until not fresh.head or budgetSpent(started,C.CensusBudgetMs)
        return
    end
    fresh.lastTurn = false
    if not scan.chunks or #scan.chunks == 0 then
        scan.chunks = job.loadedChunks
        return
    end
    repeat
        local chunk = scan.chunks[scan.chunkIndex]
        if not chunk then
            if not job.loadedChunks then return end
            local completedAt = now()
            if not job.ready then
                logCensus(job,completedAt,"initial population scan complete")
                job.ready = true
            end
            startCensus(job,completedAt)
            return
        end
        if not scanChunk(job,cell,scan,chunk,started) then return end
        scan.chunkIndex = scan.chunkIndex + 1
    until budgetSpent(started,C.CensusBudgetMs)
end

local function memberSquare(job, cell, entry)
    local zombie = entry.zombie
    if zombie:isDead() or zombie:getOnlineID() ~= entry.onlineId
        or zombie:getPersistentOutfitID() ~= entry.outfitId
        or math.floor(zombie:getZ()) ~= job.policy.z
        or not contains(job.policy.bounds,math.floor(zombie:getX()),math.floor(zombie:getY())) then return nil end
    local square = zombie:getCurrentSquare()
    if not square then return nil end
    local x, y, z = square:getX(), square:getY(), square:getZ()
    local chunkId = math.floor(x/8) .. ":" .. math.floor(y/8)
    if covered(job,chunkId) and cell:getGridSquare(x,y,z) == square then return square end
end

local function pruneDue(job)
    local target = pruneTarget(job)
    return target > 0 and #job.members > target
end

local function inspectMember(job, cell, index)
    local entry = job.members[index]
    local zombie = entry.zombie
    if entry.onlineId == -1 and zombie:getPersistentOutfitID() == entry.outfitId then
        entry.onlineId = zombie:getOnlineID()
    end
    local square = memberSquare(job,cell,entry)
    if not square then removeMember(job,zombie) end
    return entry, square
end

local function protectedFromPrune(zombie)
    if zombie:getTarget() or zombie:isReanimatedPlayer() then return true end
    if not ZombieModules.hasRegisteredOutfits() then return false end
    -- Server attachment records the module even when the outfit visual is pending.
    if zombie:hasModData()
        and ZombieModules.getById(zombie:getModData().Apocalipse_TSY_ForceModuleId) then return true end
    -- getOutfitName dresses zombies whose random outfit has not been chosen.
    return not zombie:shouldDressInRandomOutfit() and ZombieModules.getByOutfit(zombie:getOutfitName()) ~= nil
end

local function clearOfPlayers(zombie, players, started, budget)
    local x, y = zombie:getX(), zombie:getY()
    -- A player can move between ticks. Only remove after a fresh, complete check.
    for index = 0, players:size()-1 do
        if budgetSpent(started,budget) then return false end
        local player = players:get(index)
        if player and not player:isDead() then
            local dx, dy = player:getX()-x, player:getY()-y
            if dx*dx+dy*dy < C.MinPrunePlayerDistance*C.MinPrunePlayerDistance then return false end
        end
    end
    return not budgetSpent(started,budget)
end

local function despawn(zombie, onlineId, outfitId)
    pendingDespawn = detachMemberships(zombie)
    VirtualZombieManager.instance:removeZombieFromWorld(zombie)
    sendServerCommand("RegionManager","PopulationZombieRemoved",{id=onlineId,outfit=outfitId})
end

local function checkPruneCandidate(job, cell, entry, square, players, started)
    local zombie = entry.zombie
    if entry.onlineId == -1 or protectedFromPrune(zombie) then return end
    if not clearOfPlayers(zombie,players,started,C.PruneBudgetMs)
        or not cell:getChunkForGridSquare(square:getX(),square:getY(),job.policy.z)
        or budgetSpent(started,C.PruneBudgetMs) then return end
    despawn(zombie,entry.onlineId,entry.outfitId)
    removeMember(job,zombie)
    job.despawned = (job.despawned or 0) + 1
    return true
end

local function tryGlobalDespawn(cell, zombie, square, players, started, budget)
    if pendingDespawn or budgetSpent(started,budget) then return nil end
    local id = zombie:getOnlineID()
    if id == -1 or zombie:isDead() or protectedFromPrune(zombie) then return false end
    if not clearOfPlayers(zombie,players,started,budget) then return false end
    local x, y, z = square:getX(), square:getY(), square:getZ()
    if not cell:getChunkForGridSquare(x,y,z) then return false end
    if budgetSpent(started,budget) then return nil end
    if cell:getGridSquare(x,y,z) ~= square then return false end
    if budgetSpent(started,budget) then return nil end
    despawn(zombie,id,zombie:getPersistentOutfitID())
    return true
end

local function prune(job, cell, priorCount)
    if not pendingDespawn and not pruneDue(job) then return end
    local started = now()
    local newest = #job.members
    local remaining = newest
    local players = getOnlinePlayers()
    while not budgetSpent(started,C.PruneBudgetMs) do
        if pendingDespawn then
            -- Finish updating overlapping counts before another despawn can use them.
            if not removeNextMembership(pendingDespawn) then pendingDespawn = nil end
        elseif newest > priorCount and pruneDue(job) then
            -- Check new discoveries on the same turn before revisiting older members.
            local index = math.min(newest,#job.members)
            newest = index-1
            if index > priorCount then
                local entry, square = inspectMember(job,cell,index)
                if square then checkPruneCandidate(job,cell,entry,square,players,started) end
            end
            remaining = remaining-1
        elseif remaining > 0 and pruneDue(job) then
            local index = job.memberIndex or 1
            if index > #job.members then index = 1 end
            local entry, square = inspectMember(job,cell,index)
            job.memberIndex = index
            if square and not checkPruneCandidate(job,cell,entry,square,players,started)
                and not budgetSpent(started,C.PruneBudgetMs) then
                job.memberIndex = index+1
            end
            remaining = remaining-1
        else
            return
        end
    end
end

local function maintain(job, cell, time)
    job.maintenance = (job.maintenance or 0) % 3 + 1
    if job.maintenance == 1 then
        coverage(job,cell)
    elseif job.maintenance == 2 then
        if pruneDue(job) then return end
        for _ = 1, math.min(C.MembersPerStep,#job.members) do
            local index = job.memberIndex or 1
            if index > #job.members then index = 1 end
            if not job.members[index] then return end
            local _, square = inspectMember(job,cell,index)
            job.memberIndex = square and index+1 or index
        end
    else
        census(job,cell,time)
    end
end

local function spawn(job, cell, p, time)
    if #job.members >= job.loadedTarget then return end
    if not job.validated[key(math.floor(p:getX()),math.floor(p:getY()),math.floor(p:getZ()))] then
        suspend(job,time,"walking anchor expired"); return
    end
    local c, z = job.candidate, job.policy.z
    local dx,dy = p:getX()-c.x,p:getY()-c.y
    if dx*dx+dy*dy < C.MinPlayerDistance*C.MinPlayerDistance then nextCandidate(job,time); return end
    local square = squareAt(cell,c.x,c.y,z)
    if not cell:getChunkForGridSquare(c.x,c.y,z) then nextCandidate(job,time); return end
    if not spawnable(square) or SafeHouse.isSafeHouse(square,nil,false) then nextCandidate(job,time); return end
    local data = saved.regions[job.id]
    if data.issued >= job.policy.budget or (not job.policy.respawn and data.completed) then
        suspend(job,time,"budget exhausted"); return
    end
    if time - lastSpawn < C.SpawnSpacingMs then
        job.safetyStart, job.safetyIndex = nil, 0
        return
    end
    if Observer.AtLoadedCap(cell) then
        suspend(job,time,"global loaded zombie cap")
        return
    end
    local result = addZombiesInOutfit(c.x,c.y,z,1,nil,nil)
    local added = result and result:size() or 0
    if added > 0 then remember(job,result:get(0)) end
    data.issued = data.issued + added
    lastSpawn = time
    if added > 0 then
        data.completed = data.issued >= job.policy.target
        data.nextAt = time + job.policy.interval
        RegionManager.Log("Population", job.id .. ": added " .. added .. ", observed " .. job.count
            .. "/" .. job.loadedTarget .. " (loaded target), issued " .. data.issued .. "/" .. job.policy.budget)
    end
    suspend(job,time,added > 0 and "added" or "spawn rejected")
    job.nextAt = time + job.policy.interval
end

local function step(job, cell, time)
    -- A false return frees this turn for the initial census.
    if time < job.nextAt then return false end
    local data = saved.regions[job.id]
    if job.loadedTarget then
        if #job.members >= job.policy.target and not job.policy.respawn
            and job.loadedTarget == job.policy.target then data.completed = true end
        if job.loadedTarget == 0 or #job.members >= job.loadedTarget then
            if job.phase ~= "idle" then suspend(job,time,"loaded target met") end
            return false
        end
    end
    if job.phase == "idle" then
        if not job.loadedTarget or data.issued >= job.policy.budget or (not job.policy.respawn and data.completed)
            or (data.nextAt or 0) > time or Observer.AtLoadedCap(cell) then return false end
        job.phase, job.playerIndex, job.playerId = "players", 0, nil
    end
    if job.phase == "players" then
        local players = getOnlinePlayers()
        for _ = 1, C.PlayersPerStep do
            if job.playerIndex >= players:size() then
                if job.playerId then job.attempts = 0; nextCandidate(job,time)
                else suspend(job,time,"no relevant player") end
                return
            end
            local p = players:get(job.playerIndex)
            job.playerIndex = job.playerIndex + 1
            if p and not p:isDead() and p:getSquare() and math.abs(math.floor(p:getZ())-job.policy.z) <= 2
                and near(job.policy.bounds,p:getX(),p:getY(),C.ActivationDistance) then
                job.playerId = p:getOnlineID()
            end
        end
        return
    end
    if job.phase == "candidate" then nextCandidate(job,time); return end
    local p = playerFor(job)
    if not p then
        suspend(job,time,"player left")
        return
    end
    if job.phase == "exclusions" then
        for _ = 1, C.ZonesPerStep do
            local id, zone = job.exclusionCursor()
            if not id then
                local c = job.candidate
                local square = squareAt(cell,c.x,c.y,job.policy.z)
                local dx,dy = p:getX()-c.x,p:getY()-c.y
                if not spawnable(square) or SafeHouse.isSafeHouse(square,nil,false)
                    or dx*dx+dy*dy < C.MinPlayerDistance*C.MinPlayerDistance then nextCandidate(job,time)
                else startSearch(job,p,time) end
                return
            end
            if tostring(id) ~= job.id and excluded(zone,job.candidate.x,job.candidate.y,job.policy.z,job.id) then
                nextCandidate(job,time); return
            end
        end
    elseif job.phase == "search" then search(job,cell,p,time)
    elseif job.phase == "validatePath" then
        validatePath(job,cell,time)
    elseif job.phase == "playerSafety" then
        if time < job.scanStarted + C.FirstSpawnDelayMs then return false end
        local players = getOnlinePlayers()
        if not job.safetyStart then job.safetyStart, job.safetyCount = time, players:size() end
        if job.safetyCount ~= players:size() then
            job.safetyStart, job.safetyIndex = nil, 0
            return
        end
        for _ = 1, C.PlayersPerStep do
            if job.safetyIndex >= players:size() then spawn(job,cell,p,time); return end
            local other = players:get(job.safetyIndex)
            job.safetyIndex = job.safetyIndex + 1
            if other and not other:isDead() then
                local dx,dy = other:getX()-job.candidate.x, other:getY()-job.candidate.y
                if dx*dx+dy*dy < C.MinPlayerDistance*C.MinPlayerDistance then nextCandidate(job,time); return end
            end
        end
    end
end

local function uncovered(job)
    return job.loadedTiles == 0 and #job.members == 0 and job.phase == "idle"
end

local function advance(job, cell, time)
    if not job.census then
        startCensus(job,time)
        coverage(job,cell)
        return
    end
    if not job.loadedChunks then
        local w = job.watch
        if not job.startupScanTurn and w and job.census.chunkIndex <= #w.chunks then
            census(job,cell,time)
            job.startupScanTurn = true
        else
            coverage(job,cell)
            job.startupScanTurn = false
        end
        return
    end
    -- An entered region without coverage may still be waiting for streaming.
    if uncovered(job) then
        coverage(job,cell)
        return
    end
    job.monitorTurn = not job.monitorTurn
    if job.monitorTurn then maintain(job,cell,time)
    elseif step(job,cell,time) == false then census(job,cell,time) end
end

local function syncRegistry()
    if not C or C.Enabled == false then
        if registry then resetRuntime() end
        return false
    end
    local current = RegionManager.Server and RegionManager.Server.registeredZones
    if not current then
        if registry then resetRuntime() end
        return false
    end
    if registry ~= current then
        resetRuntime()
        registry = current
    end
    if not saved then
        saved = ModData.getOrCreate("RegionManager_Population")
        saved.regions = saved.regions or {}
        saved.water = saved.water or {}
        saved.waterCount = saved.waterCount or 0
    end
    return true
end

local function onClientCommand(module, command, player, args)
    if module ~= "RegionManager" or command ~= "PopulationRegionEntered" then return end
    if not player or player:isDead() or type(args) ~= "table" or type(args.id) ~= "string"
        or not syncRegistry() then return end
    local id = args.id
    local zone = registry[id]
    local job = jobs[id]
    local resolved = job and job.policy or (zone and policy(zone))
    if not resolved or not contains(resolved.bounds,player:getX(),player:getY()) then return end
    if not job then
        saved.regions[id] = saved.regions[id] or {issued=0,completed=false}
        job = {id=id,policy=resolved,phase="idle",nextAt=0,
            members={},positions={},count=0,ready=false,fresh={pending={}}}
        jobs[id] = job
        RegionManager.Log("Population", id .. ": registered, effectiveTarget=" .. resolved.target
            .. ", budget=" .. resolved.budget .. ", issued=" .. saved.regions[id].issued
            .. ", respawn=" .. tostring(resolved.respawn))
    end
    if job.watch then job.watch.entered = true end
    if job.queued then return end
    job.queued, job.hasNearbyPlayer = true, true
    enqueue(active,job)
end

function Population.Tick()
    if not syncRegistry() or (not active.head and not background.head) then
        for _ = 1, C.DeathMembershipsPerTick do
            if not pendingDespawn then break end
            if not removeNextMembership(pendingDespawn) then pendingDespawn = nil end
        end
        Observer.Tick(Observer.Enabled() and getCell(),nil,not pendingDespawn and tryGlobalDespawn)
        return
    end
    drainDeaths()
    local cell = getCell()
    if not cell then
        Observer.Tick(nil)
        return
    end
    -- Reserve every fourth turn for regions waiting on streaming when both
    -- queues have work. Either queue can use all turns when the other is empty.
    turn = (turn + 1) % 4
    local queue = active
    if not active.head or (turn == 0 and background.head) then queue = background end
    local job = dequeue(queue)
    local priorCount = #job.members
    advance(job,cell,now())
    prune(job,cell,priorCount)
    if not uncovered(job) then enqueue(active,job)
    elseif job.hasNearbyPlayer then enqueue(background,job)
    else job.queued = false end
    Observer.Tick(cell,job,not pendingDespawn and tryGlobalDespawn)
end

-- Scalar diagnostics; never expose retained zombie/square references.
function Population.GetStatus(id)
    local job = jobs[id]
    if not job then return nil end
    return {phase=job.phase,reason=job.reason,target=job.policy.target,
        issued=saved.regions[id].issued,budget=job.policy.budget,observed=#job.members,despawned=job.despawned or 0,
        ready=job.ready,maintenancePhase=job.maintenance,
        loadedTarget=job.loadedTarget,loadedTiles=job.loadedTiles,scanStarted=job.scanStarted,
        censusTiles=job.census and job.census.tiles,
        censusElapsedMs=job.census and (now()-job.census.started),
        cachedWaterTiles=saved.waterCount,searchNodes=job.search and job.search.size,
        expandedNodes=job.search and job.search.expanded,
        observer=Observer.GetComparison(job)}
end

-- Explicit maintenance escape hatch if an admin changes formerly-water terrain.
function Population.ClearWaterCache()
    if saved then saved.water, saved.waterCount = {}, 0 end
end

Events.OnTick.Add(Population.Tick)
Events.OnClientCommand.Add(onClientCommand)
Events.OnZombieDead.Add(Population.OnZombieDead)
