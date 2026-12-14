local Wall = {
    module = "RegionManagerWallClimb",
    routeMs = 35000,
    climbMs = 6000,
    clipSpeed = 1.3,
    observerSettleMs = 160,
    radius = 40,
    recruitRadius = 9,
    revealRadius = 12,
    active = "RegionManagerWallClimb",
    progress = "RegionManagerWallClimbProgress",
}

function Wall.log(message)
    print("[RegionManager WallClimb] " .. message)
end

function Wall.blendPosition(from, x, y, z, progress)
    local weight = progress * progress * (3 - 2 * progress)
    return from.x + (x - from.x) * weight, from.y + (y - from.y) * weight, from.z + (z - from.z) * weight
end

function Wall.integer(value, min, max)
    return type(value) == "number" and value >= min and value <= max and value == math.floor(value)
end

function Wall.edge(args)
    if type(args) ~= "table"
        or not Wall.integer(args.x, -100000, 100000) or not Wall.integer(args.y, -100000, 100000)
        or not Wall.integer(args.z, -31, 30)
        or not Wall.integer(args.dx, -1, 1) or not Wall.integer(args.dy, -1, 1)
        or math.abs(args.dx) + math.abs(args.dy) ~= 1 then return end
    return { x = args.x, y = args.y, z = args.z, dx = args.dx, dy = args.dy }
end

function Wall.geometry(edge)
    local cell = getCell()
    if not cell then return nil, "cell unavailable" end
    local x, y, z, dx, dy = edge.x, edge.y, edge.z, edge.dx, edge.dy
    local base = cell:getGridSquare(x, y, z)
    local behind = cell:getGridSquare(x + dx, y + dy, z)
    local top = cell:getGridSquare(x + dx, y + dy, z + 1)
    local air = cell:getGridSquare(x, y, z + 1)
    if not base or not behind or not top then return nil, "missing wall or landing square" end
    if base:getRoom() or top:getRoom() then return nil, "indoor approach or landing" end
    if not base:TreatAsSolidFloor() or not top:TreatAsSolidFloor() or not top:getFloor()
        or top:hasSlopedSurface() or base:HasStairs() or top:HasStairs() or not top:isFree(false) then
        return nil, "blocked or uneven landing"
    end
    if air and (air:TreatAsSolidFloor() or not air:isFreeOrMidair(false)) then return nil, "blocked headroom" end

    local north = dy ~= 0
    local owner = (dx + dy > 0) and behind or base
    local collide = north and IsoFlagType.collideN or IsoFlagType.collideW
    if owner:has(IsoFlagType.CantClimb) or base:getDoorTo(behind) or base:getWindowTo(behind)
        or base:getHoppableTo(behind) or base:getWallHoppableTo(behind)
        or not (owner:has(collide) or base:isWallTo(behind)) then return nil, "lower edge is not a climbable wall" end

    local lip = (dx + dy > 0) and top or air
    if lip and (lip:has(IsoFlagType.CantClimb) or lip:has(collide) or lip:getWall(north)
        or lip:getHoppable(north)
        or lip:has(north and IsoFlagType.TallHoppableN or IsoFlagType.TallHoppableW)) then return nil, "blocked roof lip" end
    if air and (air:isBlockedTo(top) or air:isSomethingTo(top)) then return nil, "blocked roof transition" end
    return top
end

function Wall.approach(edge)
    return edge.x + 0.5 + edge.dx * 0.16, edge.y + 0.5 + edge.dy * 0.16
end

function Wall.sideEdge(edge, offset)
    return { x = edge.x - edge.dy * offset, y = edge.y + edge.dx * offset,
        z = edge.z, dx = edge.dx, dy = edge.dy, player = edge.player, offset = offset }
end

function Wall.entranceGeometry(edge, primary)
    local top, reason = Wall.geometry(edge)
    if not top or edge.offset == 0 then return top, reason end
    local original = getCell():getGridSquare(primary.x + primary.dx, primary.y + primary.dy, primary.z + 1)
    if not original or original:getRoom() or not original:TreatAsSolidFloor()
        or not original:getFloor() or original:hasSlopedSurface() or original:HasStairs()
        or original:isBlockedTo(top) or original:isSomethingTo(top) then
        return nil, "landing is disconnected from the original roof"
    end
    return top
end

function Wall.near(actor, x, y, radius)
    local dx, dy = actor:getX() - x, actor:getY() - y
    return dx * dx + dy * dy <= radius * radius
end

function Wall.atBase(actor, edge)
    return math.abs(actor:getZ() - edge.z) < 0.1 and math.floor(actor:getX()) == edge.x
        and math.floor(actor:getY()) == edge.y
end

function Wall.atTopPosition(x, y, z, edge)
    return math.abs(z - edge.z - 1) < 0.1 and math.floor(x) == edge.x + edge.dx
        and math.floor(y) == edge.y + edge.dy
end

function Wall.atTop(actor, edge)
    return Wall.atTopPosition(actor:getX(), actor:getY(), actor:getZ(), edge)
end

function Wall.edgeKey(edge)
    return table.concat({edge.x, edge.y, edge.z, edge.dx, edge.dy}, ":")
end

function Wall.upright(zombie)
    return not zombie:isDead() and not zombie:isCrawling() and not zombie:isKnockedDown()
        and not zombie:isRagdoll() and not zombie:getVariableBoolean("Bandit")
end

return Wall
