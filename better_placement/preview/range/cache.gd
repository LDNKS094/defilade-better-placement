extends RefCounted

# One instance per BuildMask. Only expensive tools retain answers while inactive.
const Tool = CommandLayer.Tool
const BASE := [Tool.FACTORY, Tool.BARRACKS, Tool.MEDIC_TENT]
const FOLLOW := [Tool.OUTPOST, Tool.FOB, Tool.TANKPIT]
const QUICK := [Tool.MINE, Tool.CWALL, Tool.HMG, Tool.WIRE, Tool.TANKTRAP]

var states := {}
var answers := {}
var links := {}
var selected := 0
var _pending: Array
var _world: int
var _facilities := {}
var _posts := {}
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
var trench_bounds: Array[Rect2] = []
var pit_regions := {}
var _bases := {}
var _box_rects: Array[Rect2] = []
var _shape_changes := -1
var _force: int

func _capture_terrain(g) -> void:
	var tr: TrenchNet = g.trench
	_terrain = {}
	_bases = {}
	for rect in tr.carves + tr.holes:
		_terrain[rect] = true
	for cell in tr.cells:
		var p := tr.centre_of(cell)
		_terrain[Rect2(Vector2(p.x, p.z), Vector2.ZERO).grow(TrenchNet.CELL)] = true
	for stroke in tr.strokes.values():
		if stroke.line.is_empty():
			continue
		var bounds := Rect2(stroke.line[0], Vector2.ZERO)
		for point in stroke.line:
			bounds = bounds.expand(point)
		_terrain[bounds.grow(TrenchNet.CELL)] = hash([stroke.id, stroke.dug])
	trench_bounds.assign(_terrain.keys())
	if tr.runs != null:
		for key in tr.runs._f:
			var corner := Vector2(key) * TrenchRuns.TILE - Vector2.ONE * tr.runs.half
			trench_bounds.append(Rect2(corner, Vector2.ONE * TrenchRuns.TILE))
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
	if _team < g.supply.gates.size() and g.supply._has_base(_team):
		var gate: Vector3 = g.supply.gates[_team]
		if gate.is_finite():
			_bases[0] = [Vector2(gate.x, gate.z)]
	for f in g.supply.fobs:
		if is_instance_valid(f):
			var pos: Vector3 = f.global_position
			_bases[f.get_instance_id()] = [Vector2(pos.x, pos.z), f.team, f.built, f.hp > 0, f.global_transform, f.force]

func _capture_boxes(arena: Arena) -> void:
	var start := _box_rects.size() if arena.shape_changes == _shape_changes else 0
	_shape_changes = arena.shape_changes
	_box_rects = _box_rects.duplicate()
	_box_rects.resize(arena.boxes.size())
	for i in range(start, arena.boxes.size()):
		var box: Dictionary = arena.boxes[i]
		if box.dead:
			_box_rects[i] = Rect2()
		else:
			var size := Vector2(box.size.x, box.size.z)
			_box_rects[i] = Rect2(Vector2(box.center.x, box.center.z) - size * 0.5, size)

func _local_changes(before: Dictionary, after: Dictionary, regions: Array[Rect2]) -> void:
	var reach: float = after.reach
	for bounds: Rect2 in before.pits:
		if not after.pits.has(bounds):
			regions.append(bounds)
	if not is_same(before.terrain, after.terrain):
		for rect: Rect2 in before.terrain:
			if before.terrain[rect] != after.terrain.get(rect):
				regions.append(rect.grow(reach))
	if not is_same(before.bases, after.bases):
		for id in before.bases:
			if before.bases[id] != after.bases.get(id):
				regions.append(Rect2(before.bases[id][0], Vector2.ZERO).grow(after.spacing))
	if not is_same(before.boxes, after.boxes):
		for i in before.boxes.size():
			var rect: Rect2 = before.boxes[i]
			if rect != Rect2() and (i >= after.boxes.size() or rect != after.boxes[i]):
				regions.append(rect.grow(reach))

# Arena retains dead boxes. Both removal and reshape increment shape_changes.
func obstacle_key(arena: Arena) -> int:
	return hash([arena.boxes.size(), arena.shape_changes])

func capture(c: CommandLayer, tool := -1) -> void:
	var g = c.game
	var net = g.supply
	var tr: TrenchNet = g.trench
	_team = c.team
	stake_free = net.stake_free()
	at_cap = net.at_base_cap(_team)
	_main = HescoFob.main_now() or net.hq_due_now(_team)
	# Ignore unrelated work orders such as mines. Track dug geometry itself.
	var context := [_team, tr.cells.keys(), tr.carves, tr.holes, net.ally_force(_team), net.gates.hash()]
	for stroke in tr.strokes.values():
		context.append_array([stroke.id, stroke.dug])
	for building in g.arena.buildings:
		if building.fallen:
			context.append(building.rect)
	for f in net.fobs:
		if is_instance_valid(f):
			context.append_array([f.get_instance_id(), f.team, f.built, f.hp > 0, f.global_transform, f.force])
	if g.arena.plan != null:
		context.append(g.arena.plan.roads.hash())
	if g.arena.way != null:
		context.append(g.arena.way.segs.hash())
	_force = net.ally_force(_team)
	_spacing = maxf(net.own_spacing(), maxf(net.min_spacing(), net.enemy_spacing()))
	var pit := TankPit.footprint(Vector3.ZERO, 0.0, TankPit.dims_for(_team, g))
	_reach = maxf(pit.position.length(), pit.end.length()) + 3.0
	# Unfinished pits already block placement before any terrain or box changes.
	if tool == -1 or tool == Tool.TANKPIT:
		pit_regions = {}
		for existing: TankPit in g.pits:
			if is_instance_valid(existing):
				pit_regions[existing.carve.grow(_reach + 2.0)] = true
	var world := hash(context)
	if world != _world:
		_capture_terrain(g)
		_world = world
	var obstacles := obstacle_key(g.arena)
	if obstacles != _obstacles:
		_capture_boxes(g.arena)
		_obstacles = obstacles
	_facilities = {}
	for f: Facility in net.facilities:
		if is_instance_valid(f):
			_facilities[f.get_instance_id()] = [f.footprint_rect(), f.kind, f.global_transform]
	_posts = {}
	for f in net.posts:
		if is_instance_valid(f):
			_posts[f.get_instance_id()] = [f.global_transform, f.team, f.built, f.hp > 0,
				f.outpost != null and f.outpost.ruin]
	if tool == -1 or tool == Tool.OUTPOST:
		_collect_links(c)

func picked_id(c: CommandLayer) -> int:
	var picked = c.op_place().picked()
	return picked.get_instance_id() if picked != null else 0

func _collect_links(c: CommandLayer) -> void:
	var g = c.game
	var net = g.supply
	selected = picked_id(c)
	links = {}
	var force: int = net.ally_force(_team)
	for group in [net.fobs, net.posts]:
		for f in group:
			if not OutpostLink.feeds(f) or f.team != _team or not net.counts_for(f.force, force):
				continue
			if OutpostLink.posts_of(g, f) >= OutpostLink.room(f):
				continue
			var p: Vector3 = f.global_position
			links[f.get_instance_id()] = Vector4(p.x, p.z, OutpostLink.nearest_m(f), OutpostLink.reach(f))

func reachable(at: Vector3) -> bool:
	for id in links:
		var ring: Vector4 = links[id]
		var d := Vector2(ring.x - at.x, ring.y - at.z).length()
		if d >= ring.z and d <= ring.w:
			return true
	return false

func key(tool: int) -> int:
	var tiled := tool == Tool.TANKPIT or (tool == Tool.FOB and stake_free)
	var context := [_force] if tiled else [_world]
	var upstream := {}
	if tool in FOLLOW and not tiled:
		context.append(_obstacles)
	if tool != Tool.OUTPOST and not tiled:
		context.append(_posts)
	if tool == Tool.FOB:
		context.append_array([stake_free, at_cap, _main, _spacing])
	if tool == Tool.OUTPOST:
		context.append(selected)
		upstream = links
	_pending = [hash(context), _facilities, upstream, _posts if tool == Tool.OUTPOST else {}]
	if not tiled:
		return hash(_pending)
	var pits := pit_regions if tool == Tool.TANKPIT else {}
	var stamp := hash([_pending, _world, _obstacles, _posts, pits])
	var reach := _reach
	if tool == Tool.FOB:
		reach = maxf(Fob.foot_half(_main) * sqrt(2.0) + SupplyNet.ROAD_CLEAR, Fob.door_off(_main) + SupplyNet.BASE_CLEAR)
	var spacing := maxf(_spacing, reach * 2) if tool == Tool.FOB else reach * 2
	_pending[3] = _posts
	_pending.append({
		"terrain": _terrain, "bases": _bases, "boxes": _box_rects,
		"spacing": spacing, "reach": reach, "pits": pits,
	})
	return stamp

# Both old and new footprints matter, including moves while a tool is inactive.
func changes(slot: Vector2i) -> Array[Rect2]:
	var old: Array = states.get(slot, [])
	states[slot] = _pending
	var regions: Array[Rect2] = []
	if old.is_empty() or old[0] != _pending[0]:
		return regions
	for pair in [[old, _pending], [_pending, old]]:
		if _pending.size() > 4:
			_local_changes(pair[0][4], pair[1][4], regions)
		for id in pair[0][1]:
			var item: Array = pair[0][1][id]
			if item != pair[1][1].get(id):
				regions.append(_affected(item, slot.x))
		for id in pair[0][2]:
			var ring: Vector4 = pair[0][2][id]
			if ring != pair[1][2].get(id):
				regions.append(Rect2(Vector2(ring.x, ring.y), Vector2.ZERO).grow(ring.w + Outpost.RUIN_SNAP))
		# A new post also changes spacing around itself even when it cannot feed.
		for id in pair[0][3]:
			var post: Array = pair[0][3][id]
			if post != pair[1][3].get(id):
				var pos: Vector3 = post[0].origin
				regions.append(Rect2(Vector2(pos.x, pos.z), Vector2.ZERO).grow(OutpostLink.ENEMY_M + Outpost.RUIN_SNAP))
	return regions

func _affected(item: Array, tool: int) -> Rect2:
	var rect: Rect2 = item[0]
	# Lane checks can use the turned footprint. Other queries still use the native rect.
	var axis: Vector3 = item[2].basis.z
	var rotated := Transform2D(Vector2(axis.z, -axis.x), Vector2(axis.x, axis.z), rect.get_center())
	rect = rect.merge(rotated * Rect2(-rect.size * 0.5, rect.size))
	var lane := Facility.exit_lane(Vector3.ZERO).end.length()
	var reach := lane
	if tool in BASE:
		var pad: float = Facility.PAD[CommandLayer.TOOL_FACILITY[tool]] * 0.5
		reach = maxf(pad + 3.0, pad * sqrt(2.0))
		if tool == Tool.FACTORY:
			reach = lane
	elif tool == Tool.FOB:
		reach = maxf(Fob.foot_half(_main) + 1.0, Fob.door_off(_main) + SupplyNet.BASE_CLEAR)
	elif tool == Tool.OUTPOST:
		reach = OutpostPlan.PIT_MAX + 2.4 + Outpost.RUIN_SNAP
	var area := rect.grow(reach)
	if item[1] == Facility.Kind.FACTORY:
		var at: Vector3 = item[2].origin
		var half_pad: float = Facility.PAD[Facility.Kind.FACTORY] * 0.5
		var extra := half_pad * sqrt(2.0) if tool == Tool.FACTORY else reach
		area = area.merge(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(lane + extra))
	return area

# Coarse painted pixels are provisional. Keep only exact answers across tools.
func save(slot: Vector2i, stamp: int, asked: PackedByteArray) -> void:
	if slot.x >= 0 and slot.x not in QUICK:
		answers[slot] = [stamp, asked.duplicate()]
