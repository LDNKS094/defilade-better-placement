extends RefCounted

# Shared world snapshot. Front and background walkers own separate active slots.
const Tool = CommandLayer.Tool
# DefendLine.plane resolves campaign nodes on the main thread. Workers
# retain only the immutable origin and normal for their generation.
class Defense:
	var plane: PackedVector2Array

	func _init(value: PackedVector2Array) -> void:
		plane = value

	func closed(point: Vector2) -> bool:
		return (point - plane[0]).dot(plane[1]) < 0.0

	# Equal blocked corners can hide a legal midpoint on the open side.
	func crosses(center: Vector2, radius: float) -> bool:
		var normal := plane[1]
		return absf((center - plane[0]).dot(normal)) <= radius * (absf(normal.x) + absf(normal.y))

var defense: Defense

func defense_matches(snapshot) -> bool:
	return defense == snapshot or (defense != null and snapshot != null and defense.plane == snapshot.plane)

var base_tools: Array[int] = []
const SEARCH_RADIUS := 0.06
const OUTPOST_FOOT_RADIUS := OutpostPlan.PIT_MAX + 1.4
const OUTPOST_CLEARANCE := OutpostPlan.PIT_MAX + 2.4
const FOLLOW := [Tool.OUTPOST, Tool.FOB, Tool.TANKPIT]
const LARGE := [Tool.BUNKER_FORT, Tool.TANKPIT]
const QUICK := [Tool.MINE, Tool.CWALL, Tool.HMG, Tool.WIRE, Tool.TANKTRAP, Tool.TRENCH, Tool.HESCO]

var house_plans := {}
var circles: Array[Vector3] = []
var excluded := PackedByteArray()
var spacing_key: int
var _fallen: int
var _road_blocks := {}
var states := {}
var answers := {}
var links := {}
var selected := 0
var _pending: Array
var _world: int
var _gates: int
var _geometry: int
var _fob_geometry: int
var _fob_terrain := {}
var _facilities := {}
var _posts := {}
var _ruins := {}
var _failed_search := Vector3.INF
var _obstacles: int
var stake_free: bool
var at_cap: bool
var _main: bool
var _team: int
var _spacing: float
var _reach: float

# Snapshot geometry only on a changed world signature. Each inactive tool retains
# its previous snapshot until it consumes the delta, even across several edits.
var _terrain := {}
var _dug := {}
var only_new_spans := false
var _run_check := false
var trench_bounds: Array[Rect2] = []
var stroke_bounds := {}
var pit_regions := {}
var _pit_grounds: Array[Rect2] = []
var _pit_water

var _bases := {}
var _box_rects: Array[Rect2] = []
var stone_rects := {}
var stone_foot: Rect2
var _fob_shut_foot: Rect2
var _fob_point_foot: Rect2
var shut_regions: Array[Rect2] = []
var staked_regions := {}
var _stakes_key := -1
var _stone_revision := 0
var _changed_boxes := {}
var _occupied_key := -1
var _force: int
var _facility_gate := {}
var lying_stones := {}
var _dig_works := {}
# Main-thread walkers share excavation checks, even when edge review borrows
# the foreground walker while a different tool is selected.
var _dig_stamp := -1
var dig_cells := {}
var _works := {}
var _lines := {}
var _brush := -1
var _nest_key: int
var trench_shape_key: int
var _strips := {}
var _strip_source := 0
var _strip_half := 0.0
var _strip_count := 0
var _strip_rebuild := -1


func _init() -> void:
	# Keep the expensive factory first, then cover the entire native tool map.
	base_tools.append(Tool.FACTORY)
	for tool in CommandLayer.TOOL_FACILITY.size():
		if tool != Tool.FACTORY and CommandLayer.TOOL_FACILITY[tool] >= 0:
			base_tools.append(tool)

# Replaced as a unit. Active workers retain their read-only snapshot.
func pit_water(mask: BuildMask):
	var dims := TankPit.dims_for(mask._team, mask.game)
	var grounds: Array[Rect2] = []
	for rot in 4:
		var foot := TankPit.footprint(Vector3.ZERO, rot * PI * 0.5, dims)
		grounds.append(foot.grow(0.25 if TankPit.easy_place else 1.0))
	if grounds != _pit_grounds:
		_pit_grounds = grounds
		_pit_water = mask.command._bf_placement._range_terrain.new(null, true)
		_pit_water.capture_pit_water(grounds)
	return _pit_water

func _sync_strip_source(runs: TrenchRuns) -> void:
	var source := runs.get_instance_id() if runs != null else 0
	var half: float = runs.half if runs != null else 0.0
	if source != _strip_source or half != _strip_half:
		_strips.clear()
		_strip_source = source
		_strip_half = half
		_strip_count = 0
		_strip_rebuild = -1


func _reclaim_strips(runs: TrenchRuns, rebuild: int, reshaped: bool) -> void:
	_sync_strip_source(runs)
	if runs == null:
		return
	var count: int = runs._f.size()
	if not reshaped and rebuild == _strip_rebuild and count == _strip_count:
		return
	_strip_rebuild = rebuild
	_strip_count = count
	for tile in _strips.keys():
		if not runs._f.has(tile):
			_strips.erase(tile)

# A bilinear sample below the threshold needs at least one low node.
# Include one cell around each band for interpolation across its edges.
func run_strips(runs: TrenchRuns, tile: Vector2i) -> Array:
	_sync_strip_source(runs)
	var field: PackedFloat32Array = runs._f.get(tile, PackedFloat32Array())
	if field.is_empty():
		_strips.erase(tile)
		return []
	var cached: Array = _strips.get(tile, [])
	if not cached.is_empty() and cached[0] == field:
		return cached[1]
	var bands := []
	var start := Vector2(tile) * TrenchRuns.TILE - Vector2.ONE * runs.half
	const N := TrenchRuns.NODES
	const RES := TrenchRuns.RES
	const ROWS := 8
	for row in range(0, TrenchRuns.TN, ROWS):
		var first := N
		var last := -1
		for y in range(row, row + ROWS + 1):
			var off := y * N
			for i in range(off, off + first):
				if field[i] < SupplyNet.RUN_STEP * 0.75:
					first = i - off
					break
			for i in range(off + N - 1, off + last, -1):
				if field[i] < SupplyNet.RUN_STEP * 0.75:
					last = i - off
					break
		if last >= 0:
			var pos := start + Vector2(first, row) * RES
			bands.append(Rect2(pos, Vector2(last - first, ROWS) * RES).grow(RES + 0.001))
	# Keep an independent snapshot in case native code edits a field in place.
	_strips[tile] = [field.duplicate(), bands]
	return bands

func _capture_terrain(g) -> void:
	var tr: TrenchNet = g.trench
	_terrain = {}
	_bases = {}
	for rect in tr.carves:
		_terrain[rect] = true
	for cell in tr.cells:
		var p := tr.centre_of(cell)
		_terrain[Rect2(Vector2(p.x, p.z), Vector2.ZERO).grow(TrenchNet.CELL)] = true
	stroke_bounds.clear()
	var sections := {}
	var planned := {}
	for stroke in tr.strokes.values():
		if stroke.line.is_empty():
			continue
		var bounds := Rect2(stroke.line[0], Vector2.ZERO)
		for point in stroke.line:
			bounds = bounds.expand(point)
		stroke_bounds[stroke.id] = bounds
		var area := bounds.grow(TrenchNet.CELL)
		if not TrenchBrush.is_line(stroke.kind):
			_terrain[area] = hash([stroke.id, stroke.dug])
			continue
		# Planning changes the full run. Digging changes individual arc spans.
		_terrain[area] = stroke.id
		planned[area] = stroke.id
		for k in stroke.spans.size():
			if stroke.dug[k] == 0:
				continue
			var key := TrenchNet.section_key(stroke.id, k)
			if _dug.has(key):
				sections[key] = _dug[key]
			else:
				var arc: Vector2 = stroke.spans[k]
				var radius := (arc.y - arc.x) * 0.5 + TrenchNet.CELL
				sections[key] = Rect2(stroke.mid(k), Vector2.ZERO).grow(radius)
	_dug = sections
	# Holes affect blocked_at, but neither FOB nor pit range uses that query.
	trench_bounds.assign(_terrain.keys())
	for rect in tr.holes:
		_terrain[rect] = true
	trench_shape_key = hash([_team, _terrain, _dug, g.supply.gates])
	if g.arena.way != null:
		for seg in g.arena.way.segs:
			var bounds := Rect2(seg.a, seg.b - seg.a).abs().grow(seg.w * 0.5)
			_terrain[bounds] = hash(seg)
	for building in g.arena.buildings:
		if building.fallen:
			_terrain[building.rect] = true
	if g.arena.plan != null:
		for road in g.arena.plan.roads:
			_terrain[Rect2(road.a, road.b - road.a).abs().grow(SupplyNet.ROAD_CLEAR + road.width * 0.5)] = hash(road)
	# The native run check sees dug spans, not the bounds of planned lines.
	_fob_terrain = _terrain
	_run_check = SupplyNet.trench_rule_on and SupplyNet.run_rule_on and tr.runs != null
	if _run_check and not planned.is_empty():
		_fob_terrain = _terrain.duplicate()
		for rect in planned:
			if _terrain[rect] == planned[rect]:
				_fob_terrain.erase(rect)
	if _team < g.supply.gates.size() and g.supply._has_base(_team):
		var gate: Vector3 = g.supply.gates[_team]
		if gate.is_finite():
			_bases[0] = [Vector2(gate.x, gate.z)]
	for f in g.supply.fobs:
		if is_instance_valid(f):
			var pos: Vector3 = f.global_position
			_bases[f.get_instance_id()] = [Vector2(pos.x, pos.z), f.team, f.built, f.hp > 0, f.global_transform, f.force]

func _box_changed(index: int) -> void:
	_changed_boxes[index] = true

func _capture_boxes(arena: Arena) -> void:
	var start := _box_rects.size()
	if not arena.is_connected(&"_bf_box_changed", _box_changed):
		arena.connect(&"_bf_box_changed", _box_changed)
	_box_rects.resize(arena.boxes.size())
	var dirty := {}
	var stones := {}
	for index: int in _changed_boxes:
		if index < start:
			_update_box(arena, index, dirty, stones)
	for index in range(start, arena.boxes.size()):
		_update_box(arena, index, dirty, stones)
	if not stones.is_empty():
		_stone_revision += 1
	# A tool may be idle for many captures. Consume its changes only in changes().
	for slot: Vector2i in states:
		var state: Array = states[slot]
		if state.size() > 4:
			state[4].boxes.merge(stones if slot.x == Tool.FOB else dirty)
			if slot.x == Tool.TANKPIT:
				state[4].pit_boxes.merge(_changed_boxes)
				for index in range(start, arena.boxes.size()):
					state[4].pit_boxes[index] = true
	_changed_boxes.clear()

func pit_box_changes(slot: Vector2i) -> Dictionary:
	var state: Array = states.get(slot, [])
	return state[4].pit_boxes if state.size() > 4 else {}

func _update_box(arena: Arena, index: int, dirty: Dictionary, stones: Dictionary) -> void:
	var old := _box_rects[index]
	var box: Dictionary = arena.boxes[index]
	var rect := Rect2()
	if not box.dead:
		var size := Vector2(box.size.x, box.size.z)
		rect = Rect2(Vector2(box.center.x, box.center.z) - size * 0.5, size)
	_box_rects[index] = rect
	var previous: Rect2 = stone_rects.get(index, Rect2())
	var stone := rect if OldStones.on and OldStones.is_stone(box) else Rect2()
	if stone != previous:
		if previous.has_area():
			stones[previous] = true
		if stone.has_area():
			stone_rects[index] = stone
			stones[stone] = true
		else:
			stone_rects.erase(index)
	if not states.is_empty():
		if old != Rect2():
			dirty[old] = true
		if rect != Rect2():
			dirty[rect] = true

# Capture only sections that the native StakedGround query considers.
func _capture_stakes(tr: TrenchNet) -> void:
	var sections := {}
	var signature := []
	for stroke: TrenchNet.Stroke in tr.strokes.values():
		if stroke.line.is_empty():
			continue
		var keys := PackedInt32Array()
		for i in stroke.spans.size():
			if tr.works.has(TrenchNet.section_key(stroke.id, i)):
				keys.append(i)
		if not keys.is_empty():
			sections[stroke] = keys
			signature.append([stroke.id, stroke.kind, stroke.line, stroke.spans, keys])
	var key := hash(signature)
	if key == _stakes_key:
		return
	_stakes_key = key
	staked_regions = {}
	for stroke: TrenchNet.Stroke in sections:
		var width := TrenchBrush.width_of(stroke.kind) * 0.5
		if not TrenchBrush.is_line(stroke.kind):
			if sections[stroke].has(0):
				staked_regions[Rect2(stroke.mid(0), Vector2.ZERO).grow(width)] = true
			continue
		for i: int in sections[stroke]:
			var span: Vector2 = stroke.spans[i]
			var points := TrenchBrush.piece(stroke.line, stroke.arc, span.x, span.y)
			for j in range(1, points.size()):
				var piece := Rect2(points[j - 1], Vector2.ZERO).expand(points[j]).grow(width)
				staked_regions[piece] = true

func _local_changes(before: Dictionary, after: Dictionary, regions: Array[Rect2]) -> void:
	var reach: float = after.reach
	if not is_same(before.works, after.works):
		for cell in before.works:
			if before.works[cell] != after.works.get(cell):
				regions.append(Rect2(before.works[cell], Vector2.ZERO).grow(reach))
	for id in before.lines:
		if before.lines[id] != after.lines.get(id):
			regions.append(before.lines[id][0].grow(reach))
	for rect: Rect2 in before.lying:
		if before.lying[rect] != after.lying.get(rect):
			regions.append(rect.grow(reach))
	for bounds: Rect2 in before.pits:
		if not after.pits.has(bounds):
			regions.append(bounds)
	if not is_same(before.dug, after.dug):
		for key in before.dug:
			if not after.dug.has(key):
				regions.append(before.dug[key].grow(after.dug_reach))
	if not is_same(before.terrain, after.terrain):
		for rect: Rect2 in before.terrain:
			if before.terrain[rect] != after.terrain.get(rect):
				regions.append(rect.grow(reach))
	if not is_same(before.bases, after.bases):
		for id in before.bases:
			if before.bases[id] != after.bases.get(id):
				regions.append(Rect2(before.bases[id][0], Vector2.ZERO).grow(after.spacing))
	var foot: Rect2 = before.stone_foot
	for rect: Rect2 in before.boxes:
		if foot.has_area():
			regions.append(Rect2(rect.position - foot.end, rect.size + foot.size).grow(0.01))
		else:
			regions.append(rect.grow(before.box_reach))
	if before.shut != after.shut:
		for rect: Rect2 in before.shut:
			if rect.has_area() and not after.shut.has(rect):
				for shut_foot: Rect2 in before.shut_feet:
					regions.append(Rect2(rect.position - shut_foot.end, rect.size + shut_foot.size).grow(0.01))
	if not is_same(before.stakes, after.stakes):
		var staked_foot: Rect2 = before.staked_foot
		for rect: Rect2 in before.stakes:
			if not after.stakes.has(rect):
				regions.append(Rect2(rect.position - staked_foot.end, rect.size + staked_foot.size).grow(0.01))
	var at: Vector3 = before.failed_search
	if at.is_finite() and at != after.failed_search:
		regions.append(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(before.failed_reach))

# Arena retains dead boxes. Both removal and reshape increment shape_changes.
func obstacle_key(arena: Arena) -> int:
	return hash([arena.boxes.size(), arena.shape_changes])

func _capture_works(tr: TrenchNet, nests: bool, work_cells: Array) -> void:
	var stamp := hash([work_cells, tr.mines.keys(), tr.traps.keys(), tr.wire.keys(), tr.nests.keys() if nests else []])
	if stamp == _occupied_key:
		return
	_occupied_key = stamp
	_works = {}
	for cell in work_cells:
		var centre := tr.centre_of(cell)
		_works[cell] = Vector2(centre.x, centre.z)
	_dig_works = _works.duplicate()
	for occupied in [tr.mines, tr.traps, tr.wire]:
		for cell in occupied:
			var w := tr.centre_of(cell)
			_works[Vector2(cell)] = Vector2(w.x, w.z)
	if nests:
		for cell in tr.nests:
			var w := tr.centre_of(cell)
			_works[Vector3(cell.x, 0, cell.y)] = Vector2(w.x, w.z)

func _capture_lines(lines: Dictionary) -> void:
	var snapshot := {}
	for line in lines.values():
		var points = line.line
		if points.is_empty():
			continue
		var points_key := hash(points)
		var previous: Array = _lines.get(line.id, [])
		var bounds: Rect2
		if not previous.is_empty() and previous[1] == points_key:
			bounds = previous[0]
		else:
			bounds = Rect2(points[0], Vector2.ZERO)
			for point in points:
				bounds = bounds.expand(point)
		snapshot[line.id] = [bounds, points_key, hash([line.laid, line.data.get("cut")])]
	# Saved tool states still reference the previous line snapshot.
	_lines = snapshot

func stamp_radius(kind: int) -> float:
	return FrontWorks.PIT_R if kind == FrontWorks.Kind.PIT else FrontWorks.DUGOUT_SIZE.length() * 0.5

func capture(c: CommandLayer, tool := -1, background := false) -> void:
	var _timing = c._bf_placement._measure(&"snapshot")
	var shared := background or tool == -1
	var g = c.game
	var net = g.supply
	var tr: TrenchNet = g.trench
	_team = c.team
	var plane := CommandLayer.DEFEND_LINE.plane(g, _team)
	if plane.is_empty():
		defense = null
	elif defense == null or defense.plane != plane:
		defense = Defense.new(plane)
	stake_free = net.stake_free()
	at_cap = net.at_base_cap(_team)
	_main = HescoFob.main_now() or net.hq_due_now(_team)
	if shared or tool == Tool.FOB:
		_fob_shut_foot = net.base_ground(Vector3.ZERO, _team)
		var h := Fob.foot_half(_main)
		_fob_point_foot = Rect2(-Vector2.ONE * h, Vector2.ONE * h * 2.0)
		if OldStones.on:
			stone_foot = _fob_shut_foot.merge(_fob_point_foot).grow(OldStones.ROOM)
	if Facility.shed_ground_on and Facility.STAKED_GROUND.on and (shared or (tool >= 0 and tool != Tool.DOCKS and CommandLayer.TOOL_FACILITY[tool] >= 0)):
		_capture_stakes(tr)
	if shut_regions != CapturePoints.SHUT_GROUND._rects:
		shut_regions = CapturePoints.SHUT_GROUND._rects.duplicate()
	# Ignore unrelated work orders such as mines. Track dug geometry itself.
	_force = net.ally_force(_team)
	_gates = net.gates.hash()
	var context := [_team, tr.cells.keys(), tr.carves, tr.holes, _force, _gates]
	for stroke in tr.strokes.values():
		context.append_array([stroke.id, stroke.dug])
	var fallen := []
	var hills := (shared or tool == Tool.FOB) and Terraces.on and SupplyNet.rock_rule_on and Terraces.cur != null and not Terraces.cur.terraces.is_empty()
	if hills:
		_road_blocks = {}
	for building in g.arena.buildings:
		if building.fallen:
			fallen.append(building.rect)
			if hills:
				_road_blocks[building.rect.grow(SupplyNet.HOUSE_CLEAR)] = true
	_fallen = hash(fallen)
	context.append(_fallen)
	for f in net.fobs:
		if is_instance_valid(f):
			context.append_array([f.get_instance_id(), f.team, f.built, f.hp > 0, f.global_transform, f.force])
			if hills:
				_road_blocks[f.road_rect().grow(SupplyNet.GRADE_W * 0.5)] = true
	if g.arena.plan != null:
		context.append(g.arena.plan.roads.hash())
	if g.arena.way != null:
		context.append(g.arena.way.segs.hash())
	# Replanning the same cells in a different order must not invalidate the pit atlas.
	var work_cells := tr.works.keys()
	work_cells.sort()
	if tool in QUICK or tool == Tool.TANKPIT or shared:
		_brush = c._brush_kind if tool == Tool.TRENCH else -1
		var nests := shared or tool == Tool.HMG
		if nests:
			_nest_key = hash([_team, MgNest.lip_on, tr.parapets, tr._parapet_works.keys()])
		_capture_works(tr, nests, work_cells)
		_capture_lines(tr.lines)
	# Fallen monument slabs can appear or shatter without a box event.
	lying_stones = {}
	if not StoneMonuments.dig_under and is_instance_valid(g.arena.terraces):
		var ruins := g.arena.terraces.ruins as StoneMonuments
		if ruins != null:
			for stone in ruins.lying:
				if not stone.dead and stone.box == -1:
					lying_stones[stone.rect] = lying_stones.get(stone.rect, 0) + 1
	if shared or tool == Tool.DOCKS:
		var bridges := []
		for bridge in g.arena.bridges:
			bridges.append(is_instance_valid(bridge))
		_facility_gate[Tool.DOCKS] = hash(bridges)
	if shared or tool in [Tool.HELIPAD, Tool.SILO]:
		var tech: bool = net.tech_open(_team)
		_facility_gate[Tool.HELIPAD] = tech
		_facility_gate[Tool.SILO] = tech and NukeStrike.offered()
	_spacing = maxf(net.own_spacing(), maxf(net.min_spacing(), net.enemy_spacing()))
	var pit := TankPit.footprint(Vector3.ZERO, 0.0, TankPit.dims_for(_team, g))
	# The outer dig samples lie inside the footprint. Allow half a cell
	# for snapping plus the largest can_place radius (rock clearance).
	_reach = maxf(pit.position.length(), pit.end.length()) + TrenchNet.CELL * 1.25
	# Unfinished pits already block placement before any terrain or box changes.
	if shared or tool == Tool.TANKPIT:
		pit_regions = {}
		for existing: TankPit in g.pits:
			if is_instance_valid(existing):
				pit_regions[existing.carve.grow(_reach + 2.0)] = true
	var world := hash(context)
	var previous_trench_shape := trench_shape_key
	if world != _world:
		_capture_terrain(g)
		# Re-registering an identical road does not change clearance.
		var geometry := hash([_bases, _dug, tr.runs._f.keys() if tr.runs != null else []])
		_geometry = hash([_terrain, geometry])
		_fob_geometry = hash([_fob_terrain, geometry])
		_world = world
	_reclaim_strips(tr.runs, tr.rebuild_count, previous_trench_shape != trench_shape_key)
	var obstacles := obstacle_key(g.arena)
	if obstacles != _obstacles:
		_capture_boxes(g.arena)
		_obstacles = obstacles
	_facilities = {}
	for f: Facility in net.facilities:
		if is_instance_valid(f):
			var rect: Rect2 = f.footprint_rect()
			_facilities[f.get_instance_id()] = [rect, f.kind, f.global_transform]
			if hills:
				_road_blocks[rect.grow(SupplyNet.BASE_CLEAR)] = true
	_posts = {}
	_ruins = {}
	for f in net.posts:
		if is_instance_valid(f):
			var ruin: bool = f.outpost != null and f.outpost.ruin
			var id: int = f.get_instance_id()
			var post := [f.global_transform, f.team, f.built, f.hp > 0, ruin]
			_posts[id] = post
			if ruin:
				_ruins[id] = post
	if shared or tool == Tool.OUTPOST:
		_collect_links(c)
	# An unrelated foreground capture can precede the next pit scheduling turn.
	# Work cells and fallen slabs can change without an arena box event.
	var dig_stamp := hash([_geometry, _obstacles, work_cells, lying_stones, _posts])
	if dig_stamp != _dig_stamp:
		_dig_stamp = dig_stamp
		dig_cells.clear()

func picked_id(c: CommandLayer) -> int:
	if c._op_place == null:
		return 0
	var picked = c._op_place.picked()
	return picked.get_instance_id() if picked != null else 0

func _collect_links(c: CommandLayer) -> void:
	var g = c.game
	var net = g.supply
	var ui = c._op_place if g.command != null else null
	selected = picked_id(c) if ui != null else 0
	_failed_search = Vector3.INF
	if ui != null:
		var search = ui.search
		if search != null and search.done and not search.ok:
			var at: Vector3 = search.at
			if ui._is_for(at, ui.facing_at(at), ui.base_for(at)):
				_failed_search = at
	links = {}
	var force := _force
	for group in [net.fobs, net.posts]:
		for f in group:
			if not OutpostLink.feeds(f) or f.team != _team or not net.counts_for(f.force, force):
				continue
			if OutpostLink.posts_of(g, f) >= OutpostLink.room(f):
				continue
			var p: Vector3 = f.global_position
			links[f.get_instance_id()] = Vector4(p.x, p.z, OutpostLink.nearest_m(f), OutpostLink.reach(f))

func reachable(at: Vector3) -> bool:
	if selected != 0:
		return _within_link(at, links[selected])
	for id in links:
		if _within_link(at, links[id]):
			return true
	return false

func _within_link(at: Vector3, ring: Vector4) -> bool:
	var d := Vector2(ring.x - at.x, ring.y - at.z).length()
	return d >= ring.z and d <= ring.w

# Keep the tool in x. Negative team indices reserve one manual Outpost slot per team.
func slot_for(tool: int, team: int) -> Vector2i:
	return Vector2i(tool, -team - 1 if tool == Tool.OUTPOST and selected != 0 else team)

func shut_feet(tool: int) -> Array[Rect2]:
	if tool == Tool.FOB:
		var feet: Array[Rect2] = [_fob_shut_foot]
		# CapturePoints.ground_error checks a separate square before base_ground.
		if not CapturePoints.laying_own and not _fob_shut_foot.encloses(_fob_point_foot):
			feet.append(_fob_point_foot)
		return feet
	if tool in [Tool.OUTPOST, Tool.BUNKER_FORT]:
		if SupplyNet.shut_posts:
			var r := OUTPOST_FOOT_RADIUS if tool == Tool.OUTPOST else FobBunker.REACH + 0.4
			return [Rect2(-r, -r, r * 2.0, r * 2.0)]
	elif tool != Tool.DOCKS and CommandLayer.TOOL_FACILITY[tool] >= 0:
		return [Facility.shed_ground(Vector3.ZERO, CommandLayer.TOOL_FACILITY[tool])]
	return []

func key(tool: int) -> int:
	var outpost := tool == Tool.OUTPOST
	var context := [_force]
	if defense != null:
		context.append(defense.plane)
	if outpost:
		# A different upstream or ruin can change which native placement rule applies.
		context.append_array([_gates, selected, _ruins])
	if tool in [Tool.HELIPAD, Tool.SILO, Tool.DOCKS]:
		context.append(_facility_gate[tool])
	if tool == Tool.FOB:
		context.append_array([stake_free, at_cap, _main, _spacing])
	elif tool in QUICK:
		context.append(_nest_key if tool == Tool.HMG else _brush)
	_pending = [hash(context), _facilities, links if outpost else {}, _posts]
	var lying := lying_stones if tool in [Tool.OUTPOST, Tool.TANKPIT, Tool.TRENCH, Tool.WIRE, Tool.TANKTRAP, Tool.HMG] else {}
	var pits := pit_regions if tool == Tool.TANKPIT else {}
	var works := _dig_works if tool == Tool.TANKPIT else (_works if tool in QUICK else {})
	var lines := _lines if tool in QUICK else {}
	var obstacles := hash([_road_blocks, _stone_revision]) if tool == Tool.FOB else _obstacles
	var geometry := _fob_geometry if tool == Tool.FOB else _geometry
	var shut_bounds := shut_feet(tool)
	var shut: Array[Rect2] = []
	if not shut_bounds.is_empty():
		shut = shut_regions
	var facility_kind: int = CommandLayer.TOOL_FACILITY[tool]
	var checks_stakes := tool != Tool.DOCKS and facility_kind >= 0 and Facility.shed_ground_on and Facility.STAKED_GROUND.on
	var stakes := staked_regions if checks_stakes else {}
	var stamp := hash([_pending, _world if outpost else geometry, obstacles, pits, works, lines, lying])
	if not shut.is_empty() or not stakes.is_empty():
		stamp = hash([stamp, shut, stakes])
	var reach := _reach
	var snap_margin := Outpost.RUIN_SNAP if outpost and not _ruins.is_empty() else 0.0
	if outpost:
		stamp = hash([stamp, _failed_search])
		reach = OUTPOST_CLEARANCE + snap_margin
	elif tool == Tool.BUNKER_FORT:
		reach = FobBunker.REACH + 0.4 + maxf(TrenchNet.CELL, SupplyNet.ROAD_CLEAR)
	elif tool == Tool.FOB:
		reach = maxf(Fob.foot_half(_main) * sqrt(2.0) + SupplyNet.ROAD_CLEAR, Fob.door_off(_main) + SupplyNet.BASE_CLEAR)
	elif tool == Tool.TRENCH and not TrenchBrush.is_line(_brush):
		reach = maxf(reach, stamp_radius(_brush) + maxf(0.15, TrenchBrush.EARTH + TrenchRuns.RES))
	elif CommandLayer.TOOL_FACILITY[tool] >= 0:
		var pad: float = Facility.PAD[CommandLayer.TOOL_FACILITY[tool]]
		reach = maxf(pad + SupplyNet.ROAD_CLEAR, Facility.exit_lane(Vector3.ZERO).end.length() + 3.0)
	var spacing := maxf(_spacing, reach * 2) if tool == Tool.FOB else reach * 2
	if outpost:
		spacing = OutpostLink.ENEMY_M + Outpost.RUIN_SNAP
	elif CommandLayer.TOOL_FACILITY[tool] >= 0:
		spacing = maxf(spacing, Facility.NEAR_BASE + 1.0)
	# SupplyNet tests dug runs against the FOB footprint, not the entrance lane.
	# Keep the same sampling margin as the worker's trench regions.
	var dug_reach := Fob.foot_half(_main) + SupplyNet.RUN_STEP if tool == Tool.FOB else reach
	if outpost:
		dug_reach = reach + SupplyNet.RUN_STEP
	var box_reach := reach
	if tool != Tool.DOCKS and CommandLayer.TOOL_FACILITY[tool] >= 0 and OldStones.on and Facility.shed_ground_on:
		var kind: int = CommandLayer.TOOL_FACILITY[tool]
		var half: float = Facility.PAD[kind] * 0.5
		var stand := Facility.shed_ground(Vector3.ZERO, kind).merge(Rect2(-half, -half, half * 2.0, half * 2.0))
		box_reach = maxf(reach, stand.position.abs().max(stand.end.abs()).length() + OldStones.ROOM)
	var stake_half := float(Facility.PAD[facility_kind]) * 0.5 + 1.0 if checks_stakes else 0.0
	_pending.append({
		"dug_reach": dug_reach,
		"failed_search": _failed_search if outpost else Vector3.INF,
		"failed_reach": SEARCH_RADIUS + snap_margin,
		"road_blocks": _road_blocks if tool == Tool.FOB else {},
		"terrain": _fob_terrain if tool == Tool.FOB else _terrain, "dug": _dug, "bases": _bases, "boxes": {}, "pit_boxes": {},
		"stone_foot": stone_foot if tool == Tool.FOB else Rect2(),
		"shut": shut, "shut_feet": shut_bounds, "box_reach": box_reach,
		"stakes": stakes, "staked_foot": Rect2(-stake_half, -stake_half, stake_half * 2.0, stake_half * 2.0),
		"spacing": spacing, "reach": reach, "pits": pits, "lying": lying, "works": works, "lines": lines,
	})
	return stamp

# Both old and new footprints matter, including moves while a tool is inactive.
func changes(slot: Vector2i) -> Array[Rect2]:
	only_new_spans = false
	var old: Array = states.get(slot, [])
	states[slot] = _pending
	var regions: Array[Rect2] = []
	var hills := {}
	if old.size() != _pending.size() or old[0] != _pending[0]:
		return regions
	var snap_margin := Outpost.RUIN_SNAP if not _ruins.is_empty() else 0.0
	for pair in [[old, _pending], [_pending, old]]:
		if _pending.size() > 4:
			_local_changes(pair[0][4], pair[1][4], regions)
			if slot.x == Tool.FOB:
				_changed_tops(pair[0][4].road_blocks, pair[1][4].road_blocks, hills)
		for id in pair[0][1]:
			var item: Array = pair[0][1][id]
			if item != pair[1][1].get(id):
				regions.append(_affected(item, slot.x))
		for id in pair[0][2]:
			var ring: Vector4 = pair[0][2][id]
			if ring != pair[1][2].get(id):
				_link_change_regions(ring, snap_margin, regions)
		# A new post also changes spacing around itself even when it cannot feed.
		for id in pair[0][3]:
			var post: Array = pair[0][3][id]
			if post != pair[1][3].get(id):
				var pos: Vector3 = post[0].origin
				regions.append(Rect2(Vector2(pos.x, pos.z), Vector2.ZERO).grow(OutpostLink.ENEMY_M + Outpost.RUIN_SNAP))
	for bounds in hills:
		regions.append(bounds)
	if slot.x == Tool.FOB and not regions.is_empty() and _run_check:
		# Before compaction, each added or removed span contributes one region.
		# Net growth equals the total only if nothing was removed or changed elsewhere.
		var growth: int = _pending[4].dug.size() - old[4].dug.size()
		only_new_spans = growth == regions.size() and old[4].road_blocks == _pending[4].road_blocks and old[4].shut == _pending[4].shut
	if slot.x in [Tool.OUTPOST, Tool.FOB] and regions.size() > 1:
		# Adjacent trench cells often cover almost the same search window.
		var compact: Array[Rect2] = []
		for rect in regions:
			if not compact.is_empty() and compact[-1].intersects(rect):
				var combined := compact[-1].merge(rect)
				if combined.get_area() <= compact[-1].get_area() + rect.get_area():
					compact[-1] = combined
					continue
			compact.append(rect)
		return compact
	return regions

func _link_change_regions(ring: Vector4, snap_margin: float, regions: Array[Rect2]) -> void:
	const STRIP_M := 8.0
	var radius := ring.w + snap_margin
	var y := -radius
	while y < radius:
		var end := minf(y + STRIP_M, radius)
		var near_y := clampf(0.0, y, end)
		var half_width := sqrt(maxf(0.0, radius * radius - near_y * near_y))
		regions.append(Rect2(ring.x - half_width, ring.y + y, 2.0 * half_width, end - y))
		y = end

# A closed ramp can cut off the far end of its terrace. Match the flood
# window from RiverRoads._flood_top, including its outer grid cells.
func _changed_tops(before: Dictionary, after: Dictionary, hills: Dictionary) -> void:
	const PAD := RiverRoads.LANE_OUT + 6.0 + RiverRoads.CELL
	for obstacle: Rect2 in before:
		if not after.has(obstacle):
			for top in Terraces.cur.terraces:
				if top.bounds.grow(PAD).intersects(obstacle, true):
					hills[top.bounds] = true

# Only completed geometry crosses passes. An edit at one wall can affect
# the answer for every sampled point inside the same building.
func invalidate_houses(team: int, changes: Array[Rect2]) -> void:
	if changes.is_empty() or not house_plans.has(team):
		house_plans[team] = {}
		return
	var plans: Dictionary = house_plans[team]
	var count := changes.size()
	for site in plans.keys():
		var area: Rect2 = site.rect.grow(FobHouse.EXIT_OUT + FobHouse.EXIT_W)
		for i in count:
			if area.intersects(changes[i]):
				plans.erase(site)
				changes.append(site.rect)
				break

func _affected(item: Array, tool: int) -> Rect2:
	var rect: Rect2 = item[0]
	# Lane checks can use the turned footprint. Other queries still use the native rect.
	var axis: Vector3 = item[2].basis.z
	var rotated := Transform2D(Vector2(axis.z, -axis.x), Vector2(axis.x, axis.z), rect.get_center())
	rect = rect.merge(rotated * Rect2(-rect.size * 0.5, rect.size))
	var lane := Facility.exit_lane(Vector3.ZERO).end.length()
	var reach := lane
	if tool == Tool.BUNKER_FORT:
		reach = FobBunker.REACH + 1.4
	elif CommandLayer.TOOL_FACILITY[tool] >= 0:
		var pad: float = Facility.PAD[CommandLayer.TOOL_FACILITY[tool]] * 0.5
		reach = maxf(pad + 3.0, pad * sqrt(2.0))
		if tool == Tool.FACTORY:
			reach = lane
	elif tool == Tool.FOB:
		reach = maxf(Fob.foot_half(_main) + 1.0, Fob.door_off(_main) + SupplyNet.BASE_CLEAR)
	elif tool == Tool.OUTPOST:
		reach = OUTPOST_CLEARANCE + Outpost.RUIN_SNAP
	var area := rect.grow(reach)
	if item[1] == Facility.Kind.FACTORY:
		var at: Vector3 = item[2].origin
		var half_pad: float = Facility.PAD[Facility.Kind.FACTORY] * 0.5
		var extra := half_pad * sqrt(2.0) if tool == Tool.FACTORY else reach
		area = area.merge(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(lane + extra))
	return area

# Share exact answers across tools without retaining old display pixels.
func save(slot: Vector2i, stamp: int, asked: PackedByteArray, copy_answers := true) -> void:
	# Keep the nest disc across selections so a gun change only rechecks its neighbourhood.
	if slot.x in QUICK and slot.x != Tool.HMG:
		states.erase(slot)
	elif slot.x >= 0:
		answers[slot] = [stamp, asked.duplicate() if copy_answers else asked]
