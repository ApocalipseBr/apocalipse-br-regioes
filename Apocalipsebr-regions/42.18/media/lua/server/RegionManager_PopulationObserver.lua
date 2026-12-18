-- Shared registry for regional census and global pruning.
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
local discovered, admitted, baseline

local function reset()
    discovered, admitted, baseline = 0, 0, nil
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
    return PopulationConfig.Enabled ~= false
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
    if not zombie or entries[zombie] then return true end
    if pendingCount >= C.MaxPending then
        dropped = dropped + 1
        return false
    end
    local entry = {zombie=zombie}
    entries[zombie] = entry
    push(pending,entry)
    pendingCount, discovered = pendingCount + 1, discovered + 1
    return true
end

local function bucketKey(cx, cy, z)
    return cx .. ":" .. cy .. ":" .. z
end

local function clearPosition(entry)
    local bucket = entry.bucket
    if not bucket then return end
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
    entry.bucket, entry.key, entry.bucketIndex = nil, nil, nil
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
    if entry.key == key then return true,square end
    clearPosition(entry)
    local bucket = buckets[key]
    if not bucket then
        bucketCount = bucketCount + 1
        bucket = {count=0,members={},index=bucketCount,cursor=1}
        buckets[key], occupiedBuckets[bucketCount] = bucket, bucket
    end
    bucket.count, observed = bucket.count + 1, observed + 1
    bucket.members[bucket.count] = entry
    entry.bucket, entry.key, entry.bucketIndex = bucket, key, bucket.count
    return true,square
end

local function admit()
    if not pending.head then return false end
    local entry = pop(pending)
    pendingCount, admitted = pendingCount - 1, admitted + 1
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
        baseline = baseline or discovered
        cursor = 0
        return false
    end
    if not discover(list:get(cursor)) then return false end
    cursor = cursor + 1
    return true
end

-- Wait for the first pass through the live list and its pending admissions.
-- Later creation events do not extend that initial admission watermark.
function Observer.Ready()
    return baseline ~= nil and admitted >= baseline
end

-- Bucket membership is live and may change between slices. Callers read by
-- index and validate the current position before adding a regional member.
function Observer.GetBucket(cx, cy, z)
    return buckets and buckets[bucketKey(cx,cy,z)]
end

function Observer.ForgetPosition(zombie)
    local entry = entries and entries[zombie]
    if entry then clearPosition(entry) end
end

local workers = {admit,revisit,reconcile}
local limits = {"AdmissionsPerTick","VisitsPerTick","ReconcilePerTick"}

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
                    capSweep.removed = true
                    removed, globalDespawned = removed+1, globalDespawned+1
                    engineSize = list:size()
                end
            end
        end
    end
end

function Observer.Tick(cell, tryRemove)
    local limit = loadedCap()
    if not Observer.Enabled() or not cell then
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
    local lanes = tryRemove and limit > 0 and engineSize > limit and 4 or 3
    -- Rotate the first lane so a busy lane cannot always take the time slice.
    for offset = 0, lanes-1 do
        local index = (lane+offset-1)%lanes+1
        if index == 4 then
            enforceCap(cell,list,limit,started,tryRemove)
        else
            for _ = 1, C[limits[index]] do
                if getTimestampMs()-started >= C.BudgetMs then break end
                if not workers[index](list) then break end
            end
        end
    end
    lane = lane%lanes+1
end

function Observer.GetStatus()
    if not Observer.Enabled() or not pending then return nil end
    return {tracked=tracked, observed=observed, buckets=bucketCount, pending=pendingCount,
        droppedDiscoveries=dropped, engineListSize=engineSize, passes=passes, lastPassMs=passMs,
        ready=Observer.Ready(), loadedCap=loadedCap(), globalDespawned=globalDespawned}
end

function Observer.Track(zombie)
    if not Observer.Enabled() then return end
    if not pending then reset() end
    discover(zombie)
end

-- The engine assigns the online ID after this event. Admit on a later tick.
Events.OnZombieCreate.Add(Observer.Track)
