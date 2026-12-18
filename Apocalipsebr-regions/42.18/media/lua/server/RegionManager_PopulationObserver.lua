-- Shared registry for population diagnostics and opt-in global pruning.
if not isServer() then return end
require "RegionManager_Config"

local Observer = {}
RegionManager.PopulationObserver = Observer
local PopulationConfig = RegionManager.Config.Population
local C = PopulationConfig.Observer
local pending, current, following, entries, buckets, occupiedBuckets
local capSweep, globalDespawned
local pendingCount, tracked, observed, bucketCount, dropped
local cursor, engineSize, lane, passes, passStarted, passMs
local session = 0

local function reset()
    session = session + 1
    pending, current, following, entries, buckets, occupiedBuckets = {}, {}, {}, {}, {}, {}
    capSweep, globalDespawned = {index=1}, 0
    pendingCount, tracked, observed, bucketCount, dropped = 0, 0, 0, 0, 0
    cursor, engineSize, lane, passes, passStarted, passMs = 0, 0, 1, 0, nil, nil
end

local function loadedCap()
    local options = SandboxVars and SandboxVars.RegionManager
    local limit = options and options.LoadedZombieCap
    if PopulationConfig.Enabled ~= false and type(limit) == "number" and limit >= 1 and limit <= 65535 then
        return math.floor(limit)
    end
    return 0
end

function Observer.Enabled()
    return C.Enabled or loadedCap() > 0
end

function Observer.AtLoadedCap(cell)
    local limit = loadedCap()
    return limit > 0 and cell:getZombieList():size() >= limit
end

local function push(queue, entry)
    if queue.tail then queue.tail.next = entry
    else queue.head = entry end
    queue.tail = entry
end

local function pop(queue)
    local entry = queue.head
    queue.head, entry.next = entry.next, nil
    if not queue.head then queue.tail = nil end
    return entry
end

local function discover(zombie)
    if not zombie or entries[zombie] then return end
    if pendingCount >= C.MaxPending then
        dropped = dropped + 1
        return
    end
    local entry = {zombie=zombie}
    entries[zombie] = entry
    push(pending,entry)
    pendingCount = pendingCount + 1
end

local function bucketKey(cx, cy, z)
    return cx .. ":" .. cy .. ":" .. z
end

local function tileKey(x, y)
    return x % 8 + (y % 8) * 8 + 1
end

local function clearPosition(entry)
    local bucket = entry.bucket
    if not bucket then return end
    local tileCount = bucket.tiles[entry.tile] - 1
    bucket.tiles[entry.tile] = tileCount > 0 and tileCount or nil
    local members, index = bucket.members, entry.bucketIndex
    local last = members[bucket.count]
    members[index] = last
    members[bucket.count] = nil
    last.bucketIndex = index
    bucket.count, observed = bucket.count - 1, observed - 1
    if bucket.count == 0 then
        buckets[entry.key] = nil
        local lastBucket = occupiedBuckets[bucketCount]
        occupiedBuckets[bucket.index] = lastBucket
        occupiedBuckets[bucketCount] = nil
        lastBucket.index = bucket.index
        bucketCount = bucketCount - 1
    end
    entry.bucket, entry.key, entry.tile, entry.bucketIndex = nil, nil, nil, nil
end

local function observe(entry)
    local zombie = entry.zombie
    if zombie:getOnlineID() == -1 or zombie:isDead() then
        clearPosition(entry)
        return false
    end
    local square = zombie:getCurrentSquare()
    if not square then
        clearPosition(entry)
        entry.missedSquare = (entry.missedSquare or 0) + 1
        return entry.missedSquare < 2
    end
    entry.missedSquare = nil
    local x, y, z = square:getX(), square:getY(), square:getZ()
    local key = bucketKey(math.floor(x/8),math.floor(y/8),z)
    local tile = tileKey(x,y)
    if entry.key == key and entry.tile == tile then return true,square end
    if entry.key == key then
        local bucket = entry.bucket
        local tileCount = bucket.tiles[entry.tile] - 1
        bucket.tiles[entry.tile] = tileCount > 0 and tileCount or nil
        bucket.tiles[tile] = (bucket.tiles[tile] or 0) + 1
        entry.tile = tile
        return true,square
    end
    clearPosition(entry)
    local bucket = buckets[key]
    if not bucket then
        bucketCount = bucketCount + 1
        bucket = {count=0,tiles={},members={},index=bucketCount,cursor=1}
        buckets[key], occupiedBuckets[bucketCount] = bucket, bucket
    end
    bucket.count, observed = bucket.count + 1, observed + 1
    bucket.tiles[tile] = (bucket.tiles[tile] or 0) + 1
    bucket.members[bucket.count] = entry
    entry.bucket, entry.key, entry.tile, entry.bucketIndex = bucket, key, tile, bucket.count
    return true,square
end

local function admit()
    if not pending.head then return false end
    local entry = pop(pending)
    pendingCount = pendingCount - 1
    if observe(entry) then
        push(following,entry)
        tracked = tracked + 1
    else
        entries[entry.zombie] = nil
    end
    return true
end

local function revisit()
    if not current.head then
        if not following.head then return false end
        current, following = following, current
        passStarted = getTimestampMs()
    end
    local entry = pop(current)
    if observe(entry) then
        push(following,entry)
    else
        entries[entry.zombie] = nil
        tracked = tracked - 1
    end
    if not current.head then
        passes = passes + 1
        passMs = getTimestampMs() - passStarted
        return false -- Start the next pass on a later turn.
    end
    return true
end

local function reconcile(list)
    if cursor >= engineSize or cursor >= list:size() then
        cursor = 0
        return false
    end
    discover(list:get(cursor))
    cursor = cursor + 1
    return true
end

local function finishComparison(job, scan, time)
    local result = {registryObserved=scan.count, censusObserved=scan.censusObserved,
        loadedTiles=scan.tiles, loadedTarget=scan.target, censusReady=scan.ready,
        startedAt=scan.started, finishedAt=time,
        coverageReplaced=job.loadedChunks ~= scan.chunks, session=session}
    job.observerResult, job.observerScan = result, nil
    RegionManager.Log("Population", job.id .. ": observer " .. result.registryObserved
        .. ", square census " .. result.censusObserved .. ", covered tiles " .. result.loadedTiles
        .. ", comparison ms " .. (time-scan.started)
        .. ", coverage replaced " .. tostring(result.coverageReplaced))
end

local function compare(job)
    if not C.Enabled or not job or not job.loadedChunks then return false end
    local scan, time = job.observerScan, getTimestampMs()
    if not scan or scan.session ~= session then
        local previous = job.observerResult
        if previous and previous.session == session and time-previous.finishedAt < C.ComparisonIntervalMs then
            return false
        end
        scan = {chunks=job.loadedChunks, tiles=job.loadedTiles, target=job.loadedTarget,
            ready=job.ready, censusObserved=#job.members, started=time, index=1, count=0,
            session=session}
        job.observerScan = scan
    end
    local part = scan.chunks[scan.index]
    if not part then
        finishComparison(job,scan,time)
        return false
    end
    local bucket = buckets[bucketKey(part.cx,part.cy,job.policy.z)]
    if bucket and (scan.x or part.maxX-part.minX ~= 7 or part.maxY-part.minY ~= 7) then
        scan.x, scan.y = scan.x or part.minX, scan.y or part.minY
        scan.count = scan.count + (bucket.tiles[tileKey(scan.x,scan.y)] or 0)
        scan.x = scan.x + 1
        if scan.x > part.maxX then scan.x, scan.y = part.minX, scan.y+1 end
        if scan.y <= part.maxY then return true end
    elseif bucket then
        scan.count = scan.count + bucket.count
    end
    scan.index, scan.x, scan.y = scan.index+1, nil, nil
    return true
end

local workers = {admit,revisit,reconcile,compare}
local limits = {"AdmissionsPerTick","VisitsPerTick","ReconcilePerTick","ComparisonPerTick"}

local function enforceCap(cell, list, limit, started, tryRemove)
    if observed <= limit or engineSize <= limit then
        capSweep.remaining, capSweep.removed, capSweep.relaxed = nil, nil, nil
        return
    end
    local players, removed = getOnlinePlayers(), 0
    for _ = 1, math.min(C.BucketChecksPerTick,bucketCount) do
        if removed >= C.RemovalsPerTick or observed <= limit or engineSize <= limit
            or getTimestampMs()-started >= C.BudgetMs then return end
        if not capSweep.remaining or capSweep.remaining == 0 then
            -- If a density-first sweep made no progress, allow sparse buckets on the next sweep.
            capSweep.relaxed = capSweep.removed == false and not capSweep.relaxed
            capSweep.remaining, capSweep.removed = bucketCount, false
        end
        if capSweep.index > bucketCount then capSweep.index = 1 end
        local bucket = occupiedBuckets[capSweep.index]
        capSweep.index, capSweep.remaining = capSweep.index+1, capSweep.remaining-1
        if capSweep.relaxed or bucket.count > math.floor(limit/bucketCount) then
            if bucket.cursor > bucket.count then bucket.cursor = 1 end
            local entry = bucket.members[bucket.cursor]
            bucket.cursor = bucket.cursor + 1
            local _, square = observe(entry)
            if square and entry.bucket == bucket then
                local result = tryRemove(cell,entry.zombie,square,players,started,C.BudgetMs)
                if result == nil then return end
                if result then
                    clearPosition(entry)
                    capSweep.removed = true
                    removed, globalDespawned = removed+1, globalDespawned+1
                    engineSize = list:size()
                end
            end
        end
    end
end

function Observer.Tick(cell, job, tryRemove)
    local limit = loadedCap()
    if (not C.Enabled and limit == 0) or not cell then
        if pending then reset(); pending = nil end
        return
    end
    if not pending then reset() end
    local list = cell:getZombieList()
    engineSize = list:size()
    if capSweep.limit ~= limit or (capSweep.remaining and engineSize <= limit) then
        capSweep = {index=1,limit=limit}
    end
    local started = getTimestampMs()
    local lanes = tryRemove and limit > 0 and engineSize > limit and 5 or 4
    -- Rotate the first lane so a busy lane cannot always take the time slice.
    for offset = 0, lanes-1 do
        local index = (lane+offset-1)%lanes+1
        if index == 5 then
            enforceCap(cell,list,limit,started,tryRemove)
        else
            local input = index == 3 and list or job
            for _ = 1, C[limits[index]] do
                if getTimestampMs()-started >= C.BudgetMs then break end
                if not workers[index](input) then break end
            end
        end
    end
    lane = lane%lanes+1
end

function Observer.GetStatus()
    if not Observer.Enabled() or not pending then return nil end
    return {tracked=tracked, observed=observed, buckets=bucketCount, pending=pendingCount,
        droppedDiscoveries=dropped, engineListSize=engineSize, passes=passes, lastPassMs=passMs,
        loadedCap=loadedCap(), globalDespawned=globalDespawned}
end

function Observer.GetComparison(job)
    local result = job.observerResult
    if not C.Enabled or not result or result.session ~= session then return nil end
    return {registryObserved=result.registryObserved, censusObserved=result.censusObserved,
        loadedTiles=result.loadedTiles, loadedTarget=result.loadedTarget, censusReady=result.censusReady,
        durationMs=result.finishedAt-result.startedAt, ageMs=getTimestampMs()-result.finishedAt,
        coverageReplaced=result.coverageReplaced}
end

Events.OnZombieCreate.Add(function(zombie)
    if not Observer.Enabled() then return end
    if not pending then reset() end
    -- The engine assigns the online ID after this event. Admit on a later tick.
    discover(zombie)
end)
