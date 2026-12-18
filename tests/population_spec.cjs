const fs = require('node:fs');
const path = require('node:path');

module.exports = function(mod, run) {
    const root = path.join(mod, '42.18/media/lua');
    const config = fs.readFileSync(path.join(root, 'shared/RegionManager_Config.lua'), 'utf8');
    const source = fs.readFileSync(path.join(root, 'server/RegionManager_Population.lua'), 'utf8');
    const moduleSource = fs.readFileSync(path.join(root, 'shared/RegionManager_ZombieModules.lua'), 'utf8');
    const observerSource = fs.readFileSync(path.join(root, 'server/RegionManager_PopulationObserver.lua'), 'utf8');
    const populationClient = fs.readFileSync(path.join(root, 'client/RegionManager_PopulationClient.lua'), 'utf8');
    const client = fs.readFileSync(path.join(root, 'client/RegionManager_ClientTick.lua'), 'utf8');
    const fixture = `
        -- Match PZ Kahlua: pairs exists, global next does not.
        next=nil
        isServer=function() return true end
        require=function() end
        local function loadConfig() ${config} end
        loadConfig()
        local logs={}
        RegionManager.Log=function(_,message) logs[#logs+1]=message end
        local C=RegionManager.Config.Population
        C.FirstSpawnDelayMs=20; C.RetryMs=20; C.IntervalSeconds=1; C.SpawnSpacingMs=0
        local clock, loaded, missing, water, wall, safehouse, occupied = 0,true,false,false,false,false,false
        local clockStep=10
        local workMs, squareCost, objectCost, chunkCost, removalCost = 0, 0.0625, 0.25, 0.125, 0
        local measurePrune = false
        local chunkAvailable
        local stairs, nofloor, vehicle, collision = false,false,false,false
        local door, window, fence = false,false,false
        local worldSquares, waterReads, squareReads, pathChecks = nil, {}, {}, 0
        local probes, reads, zombieReads, playerReads, spawned = 0,0,0,0,0
        local zombies, players, state = {}, {}, {}
        local squareCache, defaultTile = {}, {}
        instanceof=function(object,name) return name=='IsoZombie' and object.zombie==true end
        local function list(t, kind)
            return {size=function() return #t end,get=function(_,i)
                if kind=='player' then playerReads=playerReads+1 end
                return t[i+1]
            end}
        end
        local function square(x,y,z)
            local coordinate=x..':'..y..':'..z
            local tile=worldSquares and worldSquares[coordinate]
            if not loaded or (worldSquares and not tile)
                or (not worldSquares and (z~=0 or y~=1 or x<0 or x>31)) then return nil end
            tile=tile or defaultTile
            local cached=squareCache[coordinate]
            if cached and cached.tile==tile then return cached end
            local result={
                tile=tile,
                getMovingObjects=function() error('regional census must not scan square occupants') end,
                isWaterSquare=function()
                    waterReads[coordinate]=(waterReads[coordinate] or 0)+1
                    return tile.water or (water and x==14)
                end,
                TreatAsSolidFloor=function() return not nofloor end,
                HasStairs=function() return stairs or tile.north or tile.west end,
                HasStairTopNorth=function() return tile.north==true end,
                HasStairTopWest=function() return tile.west==true end,
                isVehicleIntersecting=function() return vehicle end,
                isFree=function(_,countOthers) return not (countOthers and occupied and x==14) end,
                isBlockedTo=function(_,other) return wall and (x==7 or other.x==7) end,
                isHoppableTo=function() return false end,isWindowTo=function() return false end,
                testCollideAdjacentAdvanced=function() return collision end,
                testPathFindAdjacent=function(_,mover,dx,dy,dz)
                    pathChecks=pathChecks+1
                    if collision then return true end
                    local nextSquare=square(x+dx,y+dy,z+dz)
                    if not nextSquare then return true end
                    if dz~=0 then
                        local lower=dz>0 and tile or worldSquares and worldSquares[(x+dx)..':'..(y+dy)..':'..(z+dz)] or {}
                        return not ((lower.north and dx==0 and dy==-dz)
                            or (lower.west and dx==-dz and dy==0))
                    end
                    if tile.north and dy<0 or tile.west and dx<0 then return true end
                    return wall and (x==7 or x+dx==7) and not (door or window or fence)
                end,
                getX=function() return x end,getY=function() return y end,getZ=function() return z end,
                x=x,y=y,z=z
            }
            squareCache[coordinate]=result
            return result
        end
        local cell={
            getChunkForGridSquare=function(_,x,y,z)
                probes=probes+1
                workMs=workMs+chunkCost
                if loaded and not (missing and x==8 and y==8)
                    and (not chunkAvailable or chunkAvailable(x,y)) then return {} end
            end,
            getGridSquare=function(_,x,y,z)
                reads=reads+1
                workMs=workMs+squareCost
                local coordinate=x..':'..y..':'..z
                squareReads[coordinate]=(squareReads[coordinate] or 0)+1
                return square(x,y,z)
            end,
            getZombieList=function() return list(zombies) end
        }
        local function player(id,x,y,z)
            local p={id=id,x=x,y=y,z=z,dead=false}
            function p:getOnlineID() return self.id end
            function p:getX() return self.x end
            function p:getY() return self.y end
            function p:getZ() return self.z end
            function p:isDead() return self.dead end
            function p:getSquare() return square(self.x,self.y,self.z) end
            return p
        end
        players[1]=player(1,1,1,0)
        getOnlinePlayers=function() return list(players,'player') end
        getPlayerByOnlineID=function(id) for _,p in ipairs(players) do if p.id==id then return p end end end
        getCell=function() return cell end
        getTimestampMs=function() return clock+workMs end
        SafeHouse={isSafeHouse=function(sq) return safehouse and sq and sq.x==14 and {} or nil end}
        ModData={getOrCreate=function() return state end}
        local randomCoordinate=0
        ZombRand=function(a,b)
            if not b then return math.min(1,a-1) end
            if a==8 and b==16 then return 14 end
            if a==0 and (b==8 or b==256 or b==512) then return 1 end
            if b==32 then randomCoordinate=randomCoordinate+1; return randomCoordinate%2==1 and 14 or 1 end
            return a
        end
        local zombieId=0
        local function zombie(x,y,z)
            zombieId=zombieId+1
            local object={zombie=true,x=x,y=y,z=z,id=zombieId,outfit=zombieId,dead=false}
            function object:getX() return self.x end
            function object:getY() return self.y end
            function object:getZ() return self.z end
            function object:getOnlineID() return self.id end
            function object:getPersistentOutfitID() return self.outfit end
            function object:isDead() return self.dead end
            function object:getTarget() return self.target end
            function object:isReanimatedPlayer() return self.reanimated end
            function object:hasModData() return self.modData~=nil end
            function object:getModData() return self.modData end
            function object:shouldDressInRandomOutfit() return self.randomOutfit==true end
            function object:getOutfitName()
                assert(not self.randomOutfit,'pruning must not dress a zombie to inspect its outfit')
                return self.outfitName
            end
            function object:getCurrentSquare()
                if self.detached then return nil end
                for _,live in ipairs(zombies) do
                    if live==self then return square(math.floor(self.x),math.floor(self.y),math.floor(self.z)) end
                end
                return nil
            end
            return object
        end
        local removed, removalOffsets, notices = {}, {}, {}
        VirtualZombieManager={instance={removeZombieFromWorld=function(_,object)
            for i,live in ipairs(zombies) do
                if live==object then
                    table.remove(zombies,i)
                    removed[#removed+1]=clock
                    removalOffsets[#removed]=workMs
                    workMs=workMs+removalCost
                    return true
                end
            end
            error('zombie already removed')
        end}}
        sendServerCommand=function(module,command,args)
            assert(module=='RegionManager' and command=='PopulationZombieRemoved')
            notices[#notices+1]=args
        end
        addZombiesInOutfit=function(x,y,z,count)
            assert(count==1 and z==0 and x==14 and y==1)
            spawned=spawned+1
            local added=zombie(x,y,z); zombies[#zombies+1]=added
            return list({added})
        end
        local function zone(id,props)
            return {region={id=id,z=0},bounds={minX=0,minY=0,maxX=31,maxY=31},properties=props}
        end
        RegionManager.Server={registeredZones={test=zone('test',{
            zombiePopulationTarget=2,zombiePopulationMaxDensity=2,zombiePopulationBudget=4,zombieRespawn=true
        })}}
        local tick,deathHandler,entryHandler,createHandler
        Events={OnTick={Add=function(fn) tick=fn end},OnZombieDead={Add=function(fn) deathHandler=fn end},
            OnZombieCreate={Add=function(fn) createHandler=fn end},
            OnClientCommand={Add=function(fn) entryHandler=fn end}}
        local function loadZombieModules() ${moduleSource} end
        loadZombieModules()
        local function loadObserver() ${observerSource} end
        loadObserver()
        local observer=RegionManager.PopulationObserver
        local getBucket=observer.GetBucket
        local bucketReads=0
        observer.GetBucket=function(...)
            bucketReads=bucketReads+1
            local bucket=getBucket(...)
            if not bucket then return nil end
            return {count=bucket.count,members=setmetatable({}, {__index=function(_,index)
                zombieReads=zombieReads+1
                workMs=workMs+objectCost
                return bucket.members[index]
            end})}
        end
        local function loadModule() ${source} end
        loadModule()
        local function enter(p,id) entryHandler('RegionManager','PopulationRegionEntered',p,{id=id}) end
        local autoEntries, entries, lastRegistry, lastHandler = true, {}, nil, nil
        local function syncEntries()
            local zones=RegionManager.Server.registeredZones
            if zones~=lastRegistry or entryHandler~=lastHandler then entries={} end
            lastRegistry,lastHandler=zones,entryHandler
            for _,p in ipairs(players) do
                local previous,current=entries[p] or {},{}
                for id,zone in pairs(zones) do
                    local b=zone.bounds
                    if p.x>=b.minX and p.x<=b.maxX and p.y>=b.minY and p.y<=b.maxY then
                        current[id]=true
                        if not previous[id] then enter(p,id) end
                    end
                end
                entries[p]=current
            end
        end
        local function ticks(n)
            for i=1,n do
                probes,reads,zombieReads,playerReads,pathChecks,bucketReads=0,0,0,0,0,0
                workMs=0
                clock=clock+clockStep
                if autoEntries then syncEntries() end
                tick()
                assert(zombieReads<=math.min(C.CensusEntriesPerStep,math.ceil(C.CensusBudgetMs/objectCost)),
                    'unbounded registry entries per regional census')
                assert(bucketReads<=C.CensusChunksPerStep,'unbounded buckets per regional census')
                if not measurePrune then
                    assert(probes<=math.max(C.ChunkProbesPerStep+1,C.CensusChunksPerStep),'unbounded chunk work')
                    assert(playerReads<=C.PlayersPerStep,'unbounded player scan')
                    assert(reads<=math.max(math.ceil(C.CensusBudgetMs/squareCost),C.MembersPerStep,C.PathNodesPerStep+C.PathProbesPerStep,C.PathNodesPerStep*2)+2,'unbounded square work')
                end
                assert(pathChecks<=2*math.max(C.PathProbesPerStep,C.PathNodesPerStep),'unbounded edge work')
            end
        end
    `;
    run(fixture + `
        local clientTick
        autoEntries=false
        isServer=function() return false end
        isClient=function() return true end
        getPlayer=function() return players[1] end
        Events={OnTick={Add=function(fn) clientTick=fn end},OnServerCommand={Add=function() end},
            OnCreatePlayer={Add=function() end}}
        local sent=0
        sendClientCommand=function(p,module,command,args)
            sent=sent+1
            entryHandler(module,command,p,args)
        end
        local region=RegionManager.Server.registeredZones.test
        RegionManager.Client={zoneData={{id='test',name='Test',bounds=region.bounds,properties=region.properties}}}
        local function loadClient() ${client} end
        loadClient()
        RegionManager.ClientTick.setTickInterval(1)

        players[1].x=32
        enter(players[1],'test')
        clientTick(); ticks(100)
        assert(sent==0 and not RegionManager.Population.GetStatus('test'),
            'a nearby player and an out-of-bounds entry report must leave the region dormant')
        players[1].x=1
        ticks(50)
        assert(not RegionManager.Population.GetStatus('test'),'server ticks alone must not activate a region')
        clientTick(); clientTick(); ticks(20)
        local status=RegionManager.Population.GetStatus('test')
        assert(sent==1 and status and status.scanStarted,'the normal zone-entry callback must queue a scan')
        enter(players[1],'test'); ticks(1)
        assert(RegionManager.Population.GetStatus('test').scanStarted==status.scanStarted,
            'a duplicate entry must not restart the census')
        players[2]=player(2,14,1,0)
        ticks(500)
        assert(spawned==0,'an entered region must still keep additions away from any player')
    `, 'population entry callback, server validation, deduplication and player distance');

    run(fixture + `
        measurePrune=true
        C.ChunkProbesPerStep=1
        objectCost=5
        local region=RegionManager.Server.registeredZones.test
        region.bounds.maxX=127
        region.bounds.maxY=127
        region.properties.zombiePopulationTarget=1
        region.properties.zombiePopulationBudget=0
        local resident=zombie(26,1,0)
        worldSquares={['1:1:0']={},['26:1:0']={},['34:1:0']={}}
        zombies={resident}
        local population=RegionManager.Population
        for i=1,250 do
            ticks(1)
            if population.GetStatus('test').observed==1 then break end
        end
        local status=population.GetStatus('test')
        assert(status.observed==1 and status.censusChunks>0 and status.loadedTarget==nil,
            'the first chunks must be counted before coverage discovery finishes')
        local extra=zombie(34,1,0)
        zombies[2]=extra
        createHandler(extra)
        for i=1,40 do
            ticks(1)
            if #removed>0 then
                assert(zombieReads>0,'the newly discovered excess must be removed on its census turn')
                break
            end
        end
        status=population.GetStatus('test')
        assert(status.loadedTarget==nil and status.despawned==1 and status.observed==1
            and #zombies==1 and zombies[1]==resident and notices[1].id==extra.id and removed[1]==clock,
            'the census turn that finds an excess zombie should despawn it first')
    `, 'population starts before coverage completes and despawns new excess on discovery');

    run(fixture + `
        local z=zombie(1,1,0)
        zombies={z,z,zombie(2,1,0),zombie(3,1,0)}
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        ticks(2500)
        assert(RegionManager.Population.GetStatus('test').observed==3,
            'set must count unique references, including population above target')
        z.dead=true; deathHandler(z); deathHandler(z)
        ticks(1)
        assert(RegionManager.Population.GetStatus('test').observed==2,'duplicate death events must remove only one member')
        zombies[3].dead=true; zombies[4].dead=true
        deathHandler(zombies[3]); deathHandler(zombies[4]); ticks(2)
        assert(RegionManager.Population.GetStatus('test').observed==0,'swap removals must keep membership indices correct')
        assert(spawned==0)
    `, 'population deduplicates references and removes deaths from the maintained set');

    run(fixture + `
        local props=RegionManager.Server.registeredZones.test.properties
        props.zombiePopulationTarget=5100
        props.zombiePopulationBudget=0
        chunkAvailable=function(x) return x<16 end
        ticks(200)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.target==5000 and status.loadedTarget==2500)
    `, 'population applies the 5000 ceiling before scaling to loaded coverage');

    run(fixture + `
        local props=RegionManager.Server.registeredZones.test.properties
        props.zombiePopulationTarget=3
        props.zombiePopulationBudget=0
        props.zombieRespawn=false
        local near,engaged,reanimated=zombie(1,1,0),zombie(29,1,0),zombie(30,1,0)
        engaged.target=players[1]
        reanimated.reanimated=true
        local excessA,excessB,excessC=zombie(27,1,0),zombie(28,1,0),zombie(31,1,0)
        zombies={near,engaged,reanimated,excessA,excessB,excessC}
        ticks(2000)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.observed==3 and status.despawned==3 and status.issued==0 and spawned==0)
        assert(#zombies==3 and zombies[1]==near and zombies[2]==engaged and zombies[3]==reanimated)
        assert(#removed==3 and #notices==3 and removed[1]==removed[3])
        assert(notices[1].id>=excessA.id and notices[1].id<=excessC.id)
        ticks(200)
        assert(#removed==3,'pruning must stop at the loaded target')
    `, 'population despawns excess in one slice without touching nearby or protected zombies');

    run(fixture + `
        measurePrune=true
        removalCost=3
        local props=RegionManager.Server.registeredZones.test.properties
        props.zombiePopulationTarget=2
        props.zombiePopulationBudget=0
        for i=1,200 do zombies[i]=zombie(30,1,0) end
        players[2]=player(2,30,1,0)
        ticks(300)
        assert(RegionManager.Population.GetStatus('test').observed==200 and #removed==0)
        players[2].x=1
        ticks(1)
        assert(C.PruneBudgetMs==10 and #removed==4,'first slice should fill the 10 ms window')
        local firstTick=removed[1]
        assert(removed[4]==firstTick and removalOffsets[4]-removalOffsets[1]<10)
        ticks(1)
        assert(#removed==8 and removed[5]==firstTick+clockStep,'cleanup must resume on the next tick')
        ticks(100)
        assert(#removed==198 and #notices==198 and #zombies==2,'100x population must reach the target exactly')
        local first=1
        for i=2,#removed do
            if removed[i]~=removed[first] then first=i end
            assert(i-first<4 and removalOffsets[i]-removalOffsets[first]<10,'too many removals in a tick')
        end
    `, 'population uses 10 ms tick slices to clear a 100x overpopulation');

    run(fixture + `
        measurePrune=true
        squareCost=2
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        for i=1,200 do zombies[i]=zombie(30,1,0) end
        local prunedDuringInitialCensus=false
        for i=1,1500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if not status.ready and #removed>0 then prunedDuringInitialCensus=true end
            if #removed==198 then break end
        end
        local status=RegionManager.Population.GetStatus('test')
        assert(prunedDuringInitialCensus and #removed==198 and #zombies==2 and status.observed==2,
            'despawn must start during the initial census and clear crowded buckets across passes')
    `, 'population despawns while the initial census is still scanning');

    run(fixture + `
        measurePrune=true
        removalCost=10
        local zones=RegionManager.Server.registeredZones
        zones.test.properties.zombiePopulationBudget=0
        zones.overlap=zone('overlap',zones.test.properties)
        players[2]=player(2,30,1,0)
        for i=1,3 do zombies[i]=zombie(30,1,0) end
        ticks(300)
        local population=RegionManager.Population
        assert(population.GetStatus('test').observed==3 and population.GetStatus('overlap').observed==3)
        assert(population.GetStatus('test').ready and population.GetStatus('overlap').ready and #removed==0)
        players[2].x=1
        ticks(20)
        assert(#removed==1 and population.GetStatus('test').observed==2
            and population.GetStatus('overlap').observed==2,'overlapping counts must reflect a despawn before the next one')
    `, 'population updates overlapping memberships across the despawn deadline');

    run(fixture + `
        local surviving,removedOnServer=zombie(28,1,0),zombie(29,1,0)
        zombies={surviving,removedOnServer}
        cell.getZombieList=function() return list(zombies) end
        local handler
        isClient=function() return true end
        Events.OnServerCommand={Add=function(fn) handler=fn end}
        local function loadClient() ${populationClient} end
        loadClient()
        handler('RegionManager','PopulationZombieRemoved',{id=surviving.id,outfit=surviving.outfit+1})
        assert(#zombies==2,'a mismatched incarnation must be ignored')
        handler('RegionManager','PopulationZombieRemoved',{id=removedOnServer.id,outfit=removedOnServer.outfit+32768})
        assert(#zombies==1 and zombies[1]==surviving,'client should mirror only the server removal')
    `, 'population client matches removal messages by identity');

    run(fixture + `
        local z=zombie(1,1,0); zombies={z}
        squareCost=5
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        local moved=false
        for i=1,2500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status.observed==1 and not moved then z.x=14; moved=true end
            if status.ready then break end
        end
        assert(moved and RegionManager.Population.GetStatus('test').ready)
        assert(RegionManager.Population.GetStatus('test').observed==1,'moving ahead of the scan must not count twice')
    `, 'population deduplicates zombies moving between registry buckets');

    run(fixture + `
        local z=zombie(1,1,0); zombies={z}
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        ticks(200); assert(RegionManager.Population.GetStatus('test').observed==1)
        z.x=100; ticks(60)
        assert(RegionManager.Population.GetStatus('test').observed==0,'departures must be pruned')
        z.x=1; ticks(2000)
        assert(RegionManager.Population.GetStatus('test').observed==1,'rolling scan must discover returning zombies')
        z.detached=true; z.id=z.id+100; z.outfit=z.outfit+100; ticks(60)
        assert(RegionManager.Population.GetStatus('test').observed==0,'detached/recycled references must be removed')
        z.detached=false; ticks(2000)
        assert(RegionManager.Population.GetStatus('test').observed==1,'reused live object can be discovered again')
        z.dead=true; ticks(60)
        assert(RegionManager.Population.GetStatus('test').observed==0,'pruning handles missing death callbacks')
    `, 'population prunes departures, detached incarnations and missed deaths');

    run(fixture + `
        zombies={zombie(1,1,0)}
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        ticks(200)
        local maxReads=0
        for i=1,200 do
            ticks(1)
            if reads>maxReads then maxReads=reads end
            assert(workMs<=C.CensusBudgetMs+chunkCost+squareCost+objectCost,
                'maintenance must yield within one work unit of the time budget')
        end
        assert(maxReads<=C.MembersPerStep,'registry census must not look up squares for counts')
        loaded=false; ticks(100)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.loadedTarget==0 and status.observed==0,'unloading must remove detached references')
        loaded=true; ticks(2000)
        status=RegionManager.Population.GetStatus('test')
        assert(status.ready and status.observed==1,'the rolling census must rediscover loaded zombies')
        C.Enabled=false; ticks(1)
        assert(RegionManager.Population.GetStatus('test')==nil,'disable must release runtime ledgers')
    `, 'population throttles maintenance and clears ledgers on unload or disable');

    run(fixture + `
        measurePrune=true
        local region=RegionManager.Server.registeredZones.test
        region.bounds.maxX=63
        region.properties.zombiePopulationTarget=8
        region.properties.zombiePopulationBudget=0
        chunkAvailable=function(x,y)
            return x>=0 and x<(players[1].x>=32 and 64 or 56) and y>=0 and y<32
        end
        worldSquares={['1:1:0']={},['32:1:0']={},['62:1:0']={}}
        for i=1,7 do zombies[i]=zombie(1,1,0) end
        local population=RegionManager.Population
        for i=1,300 do
            ticks(1)
            if population.GetStatus('test').ready then break end
        end
        local status=population.GetStatus('test')
        assert(status.ready and status.observed==7 and status.loadedTarget==7)
        local started=status.scanStarted

        -- Hold the rolling cursor in a busy bucket while movement streams a new column.
        objectCost=2
        C.CensusChunksPerStep=1
        players[1].x=32
        for i=1,50 do
            local arrival=zombie(62,1,0)
            zombies[#zombies+1]=arrival
            createHandler(arrival)
        end
        ticks(320)
        status=population.GetStatus('test')
        assert(status.scanStarted==started and status.ready and status.loadedTarget==8
            and status.observed==8 and status.despawned==49,
            'movement must clear the newly loaded horde during the old census: target='..status.loadedTarget
                ..', observed='..status.observed..', despawned='..status.despawned)
    `, 'population scans newly streamed chunks alongside the regular census');

    run(fixture + `
        C.DeathMembershipsPerTick=0; C.MembersPerStep=0
        local z=zombie(1,1,0); zombies={z}
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        ticks(200)
        z.dead=true; deathHandler(z)
        z.dead=false; z.id=z.id+100; z.outfit=z.outfit+100
        ticks(2000)
        C.DeathMembershipsPerTick=8; ticks(2)
        assert(RegionManager.Population.GetStatus('test').observed==1,
            'delayed death from an old incarnation must not remove a newly observed one')
    `, 'population distinguishes reincarnations in delayed death processing');

    run(fixture + `
        C.DeathMembershipsPerTick=1; C.MembersPerStep=0
        local z=zombie(1,1,0); zombies={z}
        RegionManager.Server.registeredZones={}
        for i=1,12 do
            local id='overlap'..i
            RegionManager.Server.registeredZones[id]=zone(id,{zombiePopulationTarget=1,zombiePopulationBudget=0})
        end
        ticks(2000)
        for i=1,12 do assert(RegionManager.Population.GetStatus('overlap'..i).observed==1) end
        z.dead=true; deathHandler(z); deathHandler(z); ticks(1)
        local total=0
        for i=1,12 do total=total+RegionManager.Population.GetStatus('overlap'..i).observed end
        assert(total==11,'one death must process at most one overlapping membership per tick')
        ticks(30)
        for i=1,12 do assert(RegionManager.Population.GetStatus('overlap'..i).observed==0) end
    `, 'population bounds death processing across overlapping regions');

    run(fixture + `
        objectCost=5
        measurePrune=true
        RegionManager.Server.registeredZones.test.properties.zombiePopulationBudget=0
        for i=1,140 do zombies[i]=zombie(1,1,0) end
        ticks(2000)
        assert(RegionManager.Population.GetStatus('test').observed==140,
            'a crowded registry bucket must resume until all entries are counted')
    `, 'population budgets crowded registry buckets');

    run(fixture + `
        C.CensusChunksPerStep=1
        clockStep=100
        RegionManager.Server.registeredZones.test.bounds.maxY=255
        worldSquares={}
        for y=1,255 do worldSquares['1:'..y..':0']={} end
        for x=1,31 do worldSquares[x..':1:0']={} end
        local began=false
        for i=1,1800 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status and status.censusChunks and not status.ready then
                began=true
                -- Unrelated loaded-world activity changes list size every turn.
                worldSquares[(1000+i)..':1000:0']={}
                zombies[#zombies+1]=zombie(1000+i,1000,0)
            end
        end
        assert(began and spawned==2,'unrelated zombie churn must not abort local counting')
        local progress,complete=false,false
        for _,message in ipairs(logs) do
            if string.find(message,'population census progress',1,true) then progress=true end
            if string.find(message,'initial population census complete',1,true) then complete=true end
        end
        assert(progress and complete,'slow local counts need progress and completion diagnostics')
    `, 'population tolerates unrelated zombie-list changes');

    run(fixture + `
        C.CensusChunksPerStep=1; clockStep=100
        RegionManager.Server.registeredZones.test.bounds.maxY=511
        local finished=false
        for i=1,3000 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            assert(not status or status.reason~='cycle expired during census')
            if status and status.ready then finished=true; break end
        end
        assert(finished and clock>30000,'large census must make bounded progress without the placement deadline')
    `, 'population allows a large incremental census to finish');

    run(fixture + `
        local zone=RegionManager.Server.registeredZones.test
        zone.bounds={minX=5,maxX=10,minY=1,maxY=2}
        zone.properties.zombiePopulationTarget=1
        zone.properties.zombiePopulationMaxDensity=10
        zone.properties.zombieRespawn=false
        players[1].x=5
        zombies={zombie(10.5,1,0),zombie(4,1,0),zombie(10,1,1)}
        ticks(500)
        assert(spawned==0 and RegionManager.Population.GetStatus('test').observed==1,
            'clipped chunks must count inclusive edges on the configured floor')
    `, 'population scans clipped regional chunk footprints');

    run(fixture + `
        -- Also accept an iterator-only pairs implementation, as used by Kahlua.
        local standardPairs=pairs
        pairs=function(values)
            local iterator,state,control=standardPairs(values)
            return function()
                local id,value=iterator(state,control)
                control=id
                return id,value
            end
        end
        ticks(1000)
        assert(spawned==2,'resumable cursors must support iterator-only pairs')
    `, 'population Kahlua-style iteration without global next');

    run(fixture + `
        ticks(1000)
        assert(spawned==2,'configured region target should stop additions')
        assert(RegionManager.Population.GetStatus('test').target==2)
        assert(state.regions.test.issued==2)
        zombies={}; ticks(1000)
        assert(spawned==4 and state.regions.test.issued==4,'respawn must stop at persisted allowance')
        zombies={}; loadModule(); ticks(1000)
        assert(spawned==4,'restart must preserve allowance')
    `, 'population target, bounded work, replenishment and persistence');

    run(fixture + `
        C.CensusChunksPerStep=1
        RegionManager.Server.registeredZones.test.bounds.maxY=511
        for _=1,600 do
            ticks(1)
            if spawned>0 then break end
        end
        local status=RegionManager.Population.GetStatus('test')
        assert(spawned>0 and not status.ready and status.censusChunks>0,
            'placement must succeed while the initial census is still scanning')
        local before=spawned
        players[1].x=1000
        ticks(100)
        assert(spawned==before,'departure must stop additions during the initial census')
    `, 'population spawns during the initial census');

    run(fixture + `
        local props=RegionManager.Server.registeredZones.test.properties
        props.zombiePopulationTarget=4
        props.zombiePopulationBudget=4
        props.zombiePopulationMaxDensity=0
        zombies={zombie(15,1,0),zombie(16,1,0)}
        ticks(1000)
        assert(spawned==2,'obsolete density must not limit eligible additions')
    `, 'population ignores saved density settings');

    run(fixture.replace('C.FirstSpawnDelayMs=20; ', '') + `
        clockStep=100
        local status
        repeat ticks(1); status=RegionManager.Population.GetStatus('test') until status.scanStarted
        local firstAt=status.scanStarted+30000
        while clock+clockStep < firstAt do ticks(1) end
        assert(spawned==0,'first addition must wait 30 real seconds from scan start')
        ticks(3)
        assert(spawned==1,'first addition should run on the next available scheduler turn')
    `, 'population schedules the first addition 30 seconds after scan start');

    run(fixture + `
        local region=RegionManager.Server.registeredZones.test
        region.properties.zombiePopulationTarget=10
        region.properties.zombiePopulationBudget=10
        region.properties.zombieRespawn=false
        local partial=true
        chunkAvailable=function(x,y) return x>=0 and x<=24 and y>=0 and y<=(partial and 8 or 24) end
        ticks(1500)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.loadedTiles==512 and status.loadedTarget==5 and spawned==5,
            'half coverage should permit five of ten additions')
        local reported=false
        for _,message in ipairs(logs) do
            if string.find(message,'population census progress',1,true)
                and string.find(message,'tracked 5/5 (loaded target), configuredTarget=10, loadedTiles=512/1024',1,true) then
                reported=true
            end
        end
        assert(reported,'rolling logs must show the loaded count threshold even when each pass is fast')
        assert(not state.regions.test.completed,'partial coverage must not complete a one-shot encounter')
        partial=false; ticks(1500)
        assert(spawned==10 and state.regions.test.completed,
            'expanded coverage should continue toward the configured target')
    `, 'population scales its target and revisits coverage');

    run(fixture + `
        chunkAvailable=function(x,y)
            return x>=0 and x<=24 and y>=0 and y<=24 and x~=16
        end
        local props=RegionManager.Server.registeredZones.test.properties
        props.zombiePopulationTarget=10
        props.zombiePopulationBudget=10
        ticks(1500)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.loadedTiles==512 and status.loadedTarget==5 and spawned==5,
            'a loaded chunk island disconnected from the player should not count')
    `, 'population excludes disconnected loaded chunk islands');

    for (const [name, setup] of [
        ['water', 'water=true'],
        ['occupied square', 'occupied=true'],
        ['safehouse', 'safehouse=true'],
        ['stairs', 'stairs=true'],
        ['missing floor', 'nofloor=true'],
        ['vehicle obstruction', 'vehicle=true'],
        ['collision matrix', 'collision=true'],
        ['disconnected walking area', 'wall=true'],
        ['more than two floors away', 'players[1].z=3'],
        ['no stairs to other floor', 'players[1].z=1'],
        ['nearby second player', 'players[2]=player(2,14,1,0)'],
        ['noZombies overlap', `RegionManager.Server.registeredZones.excluded=zone('excluded',{noZombies=true})`],
        ['disabled module', 'C.Enabled=false'],
        ['no explicit target', 'RegionManager.Server.registeredZones.test.properties.zombiePopulationTarget=nil']
    ]) {
        run(fixture + `${setup}; ticks(700); assert(spawned==0, '${name}')`, `population rejects ${name}`);
    }

    run(fixture + `
        ticks(500); assert(spawned>0)
        zombies={}; loaded=false; ticks(1000)
        local before=spawned
        assert(before<=2,'unload must stop topups')
        loaded=true; players[1].x=1000; ticks(1000)
        assert(spawned==before,'departure must stop topups')
        players[1].x=1; ticks(1000)
        assert(spawned>before,'return should resume within remaining allowance')
        RegionManager.Server.registeredZones={}; zombies={}; before=spawned; ticks(1000)
        assert(spawned==before,'deleted region must cancel all queued work')
    `, 'population activation, unload, departure, return and hot reload');

    run(fixture + `
        C.FirstSpawnDelayMs=30000; C.RetryMs=5000; clockStep=100
        local zones=RegionManager.Server.registeredZones
        zones.test.properties.zombiePopulationInterval=260
        for i=1,24 do
            local id='distant'..i
            local x=i*1000
            zones[id]=zone(id,{zombiePopulationTarget=10})
            zones[id].bounds={minX=x,minY=0,maxX=x+31,maxY=31}
        end
        for i=1,400 do
            ticks(1)
            if spawned>0 then break end
        end
        local status=RegionManager.Population.GetStatus('test')
        assert(spawned==1 and status.ready,'24 inactive regions must not stall the loaded census or first placement')
        assert(clock>=status.scanStarted+30000 and state.regions.test.nextAt==clock+260000,
            'the first-spawn delay and per-region addition interval must still apply')

        worldSquares={['1000:1:0']={}}
        players[2]=player(2,1000,1,0)
        for i=1,120 do
            ticks(1)
            local entered=RegionManager.Population.GetStatus('distant1')
            if entered and entered.scanStarted then break end
        end
        assert(RegionManager.Population.GetStatus('distant1').scanStarted,
            'inactive regions must still detect arrivals while another region is loaded')
        assert(spawned==1,'the original region must not add again during its cooldown')
    `, 'population prioritizes loaded work when 24 other jobs are inactive');

    run(fixture + `
        RegionManager.Server.registeredZones.test.properties.zombieRespawn=false
        zombies={zombie(1,1,0),zombie(2,1,0)}
        ticks(500); assert(spawned==0 and state.regions.test.completed)
        zombies={}; ticks(1000); assert(spawned==0,'no replenishment after first target completion')
    `, 'population non-respawning encounters');

    run(fixture + `
        RegionManager.Server.registeredZones.a=zone('a',{
            zombiePopulationTarget=2,zombiePopulationMaxDensity=2,zombiePopulationBudget=2})
        ticks(1000)
        assert(spawned==2)
        assert(state.regions.test.issued==0,'overlap must have a single deterministic spawn owner')
    `, 'population overlap ownership');

    run(fixture + `
        C.ChunkProbesPerStep=1
        for i=1,500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status and status.phase=='search' then players[1].x=1000; break end
        end
        ticks(1000); assert(spawned==0,'departure during queued work must cancel spawning')
    `, 'population invalidates in-progress work');

    run(fixture + `
        for i=1,500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status and status.phase=='search' then
                zombies={zombie(1,1,0),zombie(2,1,0)}
                break
            end
        end
        ticks(2000); assert(spawned<=1,'rolling ledger must eventually observe arrivals')
    `, 'population discovers arrivals through ongoing regional bookkeeping');

    run(fixture + `
        for i=1,500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status and status.phase=='search' then loaded=false; break end
        end
        ticks(1000)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.loadedTarget==0 and status.observed==0,'unload detection must clear available coverage')
        local before=spawned; ticks(500); assert(spawned==before,'no additions after unload detection')
    `, 'population watches regional coverage independently of spawning');

    run(fixture + `
        C.ChunkProbesPerStep=1
        clockStep=1000
        ticks(1000); assert(spawned>0,'slow bounded coverage must finish without a timeout')
    `, 'population completes coverage without elapsed-time deadlines');

    for (const kind of ['door', 'window', 'fence']) {
        run(fixture + `
            wall=true; ${kind}=true
            ticks(500)
            assert(spawned==2,'pathable ${kind} must not block the route')
        `, `population traverses closed ${kind} edges`);
    }

    for (const direction of ['north', 'west']) {
        for (const descending of [false, true]) {
            const points = direction === 'north'
                ? `for x=7,14 do worldSquares[x..':1:0']={} end
                   worldSquares['7:1:0']={north=true}
                   for x=1,7 do worldSquares[x..':0:1']={} end
                   worldSquares['1:1:1']={}`
                : `for x=7,14 do worldSquares[x..':1:0']={} end
                   worldSquares['7:1:0']={west=true}
                   for x=1,6 do worldSquares[x..':1:1']={} end`;
            run(fixture + `
                worldSquares={}
                ${points}
                players[1].z=1
                ${descending ? `
                    -- Reverse the route: spawn on the upper landing's floor.
                    local reversed={}
                    for coordinate,tile in pairs(worldSquares) do
                        local x,y,z=string.match(coordinate,'(%d+):(%d+):(%d+)')
                        reversed[x..':'..y..':'..(tonumber(z)-1)]=tile
                    end
                    worldSquares=reversed
                    players[1].x=14; players[1].z=-1
                    ZombRand=function(a,b)
                        if not b then return 0 end
                        if b==32 then return 1 end
                        return a
                    end
                    addZombiesInOutfit=function(x,y,z,count)
                        assert(x==1 and y==1 and z==0 and count==1)
                        spawned=spawned+1
                        local added=zombie(x,y,z); zombies[#zombies+1]=added
                        return list({added})
                    end
                ` : ''}
                ticks(1000)
                assert(spawned==2,'must follow actual ${direction} stairs ${descending ? 'down' : 'up'}')
            `, `population traverses ${direction} stairs ${descending ? 'down' : 'up'}`);
        }
    }

    run(fixture + `
        worldSquares={}
        for x=0,31 do for y=0,31 do worldSquares[x..':'..y..':0']={} end end
        players[1].x=31; players[1].y=31
        clockStep=100; C.FirstSpawnDelayMs=30000
        ticks(460)
        assert(spawned>0,'directed search must reach a distant player at ten ticks/sec')
    `, 'population directed search avoids breadth-first flooding at real server cadence');

    run(fixture + `
        C.PathProbesPerStep=1
        ticks(3000)
        assert(spawned==2,'neighbor cursor must resume with a one-probe budget')
    `, 'population resumes partially expanded nodes within the probe budget');

    run(fixture + `
        water=true; ticks(700)
        assert(spawned==0 and waterReads['14:1:0']==1)
        assert(RegionManager.Population.GetStatus('test').cachedWaterTiles==1)
        local before=squareReads['14:1:0']
        loadModule(); ticks(700)
        assert(squareReads['14:1:0']==before,'water survives reload without square lookup')
        assert(waterReads['14:1:0']==1,'cached water must never be queried again')
        RegionManager.Population.ClearWaterCache()
        water=false; ticks(700)
        assert(spawned==2,'explicit cache clearing permits rebuilt terrain')
    `, 'population persists packed water exclusions and supports explicit terrain reset');

    run(fixture + `
        worldSquares={}
        for x=0,31 do
            worldSquares[x..':1:0']={}
            worldSquares[x..':1:1']={}
        end
        worldSquares['1:1:3']={}
        RegionManager.Server.registeredZones.test.region.z=1
        zombies={zombie(13,1,1),zombie(14,1,1)}
        players[1].z=3
        ticks(400)
        assert(RegionManager.Population.GetStatus('test').ready and spawned==0,
            'an upstairs entry must start a ground scan without making that player a placement anchor')
        players[2]=player(2,1,1,0)
        ticks(700)
        assert(spawned==2 and RegionManager.Population.GetStatus('test').observed==2,
            'only ground-floor zombies count and additions must be on the ground floor')
    `, 'population scans and spawns at z=0 regardless of the region floor');

    run(fixture + `
        worldSquares={['14:1:0']={water=true},['15:1:0']={water=true},['1:1:0']={}}
        local draws=0
        ZombRand=function(a,b)
            if not b then return 0 end
            if b==32 then
                draws=draws+1
                if draws%2==0 then return 1 end
                return draws%4==1 and 14 or 15
            end
            return a
        end
        ticks(1000)
        assert(spawned==0 and state.waterCount==2)
        assert(state.water['1:0:0'][2]==192,'row mask must retain both water bits')
        assert(waterReads['14:1:0']==1 and waterReads['15:1:0']==1)
        assert(squareReads['14:1:0']==1 and squareReads['15:1:0']==1)
    `, 'population water masks retain multiple tiles without repeat lookups');

    run(fixture + `
        C.MaxPathNodes=1
        ticks(700)
        assert(spawned==0,'node admission limit must defer instead of exceeding budget')
    `, 'population enforces the retained-node limit');

    run(fixture + `
        ticks(1000)
        local initial=0
        for _,message in ipairs(logs) do
            if string.find(message,'initial population census complete',1,true) then initial=initial+1 end
        end
        assert(spawned==2 and initial==1,'successive additions must reuse the initialized set')
        assert(RegionManager.Population.GetStatus('test').ready)
    `, 'population reuses its set across spawn attempts');

    run(fixture + `
        for i=1,500 do
            ticks(1)
            local status=RegionManager.Population.GetStatus('test')
            if status and status.phase=='validatePath' then collision=true; break end
        end
        ticks(700)
        assert(spawned==0,'route must be rechecked after geometry changes')
    `, 'population revalidates live path geometry before spawning');
    run(fixture + `
        local O=C.Observer
        local observer=RegionManager.PopulationObserver
        O.AdmissionsPerTick=1
        O.VisitsPerTick=1
        O.ReconcilePerTick=1
        O.MaxPending=2
        local readsThisTick=0
        cell.getZombieList=function()
            readsThisTick=0
            return {size=function() return #zombies end,get=function(_,index)
                readsThisTick=readsThisTick+1
                assert(readsThisTick==1,'unbounded engine list reconciliation')
                return zombies[index+1]
            end}
        end
        local region=RegionManager.Server.registeredZones.test
        region.bounds={minX=2,minY=1,maxX=16,maxY=1}
        region.properties.zombiePopulationTarget=100
        region.properties.zombiePopulationBudget=0
        players[1].x=3
        local outside,inside,edge=zombie(1,1,0),zombie(15,1,0),zombie(16,1,0)
        local expiry=inside.id
        inside.id=-1
        createHandler(inside); createHandler(inside); createHandler(edge); createHandler(outside)
        local info=observer.GetStatus()
        assert(info.pending==2 and info.droppedDiscoveries==1 and info.tracked==0,
            'create events should only enqueue distinct objects within the pending limit')
        inside.id=expiry
        zombies={outside,inside,edge}
        ticks(1)
        assert(observer.GetStatus().tracked==1,'admissions should advance only one entry per tick')
        ticks(180)
        local status=RegionManager.Population.GetStatus('test')
        info=observer.GetStatus()
        assert(info.tracked==3 and info.observed==3 and info.buckets==3 and info.passes>0,
            'bounded reconciliation must catch up with a missed create event')
        assert(status.ready and status.observed==2 and status.loadedTiles==15,
            'regional registry census must clip edge chunks and use existing covered tiles')

        inside.x=1  -- Movement out of the region, while sharing a bucket with another zombie.
        edge.id=-1 -- No death event when the engine virtualizes a zombie.
        zombies={outside,inside}
        ticks(160)
        status=RegionManager.Population.GetStatus('test')
        info=observer.GetStatus()
        assert(info.tracked==2 and info.observed==2 and info.buckets==1,
            'movement and unload must release old bucket counts')
        assert(status.observed==0 and status.loadedTiles==15,
            'covered tiles must still count toward the target when their buckets are empty')
        assert(spawned==0 and #removed==0 and #notices==0)
        C.Enabled=false
        cell.getZombieList=function() error('disabled population read the engine list') end
        ticks(1)
        assert(not observer.GetStatus() and not RegionManager.Population.GetStatus('test'))
    `, 'population registry reconciliation, clipping, movement and unload');

    run(fixture + `
        local O=C.Observer
        local observer=RegionManager.PopulationObserver
        O.AdmissionsPerTick=1
        O.VisitsPerTick=1
        O.ReconcilePerTick=0
        O.BudgetMs=2
        autoEntries=false
        cell.getZombieList=function() return list(zombies) end
        local visited={}
        local function track(x)
            local object=zombie(x,1,0)
            local getSquare=object.getCurrentSquare
            function object:getCurrentSquare()
                visited[self]=(visited[self] or 0)+1
                workMs=workMs+O.BudgetMs
                return getSquare(self)
            end
            zombies[#zombies+1]=object
            createHandler(object)
            return object
        end
        local first,second=track(5),track(6)
        for i=1,70 do
            track(7)
            ticks(1)
            assert(workMs<=O.BudgetMs,'observer exceeded shared work slice')
            if visited[first] and visited[first]>=2 and visited[second] and visited[second]>=2 then break end
        end
        assert(visited[first]>=2 and visited[second]>=2 and observer.GetStatus().passes>=1,
            'new arrivals must not prevent revisiting previously admitted entries')
        first.detached=true
        for i=1,200 do ticks(1) end
        local info=observer.GetStatus()
        assert(info.tracked==#zombies-1 and info.observed==#zombies-1,
            'consecutive detached observations must release the retained entry')
    `, 'population observer budget and stable traversal under arrivals');

    run(fixture + `
        local O=C.Observer
        local observer=RegionManager.PopulationObserver
        O.RemovalsPerTick=1
        O.BucketChecksPerTick=8
        autoEntries=false
        measurePrune=true
        removalCost=O.BudgetMs
        worldSquares={}
        cell.getZombieList=function() return list(zombies) end
        SandboxVars={RegionManager={LoadedZombieCap=0}}
        players[2]=player(2,80,1,1)
        local function track(x)
            local object=zombie(x,1,0)
            worldSquares[x..':1:0']={}
            zombies[#zombies+1]=object
            createHandler(object)
            return object
        end
        local west,east={},{}
        for _,x in ipairs({32,33,34}) do west[track(x).id]=true end
        for _,x in ipairs({48,49,50}) do east[track(x).id]=true end
        local nearby, otherPlayer, targeted, reanimated=track(0),track(79),track(110),track(118)
        targeted.target, reanimated.reanimated={},true
        ticks(25)
        assert(#zombies==10 and #removed==0 and observer.GetStatus().observed==10,
            'cap zero must keep the registry in observe-only mode')

        SandboxVars.RegionManager.LoadedZombieCap=6
        ticks(80)
        local info=observer.GetStatus()
        assert(info.loadedCap==6 and info.globalDespawned==4 and info.engineListSize==6
            and info.observed==6 and #notices==4, 'cap should drain to its limit through normal removals')
        local last, westRemoved, eastRemoved=nil,0,0
        for i,notice in ipairs(notices) do
            assert(notice.id==notice.outfit and (west[notice.id] or east[notice.id]),
                'candidate must keep its network identity and skip all protected zombies')
            local side=west[notice.id] and 'west' or 'east'
            assert(side~=last, 'crowded buckets should share removals across ticks')
            last=side
            if side=='west' then westRemoved=westRemoved+1 else eastRemoved=eastRemoved+1 end
            assert(i==1 or removed[i]~=removed[i-1], 'global removal count exceeded its per-tick quota')
            assert(removalOffsets[i]<O.BudgetMs,'a removal started after the shared deadline')
        end
        assert(westRemoved==2 and eastRemoved==2 and #zombies==6, 'crowded buckets lost unequal shares')
        SandboxVars.RegionManager.LoadedZombieCap=0
        ticks(10)
        assert(#removed==4 and observer.GetStatus().loadedCap==0)
    `, 'global population opt-in, density balance, player protection and per-tick removal limits');

    run(fixture + `
        local observer=RegionManager.PopulationObserver
        SandboxVars={RegionManager={LoadedZombieCap=5}}
        autoEntries=false
        measurePrune=true
        worldSquares={}
        cell.getZombieList=function() return list(zombies) end
        local function track(x,protected)
            local object=zombie(x,1,0)
            if protected then object.target={} end
            worldSquares[x..':1:0']={}
            zombies[#zombies+1]=object
            createHandler(object)
            return object
        end
        for x=40,43 do track(x,true) end
        local unloaded=track(48)
        local first,second=track(56),track(64)
        chunkAvailable=function(x) return x~=48 end
        ticks(150)
        assert(#removed==2 and #zombies==5 and observer.GetStatus().globalDespawned==2,
            'a protected dense bucket must not block a later sparse-bucket pass')
        for _,notice in ipairs(notices) do
            assert(notice.id==first.id or notice.id==second.id,
                'pruning must recheck actual chunk presence')
        end
        assert(zombies[5]==unloaded, 'a stale registry observation is ineligible for removal')
    `, 'global population sparse fallback and live chunk validation');

    run(fixture + `
        local observer=RegionManager.PopulationObserver
        C.Observer.RemovalsPerTick=4
        SandboxVars={RegionManager={LoadedZombieCap=0}}
        measurePrune=true
        cell.getZombieList=function() return list(zombies) end
        local zones=RegionManager.Server.registeredZones
        local props={zombiePopulationTarget=100,zombiePopulationBudget=0,zombieRespawn=true}
        zones.test.properties=props
        zones.overlap=zone('overlap',props)
        local a,b=zombie(28,1,0),zombie(29,1,0)
        zombies={a,b}
        createHandler(a); createHandler(b)
        ticks(250)
        assert(RegionManager.Population.GetStatus('test').observed==2)
        assert(RegionManager.Population.GetStatus('overlap').observed==2)
        SandboxVars.RegionManager.LoadedZombieCap=1
        ticks(150)
        assert(observer.GetStatus().globalDespawned==1 and #removed==1)
        assert(RegionManager.Population.GetStatus('test').observed==1)
        assert(RegionManager.Population.GetStatus('overlap').observed==1,
            'the global removal must detach all regional memberships')
        props.zombiePopulationBudget=5
        RegionManager.Server.registeredZones={test=zones.test}
        ticks(600)
        assert(spawned==0, 'regional additions must pause at the cap')
        zombies[1].dead=true
        zombies={}
        ticks(800)
        assert(spawned==1 and #zombies==1, 'regional additions must resume up to the cap')
    `, 'global population overlapping memberships and regional spawn gate');

    run(fixture + `
        local region=RegionManager.Server.registeredZones.test
        region.bounds.maxX=29
        region.properties.zombiePopulationTarget=1
        region.properties.zombiePopulationBudget=0
        RegionManager.ZombieModules.register({id='boss',outfitNames={'BossOutfit'}})
        local named, attached, ordinary=zombie(27,1,0),zombie(28,1,0),zombie(29,1,0)
        named.outfitName='BossOutfit'
        attached.modData={Apocalipse_TSY_ForceModuleId='boss'}
        attached.randomOutfit, ordinary.randomOutfit=true,true
        zombies={named,attached,ordinary}
        ticks(200)
        assert(#zombies==2 and #notices==1 and notices[1].id==ordinary.id,
            'regional pruning must spare both registered outfits and attached module zombies')
        assert(RegionManager.Population.GetStatus('test').observed==2,
            'protected module zombies must still count toward regional targets')

        local outsideNamed,outsideOrdinary=zombie(30,1,0),zombie(31,1,0)
        outsideNamed.outfitName='BossOutfit'
        outsideOrdinary.outfitName='OrdinaryOutfit'
        zombies[3],zombies[4]=outsideNamed,outsideOrdinary
        cell.getZombieList=function() return list(zombies) end
        SandboxVars={RegionManager={LoadedZombieCap=1}}
        measurePrune=true
        ticks(200)
        assert(#zombies==3 and #notices==2 and notices[2].id==outsideOrdinary.id,
            'global pruning must spare registered outfits even outside configured regions')
        assert(RegionManager.PopulationObserver.GetStatus().observed==3,
            'protected module zombies must still count toward the global target')
    `, 'registered zombie modules are exempt from regional and global pruning');

    run(fixture + `
        C.Observer.ReconcilePerTick=1
        C.Observer.AdmissionsPerTick=1
        worldSquares={}
        for x=1,31 do worldSquares[x..':1:0']={} end
        for x=100,249 do
            worldSquares[x..':1:0']={}
            zombies[#zombies+1]=zombie(x,1,0)
        end
        zombies[#zombies+1]=zombie(14,1,0)
        zombies[#zombies+1]=zombie(15,1,0)
        ticks(100)
        local status=RegionManager.Population.GetStatus('test')
        assert(status.loadedTarget==2 and not observer.Ready() and spawned==0,
            'loaded coverage is not sufficient to spawn before registry reconciliation')
        ticks(300)
        status=RegionManager.Population.GetStatus('test')
        assert(observer.Ready() and status.ready and status.observed==2 and spawned==0,
            'regional control must discover existing world zombies from the registry')
    `, 'population waits for registry bootstrap before spawning');

    console.log('Population registry census, coverage, proportional target, placement, work budgets, global cap and persistence checks passed.');
};
