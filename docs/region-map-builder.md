# Region map builder (42.18)

**Painel de Regiões** opens a region list and a shared map for all players. The
map opens at the local player's position. Selecting a region centers the map
on its bounds. Admins can create a region or edit a selected one. The region
list gives way to the existing scrollable properties form while editing. The
save, create and delete commands return to the region list once the server
confirms the change. Back returns to the list without submitting changes.

The map uses the same B42 API v3 data, street styling, annotations, and input
approach as ApocalipseBR-PvPTerritory's FactionMapWidget, without requiring that mod.

- New regions start in drawing mode. Drag a rectangle, then release to finish.
- Draw Region arms drawing mode again. Right-click cancels; an interrupted
  redraw restores the previous corners.
- Outside drawing mode, left drag pans and the wheel zooms around the cursor.
- Right-click the map to set either corner separately.
- Outside releases finish the drag at the viewport edge and release input state.
- Selection dimensions use inclusive tile bounds, matching region registration.

The form exposes speed and toughness plus the currently implemented deterministic
traits: cognition (door opening), sight, and hearing. Memory and strength remain
unexposed because they have no active selection/application path in this version.

Percentages accept 0 through 100. Blank removes the custom override, allowing
category properties and then sandbox defaults to apply. Explicit 0 is retained,
particularly for disabling door opening. Sense percentages are priority
thresholds, not weighted distributions: best, normal, poor, then random.
Good/Pinpoint Hearing and Bad/Poor senses are aliases; their maximum applies.
Unmatched rolls fall back to sandbox lore. Hover the trait rules button for help.

PvP behavior supports inherit/neutral, safe zone, and PvP zone. Editing preserves
the region's ID unless changed, category list, enabled state, elevation, and
properties outside the form. Submission is blocked during drawing and for
invalid percentages. Existing server admin validation and commands are used.

The optional entry message replaces the announcement checkboxes. A nonempty
message displays once on entry, including for old regions with announcement
flags disabled. Empty or whitespace-only text is silent; leaving a region never
displays a message. Clearing the field saves an empty override to suppress any
category message. Entry/exit callbacks for gameplay modules still run.

`tests/map_picker_spec.cjs` checks drag/pan/zoom, cancellation, outside releases,
scroll bounds, property round trips, and edit payloads with Lua API stubs. Run the
repository test/build/package checks. Actual map appearance, font scaling,
tooltips, and multiplayer interaction still require a B42.18 in-game check.

## Per-region PvP enforcement

The latest form also includes a forced-PvP selector: inherit the category/default,
explicitly force safety off, or leave PvP optional. It saves `forcedPvP` in
`customProperties`, including explicit false. Missing defaults to true for PvP
regions. This supersedes the old global enforcement sandbox toggle. See
[per-region policy](forced-pvp.md).
