extends TankPit

# Only free rotation needs a custom oblique placement and commit.
const ANGLE := """
func _bf_oblique_pit(yaw: float) -> bool:
	return is_finite(yaw) and not is_zero_approx(sin(yaw)) and not is_zero_approx(cos(yaw))
"""

const COMMAND := ANGLE + """
func _commit_area() -> void:
	var yaw := _pit_yaw() if _bf_local_pit() else INF
	if not _bf_oblique_pit(yaw):
		super._commit_area()
		return
	_bf_placement._pit.commit(self, yaw, _bf_placement._pit, _bf_placement._collision.solid_boxes)
"""

static func commit(command: CommandLayer, yaw: float, script: GDScript, slices: Callable) -> void:
	var at := command._area_at()
	command._pit_press = Vector3.INF
	command._pit_face = Vector3.ZERO
	if at.is_finite() and not command._erasing:
		var why := check_site(command, at, yaw, slices)
		if why.is_empty():
			var before := command.budget()
			var pit: TankPit = script.new().place(command.game, command.team, at, yaw, slices)
			command.charge(int(RtsSettings.cost(command.tool)))
			pit.set_meta("paid", float(before - command.budget()))
			command._last_click = {"node": weakref(pit), "t": Time.get_ticks_msec()}
			command.build_mode = false
			command._dragging = false
			PlayLog.note("SITED", "%s at %.0f,%.0f  %d supply" % [CommandLayer.TOOL_NAME[command.tool], at.x, at.z, before - command.budget()])
		else:
			PlayLog.note("REFUSED", "%s at %.0f,%.0f  %s" % [CommandLayer.TOOL_NAME[command.tool], at.x, at.z, why])
	command._refresh_ghost()

# Only local oblique placements enter here. Keep TankPit.setup, _stake and construction.
static func check_site(c: CommandLayer, at: Vector3, yaw: float, slices: Callable) -> String:
	var g = c.game
	if g == null or g.arena == null or g.trench == null:
		return "NO GROUND"
	if CommandLayer.DEFEND_LINE.closed(g, at, c.team):
		return CommandLayer.DEFEND_LINE.WORD
	var half: float = g.arena.half - 6.0
	if absf(at.x) > half or absf(at.z) > half:
		return "OFF MAP"
	var d := TankPit.dims_for(c.team, g)
	var turn := Basis(Vector3.UP, yaw)
	var mid: Vector3 = at - turn.z * (d.ramp_len * 0.5)
	var extent := Vector2(BAY_WIDE, d.bay_len + d.ramp_len) * 0.5
	var margin := extent + Vector2.ONE
	var radius := maxf(margin.x, margin.y)
	var why := CapturePoints.ground_error(g, mid, radius)
	if not why.is_empty():
		return why

	# Arena accepts Rect2 only. Grow the footprint before slicing, not each strip.
	var ground := extent + Vector2.ONE * (0.25 if TankPit.easy_place else 1.0)
	var strips: Array[AABB] = slices.call(mid, turn, Vector3(ground.x, 0, ground.y) * 2.0, 0.25)
	if not _ground_free(g.arena, strips):
		return "NO ROOM"

	var centre := Vector2(mid.x, mid.z)
	var pose := Transform2D(-yaw, centre)
	var way = g.arena.get("way")
	if way != null and way.live():
		if TankPit.easy_place:
			var hw := minf(extent.x, extent.y) + 0.6
			var end := extent - Vector2.ONE * hw
			var count := maxi(1, ceili(end.length() * 2.0 / 3.0))
			for i in count + 1:
				if way.covers(pose * (-end).lerp(end, float(i) / count), hw):
					return "ON THE ROAD"
		elif way.covers(Vector2(at.x, at.z), radius):
			return "ON THE ROAD"

	var trench: TrenchNet = g.trench
	if trench.on_carve(at):
		return "TOO NEAR ANOTHER PIT"
	for pit: TankPit in g.pits:
		if not is_instance_valid(pit):
			continue
		var other := pit.global_position - pit.global_basis.z * pit.ramp_len * 0.5
		var other_pose := Transform2D(-pit.global_rotation.y, Vector2(other.x, other.z))
		var other_extent := Vector2(BAY_WIDE, pit.bay_len + pit.ramp_len) * 0.5
		other_extent += Vector2.ONE * (0.5 if TankPit.easy_place else 2.0)
		if _overlap(pose, margin, other_pose, other_extent):
			return "TOO NEAR ANOTHER PIT"

	var live := margin - Vector2.ONE * 0.5
	var bounds := pose * Rect2(-live, live * 2.0)
	for id in g.arena._near_boxes(mid, live.length(), g.arena.boxes.size()):
		var box: Dictionary = g.arena.boxes[id]
		if box.dead:
			continue
		var pos := Vector2(box.center.x, box.center.z)
		var size := Vector2(box.size.x, box.size.z)
		if bounds.intersects(Rect2(pos - size * 0.5, size)) and _overlap(pose, live, Transform2D(0.0, pos), size * 0.5):
			return "SOMETHING IN THE WAY"

	if not TankPit.old and trench.runs != null:
		var x := -margin.x
		while x <= margin.x:
			var z := -margin.y
			while z <= margin.y:
				var p := pose * Vector2(x, z)
				if trench.runs.sdf(p.x, p.y) < 0.4:
					return "ON A TRENCH"
				z += 1.2
			x += 1.2
	var blocked := 0
	for cell in TankPit._site_plan(trench, at, yaw, d):
		if not trench.can_place(cell):
			blocked += 1
			if blocked > 1:
				return "CANNOT BE DUG HERE"
	if float(c.budget()) < RtsSettings.cost(c.tool):
		return "NOT ENOUGH SUPPLY"
	return ""

# Keep an existing road batch open, including when a strip fails.
static func _ground_free(arena: Arena, strips: Array[AABB]) -> bool:
	var plan := arena.plan
	var start_batch := plan != null and not plan._batch_on
	if start_batch:
		plan.batch_begin()
	var clear := _strips_clear(arena, strips)
	if start_batch:
		plan.batch_end()
	return clear

# Mirror Arena.ground_free with zero padding. Only nearby reservations need strip tests.
static func _strips_clear(arena: Arena, strips: Array[AABB]) -> bool:
	var rects: Array[Rect2] = []
	var bounds := Rect2()
	var limit := arena.half - 3.0
	for strip in strips:
		var r := Rect2(strip.position.x, strip.position.z, strip.size.x, strip.size.z)
		if absf(r.position.x) > limit or absf(r.end.x) > limit or absf(r.position.y) > limit or absf(r.end.y) > limit:
			return false
		if Terraces.on and Terraces.rect_on_rock(r, 0.5):
			return false
		if OasisPool.in_way(r, 0.3):
			return false
		if arena.water != null and not arena.water.rect_dry(r, Arena.WATER_MARGIN):
			return false
		if arena.plan != null and not arena.plan.rect_clear_of_roads(r, 0):
			return false
		for spawn in arena.spawns:
			if r.grow(Arena.SPAWN_CLEAR).has_point(Vector2(spawn.x, spawn.z)):
				return false
		bounds = r if rects.is_empty() else bounds.merge(r)
		rects.append(r)

	for other: Rect2 in arena._no_build:
		if not bounds.intersects(other):
			continue
		for r in rects:
			if not r.intersects(other):
				continue
			if arena._is_park(other) and other.grow(-0.8).encloses(r):
				continue
			return false
	return true

# Separating axes of both rectangles. As with Rect2.intersects, touching is allowed.
static func _overlap(a: Transform2D, ha: Vector2, b: Transform2D, hb: Vector2) -> bool:
	var delta := b.origin - a.origin
	for axis: Vector2 in [a.x, a.y, b.x, b.y]:
		var ra := absf(axis.dot(a.x)) * ha.x + absf(axis.dot(a.y)) * ha.y
		var rb := absf(axis.dot(b.x)) * hb.x + absf(axis.dot(b.y)) * hb.y
		if absf(axis.dot(delta)) >= ra + rb:
			return false
	return true

# Game.build_tank_pit snaps and rechecks the cardinal footprint. Enter native setup
# directly after the command layer's final check, preserving the normal event boundary.
func place(g: Node, who: int, at: Vector3, yaw: float, slices: Callable) -> TankPit:
	var kind := TankPit.mbt_for(who, g)
	_bf_yaw = yaw
	_bf_slice = slices
	if NetWorks.outer(g):
		return NetWorks.root(g, _place.bind(g, who, at, kind), [NetWorks.Ev.PIT, at, who, yaw, kind])
	return _place(g, who, at, kind)

func _place(g: Node, who: int, at: Vector3, kind: int) -> TankPit:
	name = "TankPit"
	set_meta("bp_rotation", _bf_cuts)
	g.add_child(self)
	setup(g, who, at, _bf_yaw, kind)
	g.pits.append(self)
	g._pit_reach_dirty = true
	return self

var _bf_yaw: float
var _bf_slice: Callable
var _bf_cuts: Array[Rect2] = []

func _build_site() -> void:
	rotation.y = _bf_yaw
	var mid := to_global(Vector3(0, 0, -ramp_len * 0.5))
	var span := global_basis.x.abs() * BAY_WIDE + global_basis.z.abs() * (bay_len + ramp_len)
	var size := Vector2(span.x, span.z)
	carve = Rect2(Vector2(mid.x, mid.z) - size * 0.5, size)
	super._build_site()

func _bf_opening(start: float, end: float) -> Array[Rect2]:
	const STEP := 0.12
	var cuts: Array[Rect2] = []
	var inset := (global_basis.inverse() * Vector3.RIGHT).abs() * (2.0 * STEP)
	var inner := Vector3(BAY_WIDE, 0, end - start) - inset
	if inner.z <= 0.0:
		return cuts
	var mid := to_global(Vector3(0, 0, (start + end) * 0.5))
	for strip: AABB in _bf_slice.call(mid, global_basis, inner, STEP):
		cuts.append(Rect2(strip.position.x, strip.position.z, strip.size.x, strip.size.z))
	return cuts

func carve_pieces() -> Array:
	var block := hull_block()
	if block.is_empty():
		return _bf_cuts
	var front := -bay_len * 0.5 - ramp_len
	var back := bay_len * 0.5
	var z := to_local(block.at).z
	var half: float = block.size.z * 0.5
	var pieces := _bf_opening(front, minf(z - half, back))
	pieces.append_array(_bf_opening(maxf(front, z + half), back))
	return pieces

func _build_pit() -> void:
	_bf_cuts.assign(_bf_opening(-bay_len * 0.5 - ramp_len, bay_len * 0.5))
	game.trench.carves.erase(carve)
	game.trench.carves.append_array(_bf_cuts)
	super._build_pit()

func _register_boxes() -> void:
	var mat := _mat(COL_CUT)
	for spec: Dictionary in wall_boxes(dims()):
		_boxes.append_array(game.map._bf_solid(game.arena, to_global(spec.at), global_basis,
				spec.size, 0.3, {"dress": false, "fixed": true, "slots": false, "sight": false}, mat))

func release() -> void:
	for cut in _bf_cuts:
		game.trench.carves.erase(cut)
	_bf_cuts.clear()
	super.release()
