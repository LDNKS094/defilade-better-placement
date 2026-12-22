extends RefCounted

# One instance per BuildMask. Only expensive tools retain answers while inactive.
const Tool = CommandLayer.Tool
const BASE := [Tool.FACTORY, Tool.BARRACKS, Tool.MEDIC_TENT]
const FOLLOW := [Tool.OUTPOST, Tool.FOB, Tool.TANKPIT]
const QUICK := [Tool.MINE, Tool.CWALL, Tool.HMG, Tool.WIRE, Tool.TANKTRAP]

var states := {}
var warmed := {}
var links := {}
var selected := 0
var _pending: Array
var _world: int
var _facilities := {}
var _posts := {}
var _obstacles: int
var _stake_free: bool
var _cap: bool
var _main: bool
var _team: int

func capture(c: CommandLayer, tool := -1) -> void:
	var g = c.game
	var net = g.supply
	var tr: TrenchNet = g.trench
	_team = c.team
	_stake_free = net.stake_free()
	_cap = net.at_base_cap(_team)
	_main = HescoFob.main_now() or net.hq_due_now(_team)
	# Ignore unrelated work orders such as mines. Track dug geometry itself.
	var context := [_team, tr.cells.keys(), tr.carves, tr.holes, net.ally_force(_team)]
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
	_world = hash(context)
	_obstacles = g.arena.boxes.size()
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

func outpost_clear(c: CommandLayer, at: Vector3) -> bool:
	var ui = c.op_place()
	var p: Vector3 = ui.snap(at)
	# Explicit links and ruins have their own native eligibility rules.
	if ui.picked() == null and Outpost.ruin_at(c.game, at, c.team) == null:
		if not _reachable(p) or OutpostLink.pit_blocked(c.game, p):
			return false
	return ui.why(p) in ["", "NOT ENOUGH SUPPLY"]

func _reachable(at: Vector3) -> bool:
	for id in links:
		var ring: Vector4 = links[id]
		var d := Vector2(ring.x - at.x, ring.y - at.z).length()
		if d >= ring.z and d <= ring.w:
			return true
	return false

func key(tool: int) -> int:
	var context := [_world]
	var upstream := {}
	if tool in FOLLOW:
		context.append(_obstacles)
	if tool != Tool.OUTPOST:
		context.append(_posts)
	if tool == Tool.FOB:
		context.append_array([_stake_free, _cap, _main])
	if tool == Tool.OUTPOST:
		context.append(selected)
		upstream = links
	_pending = [hash(context), _facilities, upstream, _posts if tool == Tool.OUTPOST else {}]
	return hash(_pending)

# Both old and new footprints matter, including moves while a tool is inactive.
func changes(slot: Vector2i) -> Array[Rect2]:
	var old: Array = states.get(slot, [])
	states[slot] = _pending
	var regions: Array[Rect2] = []
	if old.is_empty() or old[0] != _pending[0]:
		return regions
	for pair in [[old, _pending], [_pending, old]]:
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

func next_tool(c: CommandLayer, centre: Vector2, men: PackedVector2Array) -> int:
	capture(c)
	for tool in BASE + FOLLOW:
		if not c.tool_available(tool):
			continue
		if tool == Tool.OUTPOST and (links.is_empty() or selected != 0):
			continue
		if tool == Tool.FOB and _cap:
			continue
		var slot := Vector2i(tool, c.team)
		if warmed.get(slot) != signature(tool, key(tool), centre, men):
			return tool
	return -1

func signature(tool: int, stamp: int, centre: Vector2, men: PackedVector2Array) -> int:
	if tool == Tool.FOB and not _stake_free:
		return hash([stamp, men])
	if tool in [Tool.FOB, Tool.TANKPIT]:
		return hash([stamp, centre])
	return stamp

func warm_regions(tool: int, centre: Vector2, radius: float) -> Array[Vector3]:
	var regions: Array[Vector3] = []
	if tool == Tool.OUTPOST:
		for ring: Vector4 in links.values():
			regions.append(Vector3(ring.x, ring.y, ring.w))
		regions.sort_custom(func(a, b):
			return centre.distance_squared_to(Vector2(a.x, a.y)) < centre.distance_squared_to(Vector2(b.x, b.y)))
	elif tool == Tool.TANKPIT or (tool == Tool.FOB and _stake_free):
		regions.append(Vector3(centre.x, centre.y, radius))
	return regions
