-- ============================================================================
-- File: media/lua/client/RegionManager_ZombieModuleClient.lua
-- Client-side sound and behavior engine for registered zombie modules.
-- Handles theme music, periodic sounds, onHit sounds, vanilla sound
-- suppression, and AI redirect for any zombie matched to a module via the
-- confirmZombie pipeline.
--
-- Zombies are tracked by onlineID after the server confirms them with a
-- module ID (args.m in the ConfirmZombie payload). Vaults use the same
-- update hook for every sprinter.
-- ============================================================================
if isServer() then
    return
end

require "RegionManager_Config"
require "RegionManager_ZombieModules"
require "RegionManager_ZombieShared"
local ZombieVault = require "RegionManager_ZombieVault"

-- Debug logging gate. Set via sandbox RegionManager.DebugMode; cached at boot
-- so the per-tick hot paths don't pay SandboxVars lookup cost on every call.
local DEBUG = false
local function refreshDebugFlag()
    if SandboxVars and SandboxVars.RegionManager and SandboxVars.RegionManager.DebugMode then
        DEBUG = SandboxVars.RegionManager.DebugMode and true or false
    end
end
Events.OnGameBoot.Add(refreshDebugFlag)

RegionManager.ZombieModuleClient = RegionManager.ZombieModuleClient or {}

-- Live object identity for hot paths. The PID is retained for network requests.
local trackedZombies = {}
local managedByID = setmetatable({}, { __mode = "v" })
local discoveries = {}
local pendingStates = {}
local resistedHits = {}
local DISCOVERY_INTERVAL = 15
local REQUEST_INTERVAL_MS = 1500
local DISCOVERY_TIMEOUT_MS = 12000
local tickCounter = 0
local ZOMBIE_UPDATE_INTERVAL_TICKS = 35

-- ============================================================================
-- Theme fade-out system
-- Decoupled from zombie lifecycle so fades finish even after zombie death/removal.
-- Each entry: { emitter, instance, volume }
-- ============================================================================
local fadingThemes = {}
local FADE_DURATION_TICKS = 180 -- ~3 seconds at 60 FPS
local FADE_STEP = 1.0 / FADE_DURATION_TICKS

-- ============================================================================
-- Vanilla sound names to suppress when a module requests it
-- ============================================================================
local VANILLA_VOICE_SOUNDS = {"ZombieVoiceSprinting", "ZombieVoice", "MaleZombieVoice", "FemaleZombieVoice"}

-- ============================================================================
-- Public API: called from RegionManager_ZombieClient on ConfirmZombie
-- ============================================================================

--- Check whether a zombie's current outfit matches any of a module's outfitNames.
--- Also accepts zombies force-flagged via modData (e.g. mid-game conversions where
--- dressInNamedOutfit doesn't sync the outfit name).
---@param zombie IsoZombie
---@param moduleDef table
---@return boolean
local function outfitMatchesModule(zombie, moduleDef)
    if not moduleDef or not moduleDef.outfitNames then
        return false
    end
    -- Force-flagged zombies always match their assigned module
    local modData = zombie:getModData()
    if modData.Apocalipse_TSY_ForceModuleId == moduleDef.id then
        return true
    end
    return RegionManager.ZombieModules.getByOutfit(zombie:getOutfitName()) == moduleDef
end

--- Move the active theme to the fade queue, which outlives zombie tracking.
local function beginThemeFadeOut(data)
    if not data.themePlaying then return end
    table.insert(fadingThemes, {
        emitter = data.themeEmitter,
        instance = data.themeInstance,
        volume = 1.0
    })
    data.themePlaying = false
    data.themeInstance = nil
    data.themeEmitter = nil
end

local function applyVoicePrefix(zombie, data, prefix)
    local descriptor = zombie:getDescriptor()
    if not descriptor then return end

    local voice = descriptor:getVoicePrefix()
    local hurt = zombie:getHurtSound()
    local replacementHurt = prefix .. "Hurt"
    if voice == prefix and hurt == replacementHurt then return end

    local emitter = zombie:getEmitter()
    if voice ~= prefix then
        data.previousVoicePrefix = voice or false
        if emitter then
            emitter:stopSoundByName(zombie:getVoiceSoundName())
            emitter:stopSoundByName(zombie:getBiteSoundName())
        end
        descriptor:setVoicePrefix(prefix)
    end
    if hurt ~= replacementHurt then
        data.previousHurtSound = hurt or false
        if emitter and hurt and hurt ~= "" then emitter:stopSoundByName(hurt) end
        zombie:setHurtSound(replacementHurt)
    end
    data.appliedVoicePrefix = prefix
end

local function restoreVoicePrefix(zombie, data)
    local prefix = data.appliedVoicePrefix
    if not prefix then return end

    local descriptor = zombie:getDescriptor()
    local emitter = zombie:getEmitter()
    if descriptor and data.previousVoicePrefix ~= nil and descriptor:getVoicePrefix() == prefix then
        if emitter then
            emitter:stopSoundByName(zombie:getVoiceSoundName())
            emitter:stopSoundByName(zombie:getBiteSoundName())
        end
        descriptor:setVoicePrefix(data.previousVoicePrefix or nil)
    end
    local replacementHurt = prefix .. "Hurt"
    if data.previousHurtSound ~= nil and zombie:getHurtSound() == replacementHurt then
        if emitter then emitter:stopSoundByName(replacementHurt) end
        zombie:setHurtSound(data.previousHurtSound or nil)
    end
end

local hitSubscribers = 0
local function dispatchModuleHit(zombie, attacker, bodyPart, weapon)
    local data = trackedZombies[zombie]
    local callback = data and data.onlineID == zombie:getOnlineID() and data.moduleDef.onHitZombie
    if callback then
        local ok, err = pcall(callback, zombie, attacker, bodyPart, weapon)
        if not ok then print("RegionManager.ZombieModules: " .. data.moduleDef.id .. " onHitZombie: " .. tostring(err)) end
    end
end

local function removeTrackedZombie(zombie, data)
    restoreVoicePrefix(zombie, data)
    beginThemeFadeOut(data)
    trackedZombies[zombie] = nil
    if data.moduleDef.onHitZombie then
        hitSubscribers = hitSubscribers - 1
        if hitSubscribers == 0 then Events.OnHitZombie.Remove(dispatchModuleHit) end
    end
    if data.moduleDef.onClientDetach then
        local ok, err = pcall(data.moduleDef.onClientDetach, zombie)
        if not ok then print("RegionManager.ZombieModules: " .. data.moduleDef.id .. " onClientDetach: " .. tostring(err)) end
    end
    if managedByID[data.onlineID] == zombie then managedByID[data.onlineID] = nil end
end

--- Initialize tracking for a module zombie after ConfirmZombie.
---@param zombie IsoZombie
---@param moduleId string  The module ID from the server payload (args.m)
---@param opts table|nil   Optional convergence hints: { expectedOutfit, expectedToughness }
function RegionManager.ZombieModuleClient.initZombie(zombie, moduleId, opts)
    if not zombie or not moduleId then
        return
    end

    local moduleDef = RegionManager.ZombieModules.getById(moduleId)
    if not moduleDef then
        print("RegionManager.ZombieModuleClient: Unknown module '" .. tostring(moduleId) .. "'")
        return
    end

    -- Only track zombies whose outfit actually matches the module definition
    if not outfitMatchesModule(zombie, moduleDef) then
        print("RegionManager.ZombieModuleClient: Zombie outfit '" .. tostring(zombie:getOutfitName()) ..
                  "' does not match module '" .. moduleId .. "', skipping")
        return
    end

    local modData = zombie:getModData()
    modData.Apocalipse_TSY_IsModuleZombie = true
    local id = RegionManager.Shared.GetReliablePID(zombie)
    local onlineID = zombie:getOnlineID()
    local previous = trackedZombies[zombie]
    if previous then removeTrackedZombie(zombie, previous) end
    if onlineID >= 0 then managedByID[onlineID] = zombie end

    -- Build periodic sound state (one timer per periodic entry)
    local periodicState = {}
    if moduleDef.sounds and moduleDef.sounds.periodic then
        for idx, _ in ipairs(moduleDef.sounds.periodic) do
            periodicState[idx] = {
                lastTick = tickCounter
            }
        end
    end

    local data = {
        pid = id,
        onlineID = onlineID,
        localOwner = zombie:isLocal(),
        moduleDef = moduleDef,
        themePlaying = false,
        themeInstance = nil,
        detectPlayed = false,
        periodicState = periodicState,
        lastRedirectTick = 0,
        -- Convergence hints: self-heal outfit/toughness if they drift
        expectedOutfit = opts and opts.expectedOutfit or nil,
        expectedToughness = opts and opts.expectedToughness or nil,
        -- Cached smash target (window or door). Invalidated after each smash
        -- attempt so we only pay the instanceof() storm once per hit.
        cachedSmashWindow = nil,
        cachedSmashDoor = nil
    }
    trackedZombies[zombie] = data
    if moduleDef.onHitZombie then
        if hitSubscribers == 0 then Events.OnHitZombie.Add(dispatchModuleHit) end
        hitSubscribers = hitSubscribers + 1
    end
    if moduleDef.sounds and moduleDef.sounds.voicePrefix then
        applyVoicePrefix(zombie, data, moduleDef.sounds.voicePrefix)
    end
end

--- Remove a tracked entry by reliable PID.
--- Called when a zombie is (re)spawned on the client to discard any stale
--- tracking from a previous zombie that shared the same persistent ID (e.g.
--- recycled onlineID, chunk reload). Safe no-op when no entry exists.
---@param pid string|nil
function RegionManager.ZombieModuleClient.clearTrackedByPID(pid)
    if not pid then
        return
    end
    for zombie, data in pairs(trackedZombies) do
        if data.pid == pid then
            removeTrackedZombie(zombie, data)
            zombie:getModData().Apocalipse_TSY_IsModuleZombie = nil
        end
    end
end

local function getDiscovery(zombie)
    local entry = discoveries[zombie]
    if not entry then
        entry = { expires = getTimestampMs() + DISCOVERY_TIMEOUT_MS }
        discoveries[zombie] = entry
    end
    return entry
end

local function requestManagedState(zombie, moduleDef, entry)
    local onlineID, now = zombie:getOnlineID(), getTimestampMs()
    if onlineID < 0 or now < (entry.nextRequest or 0) then return end
    local player = getPlayer()
    if not player then return end
    entry.nextRequest = now + REQUEST_INTERVAL_MS
    managedByID[onlineID] = zombie
    sendClientCommand(player, "Apocalipse_TSY", "RequestManagedZombie", {
        zombieID = onlineID,
        managedModule = moduleDef.id,
    })
end

local function findManagedTarget(args, searchNearby)
    local cached = managedByID[args.z]
    local square = cached and cached:getSquare()
    if square and cached:getOnlineID() == args.z and not cached:isDead()
        and square:getMovingObjects():contains(cached) then return cached end
    if not searchNearby or args.hitUpdate then return end
    local cell = getCell()
    if not cell then return end
    local x, y = math.floor(args.x), math.floor(args.y)
    for dx = -2, 2 do
        for dy = -2, 2 do
            local square = cell:getGridSquare(x + dx, y + dy, args.level)
            local objects = square and square:getMovingObjects()
            if objects then
                for i = 0, objects:size() - 1 do
                    local zombie = objects:get(i)
                    if instanceof(zombie, "IsoZombie") and zombie:getOnlineID() == args.z and not zombie:isDead() then
                        return zombie
                    end
                end
            end
        end
    end
end

local function applyManagedState(args, searchNearby)
    local moduleDef = RegionManager.ZombieModules.getById(args.m)
    if not moduleDef or RegionManager.ZombieModules.getByOutfit(args.outfit) ~= moduleDef
        or not args.z or not args.pid or not args.x or not args.y or not args.level or not args.outfitID then return end
    local zombie = findManagedTarget(args, searchNearby)
    if not zombie then return false end
    local tracked = trackedZombies[zombie]
    local sameBoss = tracked and tracked.pid == args.pid and tracked.onlineID == args.z
    local outfitID = RegionManager.ZombieModules.outfitIdentity(zombie:getPersistentOutfitID())
    if not sameBoss and outfitID ~= RegionManager.ZombieModules.outfitIdentity(args.outfitID)
        and (not args.previousOutfitID or outfitID ~= RegionManager.ZombieModules.outfitIdentity(args.previousOutfitID)) then
        return false
    end

    local properties = RegionManager.Shared.DecodePayload(args.r, args.z, args.maxHits)
    if not properties then return end
    local flags = zombie:getModData()
    local previousHits = sameBoss and flags.Apocalipse_TSY_ToughnessHitCounter or 0
    local hitCounter = math.max(previousHits or 0, args.hitCounter or 0)
    local discovery = discoveries[zombie]
    local reapply = not sameBoss or (discovery and discovery.reapply)
    if reapply then
        if not moduleDef.externalCombat then
            local health = zombie:getHealth()
            properties.moduleId = moduleDef.id
            RegionManager.Shared.ServerSideProperties(zombie, properties, getSandboxOptions())
            if zombie:isLocal() then
                if properties.isSprinter and zombie:getSpeedType() ~= 1 then
                    zombie:doSprinter()
                elseif properties.isShambler and zombie:getSpeedType() ~= 3 then
                    zombie:doShambler()
                end
            end
            zombie:setHealth((not sameBoss and args.health) or health)
        end
        if zombie:getOutfitName() ~= args.outfit or
            RegionManager.ZombieModules.outfitIdentity(zombie:getPersistentOutfitID()) ~=
                RegionManager.ZombieModules.outfitIdentity(args.outfitID) then
            -- Choose the server's exact persistent outfit, including its variant.
            zombie:dressInPersistentOutfitID(args.outfitID)
            zombie:resetModelNextFrame()
        end
        flags = zombie:getModData()
        flags.Apocalipse_TSY_AssignedPID = args.pid
        flags.Apocalipse_TSY_ForceModuleId = moduleDef.id
        flags.Apocalipse_TSY_CachedPayload = args.r
        flags.Apocalipse_TSY_CachedMaxHits = args.maxHits
        if not sameBoss then
            RegionManager.ZombieModuleClient.initZombie(zombie, moduleDef.id, { expectedOutfit = args.outfit })
        end
    end
    if properties.isTough then
        local exhausted = hitCounter >= properties.maxHits
        flags.Apocalipse_TSY_ToughnessType = exhausted and "exhausted" or "tough"
        flags.Apocalipse_TSY_ToughnessHitCounter = hitCounter
        flags.Apocalipse_TSY_ToughnessMaxHits = properties.maxHits
        if exhausted then zombie:setAvoidDamage(false) end
    end
    flags.Apocalipse_TSY_IsModuleZombie = true
    discoveries[zombie] = nil
    if reapply and moduleDef.onClientAttach then
        local ok, err = pcall(moduleDef.onClientAttach, zombie, args.outfit, args.initialTargetID, args.initialTargetRemaining)
        if not ok then print("RegionManager.ZombieModules: " .. moduleDef.id .. " onClientAttach: " .. tostring(err)) end
    end
    return true
end

-- The shared hit hook already has the live target; no cell scan is needed.
function RegionManager.ZombieModuleClient.getHitModule(zombie, isKnownTough)
    local tracked = trackedZombies[zombie]
    if tracked and isKnownTough then return tracked.moduleDef.id end
    if not RegionManager.ZombieModules.hasRegisteredOutfits() then return end
    local moduleDef = RegionManager.ZombieModules.getByOutfit(zombie:getOutfitName())
    if not moduleDef or not moduleDef.protectFirstHit or zombie:getOnlineID() < 0 then return end
    local entry = getDiscovery(zombie)
    managedByID[zombie:getOnlineID()] = zombie
    zombie:getModData().Apocalipse_TSY_IsModuleZombie = true
    -- The first hit itself doubles as the sync request. Discovery can retry if it is lost.
    if entry.hitSent then return moduleDef.id, true end
    entry.hitSent = true
    entry.nextRequest = getTimestampMs() + REQUEST_INTERVAL_MS
    return moduleDef.id
end

-- ============================================================================
-- Sound helpers
-- ============================================================================

local function suppressVanillaSounds(zombie)
    local emitter = zombie:getEmitter()
    if not emitter then
        return
    end
    local voice = zombie:getVoiceSoundName()
    if emitter:isPlaying(voice) then
        emitter:stopSoundByName(voice)
    end
    for _, soundName in ipairs(VANILLA_VOICE_SOUNDS) do
        if emitter:isPlaying(soundName) then
            emitter:stopSoundByName(soundName)
        end
    end
end

local function startTheme(zombie, data)
    if data.themePlaying then
        return
    end
    local sounds = data.moduleDef.sounds
    if not sounds or not sounds.theme then
        return
    end

    local emitter = zombie:getEmitter()
    if emitter then
        -- Each listener tracks its own theme. playSound broadcasts an extra
        -- instance to nearby clients outside this tracking.
        local instance = emitter:playSoundImpl(sounds.theme.name, nil)
        if instance and instance ~= 0 then
            data.themeInstance = instance
            data.themePlaying = true
            data.themeEmitter = emitter
        end
    end
end

--- Process all active fade-outs. Called once per tick.
local function tickFadingThemes()
    local i = 1
    while i <= #fadingThemes do
        local entry = fadingThemes[i]
        entry.volume = entry.volume - FADE_STEP
        if entry.volume > 0 and pcall(entry.emitter.setVolume, entry.emitter, entry.instance, entry.volume) then
            i = i + 1
        else
            pcall(entry.emitter.stopSoundLocal, entry.emitter, entry.instance)
            fadingThemes[i] = fadingThemes[#fadingThemes]
            fadingThemes[#fadingThemes] = nil
        end
    end
end

local function playDetectSound(zombie, data)
    if data.detectPlayed then
        return
    end
    local sounds = data.moduleDef.sounds
    if not sounds or not sounds.onDetect then
        return
    end

    local sq = zombie:getSquare()
    if sq then
        getSoundManager():PlayWorldSound(sounds.onDetect.name, sq, 0, 1.0, 1.0, false)
        data.detectPlayed = true
    end
end

local function playPeriodicSounds(zombie, data)
    local sounds = data.moduleDef.sounds
    if not sounds or not sounds.periodic then
        return
    end

    local sq = zombie:getSquare()
    if not sq then
        return
    end

    for idx, def in ipairs(sounds.periodic) do
        local state = data.periodicState[idx]
        if state and (tickCounter - state.lastTick) >= def.cooldownTicks then
            if ZombRand(100) < def.chance then
                local soundName = def.names[ZombRand(#def.names) + 1]
                getSoundManager():PlayWorldSound(soundName, sq, 0, 0.7, 1.0, false)
            end
            state.lastTick = tickCounter
        end
    end
end

local function playHitSounds(zombie, moduleDef)
    local sounds = moduleDef.sounds
    if not sounds or not sounds.onHit then
        return
    end

    local sq = zombie:getSquare()
    if not sq then
        return
    end

    for _, def in ipairs(sounds.onHit) do
        if ZombRand(100) < def.chance then
            local soundName = def.names[ZombRand(#def.names) + 1]
            getSoundManager():PlayWorldSound(soundName, sq, 0, 0.6, 1.0, false)
        end
    end
end

-- ============================================================================
-- Distance helper
-- ============================================================================

local function getDistSq(a, b)
    local dx = a:getX() - b:getX()
    local dy = a:getY() - b:getY()
    return dx * dx + dy * dy
end

-- ============================================================================
-- Obstacle smashing: when a module zombie is stuck hitting a window or door,
-- damage/destroy it so the zombie can continue pursuing the player.
-- Only runs on the owning client (zombie:isLocal()).
-- ============================================================================

--- Damage or destroy a window the zombie is adjacent to.
---@param zombie IsoZombie
---@param window IsoWindow
local function smashWindow(zombie, window)
    if not window then
        return
    end
    local sq = window:getSquare()
    if isClient() and sq then
        local player = getPlayer()
        sendClientCommand(player, "Apocalipse_TSY", "ForceWindowThump", {
            zombieID = zombie:getOnlineID(),
            pid = RegionManager.Shared.GetReliablePID(zombie),
            x = sq:getX(),
            y = sq:getY(),
            z = sq:getZ()
        })
        return
    end

    -- Local fallback (single-player/offline)
    -- Destroy barricade first, then the window itself
    local barricade = window:getBarricadeForCharacter(zombie)
    if barricade then
        barricade:Damage(50)
        return
    end
    -- If the window has glass / is not broken, smash it
    if not window:isSmashed() then
        window:smashWindow()
        return
    end
    -- Broken and no barricade: the path should be clear now
end

--- Damage a door / barricaded door the zombie is adjacent to.
--- In MP, sends a server-authoritative thump command so door HP changes always sync.
--- In SP/local fallback, calls door:Thump(zombie) directly.
---@param zombie IsoZombie
---@param door IsoThumpable|IsoDoor
local function smashDoor(zombie, door)
    if not door then
        return
    end
    local sq = door:getSquare()
    if isClient() and sq then
        local player = getPlayer()
        sendClientCommand(player, "Apocalipse_TSY", "ForceDoorThump", {
            zombieID = zombie:getOnlineID(),
            pid = RegionManager.Shared.GetReliablePID(zombie),
            x = sq:getX(),
            y = sq:getY(),
            z = sq:getZ()
        })
        return
    end

    -- Local fallback (single-player/offline)
    door:Thump(zombie)
end

local function isEligibleObstacle(obj, thumper)
    if not obj then
        return false
    end
    -- Use vanilla target resolution. This naturally skips already-broken
    -- windows/doors that have no barricade left, while still accepting
    -- smashed windows that are still barricaded.
    local ok, thumpable = pcall(function()
        return obj:getThumpableFor(thumper)
    end)
    return ok and thumpable ~= nil
end

--- Scan the zombie's current square and adjacent squares for obstacles.
--- Returns the first window or door found, or nil.
---@param zombie IsoZombie
---@return IsoWindow|nil, IsoThumpable|IsoDoor|nil
local function findAdjacentObstacle(zombie)
    local sq = zombie:getSquare()
    if not sq then
        return nil, nil
    end

    -- Check objects on the zombie's square and immediate neighbours
    local squares = {sq}
    local dirs = {IsoDirections.N, IsoDirections.S, IsoDirections.W, IsoDirections.E}
    for _, dir in ipairs(dirs) do
        local adj = sq:getAdjacentSquare(dir)
        if adj then
            squares[#squares + 1] = adj
        end
    end

    for _, checkSq in ipairs(squares) do
        local objects = checkSq:getObjects()
        if objects then
            for j = 0, objects:size() - 1 do
                local obj = objects:get(j)
                if obj then
                    if instanceof(obj, "IsoWindow") and isEligibleObstacle(obj, zombie) then
                        return obj, nil
                    end
                    if (instanceof(obj, "IsoDoor") or (instanceof(obj, "IsoThumpable") and obj:isDoor())) and
                        isEligibleObstacle(obj, zombie) then
                        return nil, obj
                    end
                end
            end
        end
    end
    return nil, nil
end

-- ============================================================================
-- OnZombieUpdate - vaults for sprinters and behavior for tracked modules
-- ============================================================================

local function onZombieUpdate(zombie)
    if not zombie then
        return
    end

    local data = trackedZombies[zombie]
    if data and data.moduleDef.externalCombat then return end
    local vaulting = ZombieVault.update(zombie, tickCounter)
    if not data then
        return
    end
    local id = data.pid

    -- Dead zombie: fade out theme and clean up
    if zombie:isDead() then
        removeTrackedZombie(zombie, data)
        return
    end

    -- Validate outfit still matches the module (guards against recycled onlineIDs)
    if not outfitMatchesModule(zombie, data.moduleDef) then
        removeTrackedZombie(zombie, data)
        zombie:getModData().Apocalipse_TSY_IsModuleZombie = nil
        return
    end

    -- Throttle expensive per-zombie processing to reduce per-frame pressure.
    data.nextProcessTick = data.nextProcessTick or 0
    if tickCounter < data.nextProcessTick then
        return
    end
    data.nextProcessTick = tickCounter + ZOMBIE_UPDATE_INTERVAL_TICKS

    local moduleDef = data.moduleDef
    local behavior = moduleDef.behavior or {}
    local sounds = moduleDef.sounds or {}
    local detectionRange = behavior.detectionRange or 80

    -- ----------------------------------------------------------------
    -- Convergence: self-heal outfit and toughness if they diverged
    -- (e.g. makeInactive cycle reset them, late join, etc.)
    -- ----------------------------------------------------------------
    if data.expectedOutfit then
        local curOutfit = zombie:getOutfitName()
        if curOutfit ~= data.expectedOutfit then
            if DEBUG and not data._outfitFixLogged then
                print("[ZMC-Converge] z=" .. tostring(id) .. " outfit mismatch: got='" .. tostring(curOutfit) ..
                          "' expected='" .. tostring(data.expectedOutfit) .. "', fixing")
                data._outfitFixLogged = true
            end
            zombie:dressInNamedOutfit(data.expectedOutfit)
            zombie:resetModelNextFrame()
        else
            -- Outfit matched; allow logging again if it drifts later
            data._outfitFixLogged = nil
        end
    end

    -- Toughness convergence: repair modData if ownership transfer or
    -- makeInactive cycle wiped the toughness fields.
    if data.expectedToughness then
        local modData = zombie:getModData()
        local curType = modData.Apocalipse_TSY_ToughnessType
        -- Only converge if not exhausted (exhausted = system disengaged)
        if curType ~= "exhausted" then
            local expected = data.expectedToughness
            local needsFix = false
            if curType ~= expected.type then
                needsFix = true
            end
            local curMax = tonumber(modData.Apocalipse_TSY_ToughnessMaxHits)
            if curMax ~= expected.maxHits then
                needsFix = true
            end
            if needsFix then
                if DEBUG and not data._toughFixLogged then
                    print("[ZMC-Converge] z=" .. tostring(id) .. " toughness mismatch: type=" .. tostring(curType) ..
                              " maxHits=" .. tostring(curMax) .. " expected=" .. tostring(expected.type) .. "/" ..
                              tostring(expected.maxHits) .. ", fixing")
                    data._toughFixLogged = true
                end
                modData.Apocalipse_TSY_ToughnessType = expected.type
                modData.Apocalipse_TSY_ToughnessMaxHits = expected.maxHits
                -- Preserve existing hit counter (never reset to 0)
                if not modData.Apocalipse_TSY_ToughnessHitCounter then
                    modData.Apocalipse_TSY_ToughnessHitCounter = 0
                end
            else
                data._toughFixLogged = nil
            end
        end
    end

    if sounds.voicePrefix then
        applyVoicePrefix(zombie, data, sounds.voicePrefix)
    end

    local player = getPlayer()
    if not player or player:isDead() then
        return
    end

    local distSq = getDistSq(zombie, player)
    local detectionSq = detectionRange * detectionRange

    -- Out of detection range: fade out sounds, don't remove tracking
    if distSq > detectionSq then
        beginThemeFadeOut(data)
        return
    end

    -- Modules without a replacement prefix can still stop the regular voice.
    if sounds.suppressVanilla and not sounds.voicePrefix then
        suppressVanillaSounds(zombie)
    end

    -- Detection announcement (once per encounter)
    if sounds.onDetect then
        local detectRange = sounds.onDetect.range or 40
        if distSq <= (detectRange * detectRange) then
            playDetectSound(zombie, data)
        end
    end

    -- Theme music: distance-based start/stop
    if sounds.theme then
        local themeRange = sounds.theme.range or 60
        if distSq <= (themeRange * themeRange) then
            startTheme(zombie, data)
        else
            beginThemeFadeOut(data)
        end
    end

    -- Periodic sounds (roars, etc.)
    playPeriodicSounds(zombie, data)

    -- AI redirect to player (only owning client)
    if behavior.redirectToPlayer and not vaulting and zombie:isLocal() then
        local cooldown = behavior.redirectCooldownTicks or 300
        if (tickCounter - data.lastRedirectTick) >= cooldown then
            zombie:pathToLocationF(player:getX(), player:getY(), player:getZ())
            data.lastRedirectTick = tickCounter
        end

        -- Obstacle smashing: if the zombie is stuck on a window/door, break
        -- through it and re-redirect to the player.
        if behavior.smashObstacles then
            local smashCooldown = behavior.smashCooldownTicks or 10
            if not data.lastSmashTick then
                data.lastSmashTick = 0
            end
            if (tickCounter - data.lastSmashTick) >= smashCooldown then
                -- Vanilla tracks door/window banging via thumpTarget, not
                -- via getTarget(). A zombie can keep targeting the player
                -- while simultaneously thumping an obstacle in the way.
                local isStuck = false
                local thumpTarget = nil
                local ok, result = pcall(function()
                    return zombie:getThumpTarget()
                end)
                if ok then
                    thumpTarget = result
                end
                if thumpTarget then
                    isStuck = true
                else
                    local window, door = findAdjacentObstacle(zombie)
                    isStuck = window ~= nil or door ~= nil
                end
                if isStuck then
                    local window = nil
                    local door = nil
                    window, door = findAdjacentObstacle(zombie)
                    if window then
                        smashWindow(zombie, window)
                        data.lastSmashTick = tickCounter
                    elseif door then
                        smashDoor(zombie, door)
                        data.lastSmashTick = tickCounter
                    end
                    -- Re-redirect immediately after clearing obstacle
                    zombie:pathToLocationF(player:getX(), player:getY(), player:getZ())
                    data.lastRedirectTick = tickCounter
                end
            end
        end
    end
end

-- ============================================================================
-- OnWeaponHitCharacter - hit sounds for tracked module zombies
-- ============================================================================

local function onWeaponHitCharacter(attacker, target, weapon, damage)
    local player = getPlayer()
    if not player or attacker ~= player then
        return
    end
    if not instanceof(target, "IsoZombie") or not target:isAlive() then
        return
    end

    local data = trackedZombies[target]
    if not data then
        return
    end

    playHitSounds(target, data.moduleDef)
end

-- Called once from the shared hit handler, before the engine applies damage.
function RegionManager.ZombieModuleClient.onWeaponHitReaction(zombie)
    local tracked = trackedZombies[zombie]
    local moduleDef = tracked and tracked.moduleDef
    if not moduleDef and RegionManager.ZombieModules.hasRegisteredOutfits() then
        moduleDef = RegionManager.ZombieModules.getByOutfit(zombie:getOutfitName())
    end

    resistedHits[zombie] = nil
    if not moduleDef or moduleDef.resistKnockback ~= true or zombie:isOnFloor() then return false end
    local chance = tonumber(moduleDef.knockbackResistanceChance) or 100
    if chance >= 100 or (chance > 0 and ZombRandFloat(0, 100) < chance) then
        resistedHits[zombie] = true
        return true
    end
    return false
end

-- ============================================================================
-- Tick counter + periodic outfit enforcement
-- We iterate the trackedZombies map directly instead of scanning the full
-- cell zombie list, so cost is O(tracked) not O(cell zombies). Dead/nil
-- refs are also pruned here.
-- ============================================================================

local OUTFIT_ENFORCE_INTERVAL = 60 -- ~0.5 seconds at 60 FPS

local function onTick()
    tickCounter = tickCounter + 1
    tickFadingThemes()

    -- Vanilla writes its reaction after OnWeaponHitCharacter returns.
    for zombie in pairs(resistedHits) do
        resistedHits[zombie] = nil
        if zombie:isAlive() and zombie:getSquare() and not zombie:isOnFloor() then
            zombie:setHitForce(0)
            zombie:setStaggerBack(false)
            zombie:setKnockedDown(false)
            zombie:setHitReaction("")
            zombie:setUsePhysicHitReaction(false)
            if zombie:isCurrentState(StaggerBackState.instance()) then
                zombie:changeState(ZombieIdleState.instance())
            end
        end
    end

    if tickCounter % DISCOVERY_INTERVAL == 0 then
        local now = getTimestampMs()
        for zombie, entry in pairs(discoveries) do
            if zombie:isDead() or not zombie:getSquare() or now >= entry.expires then
                discoveries[zombie] = nil
            else
                local outfit = zombie:getOutfitName()
                local moduleDef = RegionManager.ZombieModules.getByOutfit(outfit)
                if moduleDef then
                    zombie:getModData().Apocalipse_TSY_IsModuleZombie = true
                    requestManagedState(zombie, moduleDef, entry)
                elseif outfit then
                    discoveries[zombie] = nil
                end
            end
        end
        for onlineID, state in pairs(pendingStates) do
            if now >= state.expires or applyManagedState(state.args) ~= false then
                pendingStates[onlineID] = nil
            end
        end
    end

    if tickCounter % OUTFIT_ENFORCE_INTERVAL ~= 0 then
        return
    end

    for zombie, data in pairs(trackedZombies) do
        local square = zombie:getSquare()
        if zombie:isDead() or zombie:getOnlineID() ~= data.onlineID or not square
            or not square:getMovingObjects():contains(zombie) then
            removeTrackedZombie(zombie, data)
        elseif data.expectedOutfit then
            local localOwner = zombie:isLocal()
            if localOwner and not data.localOwner then
                local discovery = getDiscovery(zombie)
                discovery.reapply = true
                requestManagedState(zombie, data.moduleDef, discovery)
            end
            data.localOwner = localOwner
            local curOutfit = zombie:getOutfitName()
            if curOutfit ~= data.expectedOutfit then
                zombie:dressInNamedOutfit(data.expectedOutfit)
                zombie:resetModelNextFrame()
            end
        end
    end
end

-- Handle server commands
---@param module string
---@param command string
---@param args table
local function Apocalipse_TSY_OnServerCommand(module, command, args)
    if module ~= "Apocalipse_TSY" then
        return
    end

    -- ========================================================================
    -- Handle tough zombie hit broadcast from server
    -- ========================================================================
    if command == "ManagedZombieState" and args then
        if applyManagedState(args, true) == false then
            pendingStates[args.z] = { args = args, expires = getTimestampMs() + DISCOVERY_TIMEOUT_MS }
        elseif args.z then
            pendingStates[args.z] = nil
        end
        return
    end
    if command == "ToughZombieHit" then
        local zombieID = args.zombieID
        local persistentID = args.persistentID
        local hitCounter = args.hitCounter
        local maxHits = args.maxHits
        local isExhausted = args.isExhausted
        local zombieX = args.x
        local zombieY = args.y
        RegionManager.Shared.ApplyToughZombieHit(zombieID, persistentID, hitCounter, maxHits, isExhausted, zombieX,
            zombieY)
        return
    end
end

-- ============================================================================
-- Register event hooks
-- ============================================================================

Events.OnZombieUpdate.Add(onZombieUpdate)
Events.OnZombieCreate.Add(function(zombie)
    ZombieVault.forget(zombie)
    local old = trackedZombies[zombie]
    if old then removeTrackedZombie(zombie, old) end
    discoveries[zombie] = nil
    if RegionManager.ZombieModules.hasRegisteredOutfits() then
        local flags = zombie:getModData()
        flags.Apocalipse_TSY_ForceModuleId = nil
        local outfit = zombie:getOutfitName()
        local moduleDef = RegionManager.ZombieModules.getByOutfit(outfit)
        flags.Apocalipse_TSY_IsModuleZombie = moduleDef and true or nil
        if moduleDef or not outfit then getDiscovery(zombie) end
    end
end)
Events.OnZombieDead.Add(function(zombie)
    ZombieVault.forget(zombie)
    local data = trackedZombies[zombie]
    if data then removeTrackedZombie(zombie, data) end
    discoveries[zombie] = nil
end)
Events.OnWeaponHitCharacter.Add(onWeaponHitCharacter)
Events.OnTick.Add(onTick)
if Events.OnDisconnect then
    Events.OnDisconnect.Add(function()
        for zombie, data in pairs(trackedZombies) do removeTrackedZombie(zombie, data) end
        for zombie in pairs(discoveries) do discoveries[zombie] = nil end
        for id in pairs(managedByID) do managedByID[id] = nil end
        for id in pairs(pendingStates) do pendingStates[id] = nil end
    end)
end
Events.OnServerCommand.Add(Apocalipse_TSY_OnServerCommand)
