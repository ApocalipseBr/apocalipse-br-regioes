const fs = require('node:fs');
const path = require('node:path');

module.exports = function (mod, run) {
    const read = name => fs.readFileSync(path.join(mod, '42.18/media/lua', name), 'utf8');
    run(`
        local function eventTable()
            return setmetatable({}, { __index = function(events, key)
                local callbacks = {}
                events[key] = { Add = function(fn) callbacks[#callbacks + 1] = fn end,
                    fire = function(...) for _, fn in ipairs(callbacks) do fn(...) end end }
                return events[key]
            end })
        end
        local server, now = true, 1000
        local storage, incoming, outgoing = {}, {}, {}
        local player = { getX = function() return 10 end, getY = function() return 10 end,
            isDead = function() return false end }
        local zombies, moving = {}, {}
        local square = { getMovingObjects = function() return moving end }
        local function makeList(values)
            return { size = function() return #values end, get = function(_, i) return values[i + 1] end }
        end
        local cell = { getZombieList = function() return makeList(zombies) end,
            getGridSquare = function() return square end }
        function moving:contains(z)
            for _, value in ipairs(zombies) do if value == z then return true end end
            return false
        end
        function moving:size() return #zombies end
        function moving:get(i) return zombies[i + 1] end
        isServer = function() return server end
        isClient = function() return not server end
        getPlayer = function() return player end
        getCell = function() return cell end
        getOnlinePlayers = function() return makeList({player}) end
        getTimestampMs = function() return now end
        getSandboxOptions = function() return {} end
        instanceof = function(z, class) return z.zombie and class == 'IsoZombie' end
        sendServerCommand = function(_, _, cmd, args) outgoing[#outgoing + 1] = {cmd, args} end
        sendClientCommand = function(_, _, cmd, args) incoming[#incoming + 1] = {cmd, args} end
        ModData = { getOrCreate = function(key)
            storage[key] = storage[key] or {}
            return storage[key]
        end }
        RegionManager = {}
        Events = eventTable()
        next = nil -- Project Zomboid's Kahlua environment does not expose it.
        require = function() end
        ${read('shared/RegionManager_ZombieShared.lua')}
        ${read('shared/RegionManager_ZombieModules.lua')}
        assert(not RegionManager.ZombieModules.hasRegisteredOutfits())
        local function loadHelper() ${read('server/RegionManager_ZombieServerHelper.lua')} end
        local serverHelper = loadHelper()
        local vault = { update = function() end, forget = function() end }
        require = function(name)
            if name == 'RegionManager_ZombieServerHelper' then return serverHelper end
            if name == 'RegionManager_ZombieVault' then return vault end
            if name == 'RegionManager_ZombieWallClimb' then return { update = function() end, forget = function() end } end
        end
        ${read('server/RegionManager_ZombieServer.lua')}
        local serverEvents = Events
        local boss = { id = 'testBoss', outfitNames = {'BossA', 'BossB'}, protectFirstHit = true,
            stats = { isTough = true, isSprinter = true, maxHits = 2, bossHealth = 5 },
            sounds = { theme = { name = 'BossTheme' } } }
        RegionManager.ZombieModules.register(boss)
        assert(RegionManager.ZombieModules.hasRegisteredOutfits())
        local function makeZombie(onlineID, outfitID, outfit)
            local z = { zombie = true, id = onlineID, outfitID = outfitID, outfit = outfit,
                flags = {}, health = 1, dead = false }
            function z:getOnlineID() return self.id end
            function z:getPersistentOutfitID() return self.outfitID end
            function z:getOutfitName() return self.outfit end
            function z:getModData() return self.flags end
            function z:isFemale() return false end
            function z:isLocal() return true end
            function z:isDead() return self.dead end
            function z:isAlive() return not self.dead end
            function z:getSquare() return square end
            function z:getX() return 10 end
            function z:getY() return 10 end
            function z:getZ() return 0 end
            function z:getHealth() return self.health end
            function z:setHealth(value) self.health = value end
            function z:doSprinter() self.sprinter = true end
        function z:getSpeedType() return self.sprinter and 1 or 2 end
            function z:setAvoidDamage(value) self.shielded = value end
            function z:avoidDamage() return self.shielded end
            function z:setKnockedDown(value) self.knockedDown = value end
            function z:setStaggerBack(value) self.staggerBack = value end
            function z:isOnFloor() return self.onFloor end
            function z:setHitForce(value) self.hitForce = value end
            function z:setHitReaction(value) self.hitReaction = value end
            function z:setUsePhysicHitReaction(value) self.physicHitReaction = value end
            function z:isCurrentState(state) return self.state == state end
            function z:changeState(state) self.state = state end
            return z
        end
        local original = makeZombie(-1, 65537, 'BossA')
        zombies = {original}
        local pid = RegionManager.ZombieModules.attachServerZombie(original, boss, 'BossA')
        original.id = 4
        serverEvents.OnTick.fire()
        assert(original.sprinter and original.health == 5 and outgoing[1][2].pid == pid)
        local function serverMessage(command, args)
            serverEvents.OnClientCommand.fire('Apocalipse_TSY', command, player, args)
        end
        serverMessage('ZombieHitTough', {zombieID = 4, managedModule = boss.id})
        assert(outgoing[#outgoing][2].hitCounter == 1)

        -- A real recreation has a fresh object and can initially have no visual.
        local reloaded = makeZombie(-1, 65537 + 32768)
        zombies = {reloaded}
        serverEvents.OnZombieCreate.fire(reloaded)
        reloaded.id = 7
        serverEvents.OnTick.fire()
        assert(reloaded.flags.Apocalipse_TSY_ToughnessHitCounter == 1)
        assert(reloaded.health == 5)
        assert(outgoing[#outgoing][2].pid == pid and outgoing[#outgoing][2].z == 7)
        local beforeLastHit = outgoing[#outgoing]

        server = false
        Events = eventTable()
        local function loadShared() ${read('shared/RegionManager_ZombieShared.lua')} end
        loadShared()
        ${read('client/RegionManager_ZombieModuleClient.lua')}
        RegionManager.Shared.ServerSideProperties = function(z) z.reapplied = (z.reapplied or 0) + 1 end
        local copy = makeZombie(7, 65537, 'BossA')
        zombies = {copy}
        Events.OnZombieCreate.fire(copy)
        assert(copy.flags.Apocalipse_TSY_IsModuleZombie == true)
        Events.OnWeaponHitCharacter.fire(player, copy)
        assert(copy.shielded and incoming[1][1] == 'ZombieHitTough' and not incoming[1][2].persistentID)
        zombies = {reloaded}
        serverMessage(incoming[1][1], incoming[1][2])
        assert(outgoing[#outgoing][2].hitCounter == 2)
        local snapshot = outgoing[#outgoing]
        zombies = {copy}
        Events.OnServerCommand.fire('Apocalipse_TSY', snapshot[1], snapshot[2])
        assert(copy.reapplied == 1 and copy.flags.Apocalipse_TSY_ToughnessType == 'exhausted')
        assert(not copy.shielded)
        Events.OnWeaponHitCharacter.fire(player, copy)
        assert(#incoming == 1 and not copy.shielded)
        local stagger, idle = {}, {}
        StaggerBackState = { instance = function() return stagger end }
        ZombieIdleState = { instance = function() return idle end }
        local rolls, roll = 0, 74
        ZombRandFloat = function() rolls = rolls + 1; return roll end
        local function checkKnockback(expected, shielded)
            copy.staggerBack, copy.knockedDown, copy.hitForce, copy.state = nil, true, 1, stagger
            Events.OnWeaponHitCharacter.fire(player, copy)
            if shielded then assert(copy.shielded and copy.staggerBack == not expected) end
            -- The engine can write its native reaction after the Lua callback.
            copy.staggerBack = true
            Events.OnTick.fire()
            assert(copy.staggerBack == not expected)
            assert(copy.knockedDown == (not shielded and not expected))
            assert(copy.hitForce == (expected and 0 or 1))
            assert(copy.state == (expected and idle or stagger))
        end
        boss.knockbackResistanceChance = 100
        checkKnockback(false)
        boss.resistKnockback = true
        boss.knockbackResistanceChance = 0
        checkKnockback(false)
        boss.knockbackResistanceChance = 75
        checkKnockback(true)
        roll = 75
        checkKnockback(false)
        boss.knockbackResistanceChance = 100
        checkKnockback(true)
        copy.onFloor = true
        checkKnockback(false)
        copy.onFloor = false
        assert(rolls == 2 and #incoming == 1 and not copy.shielded)
        copy.flags.Apocalipse_TSY_ToughnessType = 'tough'
        copy.flags.Apocalipse_TSY_ToughnessHitCounter = 0
        checkKnockback(true, true)
        assert(#incoming == 2 and incoming[2][1] == 'ZombieHitTough')
        incoming[2] = nil
        copy:setAvoidDamage(false)
        copy.flags.Apocalipse_TSY_ToughnessType = 'exhausted'
        copy.flags.Apocalipse_TSY_ToughnessHitCounter = 2
        boss.resistKnockback, boss.knockbackResistanceChance = nil, nil
        -- An older replay must not refill armor or reapply the entire loadout.
        Events.OnServerCommand.fire('Apocalipse_TSY', beforeLastHit[1], beforeLastHit[2])
        assert(copy.reapplied == 1 and copy.flags.Apocalipse_TSY_ToughnessHitCounter == 2)

        local fresh = makeZombie(7, 65537, 'BossA')
        zombies = {fresh}
        Events.OnZombieCreate.fire(fresh)
        for i = 1, 15 do Events.OnTick.fire() end
        assert(incoming[#incoming][1] == 'RequestManagedZombie')
        zombies = {reloaded}
        serverMessage(incoming[#incoming][1], incoming[#incoming][2])
        local reloadSnapshot = outgoing[#outgoing]
        zombies = {fresh}
        Events.OnServerCommand.fire('Apocalipse_TSY', reloadSnapshot[1], reloadSnapshot[2])
        assert(fresh.flags.Apocalipse_TSY_ToughnessType == 'exhausted')

        local function watchTheme(zombie)
            local emitter = { starts = 0, stops = 0 }
            function zombie:getEmitter() return emitter end
            function emitter:playSoundImpl(name, proxy)
                assert(name == 'BossTheme' and proxy == nil)
                self.starts = self.starts + 1
                return self.starts
            end
            function emitter:setVolume(instance, volume)
                assert(instance == 1 and volume < 1)
                self.volume = volume
            end
            function emitter:stopSoundLocal(instance)
                assert(instance == 1)
                self.stops = self.stops + 1
            end
            Events.OnZombieUpdate.fire(zombie)
            assert(emitter.starts == 1)
            return emitter
        end

        local freshTheme = watchTheme(fresh)
        -- The death event can arrive before the next update knows the zombie is dead.
        Events.OnZombieDead.fire(fresh)
        zombies = {copy}
        Events.OnTick.fire()
        assert(freshTheme.volume and freshTheme.stops == 0)
        for i = 1, 180 do Events.OnTick.fire() end
        Events.OnZombieUpdate.fire(fresh)
        assert(freshTheme.starts == 1 and freshTheme.stops == 1)

        -- An observing client can lose the zombie without a local death event.
        local observerTheme = watchTheme(copy)
        zombies = {}
        for i = 1, 240 do Events.OnTick.fire() end
        assert(observerTheme.volume and observerTheme.stops == 1)

        local quiet = { id = 'quiet', outfitNames = {'QuietBody'}, sounds = {
            suppressVanilla = true, voicePrefix = 'Silent',
        } }
        RegionManager.ZombieModules.register(quiet)
        local creature = makeZombie(8, 131075, 'QuietBody')
        local descriptor = { prefix = 'MaleZombie' }
        local stopped = {}
        local emitter = { stopSoundByName = function(_, name) stopped[#stopped + 1] = name end }
        function descriptor:getVoicePrefix() return self.prefix end
        function descriptor:setVoicePrefix(prefix) self.prefix = prefix end
        function creature:getDescriptor() return descriptor end
        function creature:getEmitter() return emitter end
        function creature:getVoiceSoundName() return descriptor.prefix .. 'VoiceB' end
        function creature:getBiteSoundName() return descriptor.prefix .. 'BiteB' end
        function creature:getHurtSound() return self.hurt end
        function creature:setHurtSound(sound) self.hurt = sound end
        creature.hurt = 'MaleZombieHurt'

        zombies = {creature}
        RegionManager.ZombieModuleClient.initZombie(creature, quiet.id)
        assert(descriptor.prefix == 'Silent' and creature.hurt == 'SilentHurt')
        assert(table.concat(stopped, ',') == 'MaleZombieVoiceB,MaleZombieBiteB,MaleZombieHurt')

        -- Native outfit application can reset the descriptor and hurt alias.
        descriptor.prefix, creature.hurt = 'FemaleZombie', 'FemaleZombieHurt'
        Events.OnZombieUpdate.fire(creature)
        assert(descriptor.prefix == 'Silent' and creature.hurt == 'SilentHurt')
        Events.OnZombieCreate.fire(creature)
        assert(descriptor.prefix == 'FemaleZombie' and creature.hurt == 'FemaleZombieHurt')

        -- Cleanup preserves aliases replaced independently after attachment.
        RegionManager.ZombieModuleClient.initZombie(creature, quiet.id)
        descriptor.prefix, creature.hurt = 'Other', 'OtherHurt'
        Events.OnZombieDead.fire(creature)
        assert(descriptor.prefix == 'Other' and creature.hurt == 'OtherHurt')

        server = true
        local unarmored = makeZombie(9, 196609, 'QuietBody')
        function unarmored:doShambler() self.sprinter = false end
        quiet.stats.isShambler = true
        zombies = {unarmored}
        local unarmoredPID = RegionManager.ZombieModules.attachServerZombie(unarmored, quiet, 'QuietBody')
        assert(unarmored.flags.Apocalipse_TSY_IsToughZombie == nil)
        quiet.stats.isTough, quiet.stats.maxHits = true, 3
        assert(RegionManager.ZombieModules.attachServerZombie(unarmored, quiet, 'QuietBody') == unarmoredPID)
        serverEvents.OnTick.fire()
        assert(unarmored.flags.Apocalipse_TSY_ToughnessMaxHits == 3 and outgoing[#outgoing][2].hitCounter == 0)

        local duplicateOutfit = makeZombie(10, 196609 + 32768, 'QuietBody')
        assert(not RegionManager.ZombieModules.attachServerZombie(duplicateOutfit, quiet, 'QuietBody', nil, 262145))
        assert(duplicateOutfit.flags.Apocalipse_TSY_ToughnessMaxHits == nil)

        local second = makeZombie(10, 196610, 'QuietBody')
        function second:doShambler() self.sprinter = false end
        zombies = {unarmored, second}
        local secondPID = RegionManager.ZombieModules.attachServerZombie(second, quiet, 'QuietBody', nil, 262145)
        assert(secondPID and secondPID ~= unarmoredPID)
        serverEvents.OnTick.fire()
        for hit = 1, 3 do
            serverMessage('ZombieHitTough', {zombieID = 9, managedModule = quiet.id})
            assert(unarmored.flags.Apocalipse_TSY_ToughnessHitCounter == hit)
            assert(second.flags.Apocalipse_TSY_ToughnessHitCounter == 0)
        end
        assert(unarmored.flags.Apocalipse_TSY_ToughnessType == 'exhausted')
        assert(RegionManager.ZombieModules.attachServerZombie(unarmored, quiet, 'QuietBody') == unarmoredPID)
        assert(unarmored.flags.Apocalipse_TSY_ToughnessHitCounter == 3)

        -- A restored boss damages the exact barricade selected by the engine.
        boss.behavior = { smashObstacles = true, smashDamage = 40, smashCooldownTicks = 50 }
        boss.sounds = nil
        local objects = {}
        function square:getX() return 10 end
        function square:getY() return 10 end
        function square:getZ() return 0 end
        function square:getObjects() return makeList(objects) end
        function square:transmitRemoveItemFromSquare(obstacle)
            table.remove(objects, obstacle:getObjectIndex() + 1)
            obstacle.removed = true
        end
        instanceof = function(object, class)
            return object and (object.class == class or (object.zombie and class == 'IsoZombie'))
        end
        local function makeObstacle(class, health)
            local obstacle = { class = class, health = health }
            function obstacle:getSquare() return square end
            function obstacle:getObjectIndex()
                for i, object in ipairs(objects) do if object == self then return i - 1 end end
                return -1
            end
            function obstacle:getThumpableFor()
                if not self:isDestroyed() then return self.barricade or self end
            end
            function obstacle:isDestroyed() return self.health <= 0 end
            function obstacle:getNumPlanks() return self.health > 80 and 2 or 1 end
            function obstacle:isMetal() return false end
            function obstacle:getHealth() return self.health end
            function obstacle:Damage(amount) self.health = math.max(0, self.health - amount) end
            function obstacle:sendObjectChange(change) self.change = change end
            return obstacle
        end
        IsoObjectChange = { STATE = 'STATE' }
        local door = makeObstacle('IsoDoor', 100)
        local window = makeObstacle('IsoWindow', 100)
        local boards = makeObstacle('IsoBarricade', 120)
        objects = {door, window, boards}
        window.barricade, door.barricade = boards, boards

        zombies = {reloaded}
        function reloaded:getOwnerPlayer() return self.owner end
        reloaded.owner = player
        serverMessage('RequestManagedZombie', {zombieID = 7, managedModule = boss.id})
        local restored = outgoing[#outgoing]
        local simulation = makeZombie(7, 65537, 'BossA')
        function simulation:getThumpTarget() return self.thump end
        local function updateWithTarget(target)
            simulation.thump = target
            local count = #incoming
            Events.OnZombieUpdate.fire(simulation)
            if #incoming > count then return incoming[#incoming] end
        end
        server = false
        zombies = {simulation}
        Events.OnServerCommand.fire('Apocalipse_TSY', restored[1], restored[2])
        assert(not updateWithTarget(nil))
        local request = updateWithTarget(window)
        assert(request[1] == 'SmashObstacle' and request[2].kind == 'barricade' and request[2].index == 2)
        for i = 1, 49 do Events.OnTick.fire() end
        assert(not updateWithTarget(door))
        Events.OnTick.fire()
        local throughDoor = updateWithTarget(door)
        assert(throughDoor[2].index == request[2].index)
        for i = 1, 50 do Events.OnTick.fire() end
        local direct = updateWithTarget(boards)
        assert(direct[2].index == request[2].index)

        server = true
        zombies = {reloaded}
        reloaded.owner = nil
        serverMessage(request[1], request[2])
        assert(boards.health == 120)
        reloaded.owner = player
        serverMessage(request[1], request[2])
        assert(boards.health == 80 and boards.change == 'STATE')
        serverMessage(request[1], request[2])
        assert(boards.health == 80)
        now = now + 100
        serverMessage(throughDoor[1], throughDoor[2])
        assert(boards.health == 40)
        now = now + 100
        serverMessage(direct[1], direct[2])
        assert(boards.removed and door.health == 100 and window.health == 100)
    `, 'managed zombie sync, chunk recreation, and theme cleanup');
};
