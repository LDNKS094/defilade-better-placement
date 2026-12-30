extends RefCounted

# Foreground only. Reuse the small tools' grid and clip to the missing samples.
const Tool = CommandLayer.Tool
const BLOCK := 1
const CELL := 2
const POINT := 4
const WAY := 8
const GROUND := 16 # RangeBatch.ROCK
const EPS := 0.001
const BANK := 32
const DIG := 64
const PARK := 128

var _grid
var _step: float
var _origin: Vector2
var _bounds: Rect2
var _width: int
var _flags: PackedByteArray
var _pit_groups: Array = []
var _pit_test: Callable
var _pit_index := 0

func append_pit_windows(windows: Array[Rect2i]) -> void:
	for group in _pit_groups:
		windows.append(group[1])

func cancel_pit() -> void:
	_pit_groups.clear()
	_pit_test = Callable()
	_pit_index = 0

func begin_pit(mask: BuildMask, grid, pending: PackedInt32Array, box: Rect2i) -> void:
	cancel_pit()
	var start := mask._origin + (Vector2(box.position) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	_window(grid, start, BuildMask.CELL_M, box.size)
	_pits(mask, pending, box, true)

func step_pit(mask: BuildMask, until: int, paused: bool) -> bool:
	var atlas = mask._visible_atlas
	var snapshot: bool = atlas != null and atlas.prepare_pit_base_view(mask)
	var dig_code: int = atlas._codes.DIG_ONLY if atlas != null and atlas._codes != null else -1
	var plan: TownPlan = mask.game.arena.plan
	var opened := plan != null and not plan._batch_on
	if opened:
		plan.batch_begin()
	while not _pit_groups.is_empty() and Time.get_ticks_usec() < until and (paused or not mask.game._idle_spent()):
		var group: Array = _pit_groups.front()
		var cells: PackedInt32Array = group[0]
		while _pit_index < cells.size() and Time.get_ticks_usec() < until and (paused or not mask.game._idle_spent()):
			var k := cells[_pit_index]
			if mask._cand[k] and not mask._asked[k]:
				var code := 0
				if atlas != null and atlas.pit_dig_only(mask, k):
					code = dig_code
				elif snapshot:
					code = atlas.pit_base_code(k)
				if code != 1 and code != 2 and code != dig_code:
					if not _pit_test.is_valid():
						_pit_test = _pit_prepare(mask, cells, group[1], group[2], group[3])
						if Time.get_ticks_usec() >= until or (not paused and mask.game._idle_spent()):
							break
					_pit_test.call(k)
				else:
					var value := code
					if code == dig_code:
						var p := mask._origin + (Vector2(k % mask._n, k / mask._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
						value = 2 if mask._sampling.dig_clear(mask, Vector3(p.x, 0, p.y)) else 1
					mask._asked[k] = value
					mask._px[k] = 255 if value == 2 else 0
				mask.asked += 1
			_pit_index += 1
		if _pit_index == cells.size():
			_pit_groups.pop_front()
			_pit_test = Callable()
			_pit_index = 0
	if opened:
		plan.batch_end()
	return _pit_groups.is_empty()

var _facilities
var _pit_rocks
var _fort_water
var _fort_water_regions: Array[Rect2] = []

func sample(mask: BuildMask, grid, pending: PackedInt32Array, box: Rect2i) -> void:
	var _timing = mask.command._bf_placement._measure(&"footprints")
	mask._walking = false
	mask.asked += pending.size()
	var start := mask._origin + (Vector2(box.position) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	_window(grid, start, BuildMask.CELL_M, box.size)
	if mask._tool == Tool.BUNKER_FORT:
		_fort(mask, pending, mask._px, mask._n, box.position)
	else:
		_pits(mask, pending, box)

func prepare_facility(mask: BuildMask, grid, box: Rect2i) -> void:
	var start := mask._origin + (Vector2(box.position) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	_window(grid, start, BuildMask.CELL_M, box.size)
	if _facilities == null:
		_facilities = mask.command._bf_placement._facility_range.new()
	_facilities.prepare(mask, self, box)

func begin_fort(grid, origin: Vector2, step: float, box: Rect2i) -> void:
	_window(grid, origin + Vector2(box.position) * step, step, box.size)

func _window(grid, start: Vector2, step: float, size: Vector2i) -> void:
	_grid = grid
	_origin = start
	_step = step
	grid._window(start, step, size)
	_width = size.x
	_bounds = grid._bounds
	_flags = grid._flags

func _clip(rect: Rect2) -> Rect2i:
	return _grid._clip(rect)

# Shift each obstacle into the domain of possible placement centres.
func _overlap(rect: Rect2, foot: Rect2) -> Rect2i:
	return _clip(Rect2(rect.position - foot.end, rect.size + foot.size))

func _block(rect: Rect2, foot: Rect2) -> void:
	_mark_overlap(rect, foot, false)

func _point(at: Vector2, foot: Rect2) -> void:
	_mark_overlap(Rect2(at, Vector2.ZERO), foot, true)

# _clip rounds out by EPS, less than one grid step. Resolve the two
# boundary samples per axis once, then every interior footprint intersects.
func _mark_overlap(rect: Rect2, foot: Rect2, point: bool, blocked: BitMap = null) -> void:
	var q := _overlap(rect, foot)
	if not q.has_area():
		return
	var lo := q.position
	var hi := q.end
	var first_end := _origin + Vector2(lo) * _step + foot.position + foot.size
	var last := _origin + Vector2(hi - Vector2i.ONE) * _step + foot.position
	if rect.position.x >= first_end.x:
		lo.x += 1
	if rect.position.y >= first_end.y:
		lo.y += 1
	# Rect2.has_point includes the near side. Rect2.intersects excludes touching.
	if rect.end.x < last.x or (not point and rect.end.x == last.x):
		hi.x -= 1
	if rect.end.y < last.y or (not point and rect.end.y == last.y):
		hi.y -= 1
	if blocked != null:
		if hi.x > lo.x and hi.y > lo.y:
			blocked.set_bit_rect(Rect2i(lo, hi - lo), true)
		return
	for y in range(lo.y, hi.y):
		for k in range(y * _width + lo.x, y * _width + hi.x):
			_flags[k] |= BLOCK

func _mark_fort(mask: BuildMask, arena: Arena, net: SupplyNet, foot: Rect2, r: float) -> void:
	_mark_fort_water(mask, foot)
	if SupplyNet.shut_posts:
		for rect: Rect2 in mask._ranges.shut_regions:
			if rect.has_area():
				_block(rect, foot)
	if OldStones.on:
		var stone_foot := foot.grow(OldStones.ROOM)
		for index: int in arena.box_indices_in(_bounds.grow(r + OldStones.ROOM)):
			var box: Dictionary = arena.boxes[index]
			if OldStones.is_stone(box):
				var centre := Vector2(box.center.x, box.center.z)
				var size := Vector2(box.size.x, box.size.z)
				_block(Rect2(centre - size * 0.5, size), stone_foot)
	for house in arena.buildings:
		if house != null and not house.fallen:
			_block(house.rect.grow(1.0), foot)
	for fac: Facility in net.facilities:
		if not is_instance_valid(fac):
			continue
		_block(fac.footprint_rect().grow(1.0), foot)
		if fac.kind == Facility.Kind.FACTORY:
			var q := _clip(fac.footprint_rect().grow(r + Facility.exit_lane(Vector3.ZERO).end.length()))
			for j in range(q.position.y, q.end.y):
				for i in range(q.position.x, q.end.x):
					var p := _origin + Vector2(i, j) * _step
					if Facility.on_lane(fac, Rect2(p.x - r, p.y - r, r * 2, r * 2)):
						_flags[j * _width + i] |= BLOCK
	for f in net.dug_hosts():
		if is_instance_valid(f) and f.hp > 0:
			_block(f.traffic_rect().grow(2.0), foot)
	for gate: Vector3 in net.gates:
		if gate.is_finite():
			_point(Vector2(gate.x, gate.z), foot.grow(SupplyNet.GRADE_W * 0.5))
	var plan := arena.plan
	if plan != null:
		for id in range(net._base_roads, plan.roads.size()):
			var road = plan.roads[id]
			var reach: float = road.width * 0.5 + (SupplyNet.ROAD_CLEAR + r)
			var q := _clip(Rect2(road.a, road.b - road.a).abs().grow(reach))
			for j in range(q.position.y, q.end.y):
				for i in range(q.position.x, q.end.x):
					var p := _origin + Vector2(i, j) * _step
					if plan._seg_distance(p, road.a, road.b) < reach:
						_flags[j * _width + i] |= BLOCK
	_trenches(mask.game.trench, foot, mask._ranges)
	if Terraces.on and not HollowMountain.live.is_empty() and Terraces.cur != null:
		_grid._rocks(Terraces.cur, foot.size.length() * 0.5 + Terraces.FOOT + 0.5)

func _fort(mask: BuildMask, pending: PackedInt32Array, pixels: PackedByteArray, stride: int, offset: Vector2i, index := 0, until := 0) -> int:
	var arena: Arena = mask.game.arena
	var net: SupplyNet = mask.game.supply
	var r := FobBunker.REACH + 0.4
	var foot := Rect2(-r, -r, r * 2, r * 2)
	if index == 0:
		_mark_fort(mask, arena, net, foot, r)
	var hills := Terraces.on and SupplyNet.rock_rule_on and Terraces.cur != null
	var river := net.river != null
	while index < pending.size():
		var k := pending[index]
		index += 1
		var x := k % stride - offset.x
		var y := k / stride - offset.y
		var flags := _flags[y * _width + x]
		var ok := not (flags & BLOCK)
		if ok:
			var p := _origin + Vector2(x, y) * _step
			ok = maxf(absf(p.x), absf(p.y)) + r + 2.0 <= arena.half
			if ok and mask._ranges.defense != null:
				ok = not mask._ranges.defense.closed(p)
			if ok and hills:
				ok = net.ground_y(Vector3(p.x, 0, p.y)) <= 0.1
			if ok and (flags & GROUND):
				ok = not _fort_water.ground_rock(Rect2(p + foot.position, foot.size))
			if ok and (flags & BANK):
				var water: int = _fort_water.basin_water(p)
				if water == 1:
					ok = false
				elif water == _fort_water.FULL_REVIEW:
					ok = mask.command._area_error(Vector3(p.x, 0, p.y)) in ["", "NOT ENOUGH SUPPLY"]
			if ok and (river or flags & CELL):
				var rect := Rect2(p.x - r, p.y - r, r * 2, r * 2)
				ok = (not river or arena.water.rect_dry(rect, 0.0)) and (not (flags & CELL) or not net._on_trench(rect))
		if _step == BuildMask.CELL_M:
			mask._asked[k] = 2 if ok else 1
		pixels[k] = 255 if ok else 0
		if until and (index & 7) == 0 and Time.get_ticks_usec() >= until:
			break
	return index

# The shores are fixed for the lifetime of this mask. Only visit their
# projected overlap with the base or half-grid window.
func _mark_fort_water(mask: BuildMask, foot: Rect2) -> void:
	if _fort_water == null:
		_fort_water = mask.command._bf_placement._range_terrain.new(mask, false, foot)
		_fort_water.prioritize_fort_hits()
		_fort_water_regions = _fort_water.capture_basin_water()
	for region in _fort_water_regions:
		var q := _clip(region.grow(0.01))
		for y in range(q.position.y, q.end.y):
			for x in range(q.position.x, q.end.x):
				_flags[y * _width + x] |= BANK

func _pits(mask: BuildMask, pending: PackedInt32Array, box: Rect2i, sliced := false) -> void:
	var arena: Arena = mask.game.arena
	var plan := arena.plan
	var opened := not sliced and plan != null and not plan._batch_on
	if opened:
		plan.batch_begin()
	var dims := TankPit.dims_for(mask._team, mask.game)
	var home: Vector3 = arena.spawns[mask._team % arena.spawns.size()]
	var spawn := Vector2(home.x, home.z)
	# A disc inside one 90-degree sector needs only one footprint.
	var delta := _bounds.get_center() - spawn
	if absf(absf(delta.x) - absf(delta.y)) > (_bounds.size.x + _bounds.size.y) * 0.5 + EPS:
		var yaw := TankPit._yaw_for(mask.game, Vector3(_origin.x, 0, _origin.y), mask._team)
		_pit_group(mask, pending, box, TankPit.footprint(Vector3.ZERO, yaw, dims), posmod(roundi(yaw / (PI * 0.5)), 4), sliced)
	else:
		_split_directions(mask, pending, box, spawn, dims, sliced)
	if opened:
		plan.batch_end()

func _split_directions(mask: BuildMask, pending: PackedInt32Array, box: Rect2i, spawn: Vector2, dims: Dictionary, sliced: bool) -> void:
	var groups := [PackedInt32Array(), PackedInt32Array(), PackedInt32Array(), PackedInt32Array()]
	for k in pending:
		var p := mask._origin + (Vector2(k % mask._n, k / mask._n) + Vector2.ONE * 0.5) * _step
		var d := p - spawn
		var rot: int
		if absf(absf(d.x) - absf(d.y)) < EPS or d.length_squared() < 0.01:
			rot = posmod(roundi(TankPit._yaw_for(mask.game, Vector3(p.x, 0, p.y), mask._team) / (PI * 0.5)), 4)
		elif absf(d.x) > absf(d.y):
			rot = 1 if d.x > 0 else 3
		else:
			rot = 0 if d.y > 0 else 2
		groups[rot].append(k)
	for rot in 4:
		if not groups[rot].is_empty():
			var foot := TankPit.footprint(Vector3.ZERO, rot * PI * 0.5, dims)
			_pit_group(mask, groups[rot], box, foot, rot, sliced)

func _pit_group(mask: BuildMask, pending: PackedInt32Array, box: Rect2i, foot: Rect2, rot: int, sliced: bool) -> void:
	if sliced:
		_pit_groups.append([pending, box, foot, rot])
	else:
		_pit_direction(mask, pending, box, foot, rot)

func _pit_direction(mask: BuildMask, pending: PackedInt32Array, box: Rect2i, foot: Rect2, rot: int) -> void:
	var test := _pit_prepare(mask, pending, box, foot, rot)
	for k in pending:
		test.call(k)

# The detail pass owns a separate grid. Only prepare the remaining edge
# rectangle when every point uses the same automatic orientation.
func pit_edge_test(mask: BuildMask, pending: PackedInt32Array) -> Callable:
	var lo := Vector2i.ONE * mask._n
	var hi := Vector2i.ZERO
	for k in pending:
		var cell := Vector2i(k % mask._n, k / mask._n)
		lo = lo.min(cell)
		hi = hi.max(cell)
	var box := Rect2i(lo * 2, (hi - lo) * 2 + Vector2i.ONE * 3)
	var start := mask._origin + Vector2(box.position) + Vector2.ONE
	var home: Vector3 = mask.game.arena.spawns[mask._team % mask.game.arena.spawns.size()]
	var delta := start + Vector2(box.size) * 0.5 - Vector2(home.x, home.z)
	if absf(absf(delta.x) - absf(delta.y)) <= (box.size.x + box.size.y) * 0.5 + EPS:
		return Callable()
	_window(mask.command._bf_placement._range_batch.new(), start, 1.0, box.size)
	var yaw := TankPit._yaw_for(mask.game, Vector3(start.x, 0, start.y), mask._team)
	var foot := TankPit.footprint(Vector3.ZERO, yaw, TankPit.dims_for(mask._team, mask.game))
	return _pit_prepare(mask, pending, box, foot, posmod(roundi(yaw / (PI * 0.5)), 4), true)

func _pit_prepare(mask: BuildMask, pending: PackedInt32Array, box: Rect2i, foot: Rect2, rot: int, detail := false) -> Callable:
	var arena: Arena = mask.game.arena
	var tr: TrenchNet = mask.game.trench
	var rect := foot.grow(1.0)
	var ground := foot.grow(0.25) if TankPit.easy_place else rect
	var live := rect.grow(-0.5)
	var reach: float = mask._ranges._reach
	# Native rectangle fills avoid stamping overlapping box and road pixels in script.
	var blocked := BitMap.new()
	var digging := BitMap.new()
	blocked.create(box.size)
	digging.create(box.size)
	if not detail:
		_flags.fill(BLOCK)
		for k in pending:
			_flags[(k / mask._n - box.position.y) * _width + k % mask._n - box.position.x] = 0
	for id in arena.box_indices_in(_bounds.grow(reach)):
		var obstacle: Rect2 = mask._ranges._box_rects[id]
		if obstacle.has_area():
			_mark_overlap(obstacle, live, false, blocked)
			var cells: Rect2i = _grid._clip(obstacle.grow(reach))
			if cells.has_area():
				digging.set_bit_rect(cells, true)
	for slab: Rect2 in mask._ranges.lying_stones:
		_grid._mark(slab.grow(reach), DIG)
	for centre: Vector2 in mask._ranges._dig_works.values():
		_grid._mark(Rect2(centre, Vector2.ZERO).grow(reach), DIG)
	for pit: TankPit in mask.game.pits:
		if is_instance_valid(pit):
			_block(pit.carve.grow(0.5 if TankPit.easy_place else 2.0), rect)
	for carve in tr.carves:
		_grid._rectangle(carve)
		_grid._mark(carve.grow(reach), DIG)
	for sp in arena.spawns:
		_point(Vector2(sp.x, sp.z), ground.grow(Arena.SPAWN_CLEAR))
	for other: Rect2 in arena._no_build:
		if not _bounds.grow(reach).intersects(other):
			continue
		if arena._is_park(other):
			_grid._mark(other.grow(reach), PARK)
		else:
			_block(other, ground)
	var plan := arena.plan
	if plan != null:
		for id in plan._batch_near(_bounds.grow(reach + plan._batch_max_w * 0.5)):
			var road = plan.roads[id]
			var pad: float = road.width * 0.5
			var delta: Vector2 = road.b - road.a
			var area := ground.grow(pad)
			if _overlap(Rect2(road.a, delta).abs(), area).has_area():
				var steps := maxi(1, ceili(delta.length() / maxf(0.5, pad)))
				for i in steps + 1:
					_mark_overlap(Rect2(road.a + delta * (float(i) / steps), Vector2.ZERO), area, true, blocked)
	var way := arena.way
	if way != null and way.live():
		for seg in way.segs:
			var path := Rect2(seg.a, seg.b - seg.a).abs().grow(reach + seg.w * 0.5)
			if path.intersects(_bounds):
				_grid._mark(path, WAY)
	if mask.game.supply.points != null:
		for post in mask.game.supply.points.points:
			var at := Vector2(post.at.x, post.at.z)
			_grid._mark(Rect2(at, Vector2.ZERO).grow(reach + CapturePost.FOOT_R), POINT)
	if Terraces.on and Terraces.cur != null:
		_grid._rocks(Terraces.cur, reach + Terraces.FOOT + 0.5)
	_trenches(tr, rect, mask._ranges)
	var banks = mask._ranges.pit_water(mask)
	# Keep the live rock index off the water snapshot shared with workers.
	if _pit_rocks == null:
		_pit_rocks = mask.command._bf_placement._range_terrain.new(null, false)
	for region: Rect2 in banks.pit_candidates:
		_grid._mark(region.grow(banks.WATER_EPS), BANK)
	for region: Rect2 in banks.dig_candidates:
		_grid._mark(region, DIG)
	var wet := arena.water != null and arena.water.has_water()
	var stride := mask._n * (2 if detail else 1)
	return func(k: int) -> bool:
		var x := k % stride - box.position.x
		var y := k / stride - box.position.y
		var flags := _flags[y * _width + x]
		var ok := not (flags & BLOCK) and not blocked.get_bit(x, y)
		if ok:
			var p := _origin + Vector2(x, y) * _step
			var base := Rect2(p + ground.position, ground.size)
			var far := base.position.abs().max(base.end.abs())
			ok = maxf(absf(p.x), absf(p.y)) <= arena.half - 6.0 and maxf(far.x, far.y) <= arena.half - 3.0
			if ok and mask._ranges.defense != null:
				ok = not mask._ranges.defense.closed(p)
			if ok and flags & PARK:
				# Native park exceptions depend on the complete footprint.
				ok = arena.ground_free(base, 0)
			elif ok:
				if flags & GROUND:
					ok = not _pit_rocks.ground_rock(base)
				if ok and wet:
					ok = arena.water.rect_dry(base, Arena.WATER_MARGIN)
				if ok and flags & BANK:
					var answer: int = banks.pit_water(p, rot)
					ok = not OasisPool.in_way(base, 0.3) if answer == banks.FULL_REVIEW else answer == 2
			if ok and flags & POINT:
				var mid := p + rect.get_center()
				ok = CapturePoints.ground_error(mask.game, Vector3(mid.x, 0, mid.y), maxf(rect.size.x, rect.size.y) * 0.5).is_empty()
			if ok and flags & WAY:
				ok = _way_clear(way, p, foot)
			if ok and flags & CELL:
				ok = not mask.game.supply._on_trench(Rect2(p + rect.position, rect.size))
			if ok and (flags & (DIG | CELL | WAY | POINT | GROUND | PARK) or digging.get_bit(x, y) or maxf(far.x, far.y) > arena.half - TrenchNet.CELL * 1.5):
				ok = mask._sampling.dig_clear(mask, Vector3(p.x, 0, p.y), rot * PI * 0.5)
		if not detail:
			mask._asked[k] = 2 if ok else 1
			mask._px[k] = 255 if ok else 0
		return ok

func _way_clear(way: WayField, p: Vector2, foot: Rect2) -> bool:
	if not TankPit.easy_place:
		return not way.covers(p, maxf(foot.size.x, foot.size.y) * 0.5 + 1.0)
	var hw := minf(foot.size.x, foot.size.y) * 0.5 + 0.6
	var a := p + foot.position + Vector2.ONE * hw
	var b := p + foot.end - Vector2.ONE * hw
	var steps := maxi(1, ceili(a.distance_to(b) / 3.0))
	for i in steps + 1:
		if way.covers(a.lerp(b, float(i) / steps), hw):
			return false
	return true

# Clip the original sampling lattice to the shared trench bands.
func _trenches(tr: TrenchNet, foot: Rect2, cache) -> void:
	if not SupplyNet.trench_rule_on:
		return
	var extent := Rect2(_bounds.position + foot.position, _bounds.size + foot.size).grow(1.0)
	for cell in _grid.nearby_cells(tr, tr.cells, extent.grow(TrenchNet.CELL)):
		var w := tr.centre_of(cell)
		var rect := Rect2(Vector2(w.x, w.z), Vector2.ZERO).grow(TrenchNet.CELL)
		_grid._mark(Rect2(rect.position - foot.end, rect.size + foot.size), CELL)
	var runs := tr.runs
	if not SupplyNet.run_rule_on or runs == null:
		return
	var lo := Vector2i(((extent.position + Vector2.ONE * runs.half) / TrenchRuns.TILE).floor())
	var hi := Vector2i(((extent.end + Vector2.ONE * runs.half) / TrenchRuns.TILE).floor())
	const D := SupplyNet.RUN_STEP
	var span := ((foot.size + Vector2.ONE * 0.01) / D).floor() * D
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			var tile := Vector2i(x, y)
			if not runs._f.has(tile):
				continue
			for band: Rect2 in cache.run_strips(runs, tile):
				var q := _overlap(band, foot)
				for j in range(q.position.y, q.end.y):
					var z0 := _origin.y + j * _step + foot.position.y
					var z := z0 + maxf(0, ceilf((band.position.y - z0) / D)) * D
					var end_z := minf(z0 + span.y, band.end.y)
					if z > end_z:
						continue
					for i in range(q.position.x, q.end.x):
						var k := j * _width + i
						if _flags[k] & BLOCK:
							continue
						var x0 := _origin.x + i * _step + foot.position.x
						var u := x0 + maxf(0, ceilf((band.position.x - x0) / D)) * D
						var end_x := minf(x0 + span.x, band.end.x)
						while u <= end_x:
							var v := z
							while v <= end_z:
								if runs.sdf(u, v) < D * 0.75:
									_flags[k] |= BLOCK
									break
								v += D
							if _flags[k] & BLOCK:
								break
							u += D
