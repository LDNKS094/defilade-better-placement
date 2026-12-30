extends RefCounted

# One FOB range pass. A house needs a usable exit and hatch, not a ranked
# layout. Keep the native placement plan and its cache out of this search.
const Tool = CommandLayer.Tool
const PLAN := &"bp_range_house"
var pending := -1
var _frame := -1
var _answers := {}
var _plan: FobHouse
var _side := 0
var _offset := 0
var _neighbours: Array[Rect2] = []
var _door_keep: float
var _solids: Array[Rect2]
var _doors := PackedVector2Array()
var _stairs := Rect2()
var _axes := 0
var _xs := PackedFloat64Array()
var _zs := PackedFloat64Array()
var _index := 0
var _blocked := PackedByteArray()
const BATCH := 8
const FOOT_OFFSET := 0.6
const INNER := 0.70 # Below 1/sqrt(2), including rounding at corner contacts.

# Use idle time while the worker is still producing ground tiles. Keep this
# cursor separate from the regular walker, which can pause mid-search.
var _sites: Array[Rect2i] = []
var _offset_in_site := 0

func queue_sites(mask: BuildMask, focus: Vector2) -> void:
	var cell := Vector2i(((focus - mask._origin) / BuildMask.CELL_M).floor())
	for building in mask.game.arena.buildings:
		if not FobHouse.eligible(building):
			continue
		var rect: Rect2 = building.rect
		var lo := Vector2i(((rect.position - mask._origin) / BuildMask.CELL_M).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((rect.end - mask._origin) / BuildMask.CELL_M).ceil()).min(Vector2i.ONE * mask._n)
		if hi.x > lo.x and hi.y > lo.y:
			_sites.append(Rect2i(lo, hi - lo))
	_sites.sort_custom(func(a, b): return a.get_center().distance_squared_to(cell) > b.get_center().distance_squared_to(cell))

func warm(mask: BuildMask, stop: int) -> bool:
	while not _sites.is_empty() and Time.get_ticks_usec() < stop and not mask.game._idle_spent():
		var box := _sites.back() as Rect2i
		var row := box.position.y + _offset_in_site / box.size.x
		var k := row * mask._n + box.position.x + _offset_in_site % box.size.x
		if not mask._asked[k]:
			var answer := sample(mask, k, true)
			if answer == 0:
				continue
			if answer > 0:
				mask._asked[k] = answer
		_offset_in_site += 1
		if _offset_in_site == box.get_area():
			_offset_in_site = 0
			_sites.pop_back()
	return not _sites.is_empty()

# Zero leaves this cell unasked. Both walkers check their budget before retrying.
func sample(mask, cell: int, houses_only := false) -> int:
	var p: Vector2 = mask._origin + Vector2(cell % mask._n + 0.5, int(cell / mask._n) + 0.5) * BuildMask.CELL_M
	var at := Vector3(p.x, 0, p.y)
	var game: Node = mask.game
	var site = FobHouse.site_of(game, at)
	if site == null:
		pending = -1
		if houses_only:
			return -1 # Use the native ground walker.
		return 2 if mask.command.ground_error(Tool.FOB, at, mask._team).is_empty() else 1

	# Map bounds use the cursor before the native query switches to the centre.
	var main: bool = mask._ranges._main
	var half: float = game.arena.half
	var h := Fob.foot_half(main)
	if mask._ranges.defense != null and mask._ranges.defense.closed(p):
		pending = -1
		return 1
	if absf(p.x) + h + 4.4 > half or p.y - h - 4.4 < -half or p.y + Fob.door_off(main) + 3.0 > half:
		pending = -1
		return 1
	var cache = mask._ranges
	if cache.at_cap or (FobHouse.enemy_close_on and not cache.circles.is_empty() and cache.excluded[cell]):
		pending = -1
		return 1
	var plans: Dictionary = cache.house_plans[mask._team]
	if not plans.has(site):
		if pending != cell or _plan.b != site:
			_begin(game, site, mask._team)
			pending = cell
		if not _advance():
			return 0
		plans[site] = _plan
	pending = -1

	# All house cells share the same centre. Recheck live occupants next frame.
	var frame := Engine.get_process_frames()
	if frame != _frame:
		_frame = frame
		_answers.clear()
	if not _answers.has(site):
		game.set_meta(PLAN, plans[site])
		_answers[site] = 2 if mask.command.ground_error(Tool.FOB, at, mask._team).is_empty() else 1
		game.remove_meta(PLAN)
	return _answers[site]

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
	_collect_neighbours()
	_door_keep = FobHouse.DOOR_KEEP if site.get("hall") == null else FobHouse.DOOR_KEEP * 2.0
	_doors.clear()
	for door in site.doors:
		_doors.append(Vector2(door.pos.x, door.pos.z))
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
	for i in BATCH:
		if _index == _xs.size() * _zs.size():
			if _axes == 2:
				_plan.why = "NO ROOM FOR A HATCH"
				return true
			_next_axis()
			continue
		var x := (_index / _zs.size() + _xs.size() / 2) % _xs.size()
		var z := (_index % _zs.size() + _zs.size() / 2) % _zs.size()
		# Most houses pass the first batch without building a grid.
		if _index == BATCH:
			_filter_grid()
		_index += 1
		if _index > BATCH and _blocked[x * _zs.size() + z]:
			continue
		if _fits(_xs[x], _zs[z]):
			return true
	return false

# Same footprint and door distances as FobHouse._mouth_ok. The arena index
# covers every building rectangle plus HOUSE_PAD, including multi-wing sites.
func _collect_neighbours() -> void:
	_neighbours.clear()
	var arena: Arena = _plan.game.arena
	var bounds := _plan.wing.grow(1.01)
	var margin := FobHouse.EXIT_W * 0.5 + 0.3
	var buildings := arena.buildings
	if Arena.house_cells_on and arena._house_count == buildings.size():
		var seen := {}
		var lo := Vector2i((bounds.position / Arena.HOUSE_CELL).floor())
		var hi := Vector2i((bounds.end / Arena.HOUSE_CELL).floor())
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				for other in arena._house_cells.get(Vector2i(x, y), []):
					seen[other] = true
		for other in seen:
			_add_neighbour(other, bounds, margin)
	else:
		for other in buildings:
			_add_neighbour(other, bounds, margin)

func _add_neighbour(other, bounds: Rect2, margin: float) -> void:
	if other != _plan.b and not other.fallen:
		var rect: Rect2 = other.rect.grow(margin)
		if rect.intersects(bounds):
			_neighbours.append(rect)

func _mouth_ok(at: Vector2, normal: Vector2) -> bool:
	var outside := at + normal * 0.4
	for wing: Rect2 in _plan.b.wings:
		if wing.has_point(outside):
			return false
	for door in _doors:
		if door.distance_to(at) < _door_keep:
			return false
	var end := outside + normal * 0.6
	for rect in _neighbours:
		if rect.has_point(end):
			return false
	return true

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
	if not _mouth_ok(at, normal):
		return false
	var line := _plan._exit_line(at, normal, _plan.game.trench)
	return not line.is_empty() and (not FobHouse.mouths_fix or _plan._line_clear(at, normal, tangent, at.distance_to(line[-1])))

func _start_hatches() -> void:
	var b = _plan.b
	_solids = _plan._inside_solids(FobHouse.hatch_keep_on)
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
	# Trim impossible rows and columns without changing the native grid phase.
	# _fits retains the exact float comparisons at the two boundaries.
	var margin := Vector2.ONE * (FobHouse.WALL_T + FobHouse.HATCH_CLEAR - 0.001)
	var lo := _plan.wing.position + margin + Vector2(hx, hz)
	var hi := _plan.wing.end - margin - Vector2(hx, hz)
	if _axes == 1:
		lo.x = maxf(lo.x, _plan.cellar.position.x + hx + FOOT_OFFSET - 0.001)
	else:
		lo.y = maxf(lo.y, _plan.cellar.position.y + hz + FOOT_OFFSET - 0.001)
	var x := inner.position.x + hx
	while x <= inner.end.x - hx + 0.001:
		if x >= lo.x and x <= hi.x:
			_xs.append(x)
		x += FobHouse.HATCH_STEP
	var z := inner.position.y + hz
	while z <= inner.end.y - hz + 0.001:
		if z >= lo.y and z <= hi.y:
			_zs.append(z)
		z += FobHouse.HATCH_STEP

# The inscribed square never cuts off a rounded corner. Exact checks
# below decide tangencies and the remaining candidates.
func _block(centre: Rect2, pad: Vector2) -> void:
	var lo := centre.position - pad
	var hi := centre.end + pad
	var z0 := _zs.bsearch(lo.y)
	var z1 := _zs.bsearch(hi.y)
	if z0 == z1:
		return
	for x in range(_xs.bsearch(lo.x), _xs.bsearch(hi.x)):
		var row := x * _zs.size()
		for k in range(row + z0, row + z1):
			_blocked[k] = 1

func _filter_grid() -> void:
	_blocked.resize(_xs.size() * _zs.size())
	_blocked.fill(0)
	var half := Vector2(FobHouse.HATCH_L, FobHouse.HATCH_W) * 0.5
	var offset := Vector2.RIGHT * (half.x + FOOT_OFFSET)
	if _axes == 2:
		half = Vector2(half.y, half.x)
		offset = Vector2.DOWN * (half.y + FOOT_OFFSET)
	for door in _doors:
		_block(Rect2(door, Vector2.ZERO), half + Vector2.ONE * (FobHouse.HATCH_DOOR * INNER))
	for obstacle in _solids:
		_block(obstacle, half + Vector2.ONE * (FobHouse.HATCH_CLEAR * INNER))
		_block(Rect2(obstacle.position + offset, obstacle.size), Vector2.ONE * (0.35 + 0.15 * INNER))

func _fits(x: float, z: float) -> bool:
	var along := _axes == 1
	var hx := (FobHouse.HATCH_L if along else FobHouse.HATCH_W) * 0.5
	var hz := (FobHouse.HATCH_W if along else FobHouse.HATCH_L) * 0.5
	var hatch := Rect2(x - hx, z - hz, hx * 2, hz * 2)
	if _stairs.size.x > 0 and _stairs.intersects(hatch):
		return false
	var dir := Vector2.RIGHT if along else Vector2.DOWN
	var foot := Vector2(x, z) - dir * (hx if along else hz) - dir * FOOT_OFFSET
	if not _plan.cellar.has_point(foot):
		return false
	for door in _doors:
		if FobHouse._rect_gap(hatch, door) < FobHouse.HATCH_DOOR:
			return false
	if _plan._clearance(hatch, _solids) < FobHouse.HATCH_CLEAR:
		return false
	return _plan._clearance(Rect2(foot - Vector2.ONE * 0.35, Vector2.ONE * 0.7), _solids) >= 0.15
