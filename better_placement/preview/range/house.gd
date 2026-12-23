extends RefCounted

# One FOB warm-up pass. A house needs a usable exit and hatch, not a ranked
# layout. Keep the native placement plan and its cache out of this search.
const Tool = CommandLayer.Tool
const PLAN := &"bp_range_house"
var pending := -1
var _plans := {}
var _plan: FobHouse
var _side := 0
var _offset := 0
var _solids: Array[Rect2]
var _doors := PackedVector2Array()
var _stairs := Rect2()
var _axes := 0
var _xs := PackedFloat64Array()
var _zs := PackedFloat64Array()
var _index := 0

# Zero leaves this cell unasked. Both walkers check their budget before retrying.
func sample(mask, cell: int) -> int:
	var p: Vector2 = mask._origin + Vector2(cell % mask._n + 0.5, int(cell / mask._n) + 0.5) * BuildMask.CELL_M
	var at := Vector3(p.x, 0, p.y)
	var game: Node = mask.game
	var site = FobHouse.site_of(game, at)
	if site != null and not _plans.has(site):
		if pending != cell or _plan.b != site:
			_begin(game, site, mask._team)
			pending = cell
		if not _advance():
			return 0
		_plans[site] = _plan
	pending = -1
	# Run the native cap, campaign, garrison and spacing checks on every sample.
	if site != null:
		game.set_meta(PLAN, _plans[site])
	var ok: bool = mask.command.ground_error(Tool.FOB, at, mask._team).is_empty()
	if site != null:
		game.remove_meta(PLAN)
	return 2 if ok else 1

func _begin(game: Node, site, team: int) -> void:
	_plan = FobHouse.new()
	_plan.game = game
	_plan.b = site
	_plan.team = team
	_plan.why = ""
	_plan.wing = FobHouse.main_wing(site)
	if FobHouse.big_on:
		_plan.wing = _plan._base_part(_plan.wing)
	var inset := Vector2.ONE * (FobHouse.WALL_T + FobHouse.INSET)
	_plan.cellar = Rect2(_plan.wing.position + inset, _plan.wing.size - inset * 2)
	_side = 0
	_offset = 0
	_axes = 0

func _advance() -> bool:
	if _axes == 0:
		if _exit_found():
			_start_hatches()
		elif _side == 4:
			_plan.why = "NO GROUND FOR ITS TRENCHES"
			return true
		return false
	for i in 8:
		if _index == _xs.size() * _zs.size():
			if _axes == 2:
				_plan.why = "NO ROOM FOR A HATCH"
				return true
			_next_axis()
			continue
		var x := (_index / _zs.size() + _xs.size() / 2) % _xs.size()
		var z := (_index % _zs.size() + _zs.size() / 2) % _zs.size()
		_index += 1
		if _fits(_xs[x], _zs[z]):
			return true
	return false

# Same centre-out candidates as FobHouse._side_mouth, one per step.
func _exit_found() -> bool:
	var wing := _plan.wing
	var normal := FobHouse._side_n(_side)
	var tangent := Vector2(-normal.y, normal.x)
	var length := wing.size.y if _side < 2 else wing.size.x
	var limit := length * 0.5 - FobHouse.CORNER_KEEP
	if _offset > 2 * floori(limit / 0.25):
		_side += 1
		_offset = 0
		return false
	var shift := ((_offset + 1) / 2) * 0.25 * (1 if _offset % 2 else -1)
	_offset += 1
	var at := wing.get_center() + normal * wing.size * 0.5 + tangent * shift
	if not _plan._mouth_ok(at, normal):
		return false
	var line := _plan._exit_line(at, normal, _plan.game.trench)
	return not line.is_empty() and (not FobHouse.mouths_fix or _plan._line_clear(at, normal, tangent, at.distance_to(line[-1])))

func _start_hatches() -> void:
	var b = _plan.b
	_solids = _plan._inside_solids(FobHouse.hatch_keep_on)
	_doors.clear()
	for d in b.doors:
		_doors.append(Vector2(d.pos.x, d.pos.z))
	for room in b.rooms:
		for d in room.doors:
			_doors.append(Vector2(d.pos.x, d.pos.z))
	_stairs = Rect2()
	if b.has_upper:
		_stairs = RoofWalk.well_of(b).grow(0.6)
		if _stairs.size.x <= 0:
			_stairs = Rect2(Vector2(b.stair_foot.x, b.stair_foot.z) - Vector2.ONE * 1.2, Vector2.ONE * 2.4)
	_next_axis()

# Preserve the native grid, including its floating-point increments.
func _next_axis() -> void:
	_axes += 1
	_index = 0
	_xs.clear()
	_zs.clear()
	var inner := _plan.cellar.grow(-0.15)
	var hx := (FobHouse.HATCH_L if _axes == 1 else FobHouse.HATCH_W) * 0.5
	var hz := (FobHouse.HATCH_W if _axes == 1 else FobHouse.HATCH_L) * 0.5
	var x := inner.position.x + hx
	while x <= inner.end.x - hx + 0.001:
		_xs.append(x)
		x += FobHouse.HATCH_STEP
	var z := inner.position.y + hz
	while z <= inner.end.y - hz + 0.001:
		_zs.append(z)
		z += FobHouse.HATCH_STEP

func _fits(x: float, z: float) -> bool:
	var along := _axes == 1
	var hx := (FobHouse.HATCH_L if along else FobHouse.HATCH_W) * 0.5
	var hz := (FobHouse.HATCH_W if along else FobHouse.HATCH_L) * 0.5
	var hatch := Rect2(x - hx, z - hz, hx * 2, hz * 2)
	if _stairs.size.x > 0 and _stairs.intersects(hatch):
		return false
	var dir := Vector2.RIGHT if along else Vector2.DOWN
	var foot := Vector2(x, z) - dir * (hx if along else hz) - dir * 0.6
	if not _plan.cellar.has_point(foot):
		return false
	for door in _doors:
		if FobHouse._rect_gap(hatch, door) < FobHouse.HATCH_DOOR:
			return false
	if _plan._clearance(hatch, _solids) < FobHouse.HATCH_CLEAR:
		return false
	return _plan._clearance(Rect2(foot - Vector2.ONE * 0.35, Vector2.ONE * 0.7), _solids) >= 0.15
