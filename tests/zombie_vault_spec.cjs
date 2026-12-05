const fs = require('node:fs');
const path = require('node:path');

module.exports = function (mod, run) {
    const source = fs.readFileSync(path.join(mod, '42.18/media/lua/client/RegionManager_ZombieVault.lua'), 'utf8');
    run(`
        local function loadVault() ${source} end
        local vault = loadVault()
        local now = 1000
        local tick = 0
        local function update(zombie) return vault.update(zombie, tick) end
        local multiplayer = true
        getTimestampMs = function() return now end
        isClient = function() return multiplayer end
        instanceof = function(object, class) return object.class == class end
        IsoDirections = { N = "N", S = "S", E = "E", W = "W" }
        IsoFlagType = setmetatable({}, { __index = function(_, key) return key end })
        local cell = { getGridSquare = function() return nil end }
        getCell = function() return cell end

        local objects, edgeScans = {}, 0
        local list = {
            size = function() return #objects end,
            get = function(_, index) return objects[index + 1] end,
        }
        local square = {
            getX = function() return 10 end, getY = function() return 20 end, getZ = function() return 0 end,
            isOutside = function() return true end,
            getObjects = function() edgeScans = edgeScans + 1; return list end,
        }
        local landing = {
            TreatAsSolidFloor = function() return true end,
            isOutside = function() return true end,
            isSolid = function() return false end,
            isSolidTrans = function() return false end,
        }
        function square:getAdjacentSquare() return landing end
        local fence = {
            getObjectIndex = function() return 0 end,
            getProperties = function()
                return { has = function(_, flag) return flag == "TallHoppableN" end }
            end,
        }
        local window = {
            class = "IsoWindow", breaks = 0, debris = 0,
            getObjectIndex = function() return 0 end,
            getSquare = function() return square end,
            IsOpen = function() return false end,
            isSmashed = function(self) return self.breaks > 0 end,
            isInvincible = function() return false end,
            isBarricaded = function(self) return self.barricaded end,
            smashWindow = function(self) self.breaks = self.breaks + 1 end,
            addBrokenGlass = function(self) self.debris = self.debris + 1 end,
        }

        local fenceState = { setParams = function(_, zombie, dir) zombie.crossingDirection = dir end }
        ClimbOverFenceState = { instance = function() return fenceState end }
        local function zombie(owner, action, target)
            local z = { owner = owner, action = action, thumpTarget = target, vars = {}, events = 0 }
            function z:getSpeedType() return 1 end
            function z:getActionStateName() return self.action end
            function z:getRealState() return self.realState end
            function z:isDead() return false end
            function z:isCrawling() return false end
            function z:isRagdoll() return false end
            function z:isKnockedDown() return false end
            function z:isLocal() return self.owner end
            function z:getSquare() return square end
            function z:getCardinalDirection() return "N" end
            function z:getY() return 20.2 end
            function z:getThumpTarget() return self.thumpTarget end
            function z:setThumpTarget(value) self.thumpTarget = value end
            function z:faceDirection(dir) assert(dir == "N") end
            function z:getVariableBoolean(key) return self.vars[key] == true end
            function z:getVariableString(key) return self.vars[key] or "" end
            function z:setVariable(key, value) self.vars[key] = value end
            function z:clearVariable(key) self.vars[key] = nil end
            function z:reportEvent(event)
                assert(event == "EventClimbFence" and self.crossingDirection == "N")
                assert(self.vars.RegionManagerFenceVault == "tall")
                self.events = self.events + 1
            end
            return z
        end

        local observer = zombie(false, "thump", window)
        update(observer)
        assert(window.breaks == 0, "a remote zombie must not smash a window")
        local owner = zombie(true, "thump", window)
        window.barricaded = true
        assert(not update(owner) and window.breaks == 0)
        window.barricaded = false
        tick = 9
        assert(not update(owner) and window.breaks == 0, "window checks wait ten ticks")
        tick = 10
        assert(update(owner) and window.breaks == 1)
        update(owner)
        assert(window.breaks == 1 and window.debris == 1)

        observer.action = "climbwindow"
        observer.vars.ClimbWindowOutcome = "success"
        assert(update(observer) and observer.vars.RegionManagerWindowVault)
        local lowVault = zombie(false, "climbfence")
        assert(update(lowVault) and lowVault.vars.RegionManagerFenceVault == "clean")

        objects[1] = fence
        owner = zombie(true, "thump", fence)
        assert(update(owner) and owner.events == 0 and owner.thumpTarget == nil)
        owner.action = "idle"
        assert(update(owner) and owner.events == 1, "a queued climb starts before the next scan")
        assert(update(owner) and owner.events == 1, "a pending climb reports only once")
        owner.action = "climbfence"
        assert(update(owner) and owner.vars.RegionManagerFenceVault == "tall")
        owner.action = "idle"
        assert(not update(owner) and owner.vars.RegionManagerFenceVault == "clean")

        observer = zombie(false, "walktoward-network")
        local firstScan = edgeScans + 1
        assert(not update(observer) and observer.events == 0 and edgeScans == firstScan)
        tick = 19
        assert(not update(observer) and edgeScans == firstScan)
        tick = 20
        assert(not update(observer) and edgeScans == firstScan + 1)
        tick = 21
        observer.realState = "climbfence"
        assert(update(observer) and observer.events == 1 and edgeScans == firstScan + 1)
        assert(update(observer) and observer.events == 1)
        vault.forget(observer)
        assert(not observer.vars.RegionManagerFenceVault and not observer.vars.RegionManagerWindowVault)

        -- A sprinter can enter vault reach before the previous scan interval expires.
        local approaching = zombie(true, "lunge")
        function approaching:getY() return 20.6 end
        assert(not update(approaching) and approaching.events == 0)
        function approaching:getY() return 20.2 end
        tick = 22
        assert(update(approaching) and approaching.events == 1)

        local queued = zombie(true, "thump", fence)
        assert(update(queued) and queued.events == 0)
        SandboxVars = { RegionManager = { SprinterFenceVaults = false } }
        local lastScan = edgeScans
        queued.action = "idle"
        assert(not update(queued) and queued.events == 0 and not queued.vars.RegionManagerFenceVault)
        local disabledTall = zombie(true, "thump", fence)
        assert(not update(disabledTall) and disabledTall.thumpTarget == fence and edgeScans == lastScan)
        local disabledLow = zombie(false, "climbfence")
        assert(update(disabledLow) and not disabledLow.vars.RegionManagerFenceVault)
        assert(not disabledLow.vars.ClimbFenceOutcome, "vanilla fence outcomes are preserved")
        window.breaks = 0
        local disabledWindow = zombie(true, "thump", window)
        assert(update(disabledWindow) and window.breaks == 1 and disabledWindow.vars.RegionManagerWindowVault)

        SandboxVars.RegionManager.SprinterFenceVaults = true
        disabledLow.action = "idle"
        assert(not update(disabledLow) and disabledLow.vars.RegionManagerFenceVault == "clean")
    `, '42.18 sprinter window and fence vaults');
};
