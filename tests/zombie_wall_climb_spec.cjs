const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

module.exports = (mod, run) => {
    const media = path.join(mod, '42.18', 'media');
    const load = name => fs.readFileSync(path.join(media, 'lua', name + '.lua'), 'utf8');
    const fixture = `
        local clock, multiplayer, paused = 1000, false, false
        getTimestampMs = function() return clock end
        isClient = function() return multiplayer end
        isGamePaused = function() return paused end
        local function event()
            local entry = {}
            entry.Add = function(fn) entry.run = fn end
            return entry
        end
        Events = { OnTick = event(), OnTickEvenPaused = event(), OnServerCommand = event(), OnClientCommand = event(),
            OnDisconnect = event(), OnGameStart = event() }
        IsoDirections = { N = 'N', W = 'W', S = 'S', E = 'E' }
        IsoFlagType = setmetatable({}, { __index = function(_, k) return k end })
        instanceof = function(actor, class) return actor.class == class end

        local squares = {}
        local function tile(x, y, z, floor)
            local square = { floor = floor, flags = {} }
            function square:getRoom() return self.room end
            function square:TreatAsSolidFloor() return self.floor end
            function square:getFloor() return self.floor end
            function square:hasSlopedSurface() return self.slope end
            function square:HasStairs() return self.stairs end
            function square:isFree() return not self.blocked end
            square.isFreeOrMidair = square.isFree
            function square:has(flag) return self.flags[flag] end
            function square:getDoorTo() return self.door end
            function square:getWindowTo() return self.window end
            function square:getHoppableTo() return self.fence end
            function square:getWallHoppableTo() return self.fence end
            function square:isWallTo() return false end
            function square:getWall() return self.wall end
            function square:getHoppable() return self.fence end
            function square:isBlockedTo() return self.upperEdgeBlocked end
            function square:isSomethingTo() return false end
            function square:getX() return x end
            function square:getY() return y end
            squares[x .. ':' .. y .. ':' .. z] = square
            return square
        end
        local base = tile(10, 20, 0, true)
        local behind = tile(11, 20, 0, true)
        behind.flags.collideW = true
        local top = tile(11, 20, 1, true)
        local function addSide(y)
            local approach = tile(10, y, 0, true)
            tile(11, y, 0, true).flags.collideW = true
            return tile(11, y, 1, true), approach
        end
        local cell = {
            getGridSquare = function(_, x, y, z) return squares[x .. ':' .. y .. ':' .. z] end,
            getChunkForGridSquare = function() return true end,
            createNewGridSquare = function(_, x, y, z) return tile(x, y, z, false) end,
        }
        getCell = function() return cell end

        local function player(id, x, y, z)
            return { class = 'IsoPlayer', id = id, x = x, y = y, z = z,
                getOnlineID = function(self) return self.id end,
                getX = function(self) return self.x end, getY = function(self) return self.y end,
                getZ = function(self) return self.z end, isDead = function(self) return self.dead end,
                getPlayerNum = function(self) return self.id - 1 end,
                isLocalPlayer = function(self) return self.localViewer end,
                getVehicle = function(self) return self.vehicle end,
                getVariableBoolean = function(self) return self.parkouring == true end,
                getVariableString = function(self) return self.otherAction or (self.parkouring and 'KJLC_LedgeUp' or '') end,
                getVariableFloat = function(_, _, default) return default end,
                getActionStateName = function(self) return self.state or 'actions' end,
                isKnockedDown = function(self) return self.knocked end, isRagdoll = function() return false end,
                isClimbing = function(self) return self.climbing end,
                setbClimbing = function(self, value) self.climbing = value end,
                setForceX = function(self, x) self.x = x end, setForceY = function(self, y) self.y = y end,
                setZ = function(self, z) self.z = z end, setLastZ = function() end,
                setbFalling = function() end, setFallTime = function() end, setLastFallSpeed = function() end,
                setCurrentSquareFromPosition = function(self) self.squareUpdated = true end,
                setMovingSquareNow = function(self) self.movingSquareUpdated = true end }
        end
        local runner, simulator, viewer = player(1, 11.24, 20.5, 1), player(2, 10.1, 20.5, 0), player(3, 10.5, 19.5, 0)
        runner.localViewer = true
        local function zombie(id, isLocal, x)
            local z = { id = id, x = x or 10.65, y = 20.5, z = 0, localOwner = isLocal,
                action = 'walktoward', target = runner, owner = simulator, vars = {}, moves = 0,
                collidable = true, alpha = {}, targetAlpha = {}, outline = {} }
            function z:getOnlineID() return self.id end
            function z:isLocal() return self.localOwner end
            function z:getOwnerPlayer() return self.owner end
            function z:getX() return self.x end
            function z:getY() return self.y end
            function z:getZ() return self.z end
            function z:isDead() return self.dead end
            function z:isCrawling() return self.crawling end
            function z:isKnockedDown() return self.knocked end
            function z:isRagdoll() return self.ragdoll end
            function z:getActionStateName() return self.action end
            function z:getTarget() return self.target end
            function z:setVariable(key, value) self.vars[key] = value end
            function z:clearVariable(key) self.vars[key] = nil end
            function z:getVariableBoolean(key) return self.vars[key] == true end
            function z:getVariableString(key) return tostring(self.vars[key] or '') end
            function z:pathToCharacter(target) self.resumed = target end
            function z:pathToLocationF(x, y, level)
                self.paths = (self.paths or 0) + 1
                self.goal = {x, y, level}
            end
            function z:getPathFindBehavior2()
                return {
                    cancel = function() self.cancelled = true; self.soundGoal = nil end,
                    isGoalSound = function() return self.soundGoal end,
                }
            end
            function z:reportEvent(name) self.lastEvent = name end
            function z:faceDirection(dir) self.facing = dir end
            function z:setX(value) self.x = value; self.moves = self.moves + 1 end
            function z:setY(value) self.y = value end
            function z:setZ(value) self.z = value end
            function z:setbClimbing(value) self.climbing = value end
            function z:setCollidable(value) self.collidable = value end
            function z:setCurrentSquareFromPosition() self.placed = true end
            function z:setMovingSquareNow() self.movingSquareUpdated = true end
            function z:getAlpha(index) return self.alpha[index] or 0 end
            function z:getTargetAlpha(index) return self.targetAlpha[index] or 0 end
            function z:setAlpha(index, value) self.alpha[index] = value end
            function z:setTargetAlpha(index, value) self.targetAlpha[index] = value end
            function z:setAlphaAndTarget(index, value) self.alpha[index], self.targetAlpha[index] = value, value end
            function z:isOutlineHighlight(index) return self.outline[index] == true end
            function z:setOutlineHighlight(index, enabled) self.outline[index] = enabled end
            for _, name in ipairs({'setPath2','setThumpTarget','setNextX','setNextY','setLastX','setLastY',
                'setLastZ','setbFalling','setFallTime','setLastFallSpeed'}) do z[name] = function() end end
            return z
        end
        local edge = { x = 10, y = 20, z = 0, dx = 1, dy = 0 }
        local Wall = (function() ${load('shared/RegionManager_WallClimbShared')} end)()
        local remoteCode = function() ${load('client/RegionManager_RemoteParkour')} end
        local logs = {}
        Wall.log = function(message) logs[#logs + 1] = message end
        local activeClimb
        local function clientCode()
            local function loadClient() ${load('client/RegionManager_ZombieWallClimb')} end
            activeClimb = loadClient()
            return activeClimb
        end
        local serverCode = function() ${load('server/RegionManager_WallClimbServer')} end
        local packets = {}
        local function packet(player, module, command, args)
            assert(module == Wall.module)
            packets[#packets + 1] = { player = player, command = command, args = args }
        end
        sendClientCommand, sendServerCommand = packet, packet
        local actors = {}
        local nearby = { runner, simulator, viewer }
        getOnlinePlayers = function()
            return { size = function() return #nearby end, get = function(_, i) return nearby[i + 1] end }
        end
        getPlayerByOnlineID = function(id) return nearby[id] end
        local helper = {
            FindZombieByOnlineID = function(id) return actors[id] end,
            SendToPlayersNear = function(module, command, payload)
                for _, player in ipairs(nearby) do packet(player, module, command, payload) end
            end,
        }
        require = function(name)
            if name == 'RegionManager_WallClimbShared' then return Wall end
            if name == 'RegionManager_RemoteParkour' then return remoteCode() end
            if name == 'RegionManager_ZombieServerHelper' then return helper end
            error(name)
        end
        KJLC = { PATHS = { KJLC_LedgeUp = {
            a = { 2.7, 0.35, 0.1, -0.24 }, z = { 0, 0.35, 0.9, 1 }, takeoff = 1 / 3, dur = 5.0667
        } } }
        local function signal() activeClimb.ledgeUp(runner, 10, 20, 0, 1, 0) end
        local function sendEvent(command, args) Events.OnServerCommand.run(Wall.module, command, args) end
    `;
    run(fixture + `
        assert(Wall.geometry(edge) == top)
        for _, direction in ipairs({ { 1, 0 }, {-1, 0}, {0, 1}, {0, -1} }) do
            local dx, dy = direction[1], direction[2]
            local foot = tile(30, 40, 0, true)
            local back = tile(30 + dx, 40 + dy, 0, true)
            local lip = tile(30 + dx, 40 + dy, 1, true)
            local air = tile(30, 40, 1, false)
            local wallOwner = dx + dy > 0 and back or foot
            local lipOwner = dx + dy > 0 and lip or air
            local flag = dx == 0 and 'collideN' or 'collideW'
            local e = Wall.edge({x=30, y=40, z=0, dx=dx, dy=dy})
            wallOwner.flags[flag] = true
            assert(Wall.geometry(e) == lip)
            lipOwner.flags[flag] = true
            assert(not Wall.geometry(e))
            lipOwner.flags[flag] = nil
            wallOwner.flags.CantClimb = true
            assert(not Wall.geometry(e))
            wallOwner.flags.CantClimb = nil
            lip.blocked = true
            assert(not Wall.geometry(e))
        end
        assert(not Wall.edge({x=0/0,y=20,z=0,dx=1,dy=0}))
        assert(not Wall.edge({x=10,y=20,z=0,dx=1,dy=1}))
        assert(not Wall.edge({x=10,y=20,z=0.1,dx=1,dy=0}))
        base.window = true
        assert(not Wall.geometry(edge))
        base.window = nil
        top.slope = true
        assert(not Wall.geometry(edge))
    `, 'wall climb geometry and proof of landing');

    run(fixture + `
        KJLC = nil
        local climb = clientCode()
        Events.OnGameStart.run()
        assert(not climb.update(zombie(-1, true)) and #packets == 0, 'Regions works without KineticsParkour')
    `, 'parkour integration is optional');

    run(fixture + `
        local climb = clientCode()
        local walker = zombie(-1, true, 8.5)
        local bystander = zombie(-1, true)
        bystander.target = viewer
        assert(not climb.update(walker), 'normal pursuit before a parkour signal')
        runner.z = 0
        signal()
        assert(not climb.update(walker), 'failed player climb publishes no route')
        runner.z = 1
        signal()
        walker.target = nil
        assert(climb.update(walker) and walker.paths == 1, 'recent pursuit paths to the ledge')
        assert(walker.goal[1] == 10.66 and walker.goal[3] == 0)
        assert(climb.update(walker) and walker.paths == 1, 'approach requests are throttled')
        assert(not climb.update(bystander), 'another player is not a match')
        walker.x = 10.65
        assert(climb.update(walker) and walker.vars[Wall.active] and walker.facing == 'E')
        assert(walker.moves == 0, 'wait for the animation to start')
        local follower = zombie(-1, true)
        follower.target = nil
        assert(climb.update(follower) and not follower.vars[Wall.active], 'nearby targetless follower queues behind climber')
        local distant = zombie(-1, true, 22)
        distant.target = nil
        assert(not climb.update(distant), 'unengaged zombies only join within the local recruitment radius')
        walker.vars[Wall.progress] = '50'
        assert(climb.update(walker) and walker.z > 0 and walker.z < 1 and walker.placed)
        assert(walker.climbing and not walker.collidable)
        Events.OnTick.run()
        assert(not walker.climbing, 'physics flag is cleared before drawing')
        assert(walker:getAlpha(0) == 1 and walker:isOutlineHighlight(0), 'the roof player can see the climbing pose')
        assert(walker:getAlpha(1) == 0 and not walker:isOutlineHighlight(1), 'other viewports retain normal visibility')
        walker.target = runner
        walker.vars[Wall.progress] = '100'
        assert(not climb.update(walker) and walker.z == 1 and math.floor(walker.x) == 11)
        assert(walker.resumed == runner and walker.collidable and not walker.vars[Wall.active])
        assert(walker:getAlpha(0) == 0 and not walker:isOutlineHighlight(0), 'landing restores normal visibility')
        clock = clock + 16000
        assert(climb.update(follower) and follower.vars[Wall.active], 'next zombie may follow')
        follower.vars[Wall.progress] = '20'
        assert(climb.update(follower))
        clock = clock + 200
        top.blocked = true
        assert(not climb.update(follower) and follower.z < 1 and follower.collidable, 'blocked landing aborts')
        top.blocked = false
        local crawler = zombie(-1, true)
        crawler.crawling = true
        assert(not climb.update(crawler))
        clock = clock + Wall.routeMs
        assert(not climb.update(zombie(-1, true)), 'route expires')
        assert(#packets == 0, 'single-player uses no commands')
    `, 'single-player targeting, climb, landing, reservation, and cancellation');

    run(fixture + `
        local north = addSide(19)
        local south, southBase = addSide(21)
        southBase.room = true
        assert(Wall.entranceGeometry(Wall.sideEdge(edge, -1), edge) == north)
        assert(not Wall.entranceGeometry(Wall.sideEdge(edge, 1), edge), 'never start from inside')
        southBase.room = nil
        north.upperEdgeBlocked = true
        top.upperEdgeBlocked = true
        assert(not Wall.entranceGeometry(Wall.sideEdge(edge, -1), edge), 'roof wall blocks the lateral landing')
        top.upperEdgeBlocked, north.upperEdgeBlocked = nil, nil

        local climb = clientCode()
        signal()
        local middle, left, right = zombie(90, true), zombie(91, true), zombie(92, true)
        left.y, right.y = 19.5, 21.5
        assert(climb.update(middle) and middle.vars[Wall.active])
        assert(climb.update(left) and left.vars[Wall.active], 'another edge can climb in parallel')
        assert(climb.update(right) and right.vars[Wall.active], 'both sides can climb at the same time')
        middle.vars[Wall.progress], left.vars[Wall.progress], right.vars[Wall.progress] = '100', '30', '20'
        assert(not climb.update(middle) and middle.z == 1 and math.floor(middle.y) == 20)
        assert(logs[#logs]:find('Zombie 90 landed at ledge 10:20:0:1:0', 1, true))
        assert(climb.update(left) and climb.update(right))
        south.blocked = true
        clock = clock + 200
        assert(not climb.update(right) and right.z < 1 and right.collidable)
        assert(logs[#logs]:find('Zombie 92 aborted at ledge 10:21:0:1:0 (blocked or uneven landing, progress 20%)', 1, true))
        left.vars[Wall.progress] = '100'
        assert(not climb.update(left) and left.z == 1 and math.floor(left.y) == 19)
    `, 'adjacent entrances share a roof, climb in parallel, and log landing or abort');

    run(fixture + `
        local path = KJLC.PATHS.KJLC_LedgeUp
        path.a, path.z = { 2.7, 0.35, 0.1, -0.1, -0.24 }, { 0, 0.3, 0.7, 1, 1 }
        local climb = clientCode()
        signal()
        local walker = zombie(90, true)
        assert(climb.update(walker))
        walker.vars[Wall.progress] = '50'
        assert(climb.update(walker) and walker.z > 0 and walker.z < 1)
        local height = walker.z
        walker.action, walker.facing, walker.soundGoal = 'turnalerted', 'N', true
        walker.vars[Wall.progress] = '0'
        clock = clock + 50
        assert(climb.update(walker) and walker.z == height and walker.facing == 'E')
        assert(not walker.soundGoal, 'an incidental sound path is cancelled while climbing')
        walker.vars[Wall.progress] = nil
        clock = clock + 1000
        assert(not climb.update(walker) and walker.z == 1 and math.floor(walker.x) == 11)
        assert(logs[#logs]:find('Zombie 90 landed', 1, true) and not logs[#logs]:find('progress 100%', 1, true))
        assert(walker.lastEvent == 'ActiveAnimFinishing' and not walker.vars[Wall.active])
        walker.action = 'walktoward'
        assert(not climb.update(walker) and walker.resumed == runner and walker.collidable)

        local onRoof = zombie(91, true)
        assert(climb.update(onRoof))
        onRoof.vars[Wall.progress] = '50'
        assert(climb.update(onRoof))
        onRoof.x, onRoof.z, onRoof.vars[Wall.progress] = 11.24, 1, '0'
        assert(not climb.update(onRoof) and onRoof.resumed == runner and not onRoof.vars[Wall.active],
            'a zombie already on the validated roof does not wait for a new clip')
    `, 'sound turn and restarted or missing animation cues preserve ascent and resume pursuit at roof');

    run(fixture + `
        local climb = clientCode()
        signal()
        local walker = zombie(90, true)
        assert(climb.update(walker))
        walker.vars[Wall.progress] = '40'
        assert(climb.update(walker) and walker.z > 0)
        walker.action = 'hitreaction'
        assert(not climb.update(walker) and walker.z < 1 and walker.collidable and not walker.climbing)
        assert(logs[#logs]:find('zombie interrupted in hitreaction', 1, true))

        local notYetAirborne = zombie(91, true)
        assert(climb.update(notYetAirborne))
        notYetAirborne.action = 'turnalerted'
        assert(not climb.update(notYetAirborne) and not notYetAirborne.vars[Wall.active])

        local knocked = zombie(93, true)
        assert(climb.update(knocked))
        knocked.vars[Wall.progress] = '40'
        assert(climb.update(knocked))
        knocked.action, knocked.knocked = 'turnalerted', true
        assert(not climb.update(knocked) and knocked.z < 1 and knocked.collidable and not knocked.climbing)

        local blocked = zombie(92, true)
        assert(climb.update(blocked))
        blocked.vars[Wall.progress] = '40'
        assert(climb.update(blocked))
        blocked.action, blocked.vars[Wall.progress] = 'turnalerted', '0'
        top.blocked = true
        clock = clock + 250
        assert(not climb.update(blocked) and blocked.z < 1 and blocked.collidable and not blocked.climbing)
        assert(logs[#logs]:find('blocked or uneven landing', 1, true))
    `, 'hit and blocked landing still abort even when the sound-turn exception is available');

    run(fixture + `
        multiplayer = true
        local climb = clientCode()
        signal()
        assert(#packets == 1 and packets[1].player == runner and packets[1].command == 'LedgeUp')
        local route = {x=10,y=20,z=0,dx=1,dy=0,player=1,id=41}
        sendEvent('Route', route)
        local owner = zombie(100, true)
        local observer = zombie(101, false)
        assert(not climb.update(observer) and #packets == 1)
        assert(climb.update(owner) and #packets == 2 and packets[2].player == simulator)
        assert(not owner.vars[Wall.active] and owner.moves == 0, 'wait for server acceptance')
        local attempt = {x=10,y=20,z=0,dx=1,dy=0,zombie=100,id=42,route=41,token=packets[2].args.token}
        sendEvent('Start', attempt)
        assert(owner.vars[Wall.active] and owner.moves == 0)
        owner.vars[Wall.progress] = '44'
        assert(climb.update(owner) and owner.moves == 1)
        sendEvent('Start', attempt)
        owner.vars[Wall.progress] = '50'
        assert(climb.update(owner) and owner.moves == 2, 'duplicate start never resets playback')
        owner.localOwner = false
        assert(not climb.update(owner) and not owner.vars[Wall.active] and owner.collidable)
        assert(owner.moves == 2, 'ownership handoff never moves the zombie again')
        assert(#packets == 2, 'the former owner does not issue an end command')
        local remote = {x=10,y=20,z=0,dx=1,dy=0,zombie=101,id=45,route=41,token=2,player=1}
        sendEvent('Start', remote)
        assert(climb.update(observer) and observer.vars[Wall.active])
        observer.vars[Wall.progress] = '60'
        assert(climb.update(observer) and observer.moves == 0 and observer.z == 0)
        Events.OnTick.run()
        assert(observer.z > 0 and observer.z < 1 and observer:getAlpha(0) == 1 and observer:isOutlineHighlight(0))
        local ascentZ = observer.z
        observer.z = 0
        clock = clock + 50
        assert(climb.update(observer))
        Events.OnTick.run()
        assert(observer.z >= ascentZ, 'observer reapplies fractional height after native movement')
        sendEvent('End', { zombie = 101, id = 45 })
        assert(observer.z == 0 and not observer.vars[Wall.active]
            and observer:getAlpha(0) == 0 and not observer:isOutlineHighlight(0))
        sendEvent('Start', remote)
        assert(not climb.update(observer), 'ended attempt does not replay')
        remote.id = 46
        sendEvent('Start', remote)
        assert(climb.update(observer))
        observer.action = 'hitreaction'
        assert(not climb.update(observer) and observer.z == 0 and not observer.vars[Wall.active])
    `, 'client ownership, acceptance, observer playback and deduplication');

    run(fixture + `
        multiplayer = true
        local climb = clientCode()
        local observer = zombie(101, false)
        sendEvent('Start', {x=10,y=20,z=0,dx=1,dy=0,zombie=101,id=45,route=41,token=2,player=1})
        assert(climb.update(observer))
        clock = clock + 2700
        assert(climb.update(observer))
        Events.OnTick.run()
        local height = observer.z
        assert(height > 0 and height < 1, 'observer prediction never commits a floor change')
        sendEvent('End', {zombie=101,id=45,landed=true})
        assert(not observer.vars[Wall.active])
        clock = clock + 80
        Events.OnTick.run()
        assert(observer.z > height and observer.z < 1, 'confirmed landings blend toward the roof')
        clock = clock + 81
        Events.OnTick.run()
        assert(observer.z == 1 and math.floor(observer.x) == 11 and observer.movingSquareUpdated)
        assert(#packets == 0 and not climb.update(observer), 'the observer sends no commands and releases playback')
        assert(logs[#logs]:find('landed', 1, true))
        observer.z, observer.action = 0, 'walktoward-network'
        local moves = observer.moves
        Events.OnTick.run()
        assert(observer.z == 0 and observer.moves == moves and #packets == 0,
            'Regions leaves post-climb descent to the game')
        assert(logs[#logs]:find('Z 1.00 -> 0.00, state walktoward-network', 1, true))
    `, 'zombie observer blends the existing confirmed End into the rooftop position');

    run(fixture + `
        multiplayer = true
        local climb = clientCode()
        local attempt = {x=10,y=20,z=0,dx=1,dy=0,zombie=101,id=45,route=41,token=2,player=1}
        local function nearRoof()
            local observer = zombie(101, false)
            sendEvent('Start', attempt)
            assert(climb.update(observer))
            observer.vars[Wall.progress] = '95'
            Events.OnTick.run()
            assert(observer.z >= 0.95 and observer.z < 1)
            attempt.id = attempt.id + 1
            return observer
        end

        local observer = nearRoof()
        sendEvent('End', {zombie=101,id=45,landed=false})
        assert(observer.z >= 0.95 and observer.vars[Wall.active], 'an unclassified late End does not roll back the ascent')
        observer.action = 'face-target'
        observer.vars[Wall.progress] = '100'
        assert(climb.update(observer))
        Events.OnTick.run()
        clock = clock + Wall.observerSettleMs
        assert(climb.update(observer))
        Events.OnTick.run()
        assert(observer.z == 1 and math.floor(observer.x) == 11 and not observer.vars[Wall.active])
        assert(logs[#logs]:find('via climb path', 1, true) and #packets == 0)

        observer = nearRoof()
        sendEvent('End', {zombie=101,id=46,landed=false,reason='owner aborted climb'})
        assert(observer.z == 0 and not observer.vars[Wall.active], 'an explicit abort still wins near the roof')

        observer = nearRoof()
        top.blocked = true
        observer.vars[Wall.progress] = '100'
        Events.OnTick.run()
        assert(observer.z == 0 and not observer.vars[Wall.active], 'a blocked roof prevents a predicted landing')

        top.blocked = false
        observer = nearRoof()
        observer.vars[Wall.progress] = '100'
        Events.OnTick.run()
        clock = clock + Wall.observerSettleMs
        Events.OnTick.run()
        assert(observer.z == 1 and not observer.vars[Wall.active], 'the authored landing can finish before End arrives')
        sendEvent('End', {zombie=101,id=48,landed=false})
        assert(observer.z == 1 and #packets == 0, 'a late End leaves the completed position to vanilla')
    `, 'zombie observer finishes the roof path with or without a late unclassified End');

    run(fixture + `
        multiplayer = true
        addSide(19)
        local climb = clientCode()
        sendEvent('Route', {x=10,y=20,z=0,dx=1,dy=0,player=1,id=41,left=true})
        local owner = zombie(100, true)
        assert(climb.update(owner) and packets[1].args.offset == 0)
        sendEvent('Busy', {zombie=100, token=packets[1].args.token, id=50, key='10:20:0:1:0'})
        assert(climb.update(owner) and #packets == 1 and owner.goal[2] == 19.5, 'busy edge reroutes to available side')
        owner.y = 19.5
        assert(climb.update(owner) and packets[2].args.offset == -1)
        sendEvent('Start', {x=10,y=19,z=0,dx=1,dy=0,zombie=100,id=51,route=41,
            token=packets[2].args.token,player=1,offset=-1})
        assert(owner.vars[Wall.active])
        owner.vars[Wall.progress] = '100'
        assert(not climb.update(owner) and owner.z == 1 and math.floor(owner.y) == 19)
    `, 'client reroutes after a busy response and takes the approved side');

    run(fixture + `
        multiplayer = true
        runner.localViewer, runner.x, runner.z, runner.parkouring = false, 10.65, 0, true
        simulator.localViewer, simulator.parkouring = true, true
        local path = KJLC.PATHS.KJLC_LedgeUp
        local checked = 0
        KJLC.findLedge = function(player)
            assert(player == runner)
            checked = checked + 1
            return {sq=base, z=0, wall=11, dist=0.35, lateral=20.5, d={dx=1,dy=0,s=1,axis='x'}}
        end
        KJLCClimbAction = { pathAt = function(_, progress) return 0.35 - progress, progress end }
        clientCode()
        Events.OnTick.run()
        assert(checked == 1 and runner.z == 0 and simulator.z == 0)
        clock = clock + 1000
        paused = true
        Events.OnTickEvenPaused.run()
        assert(not runner.climbing, 'paused frames never set the climb flag')
        paused = false
        Events.OnTickEvenPaused.run()
        assert(runner.climbing and not simulator.climbing, 'physics holds only the remote climber')
        Events.OnTick.run()
        assert(runner.z > 0 and runner.z < 1 and runner.x < 11 and runner.squareUpdated and not runner.climbing)
        local firstHeight = runner.z
        runner.parkouring, runner.z = false, 0
        clock = clock + 300
        Events.OnTick.run()
        assert(runner.z > firstHeight, 'a cue gap and a native pose reset do not rewind ascent')
        clock = clock + 500
        Events.OnTickEvenPaused.run()
        assert(runner.climbing, 'an airborne cue gap longer than the ground grace still holds physics')
        Events.OnTick.run()
        assert(not runner.climbing)
        runner.parkouring = true
        clock = clock + 200
        Events.OnTick.run()
        assert(checked == 1, 'the returning cue does not start a second prediction')
        assert(runner.z > 0.25 and runner.z < 1, 'the observer reconstructs a continuous fractional Z')
        local beforeLanding = runner.z
        sendEvent('Route', {x=10,y=20,z=0,dx=1,dy=0,player=1,id=55})
        clock = clock + 80
        Events.OnTickEvenPaused.run()
        assert(runner.climbing, 'the landing blend also holds physics')
        Events.OnTick.run()
        assert(runner.z > beforeLanding and runner.z < 1 and not runner.climbing,
            'server confirmation blends the last part of the climb and releases the physics flag')
        clock = clock + 81
        Events.OnTick.run()
        assert(runner.z == 1 and math.floor(runner.x) == 11 and runner.movingSquareUpdated)
        assert(simulator.z == 0 and #packets == 0, 'no observer commands or local-player writes')
        runner.x, runner.z = 12.1, 1
        Events.OnTick.run()
        assert(runner.x == 12.1, 'native rooftop movement takes over immediately')
        clock = clock + 501
        runner.parkouring, runner.z = false, 0
        Events.OnTick.run()
        assert(runner.z == 0, 'a stale ledge does not undo a later descent')
    `, 'observed player ascent and authoritative landing without observer commands');

    run(fixture + `
        multiplayer = true
        runner.localViewer, runner.x, runner.z = false, 10.65, 0
        clientCode()
        sendEvent('Route', {x=10,y=20,z=0,dx=1,dy=0,player=1,id=56})
        clock = clock + 161
        Events.OnTick.run()
        assert(runner.z == 1, 'a missed animation cue does not strand a remote player downstairs')
        runner.localViewer, runner.z = true, 0
        sendEvent('Route', {x=10,y=20,z=0,dx=1,dy=0,player=1,id=57})
        Events.OnTick.run()
        assert(runner.z == 0, 'a confirmation never moves a local player')
    `, 'remote floor correction when the player animation signal is missed');

    run(fixture + `
        multiplayer = true
        runner.localViewer, runner.x, runner.z, runner.parkouring = false, 10.65, 0, true
        KJLC.findLedge = function()
            return {sq=base, z=0, wall=11, dist=0.35, lateral=20.5, d={dx=1,dy=0,s=1,axis='x'}}
        end
        KJLCClimbAction = { pathAt = function(_, progress) return 0.35, progress end }
        clientCode()
        Events.OnTick.run()
        clock = clock + 1500
        Events.OnTick.run()
        assert(runner.z > 0 and runner.z < 1)
        runner.parkouring = nil
        clock = clock + 3000
        Events.OnTickEvenPaused.run()
        assert(not runner.climbing, 'an expired prediction does not suppress falling')
        Events.OnTick.run()
        assert(runner.z == 0 and #packets == 0, 'an aborted remote action releases its predicted height')
    `, 'observer releases a predicted climb when the native action ends');

    run(fixture + `
        multiplayer = true
        serverCode()
        local function request(command, player, payload)
            Events.OnClientCommand.run(Wall.module, command, player, payload)
        end
        runner.x, runner.z = 10.65, 0
        request('LedgeUp', runner, edge)
        assert(#packets == 0, 'wait for replicated landing')
        runner.x, runner.z = 12.6, 1
        Events.OnTick.run()
        assert(#packets == 3 and packets[1].command == 'Route', 'native update can arrive one tile past the landing')
        local route = packets[1].args
        actors[100], actors[101] = zombie(100, true, 9.45), zombie(101, true)
        local start = {zombie=100, player=1, route=route.id, token=1}
        request('Start', viewer, start)
        assert(#packets == 3, 'only the engine-assigned simulation owner may start')
        actors[100].target = viewer
        request('Start', simulator, start)
        assert(#packets == 3, 'reject a different active pursuit')
        actors[100].target = runner
        request('Start', simulator, start)
        assert(#packets == 6 and packets[4].player == simulator and packets[4].command == 'Start')
        assert(packets[4].args.token == 1 and packets[4].args.route == route.id and packets[4].args.player == 1)
        local id = packets[4].args.id
        request('Start', simulator, {zombie=101, player=1, route=route.id, token=2})
        request('End', viewer, {zombie=100, id=id})
        assert(#packets == 7 and packets[7].command == 'Busy', 'reserve the ledge and require owner for explicit end')
        request('End', simulator, {zombie=100, id=id, landed=true})
        assert(#packets == 10 and packets[8].command == 'End' and packets[8].args.landed)
        request('Start', simulator, {zombie=101, player=1, route=route.id, token=2})
        assert(#packets == 13, 'release the ledge on end')
        actors[101].owner = viewer
        Events.OnTick.run()
        assert(#packets == 16 and packets[14].command == 'End' and not packets[14].args.landed,
            'server cancels on ownership change')
        clock = clock + Wall.routeMs
        Events.OnTick.run()
        request('Start', simulator, start)
        assert(#packets == 16, 'server rejects expired route')
    `, 'server landing check, authority, spacing, handoff, and expiration');

    run(fixture + `
        multiplayer = true
        addSide(19)
        serverCode()
        local function request(command, player, payload)
            Events.OnClientCommand.run(Wall.module, command, player, payload)
        end
        request('LedgeUp', runner, edge)
        local route = packets[1].args
        assert(route.left and not route.right, 'publish only validated side edges')
        actors[100], actors[101], actors[102] = zombie(100, true), zombie(101, true), zombie(102, true)
        actors[101].y, actors[101].owner = 19.5, viewer
        request('Start', simulator, {zombie=102, player=1, route=route.id, token=3, offset=1})
        assert(#packets == 3, 'reject an unadvertised side')
        request('Start', simulator, {zombie=100, player=1, route=route.id, token=1, offset=0})
        request('Start', viewer, {zombie=101, player=1, route=route.id, token=2, offset=-1})
        assert(#packets == 9 and packets[7].args.y == 19 and packets[7].args.offset == -1)
        request('End', simulator, {zombie=100, id=packets[4].args.id, reason='owner aborted climb'})
        assert(#packets == 12 and packets[10].args.key == '10:20:0:1:0'
            and packets[10].args.reason == 'owner aborted climb')
        actors[102].y = 19.5
        request('Start', simulator, {zombie=102, player=1, route=route.id, token=3, offset=-1})
        assert(#packets == 13 and packets[13].command == 'Busy', 'ending center leaves side reserved')
    `, 'server validates and reserves adjacent entrances independently across owners');

    if (process.env.KINETICS_MOD) {
        const action = fs.readFileSync(path.join(process.env.KINETICS_MOD,
            '42/media/lua/client/KineticsParkour/KJLC_Action.lua'), 'utf8');
        run(fixture + `
            local climb = clientCode()
            multiplayer = true
            Events.OnPlayerUpdate = event()
            require = function() end
            ISBaseTimedAction = { derive = function() return {} end }
            KJLC.grantXp = function() end
            KJLC.hold = function() end
            KJLC.cfg = {}
            runner.getStats = function() return { remove=function() end } end
            local function loadAction() ${action} end
            loadAction()
            local original = KJLCClimbAction.finish
            Events.OnGameStart.run()
            local hooked = KJLCClimbAction.finish
            assert(hooked ~= original, 'Regions installs its hook after the stock action loads')
            Events.OnGameStart.run()
            assert(KJLCClimbAction.finish == hooked, 'the hook is installed once')
            local function finish(anim, land)
                local actor = { phase = 'climbing', character = runner,
                    ledge = { anim = anim, sq = base, z = 0, d = {dx = 1, dy = 0} },
                    placeAt = function() runner.z = land and 1 or 0 end,
                    forceComplete = function() end,
                }
                KJLCClimbAction.finish(actor)
                KJLCClimbAction.finish(actor)
            end
            finish('KJLC_LedgeOff', true)
            finish('KJLC_LedgeUp', false)
            assert(#packets == 0)
            finish('KJLC_LedgeUp', true)
            assert(#packets == 1 and packets[1].command == 'LedgeUp', 'completed ledge-up emits once')
        `, 'KineticsParkour timed action integration');
    }

    const anims = path.join(media, 'AnimSets', 'zombie');
    const panel = fs.readFileSync(path.join(anims, 'idle', 'RegionManagerWallClimb.xml'), 'utf8');
    assert.match(panel, /<m_AnimName>Bob_KJLC_LedgeUp<\/m_AnimName>/);
    assert.match(panel, /<m_SpeedScale>1\.3<\/m_SpeedScale>/);
    assert.match(panel, /RegionManagerWallClimbProgress=100/);
    for (const state of ['pathfind', 'walktoward', 'lunge', 'walktoward-network', 'lunge-network', 'thump', 'turnalerted']) {
        const file = fs.readFileSync(path.join(anims, state, 'RegionManagerWallClimb.xml'), 'utf8');
        assert.match(file, /x_include="\.\.\/idle\/RegionManagerWallClimb\.xml"/);
    }
    console.log('Wall climb geometry, pursuit, ownership, animation cues and relay checks passed.');
};

