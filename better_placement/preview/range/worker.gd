extends RefCounted

# Only capture() reads the scene. Each job owns its geometry and publishes
# complete tiles. Zero means the main thread must run the normal range query.
var _scale := 1
var _cell := BuildMask.CELL_M
const REVIEW := 0
const BLOCKED := 1
const CLEAR := 2
const ROAD_ONLY := 3 # Internal tile result. Never publish as a BuildMask answer.
const DOOR_ONLY := 4
const DIG_ONLY := 5 # Footprint passed. Resolve snapped excavation cells on the main thread.
const SOUTH := 16 # Review bit separate from boundary and obstacle flags.
const EPS := 0.01
const ALL := 15
const WATER := 32
const DIG := 64

var _side: int
var _origin: Vector2
var _half: float
var _pit: bool
var _pit_water
var _dig_regions: Array[Rect2] = []
var _dig_reach: float
var _terrain
var _feet: Array[Rect2] = []
var _spawn: Vector2
var _easy: bool
var _boxes: Array[Rect2]
var _reservations := {} # Rect2 -> park exemption, captured on the main thread.
var _ways: Array = []
var _roads: Array = []
var _regions: Array[Rect2] = []
var _water_regions: Array[Rect2] = []
var _houses: Array[Rect2] = []
var _fob_blockers: Array[Rect2] = []
var _points := PackedVector2Array()
var _buildings: Array[Rect2] = []
var _fh: float
var _door: float
var _alternate_doors: bool
var _zones: Array[Vector3]
var _blocked := PackedByteArray()
var _review := PackedByteArray()
var _house := PackedByteArray()
var _lock := Mutex.new()
var _ready := {}
# Only drain() publishes these hints after join. The main thread still resolves
# DIG_ONLY and REVIEW, and the atlas checks both tiles before querying a point.
var _edge_ids: Array[Vector2i] = []
var _edge_width := 0
var _edge_built := {}
var _edge_live := {}
# Main thread only. The first published tile fences all writes to the obstacle layers.
var _defense
var can_query := false
var _focus: Array[Vector2i] = []
var _cancelled := false

func capture(mask, zones: Array[Vector3]) -> void:
	var timing = mask.command._bf_placement._measure(&"worker_capture")
	_defense = mask._ranges.defense
	_pit = mask._tool == CommandLayer.Tool.TANKPIT
	_scale = 2 if mask.command._bf_range_fade else 1
	_cell = BuildMask.CELL_M / _scale
	_side = mask._n * _scale
	# Align even samples with the original cell centres.
	_origin = mask._origin + Vector2.ONE * ((BuildMask.CELL_M - _cell) * 0.5)
	var g = mask.game
	var arena: Arena = g.arena
	_half = arena.half
	_terrain = mask.command._bf_placement._range_terrain.new(mask, _pit)
	var reach: float
	if _pit:
		_easy = TankPit.easy_place
		_pit_water = mask._ranges.pit_water(mask)
		_water_regions = _pit_water.pit_candidates
		var dims = TankPit.dims_for(mask._team, g)
		for rot in 4:
			_feet.append(TankPit.footprint(Vector3.ZERO, rot * PI * 0.5, dims))
		var home: Vector3 = arena.spawns[mask._team % arena.spawns.size()]
		_spawn = Vector2(home.x, home.z)
		reach = mask._ranges._reach
		_dig_reach = reach
		for slab: Rect2 in mask._ranges.lying_stones:
			_dig_regions.append(slab.grow(reach))
		for centre: Vector2 in mask._ranges._dig_works.values():
			_dig_regions.append(Rect2(centre, Vector2.ZERO).grow(reach))
		_boxes = mask._ranges._box_rects.duplicate()
		for area: Rect2 in arena._no_build:
			_reservations[area] = arena._is_park(area)
		for sp in arena.spawns:
			_regions.append(Rect2(Vector2(sp.x, sp.z), Vector2.ZERO).grow(reach + Arena.SPAWN_CLEAR))
		for bounds: Rect2 in mask._ranges.pit_regions:
			_regions.append(bounds)
		if arena.way != null and arena.way.live():
			for segment in arena.way.segs:
				_ways.append([segment.a, segment.b, segment.w])
	else:
		_zones = zones
		_fh = Fob.foot_half(mask._ranges._main)
		_water_regions = _terrain.capture_fob_water(g.supply, mask._team, _fh)
		var stone_foot: Rect2 = mask._ranges.stone_foot
		for rect: Rect2 in mask._ranges.stone_rects.values():
			_fob_blockers.append(Rect2(rect.position - stone_foot.end, rect.size + stone_foot.size))
		var shut_feet: Array[Rect2] = mask._ranges.shut_feet(CommandLayer.Tool.FOB)
		for rect: Rect2 in mask._ranges.shut_regions:
			if rect.has_area():
				for foot in shut_feet:
					_fob_blockers.append(Rect2(rect.position - foot.end, rect.size + foot.size))
		_door = Fob.door_off(mask._ranges._main)
		_alternate_doors = SupplyNet.FOB_DOORS.on
		var h := Fob.pad_for(mask._ranges._main) * 0.5
		_feet.append(Rect2(-Vector2.ONE * h, Vector2.ONE * h * 2))
		reach = _fh
		for building in arena.buildings:
			if FobHouse.enabled:
				_houses.append(building.rect)
			if not building.fallen:
				_buildings.append(building.rect)
		var keep := maxf(_fh + 1.0, _door + SupplyNet.BASE_CLEAR)
		for fac in g.supply.facilities:
			if is_instance_valid(fac):
				_regions.append(fac.footprint_rect().grow(keep + Facility.exit_lane(Vector3.ZERO).end.length()))
		for f in g.supply.fobs:
			if is_instance_valid(f):
				var v: Vector3 = f.global_position
				_regions.append(f.road_rect().grow(keep + SupplyNet.GRADE_W))
				_regions.append(Rect2(Vector2(v.x, v.z), Vector2.ZERO).grow(keep * 2))
		for v in g.supply.gates:
			if v.is_finite():
				_regions.append(Rect2(Vector2(v.x, v.z), Vector2.ZERO).grow(keep))
	if arena.plan != null:
		var roads = arena.plan.roads
		for i in range(0 if _pit else g.supply._base_roads, roads.size()):
			var road = roads[i]
			_roads.append([road.a, road.b, road.width])
	if g.supply.points != null:
		for point in g.supply.points.points:
			var pos := Vector2(point.at.x, point.at.z)
			if _pit or CapturePoints.laying_own:
				_regions.append(Rect2(pos, Vector2.ZERO).grow(reach + CapturePost.FOOT_R))
			else:
				_points.append(pos)
	# Snapshot only rectangles. No live trench objects cross into the worker.
	for rect in mask._ranges.trench_bounds:
		_regions.append(rect.grow(reach + SupplyNet.RUN_STEP))
	var runs: TrenchRuns = g.trench.runs
	if SupplyNet.trench_rule_on and SupplyNet.run_rule_on and runs != null:
		for tile in runs._f:
			for band: Rect2 in mask._ranges.run_strips(runs, tile):
				_regions.append(band.grow(reach))

func cancel() -> void:
	_lock.lock()
	_cancelled = true
	_lock.unlock()

func _stopped() -> bool:
	_lock.lock()
	var stopped := _cancelled
	_lock.unlock()
	return stopped

# Only the worker mutates the remaining tile map. New views replace old
# requests and never wait for a tile to finish.
func focus(ids: Array[Vector2i]) -> void:
	var next := ids.duplicate()
	_lock.lock()
	_focus = next
	_lock.unlock()

func take(id: Vector2i) -> PackedByteArray:
	_lock.lock()
	if not can_query and not _ready.is_empty():
		can_query = true
	var tile: PackedByteArray = _ready.get(id, PackedByteArray())
	_ready.erase(id)
	_lock.unlock()
	return tile

func drain() -> Dictionary:
	# The atlas calls this after joining the completed task.
	if not _cancelled:
		_edge_live = _edge_built
	_edge_built = {}
	var results := _ready
	if not _cancelled and not results.is_empty():
		can_query = true
	_ready = {}
	return results

# Limit speculative work to previously imported tiles in this local refresh.
func queue_pit_edges(queued: Array, recheck: Dictionary, stride: int) -> void:
	if not _pit or _scale != 2 or recheck.is_empty():
		return
	_edge_width = stride * 2
	for id: Vector2i in queued:
		if recheck.has(id):
			_edge_ids.append(id)
			if _edge_ids.size() == 8:
				break

func run(tiles: Dictionary) -> void:
	if _stopped():
		return
	_blocked.resize(_side * _side)
	_review.resize(_side * _side)
	for rect in _regions:
		if _stopped():
			return
		_paint(_review, rect.grow(EPS), ALL)
	for rect in _water_regions:
		if _stopped():
			return
		_paint(_review, rect.grow(EPS), WATER)
	if _pit:
		_pit_obstacles()
	else:
		_fob_obstacles()
	if _stopped():
		return
	_mark_roads()
	var order := tiles.keys()
	order.reverse()
	while not tiles.is_empty():
		_lock.lock()
		var id: Vector2i = order.pop_back() if _focus.is_empty() else _focus.pop_back()
		_lock.unlock()
		if not tiles.has(id):
			continue
		var rect: Rect2i = tiles[id]
		tiles.erase(id)
		var data := PackedByteArray()
		data.resize(rect.get_area())
		var index := 0
		for y in range(rect.position.y, rect.end.y):
			if _stopped():
				return
			for x in range(rect.position.x, rect.end.x):
				var at := _origin + Vector2(x * _scale + 0.5, y * _scale + 0.5) * _cell
				var k := (y * _side + x) * _scale
				data[index] = _pit_answer(at, k) if _pit else fob_answer(at, k)
				index += 1
		_lock.lock()
		var stop := _cancelled
		if not stop:
			_ready[id] = data
		_lock.unlock()
		if stop:
			return

	# Base tiles always go first. Skip even/even positions already sampled above.
	for id in _edge_ids:
		var first := id * _edge_width
		var extent := (Vector2i.ONE * _side - first).min(Vector2i.ONE * _edge_width)
		var codes := PackedByteArray()
		codes.resize(_edge_width * _edge_width)
		for y in extent.y:
			if _stopped():
				return
			var odd := (y & 1) != 0
			for x in range(0 if odd else 1, extent.x, 1 if odd else 2):
				codes[y * _edge_width + x] = edge_answer(first + Vector2i(x, y))
		_edge_built[id] = codes

# Project the obstacle into candidate-centre space. Strict interior only;
# round-off at boundaries is left to the native query.
func _paint(layer: PackedByteArray, rect: Rect2, flags: int) -> void:
	var lo := (rect.position - _origin) / _cell - Vector2.ONE * 0.5
	var hi := (rect.end - _origin) / _cell - Vector2.ONE * 0.5
	var x0 := maxi(0, ceili(lo.x + 0.001))
	var x1 := mini(_side, ceili(hi.x - 0.001))
	if x1 <= x0:
		return
	# Each byte holds independent direction flags. Repeating an OR is harmless.
	var wide := flags * 0x0101010101010101
	for y in range(maxi(0, ceili(lo.y + 0.001)), mini(_side, ceili(hi.y - 0.001))):
		var i := y * _side + x0
		var end := y * _side + x1
		if end - i < 8:
			for k in range(i, end):
				layer[k] |= flags
			continue
		# Anchor the last group at the right edge so it stays inside the row.
		var last := end - 8
		for k in range(i, last, 8):
			layer.encode_u64(k, layer.decode_u64(k) | wide)
		layer.encode_u64(last, layer.decode_u64(last) | wide)

func _solid(rect: Rect2, flags: int) -> void:
	_paint(_blocked, rect, flags)
	_paint(_review, rect.grow(EPS), flags)

# CapturePoints.ground_error uses the distance to the closest footprint
# edge. The bounding square alone also includes legal corner cells.
func _fob_obstacles() -> void:
	var extent := Vector2.ONE * (_fh + CapturePost.FOOT_R)
	for point in _points:
		var lo := Vector2i(((point - extent - _origin) / _cell).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((point + extent - _origin) / _cell).ceil()).min(Vector2i.ONE * _side)
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				var at := _origin + Vector2(x + 0.5, y + 0.5) * _cell
				var dx := maxf(absf(point.x - at.x) - _fh, 0.0)
				var dz := maxf(absf(point.y - at.y) - _fh, 0.0)
				if dx * dx + dz * dz < CapturePost.FOOT_R * CapturePost.FOOT_R:
					_blocked[y * _side + x] = 1
	for rect in _fob_blockers:
		if _stopped():
			return
		_solid(rect, ALL)
	_house.resize(_side * _side)
	for r in _houses:
		if _stopped():
			return
		_paint(_house, r.grow(EPS), 1)
	for r in _buildings:
		if _stopped():
			return
		_solid(r.grow(_fh + 1.0), 1)
		var entrance := r.grow(SupplyNet.HOUSE_CLEAR + EPS)
		entrance.position.y -= _door
		_paint(_review, entrance, SOUTH)

# Houses use their own conversion rules even when the ground is blocked.
func base_index(cell: Vector2i) -> int:
	return (cell.y * _side + cell.x) * _scale

func refresh_pit_query() -> bool:
	_lock.lock()
	if not _cancelled and not _ready.is_empty():
		can_query = true
	var ready := can_query and not _cancelled
	_lock.unlock()
	return ready

func live_pit_snapshot() -> bool:
	return _pit and can_query and not _stopped()

# A retained snapshot was fenced on the main thread before the task was
# cancelled. Only its immutable raster and foreground terrain cache are read.
func foreground_pit_code(cell: Vector2i, retained := false) -> int:
	if not can_query or not _pit or _scale != 2 or (not retained and _stopped()):
		return 0
	if not Rect2i(Vector2i.ZERO, Vector2i.ONE * _side).has_point(cell):
		return 0
	if not _edge_live.is_empty() and ((cell.x | cell.y) & 1):
		var tile = _edge_live.get(cell / _edge_width)
		if tile != null:
			return tile[(cell.y % _edge_width) * _edge_width + cell.x % _edge_width]
	return edge_answer(cell, true)

func foreground_edge_blocked(cell: Vector2i) -> bool:
	if not can_query or _scale != 2 or _stopped():
		return false
	if not Rect2i(Vector2i.ZERO, Vector2i.ONE * _side).has_point(cell):
		return false
	return edge_answer(cell, true) == BLOCKED

func edge_answer(cell: Vector2i, foreground := false) -> int:
	var k := cell.y * _side + cell.x
	var at := _origin + (Vector2(cell) + Vector2.ONE * 0.5) * _cell
	return _pit_answer(at, k, foreground) if _pit else fob_answer(at, k, foreground)

func mark_fob_obstacles(box: Rect2i, answers: PackedByteArray) -> void:
	for row in range(box.position.y, box.end.y):
		for x in range(box.position.x, box.end.x):
			var k := row * (_side / _scale) + x
			var j := base_index(Vector2i(x, row))
			if _blocked[j] and not _house[j] and answers[k] == 0:
				answers[k] = BLOCKED

func fob_answer(at: Vector2, k: int, foreground := false) -> int:
	if _defense != null and _defense.closed(at):
		return BLOCKED
	if absf(at.x) + _fh + 4.4 > _half or at.y - _fh - 4.4 < -_half or at.y + _door + 3.0 > _half:
		return BLOCKED
	if _house[k]:
		return REVIEW
	if _blocked[k]:
		return BLOCKED
	for z in _zones:
		var d := at.distance_squared_to(Vector2(z.x, z.y))
		if d < (z.z - EPS) * (z.z - EPS):
			return BLOCKED
		if d <= (z.z + EPS) * (z.z + EPS):
			return REVIEW
	var flags := _review[k]
	var ground: int = _terrain.fob(at, _fh, foreground, bool(flags & WATER))
	if ground == BLOCKED:
		return BLOCKED
	if ground == _terrain.FULL_REVIEW:
		return REVIEW
	flags &= ~WATER
	# The expanded entrance includes a thin uncertain border. A proven open
	# door suffices there too. A failed check must retain the native verdict.
	if ground == CLEAR and flags == SOUTH and _alternate_doors:
		return DOOR_ONLY
	if flags:
		return REVIEW
	return ROAD_ONLY if ground == REVIEW else CLEAR

func _pit_sector_possible(rect: Rect2, rot: int) -> bool:
	var lo := rect.position - _spawn
	var hi := rect.end - _spawn
	var x := maxf(0.0,maxf(lo.x,-hi.x))
	var y := maxf(0.0,maxf(lo.y,-hi.y))
	match rot:
		0: return hi.y + EPS >= x
		1: return hi.x + EPS >= y
		2: return -lo.y + EPS >= x
		3: return -lo.x + EPS >= y
	return true

func _pit_obstacles() -> void:
	# Snapped dig cells can touch obstacles beyond the pit's live box.
	for box in _boxes:
		if box.has_area():
			_paint(_review, box.grow(_dig_reach), DIG)
	var hills: TerraceSet = _terrain._hills
	if hills != null:
		var size := Vector2.ONE * TerraceSet.CCELL
		for y in hills._cpx:
			for x in hills._cpx:
				if hills._c[y * hills._cpx + x]:
					var tile := Rect2(hills._lo + Vector2(x, y) * size, size)
					_paint(_review, tile.grow(_dig_reach + Terraces.FOOT + TerraceSet.CELL), DIG)
	for r in _dig_regions:
		_paint(_review, r, DIG)
	for r: Rect2 in _pit_water.dig_candidates:
		_paint(_review, r.grow(EPS), DIG)
	for rot in 4:
		var live := _feet[rot].grow(0.5)
		var ground := _feet[rot].grow(0.25 if _easy else 1.0)
		for box in _boxes:
			if _stopped():
				return
			if box.has_area():
				var rect := Rect2(box.position-live.end,box.size+live.size)
				if _pit_sector_possible(rect.grow(EPS), rot):
					_solid(rect, 1 << rot)
		_mark_reservations(ground, rot)
	for way in _ways:
		if _stopped():
			return
		_paint(_review, Rect2(way[0], Vector2.ZERO).expand(way[1]).grow(_dig_reach + way[2] * 0.5), DIG)
		_mark_way(way[0], way[1], way[2])

# Keep parks and near-touching footprints on the native review path.
func _mark_reservations(ground: Rect2, rot: int) -> void:
	for r: Rect2 in _reservations:
		var rect := Rect2(r.position - ground.end, r.size + ground.size)
		var review := rect.grow(EPS)
		if _pit_sector_possible(review, rot):
			_paint(_review, review, 1 << rot)
			if r.has_area() and not _reservations[r]:
				_paint(_blocked, rect.grow(-EPS), 1 << rot)

func _pit_answer(at: Vector2, k: int, foreground := false) -> int:
	if _defense != null and _defense.closed(at):
		return BLOCKED
	if maxf(absf(at.x), absf(at.y)) > _half - 6.0:
		return BLOCKED
	var d := at - _spawn
	if absf(absf(d.x) - absf(d.y)) < EPS:
		return REVIEW
	var rot := posmod(roundi(atan2(d.x, d.y) / (PI * 0.5)), 4)
	var flag := 1 << rot
	if _blocked[k] & flag:
		return BLOCKED
	var foot := _feet[rot]
	foot.position += at
	foot = foot.grow(0.25 if _easy else 1.0)
	var far := foot.position.abs().max(foot.end.abs())
	if maxf(far.x, far.y) > _half - 3.0 or _terrain.pit_blocked(foot, foreground):
		return BLOCKED
	if _review[k] & flag:
		return REVIEW
	if _review[k] & WATER:
		var water: int = _pit_water.pit_water(at, rot)
		if water != CLEAR:
			return REVIEW if water == _terrain.FULL_REVIEW else water
	return DIG_ONLY if _review[k] & DIG or maxf(far.x, far.y) > _half - TrenchNet.CELL * 1.5 else CLEAR

# TownPlan samples road centre lines at half-width intervals.
func _mark_roads() -> void:
	for road in _roads:
		if _stopped():
			return
		var a: Vector2 = road[0]
		var delta: Vector2 = road[1] - a
		var radius: float = road[2] * 0.5 + (0.0 if _pit else 2.0)
		var steps := maxi(1, ceili(delta.length() / maxf(0.5, radius)))
		if not _pit:
			var pad: float = road[2] * 0.5 + SupplyNet.ROAD_CLEAR + _feet[0].size.x * 0.5
			_paint(_review, Rect2(a, delta).abs().grow(pad + EPS), 1)
		for rot in _feet.size():
			var foot := _feet[rot].grow(radius + ((0.25 if _easy else 1.0) if _pit else 0.0))
			if _pit:
				var segment := Rect2(a, delta).abs()
				var envelope := Rect2(segment.position - foot.end, segment.size + foot.size)
				if not _pit_sector_possible(envelope.grow(EPS), rot):
					continue
			for i in steps + 1:
				var point := a + delta * (float(i) / steps)
				_solid(Rect2(point - foot.end, foot.size), 1 << rot)

# WayField covers finite segments, including their endpoints.
func _mark_way(a: Vector2, b: Vector2, width: float) -> void:
	var segment := b - a
	var length_sq := maxf(segment.length_squared(), 0.000001)
	for rot in 4:
		var foot := _feet[rot]
		var pad := minf(foot.size.x, foot.size.y) * 0.5 + 0.6 if _easy else maxf(foot.size.x, foot.size.y) * 0.5 + 1.0
		var offset := Vector2.ONE * pad
		var u := foot.position + offset if _easy else Vector2.ZERO
		var v := foot.end - offset if _easy else Vector2.ZERO
		var steps := maxi(1, ceili(u.distance_to(v) / 3.0))
		var reach := width * 0.5 + pad
		var rect := Rect2(a, segment).abs().grow(reach + EPS)
		var envelope := Rect2(rect.position - u.max(v), rect.size + u.max(v) - u.min(v))
		if not _pit_sector_possible(envelope, rot):
			continue
		var lo := (rect.position - u.max(v) - _origin) / _cell - Vector2.ONE * 0.5
		var hi := (rect.end - u.min(v) - _origin) / _cell - Vector2.ONE * 0.5
		for y in range(maxi(0, ceili(lo.y)), mini(_side, ceili(hi.y))):
			if _stopped():
				return
			for x in range(maxi(0, ceili(lo.x)), mini(_side, ceili(hi.x))):
				var k := y * _side + x
				var flag := 1 << rot
				if _blocked[k] & flag:
					continue
				var at := _origin + Vector2(x+0.5, y+0.5) * _cell
				var start := at + foot.position + offset if _easy else at
				var end := at + foot.position + foot.size - offset if _easy else at
				for j in steps + 1:
					var point := start.lerp(end, float(j) / steps)
					var t := clampf((point - a).dot(segment) / length_sq, 0.0, 1.0)
					if point.distance_to(a + segment * t) < reach:
						_blocked[k] |= flag
						break
