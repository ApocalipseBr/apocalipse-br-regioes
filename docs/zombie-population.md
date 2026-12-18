# Zombie population control (42.18)

`media/lua/server/RegionManager_Population.lua` is a separate server module.
It adds or removes zombies based on an explicit regional target scaled by loaded
chunk coverage. The server measures coverage and checks walking routes without
requesting chunk loads.

## Configure a region

Add these properties to a region's `customProperties` in
`RegionManager_Regions.txt` (or the shared config when defining defaults):

```json
{
  "id": "population_example",
  "name": "Population example",
  "x1": 12000,
  "y1": 1000,
  "x2": 12063,
  "y2": 1063,
  "z": 0,
  "enabled": true,
  "categories": ["DEADZONE"],
  "customProperties": {
    "zombiePopulationTarget": 60,
    "zombiePopulationBudget": 120,
    "zombiePopulationInterval": 10,
    "zombieRespawn": true
  }
}
```

This is one element of the existing regions file, not a replacement for its
outer structure. Use the existing region reload/admin workflow after editing.
The map picker's Zombie population control section edits count,
lifetime allowance, addition interval and replenishment. Blank numeric fields
remove the explicit override and inherit category/module defaults. Count and
allowance must be whole numbers; invalid values prevent submission.

| Property | Meaning/default |
| --- | --- |
| `zombiePopulationTarget` | Positive count enables population control for a region; absent or zero disables it |
| `zombiePopulationBudget` | Total successful additions allowed for the region ID across unloads and server restarts, capped at 5000. Defaults to the region target |
| `zombiePopulationInterval` | Minimum real seconds between additions in that region; default 30, minimum 1 |
| `zombieRespawn` | True permits repeated top-ups within the remaining budget; otherwise the encounter permanently stops once its target is observed or that many zombies have been added |

The region target is capped at 5000. Each coverage pass computes
`floor(target × covered tiles ÷ region tiles)`. A target of 10 with half the
region covered allows up to five living zombies at ground level (`z=0`).
Coverage includes the in-bounds tiles of loaded chunks connected to at least
one nearby player through adjacent loaded chunks. Walking validation checks
each proposed spawn separately. Saved density fields have no effect.

No existing example region is automatically opted in. Setting
`RegionManager.Config.Population.Enabled=false` disables this module globally.

## Activation and monitoring

Each tick advances at most one region job. Regions with active bookkeeping
or placement share three out of every four turns while there are regions
waiting for chunks to stream in after an entry. Those waiting regions share
the fourth turn and rejoin active work once covered. Each group runs
round-robin and uses every turn when the other group is empty. Loading or
reloading regions replaces the registered table and cancels old work.

The existing client zone-entry callback reports the region ID for regions with
a population target. The server verifies the registered policy and the living
player's position within the region before queuing the job. Duplicate entries
share the same scan. A region with no nearby players, coverage, or tracked
zombies retires from the queue until the next verified entry.

The first addition becomes eligible 30 real seconds after the scan starts. Each
coverage pass starts from the nearby players' current chunks and visits neighboring
loaded chunks in batches. The rolling census skips chunks that have unloaded.
Newly covered chunks get their own scan turns alongside the rolling census,
so movement can bring new zombies into bookkeeping during an ongoing pass.
Living zombies at `z=0` enter
a reference set that deduplicates repeated observations. Placement
can start while the census is still running.

Once initialized, bookkeeping continues independently of spawn attempts,
intervals, target completion and lifetime allowance. Maintenance alternates with
placement work, rotating through rolling chunk coverage checks, stale-reference
pruning and a rolling tile scan. Idle placement turns also run the census,
including while the population is at target. Tile scans keep their cursor across
spawns and loop continuously; a new spawn does not start a new regional census.
Each tile's initial object-list length limits its scan, so arrivals cannot extend
it indefinitely. Local or unrelated list changes do not abort bookkeeping.

Spawning reads the current dense-array length before placement and again
immediately before the engine spawn call. Successful additions enter that set
immediately. Removal swaps the last entry into the removed slot, updating the
lookup in constant time. `OnZombieDead` queues bounded removals from all tracked
overlapping regions; repeated death callbacks are deduplicated. Background
pruning also removes dead zombies if the callback was missed, zombies leaving
the bounds/floor, detached objects and changed online-ID/outfit incarnations.
Pruning checks the current square against the live cell without calling
`getMovingObjectIndex()`, which performs a linear square-list search in Java.

The server starts despawning during the initial census as soon as the tracked
count exceeds its target. The census starts with the first discovered chunks
while coverage discovery continues. While discovering the first footprint or
an expansion, despawning uses the configured target as a conservative upper bound.
Once coverage is known,
despawning uses the positive loaded target. The selected region gets a 10 ms
despawn slice, checks newly scanned zombies for removal on that same turn, and
uses any remaining time to revisit tracked members. Pruning skips reanimated
players, zombies with targets, zombies within 24 tiles of a living player, and
zombies with a registered module outfit or server module attachment.
Despawn does not spend or refund the region's lifetime spawn allowance and
works when replenishment is disabled. Clients remove the matching zombie
when notified by the server.

Streaming updates the covered target on subsequent passes. A missing chunk
skips that part of the scan or rejects the candidate at placement. Background
pruning removes stale references. Partial coverage alone cannot complete a
one-shot encounter. Region reload, module disable and server restart clear the
runtime sets.

The player anchor is revalidated during activation and placement. Departure
cancels the active placement attempt, and another player can become the anchor
on a later attempt. Returning preserves the spent spawn allowance and the
normal addition interval.

Coverage checks use `getCell():getChunkForGridSquare`, which delegates to
`ServerMap.getChunk` on the dedicated server. A region is never inferred to
be loaded from its center, corners, one player's claimed relevance radius,
or old zombie-list contents.

## Placement rules

- Spawn only at `z=0`, on loaded, solid-floor,
  unoccupied, non-water squares; reject stairs and vehicle intersections.
- Reject native safehouses and same-floor `noZombies` region overlaps.
  `noZombies` is an exclusion for additions, not removal of existing zombies.
- Accept the first viable route to the selected nearby player; no shortest-path
  requirement. A greedy best-first heap prioritizes tiles toward the player
  instead of expanding a breadth-first diamond. Search nodes include x/y/z.
- Use the engine's `testPathFindAdjacent(nil,dx,dy,dz)` in both directions.
  Its path matrix permits window edges and `canPath` door/low-fence edges,
  unlike physical collision checks that reject those interactions. A route may
  require opening, smashing or climbing; it does not grant new zombie abilities
  or force the spawned zombie to pursue the player.
- Allow floor changes only between a real north/west top stair and its upper
  landing. Search stays within two floors of the spawn floor, and inside the
  region rectangle extended by 96 tiles on each side. Missing squares, walls,
  vehicle obstructions and arbitrary vertical transitions remain blocked.
  Stair tiles can be traversed but cannot be spawn locations.
- Keep spawn coordinates at least 12 horizontal tiles from living players,
  including players on other floors. This is a proximity check, not a
  guarantee that the spawn is outside every player's line of sight.
- Overlapping controlled regions choose the lexicographically smallest region
  ID as owner of a spawn location. Counts still include all zombies in each
  region. This avoids duplicate additions at shared coordinates.

Reachability search is limited to 1024 admitted nodes, with at most
16 coordinate attempts per cycle. Failure to prove reachability defers spawning.
Movement of the selected player to another tile restarts candidate search rather
than reprioritizing an entire heap. Larger detours may still exceed the bounded
search. Terrain, doors, vehicles and players can change after an incremental
check; the adjacent path matrix is not a full engine navmesh/AI guarantee.

Water observations are permanent negative entries in this world's population
ModData: packed eight-bit row masks per 8x8 chunk/floor. Subsequent candidate,
search and final-validation requests skip a known water coordinate before any
square lookup or water query, including after region reloads and server restarts.
Only observed water is cached; unavailable squares and dynamic obstructions are
never permanently excluded. No square objects are retained. Storage grows with
unique water encountered, with no eviction or full-world scan. If an admin
rebuilds formerly-water terrain, explicitly call the server-side
`RegionManager.Population.ClearWaterCache()` to permit it to be checked again.

## Work budgets and freshness

Global settings live in `RegionManager.Config.Population`. Each initial or
rolling tile-scan turn uses `CensusBudgetMs=5` of wall-clock time. The scanner
checks the clock after each moving object, finished tile, or skipped chunk and
resumes the saved cursor on the next scan turn. Resuming a crowded tile includes
reopening its square and moving-object list, and at least one pending object is
processed per turn. A single unit of work can carry the turn past 5 ms because
native calls run to completion. Non-zombie objects also consume scan time.
Missing squares inside a loaded chunk contribute zero. The regional census
uses the existing negative water cache. Idle placement turns add census work
for both initial and rolling scans. Other maintenance turns probe at most eight chunks or check
at most `MembersPerStep=8` references for stale entries when the region is at
or below target.
Only one region advances per tick. After initialization its selected turns
alternate between maintenance and placement, and maintenance rotates its three
tasks. A tile scan gets at least one turn out of every six selected region
turns with coverage and can use idle placement turns between them.
On each selected turn, an overpopulated region also gets a
`PruneBudgetMs=10` wall-clock slice for candidate checks, despawns, and
overlapping membership updates. Once the budget is spent, the server returns
to the tick loop. A native removal already in progress can run to completion.
Overlapping regions' counts are updated before the next despawn.
In addition, `DeathMembershipsPerTick=8` bounds queued death processing globally;
the event callback itself only queues a cursor. A backlog can delay removal,
and the reference count can temporarily overstate the living population.
Other phases do at most eight chunk probes, four player reads, four
region exclusion checks, or eight path-node expansions/validations, depending
on its phase. Search performs at most 32 neighbor-square probes plus eight active
node-square reads per step (`PathProbesPerStep` and `PathNodesPerStep`). A partial
neighbor expansion resumes next time instead of overshooting that budget.
There are at most eight possible neighbors per node: four same-floor cardinal
neighbors, two oriented top-stair ascents and two possible stair descents.
Heap operations are bounded by the 1024 admitted-node limit. Native
API calls can do their own internal work; these bounds do not guarantee a
particular millisecond duration. No full-world square traversal is performed.

At most one zombie is requested per successful cycle. There is a global
one-second spacing between spawn requests, in addition to the region interval.
Successful result-list sizes are charged to the persisted allowance.

Coverage, scanning, search and placement have no elapsed-time expiry. Work can
span as many ticks as needed under their respective budgets. The 30-second
first-addition delay, retry delay, region addition interval and global spawn
spacing remain pacing controls. Search restarts when its player anchor changes
tile, and player-safety scanning restarts when the player-list size changes.
Chunk watching continues during placement; there is no full-region coverage
pass or recount required for every addition. The candidate chunk, square,
walking route and player distances still receive placement checks.

These are approximate multi-tick observations. During the initial scan,
zombies in unvisited blocks may push the true regional count above its target
before the census catches up. Reference membership prevents double counting a
moving object, but arrivals can be missed until a later pass and departed/dead
objects can remain until bounded cleanup.
Local list shrinkage may skip entries until a subsequent scan. Memory grows
with the number of unique regional members; the count is not capped at the
target. Large regions take longer to refresh without increasing per-tick work.
When vanilla population, migration, or another mod pushes a region above its
target, the controller pauses additions and prunes eligible loaded zombies in
bounded batches.

## Persistence and diagnostics

`ModData.getOrCreate("RegionManager_Population")` stores per-region `issued`,
`completed` and `nextAt` (Unix milliseconds). Renaming a region creates a new
identity/allowance; editing its bounds or reloading its existing ID does not
reset spent additions. Raising the budget explicitly allows further additions
when respawn is true. Changing a completed one-shot region to respawn true
also allows remaining budget to be used. Removed IDs retain their small saved
ledger so re-adding an ID does not silently reset its allowance.

Server-side diagnostics:

```lua
local status = RegionManager.Population.GetStatus("population_example")
-- phase, reason, target, issued, budget, observed, cachedWaterTiles,
-- loadedTarget, loadedTiles, scanStarted, censusTiles, censusElapsedMs, ready,
-- searchNodes, expandedNodes,
-- maintenancePhase (1=coverage, 2=prune, 3=tiles); status is nil before an accepted entry.
-- observed is the current reference-array length, not a partial-pass count.
```

Enable **Debug logs** in the RegionManager sandbox page (`DebugMode`, default
false) for registration, initial scan start/completion, rolling scan progress, pause reasons and
successful additions through the existing `RegionManager.Log` logging path.
Progress is logged at most once every five seconds per region across scan passes.
`tracked 3/5 (loaded target), configuredTarget=10, loadedTiles=512/1024`
means three tracked zombies against a loaded target of five. `tiles` is the
number of tiles finished in the current scan pass, and `elapsedMs` is the wall
time since that pass started. A count below the loaded target allows placement
to proceed subject to the other spawn checks. A surplus suppresses additions.
Pruning removes invalid or departed references. Repeated pause
reasons are suppressed until the reason changes or initialization restarts.
Population logs are server-side;
map-form and PvP diagnostics are client-side.
A changed final walking anchor reports `walking anchor expired`. There are no scan/coverage timeout pause reasons.
The scanner retains no square or object-list references. The runtime member
array deliberately retains zombie references until removal or invalidation;
scalar diagnostics never expose those objects.

## Registry and count comparisons

`RegionManager.Config.Population.Observer.Enabled` defaults to `true` and enables
count comparisons. The registry runs on the dedicated server, including when
no configured region is active. A positive global cap keeps the registry
running even when comparisons are disabled.

`OnZombieCreate` queues each object at most once. The observer admits it on a
later tick and reconciles a small slice of the engine's live zombie list for
objects missed by the hook or already present at startup. Admitted objects
move through two alternating queues. New arrivals join the following pass,
so the pass in progress can finish even during continuous spawning. An
unloaded or dead object loses its observation on the next visit. A missing
square removes the observation immediately and releases the tracked reference
after a second consecutive miss.

The registry stores counts by 8×8 chunk, floor, and tile. For a regional
comparison it uses the current controller's captured coverage footprint,
including empty chunks. Fully covered chunks use their bucket totals and
boundary chunks count only in-bounds tiles. This comparison needs only the
cached coverage and bucket counts. Both counts are rolling observations. A zombie
can move between readings, and the coverage list can be replaced while a
comparison is in progress.

The observer has a shared 2 ms Lua time slice and independent per-tick
limits for admissions (32), tracked visits (64), engine list reads (32), and
comparison steps (32). A comparison step reads one full chunk or one clipped
tile. Pending discoveries are capped at 4096. Reconciliation retries
discoveries that were missed or dropped. These are work limits. The final
operation in a slice can finish after the timer threshold.

```lua
local registry = RegionManager.PopulationObserver.GetStatus()
-- tracked, observed, buckets, pending, droppedDiscoveries, engineListSize,
-- passes, lastPassMs, loadedCap, globalDespawned

local region = RegionManager.Population.GetStatus("population_example")
local comparison = region and region.observer
-- registryObserved, censusObserved, censusReady, loadedTiles, loadedTarget,
-- durationMs, ageMs, coverageReplaced
```

The square census count and loaded footprint are captured when the comparison
starts. `coverageReplaced` reports whether the controller committed another
coverage pass before the comparison finished. With **Debug logs** enabled,
completed comparisons are logged at most once every five seconds per region.
A sustained backlog, long pass times, or a count gap that persists while an
area is stable can help explain a delayed global cap.

## Optional global loaded zombie cap

In the **RegionManager** sandbox page, set **Global loaded zombie cap**
(`RegionManager.LoadedZombieCap`) to a positive integer. The default **0** gives
observe-only behavior for the registry. The regional controller continues to
use its square census and regional targets. Regiões pauses its own additions
while the live list is at or above the global limit.

When both the registry count and the live zombie list exceed the cap, the global
worker rotates through occupied chunk-and-floor buckets, checking one candidate
per bucket turn. It starts with buckets above their share of the cap
(`floor(cap / occupied buckets)`). If a round makes no progress, the next
round also considers sparser buckets. This gives crowded areas priority and
lets pruning proceed when their candidates are protected.

Each global removal requires a fresh square and loaded-chunk check. Living
players protect zombies closer than 24 tiles horizontally, on any floor.
Both regional and global pruning protect zombies with a target, reanimated
players, and zombies with a registered module outfit or an active server module
attachment. Protected module zombies still count toward population targets.
The global worker shares the registry's 2 ms slice, checks up to 24 buckets,
and removes up to
four zombies per server tick. Removals update overlapping regional ledgers
through the existing bounded cleanup and use the same multiplayer notification.

The cap converges as registry entries are refreshed and eligible candidates
become available. The count can stay above the limit while zombies are
protected or streaming in. It applies to loaded zombies only. Server status
reports the configured limit as `loadedCap` and successful global removals
since registry initialization as `globalDespawned`.

## Validation

`tests/population_spec.cjs` exercises partial/full coverage, reactivation,
departure during work, proportional targets, the 30-second gate, rolling coverage,
budgets across module reload, one-shot encounters, overlaps, water, occupancy,
missing floors, vehicles, collision, safehouses, other players, and per-tick work
limits. It also exercises pathable door/window/fence edges, north/west stair
ascents and descents, distant-player search at ten ticks/second, partial neighbor
expansion, live geometry revalidation and persistent floor-specific water
exclusions. Local-census cases cover time-budget checkpoints on crowded tiles,
cheap tiles beyond the former square quota, non-zombie objects, unrelated zombie-list churn, large incremental
scans, progress/completion logs and clipped chunk boundaries. Reference-set
cases verify duplicate observations, movement ahead of the scanner, above-target
counts, death callbacks and missed callbacks, bounded death removal across 12
overlapping regions, departures, detached/reused objects, maintenance throttling,
set reuse across additions and unload/disable cleanup. The global cap cases
exercise opt-in behavior, density scheduling, player and zombie protections,
live chunk validation, overlapping memberships, spawn gating, and per-tick
limits. The suite runs through `npm test` and package validation.

These game-API stubs cannot verify actual Kahlua overload dispatch, native
collision geometry, chunk-streaming timing, multiplayer replication or frame
cost. Before production, test the packaged mod on a disposable dedicated save
with two players: enter/leave, split coverage, change floors, open/close doors,
add/remove vehicle obstructions, restart and reload regions, and inspect debug
counts and frame timings. Source evidence and API boundaries are recorded in
`zombie-population-research.md`.
