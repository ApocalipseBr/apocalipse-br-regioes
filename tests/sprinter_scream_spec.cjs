const fs = require('node:fs');
const path = require('node:path');

module.exports = (mod, run) => {
    const source = fs.readFileSync(path.join(mod, '42.18/media/lua/client/Apocalipse_TSY_Main.lua'), 'utf8');
    const fixture = `
        local clock, roll, rolls, sounds, alerts = 50, 0, 0, {}, {}
        local function event()
            local hooks = {}
            return {
                Add = function(fn) hooks[#hooks + 1] = fn end,
                Remove = function(fn)
                    for i = #hooks, 1, -1 do if hooks[i] == fn then table.remove(hooks, i) end end
                end,
                run = function(...)
                    local scheduled = { table.unpack(hooks) }
                    for _, fn in ipairs(scheduled) do fn(...) end
                end,
            }
        end
        Events = {OnGameStart = event(), OnZombieDead = event(), OnZombieUpdate = event(), OnTick = event()}
        local player = {getX = function() return 0 end, getY = function() return 0 end,
            getZ = function() return 1 end, isDead = function() return false end}
        getPlayer = function() return player end
        isServer = function() return false end
        getGameTime = function() return { getWorldAgeHours = function() return clock end } end
        getClimateManager = function() return { getNightStrength = function() return 0 end } end
        getSoundManager = function()
            return { PlayWorldSound = function(_, name, square) sounds[#sounds + 1] = {name, square} end }
        end
        addSound = function(_, _, _, z) alerts[#alerts + 1] = z end
        ZombRand = function(min, max)
            if min == 0 and max == 100 then rolls = rolls + 1; return roll end
            return min
        end
        local settings = { TickRate = 6, ScreechChance = 100, ChaseScreechChance = 50,
            ClusterCooldownHours = 0.01, ChaseCooldownHours = 0.03 }
        SandboxVars = { Apocalipse_TSY = settings }
        local function zombie(dist)
            local z = { dist = dist, data = {}, target = player, visible = true, checks = 0 }
            function z:isDead() return self.dead end
            function z:getModData() return self.data end
            function z:getTarget() return self.target end
            function z:getOutfitName() return self.outfit end
            function z:getX() return self.dist end
            function z:getY() return 0 end
            function z:getSpeedType() self.checks = self.checks + 1; return self.speed or 1 end
            function z:DistTo() return self.dist end
            function z:CanSee() return self.visible end
            function z:getSquare() return self end
            function z:playSound(name) sounds[#sounds + 1] = { name, self } end
            return z
        end
        local function tick(count)
            for i = 1, count or 1 do Events.OnTick.run() end
        end
        local load = function() ${source} end
        load()
        Events.OnGameStart.run()
        local update = Events.OnZombieUpdate.run
    `;

    run(fixture + `
        local first, second = zombie(12), zombie(14)
        first.data.Apocalipse_TSY_NextTick = 100000
        first.data.Apocalipse_TSY_IgnoreAlertUntil = 100000
        tick()
        update(first)
        assert(#sounds == 1 and sounds[1][2] == first and alerts[1] == 1, 'old tick deadlines do not silence a new session')
        update(second)
        assert(#sounds == 1 and not second.data.Apocalipse_TSY_HasFarScreamed and rolls == 1,
            'a full cluster defers discovery without using up the roll')
        tick(5)
        update(second)
        assert(second.checks == 1, 'the scream sampler keeps its own six-tick budget')
        clock = clock + 0.011
        tick()
        update(second)
        assert(#sounds == 2 and sounds[2][2] == second, 'discovery plays after the cluster clears')

        local close = zombie(4)
        update(close)
        tick(6)
        update(close)
        assert(not close.data.Apocalipse_TSY_HasNearScreamed, 'a full cluster does not consume close scream')
        clock = clock + 0.011
        tick(6)
        update(close)
        tick(11)
        assert(#sounds == 3 and sounds[3][2] == close, 'the delayed close scream is recovered')
    `, 'sprinter scream cadence, stale deadlines, discovery and near cluster retry');

    run(fixture + `
        settings.TickRate = 1
        settings.ScreechChance = 0
        settings.EnableNearScream = false
        settings.AlertNearbyZombies = false
        tick()
        local sprinter, shambler, boss, blocked = zombie(15), zombie(15), zombie(15), zombie(15)
        shambler.speed = 3
        boss.data.Apocalipse_TSY_IsModuleZombie = true
        blocked.visible = false
        update(shambler)
        update(boss)
        update(blocked)
        assert(not shambler.data.Apocalipse_TSY_HasFarScreamed and not boss.data.Apocalipse_TSY_HasFarScreamed
            and not blocked.data.Apocalipse_TSY_HasFarScreamed)
        update(sprinter)
        assert(#sounds == 0 and rolls == 0, '0 percent discovery is disabled even when the roll would be zero')
        roll = 99
        update(sprinter)
        assert(rolls == 1 and #sounds == 0)
        clock = clock + 0.02
        tick()
        update(sprinter)
        assert(rolls == 1, 'a failed chase roll still waits for the configured cooldown')
        clock = clock + 0.011
        tick()
        roll = 0
        update(sprinter)
        assert(rolls == 2 and #sounds == 1 and #alerts == 0)
    `, 'sprinter eligibility, zero discovery chance and chase chance cooldown');

    run(fixture + `
        settings.TickRate = 1
        settings.ChaseScreechChance = 100
        tick()
        local first, follower = zombie(12), zombie(4)
        update(first)
        update(follower)
        update(follower)
        assert(not follower.data.Apocalipse_TSY_HasNearScreamed)
        follower.dist = 15
        clock = clock + 0.04
        tick()
        update(follower)
        assert(#sounds == 2 and sounds[2][2] == follower,
            'a sprinter can still scream during pursuit if its close scream was blocked')
    `, 'close-range cluster suppression does not block later chase screams');

    run(fixture + `
        settings.TickRate = 1
        local nemesis = zombie(14)
        nemesis.outfit = 'Nemesis'
        RegionManager = { ZombieModules = {
            hasRegisteredOutfits = function() return true end,
            getByOutfit = function(name) if name == 'Nemesis' then return {} end end,
        } }
        local external = zombie(16)
        external.data.Apocalipse_TSY_SuppressSprinterScreams = true
        tick()
        update(nemesis)
        update(external)
        assert(#sounds == 0 and rolls == 0 and #alerts == 0, 'reserved voices are skipped before any scream roll')
        assert(not nemesis.data.Apocalipse_TSY_IsModuleZombie, 'the outfit is sufficient before confirmation')

        local pending = zombie(4)
        update(pending)
        update(pending)
        assert(pending.data.Apocalipse_TSY_HasNearScreamed and #sounds == 0)
        pending.data.Apocalipse_TSY_SuppressSprinterScreams = true
        tick(11)
        assert(#sounds == 0, 'a delayed close scream honors an opt-out received after scheduling')
        pending.data.Apocalipse_TSY_SuppressSprinterScreams = nil
        assert(external.data.Apocalipse_TSY_SuppressSprinterScreams, "Regions does not clear another mod's flag")
    `, 'Nemesis outfit and per-zombie sound opt-out');

    console.log('Sprinter scream cadence, cluster retry and chase cooldown checks passed.');
};

