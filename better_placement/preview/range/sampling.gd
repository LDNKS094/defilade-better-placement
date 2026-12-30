extends RefCounted

const Tool = CommandLayer.Tool
enum GroundResult { NATIVE, CLEAR, BLOCKED, WATER_RING }
var _batch
var _large
var _outpost_ring_at := Vector3.INF
var _outpost_auto := false
var _outpost_area := Rect2i()
var _outpost_missing := Rect2i()
var _outpost_flags := PackedByteArray()
var _outpost_ring_water := PackedByteArray()
var _crossing_frame := -1
var _crossing_window

# Quick tools publish a complete disc. Only queue uncached cells, once each.
var _pending := PackedInt32Array()
var _index := 0
var _queued_windows: Array[Rect2i] = []
var _window_cells := PackedInt32Array()
var _window_index := 0
var _window_offset := Vector2i.ZERO

func prepare(mask: BuildMask, box: Rect2i) -> void:
	var _timing = mask.command._bf_placement._measure(&"range_samples")
	_index = 0
	_pending.clear()
	var left := mask._n
	var right := 0
	for j in range(box.position.y, box.end.y):
		var row := j * mask._n
		for k in range(row + box.position.x, row + box.end.x):
			if mask._cand[k] == 0:
				continue
			if mask._asked[k] == 0:
				_pending.append(k)
				left = mini(left, k - row)
				right = maxi(right, k - row)
			else:
				mask._px[k] = 255 if mask._asked[k] == 2 else 0
	if mask.command._bf_placement._diagnostics != null:
		mask.command._bf_placement._diagnostics.samples(_pending.size())
	mask._walking = not _pending.is_empty()
	if not mask._walking:
		return
	var large: bool = mask._tool in mask._ranges.LARGE
	if _batch == null:
		_batch = mask.command._bf_placement._range_batch.new()
	var top := _pending[0] / mask._n
	var bottom := _pending[-1] / mask._n
	var area := Rect2i(left, top, right - left + 1, bottom - top + 1)
	if large:
		if _large == null:
			_large = mask.command._bf_placement._large_range.new()
		_large.sample(mask, _batch, _pending, area)
	else:
		_batch.sample(mask, _pending, area)

func pit_dependencies_changed(mask: BuildMask, changes: Array[Rect2]) -> bool:
	var queued: Array[Rect2i] = _queued_windows.duplicate()
	if _large != null:
		_large.append_pit_windows(queued)
	for box: Rect2i in queued:
		var world := Rect2(mask._origin + Vector2(box.position) * BuildMask.CELL_M, Vector2(box.size) * BuildMask.CELL_M)
		var dependency := world.grow(mask._ranges._reach + BuildMask.CELL_M)
		for change: Rect2 in changes:
			if dependency.intersects(change):
				return true
	return false

func queue_windows(boxes: Array) -> void:
	_queued_windows.append_array(boxes)

func windows_pending() -> bool:
	return not _queued_windows.is_empty()

func cancel_windows() -> void:
	if windows_pending():
		_queued_windows.clear()
		_window_cells.clear()
		_window_index = 0
		if _large != null:
			_large._facilities = null
			_large.cancel_pit()

func step_windows(mask: BuildMask, until: int, paused: bool) -> void:
	while windows_pending() and Time.get_ticks_usec() < until and (paused or not mask.game._idle_spent()):
		_step_window(mask, until, paused)

func _step_window(mask: BuildMask, until: int, paused: bool) -> void:
	if _window_cells.is_empty():
		if _batch == null:
			_batch = mask.command._bf_placement._range_batch.new()
		if _large == null:
			_large = mask.command._bf_placement._large_range.new()
		var box: Rect2i = _queued_windows.front()
		var left := box.end.x
		var right := box.position.x
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var k := y * mask._n + x
				if mask._cand[k] == 0:
					continue
				if mask._asked[k] == 0:
					_window_cells.append(k)
					left = mini(left, x)
					right = maxi(right, x)
				else:
					mask._px[k] = 255 if mask._asked[k] == 2 else 0
		if _window_cells.is_empty():
			_queued_windows.pop_front()
			return
		if not mask._background and mask.command._bf_placement._diagnostics != null:
			mask.command._bf_placement._diagnostics.samples(_window_cells.size())
		var top := _window_cells[0] / mask._n
		var bottom := _window_cells[-1] / mask._n
		var area := Rect2i(left, top, right - left + 1, bottom - top + 1)
		if mask._tool == Tool.BUNKER_FORT:
			_window_offset = area.position
			_large.begin_fort(_batch, mask._origin + Vector2.ONE * BuildMask.CELL_M * 0.5, BuildMask.CELL_M, area)
		elif mask._tool == Tool.TANKPIT:
			_large.begin_pit(mask, _batch, _window_cells, area)
		else:
			_large.prepare_facility(mask, _batch, area)
		_window_index = 0
	if mask._tool == Tool.TANKPIT:
		if _large.step_pit(mask, until, paused):
			_window_cells.clear()
			_queued_windows.pop_front()
		return
	var advanced: int
	if mask._tool == Tool.BUNKER_FORT:
		advanced = _large._fort(mask, _window_cells, mask._px, mask._n, _window_offset, _window_index, until)
	else:
		advanced = _large._facilities.step(mask, _window_cells, _window_index, until, paused)
	mask.asked += advanced - _window_index
	_window_index = advanced
	if _window_index == _window_cells.size():
		_window_cells.clear()
		_window_index = 0
		_queued_windows.pop_front()
		_large._facilities = null

func local_edges(mask) -> bool:
	if mask._tool == Tool.TRENCH:
		return TrenchBrush.is_line(mask._brush_kind)
	return mask._tool in [Tool.BUNKER_FORT, Tool.MINE, Tool.CWALL, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO]

func sample_edges(mask, pending: PackedInt32Array, pixels: PackedByteArray, start: Vector2, width: int, box: Rect2i, index: int) -> int:
	if mask._tool == Tool.BUNKER_FORT:
		var until: int = Time.get_ticks_usec() + mask.VISIBLE_US
		if index == 0:
			_large.begin_fort(_batch, start, 1.0, box)
		return _large._fort(mask, pending, pixels, width, box.position, index, until)
	_batch.sample_edges(mask, pending, pixels, start, width, box)
	return pending.size()

func next() -> int:
	if _index == _pending.size():
		return -1
	_index += 1
	return _pending[_index - 1]

func _point(mask: BuildMask, k: int) -> Vector2:
	return mask._origin + (Vector2(k % mask._n, k / mask._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M

func resolve(mask: BuildMask, cell: int) -> void:
	var p := _point(mask, cell)
	var ok := query(mask, Vector3(p.x, 0, p.y))
	mask._asked[cell] = 2 if ok else 1
	mask._px[cell] = 255 if ok else 0

func query(mask, at: Vector3) -> bool:
	if mask._tool == Tool.FACTORY:
		mask._dirty = true
		return not CommandLayer.DEFEND_LINE.closed(mask.game, at, mask._team) and mask._angles.query(at, mask)
	var c: CommandLayer = mask.command
	var p := Vector2(at.x, at.z)
	if mask._tool == Tool.HMG:
		var site := c.trench.nest_lip(at, c.team)
		if not site.is_empty():
			return site.ok and not CommandLayer.DEFEND_LINE.closed(c.game, site.at, c.team)
		var cell := c.trench.cell_of(at)
		return not CommandLayer.DEFEND_LINE.closed(c.game, c.trench.centre_of(cell), c.team) and c.trench.can_place_nest(cell)
	if mask._tool == Tool.TANKPIT:
		return _pit_clear(mask, at)
	if mask._tool == Tool.OUTPOST:
		if _outpost_auto:
			# A trench search only applies at its own site. Automatic fast sampling excludes ruins.
			var search = c.op_place().search
			if search != null and at.distance_to(search.at) <= mask._ranges.SEARCH_RADIUS:
				return outpost_clear(c, mask._ranges, at)
			if not mask._ranges.reachable(at):
				return false
			match _open_ground(mask, p):
				GroundResult.BLOCKED:
					return false
				GroundResult.WATER_RING:
					return outpost_clear(c, mask._ranges, at, false, true)
				GroundResult.CLEAR:
					return (not CommandLayer.DEFEND_LINE.closed(c.game, at, c.team)
							and OutpostLink.pick_why(c.game, at, c.team, null).is_empty())
			return outpost_clear(c, mask._ranges, at, true)
		return outpost_clear(c, mask._ranges, at)
	if c.area_tool():
		return c._area_error(at) in ["", "NOT ENOUGH SUPPLY"]

	# Check ground only. The live stroke still owns its path, overlaps and cost.
	if c.brush_active():
		if not TrenchBrush.is_line(mask._brush_kind):
			return c._stamp_ok(c._stamp_at(p))
		var radius := TrenchBrush.width_of(mask._brush_kind) * 0.5 + 0.15
		var tr := c.trench
		if CommandLayer.DEFEND_LINE.closed(c.game, at, c.team) or maxf(absf(p.x), absf(p.y)) > tr.half - TrenchBrush.EDGE:
			return false
		if mask._tool == Tool.TRENCH and c._bf_crossing_brush(mask._brush_kind) and tr._on_way(at, radius - TrenchNet.WAY_SHOULDER):
			var frame := Engine.get_process_frames()
			if _crossing_frame != frame:
				_crossing_frame = frame
				_crossing_window = tr._bf_crossing_window(Rect2(p, Vector2.ZERO))
			var arena: Arena = tr.game.arena
			return (not _crossing_window.shut(tr.game, p, radius) and arena.building_at(at) == null
					and not OasisPool.by(at, radius + TrenchNet.DRY) and not tr.hall_shut(at, radius)
					and not StoneMonuments.stone_lies(arena, at, radius))
		return not tr.blocked_at(at, radius)
	return c._can_place(c.trench.cell_of(at))

# Each candidate keeps its automatic heading while the live ghost turns.
# TankPit allows at most one failed excavation cell. Adjacent ground
# samples share most of their snapped trench cells, including on turns.
func dig_clear(mask, at: Vector3, yaw := INF, team := -1) -> bool:
	if team < 0:
		team = mask._team
	if not is_finite(yaw):
		yaw = TankPit._yaw_for(mask.game, at, team)
	var cells: Dictionary = mask._ranges.dig_cells
	var tr: TrenchNet = mask.game.trench
	var dims := TankPit.dims_for(team, mask.game)
	var failed := false
	for cell in TankPit._site_plan(tr, at, yaw, dims):
		if not cells.has(cell):
			cells[cell] = tr.can_place(cell)
		if not cells[cell]:
			if failed:
				return false
			failed = true
	return true

func _pit_clear(mask, at: Vector3, _team := -1) -> bool:
	var timing = mask.command._bf_placement._measure(&"pit_clear")
	var game: Node = mask.game
	if _team < 0:
		_team = mask._team
	var arena: Arena = game.arena
	var trench: TrenchNet = game.trench
	if CommandLayer.DEFEND_LINE.closed(game, at, _team):
		return false
	if absf(at.x) > arena.half - 6.0 or absf(at.z) > arena.half - 6.0:
		return false
	var yaw := TankPit._yaw_for(game, at, _team)
	var dims := TankPit.dims_for(_team, game)
	var foot := TankPit.footprint(at, yaw, dims)
	var rect := foot.grow(1.0)
	var mid := Vector3(rect.get_center().x, 0, rect.get_center().y)
	var radius := maxf(rect.size.x, rect.size.y) * 0.5
	if not CapturePoints.ground_error(game, mid, radius).is_empty():
		return false
	if not arena.ground_free(foot.grow(0.25) if TankPit.easy_place else rect, 0):
		return false
	var way = arena.get("way")
	if way != null and way.live():
		if TankPit.easy_place:
			var hw := minf(foot.size.x, foot.size.y) * 0.5 + 0.6
			var a := foot.position + Vector2.ONE * hw
			var b := foot.end - Vector2.ONE * hw
			var steps := maxi(1, ceili(a.distance_to(b) / 3.0))
			for i in steps + 1:
				if way.covers(a.lerp(b, float(i) / steps), hw):
					return false
		elif way.covers(Vector2(at.x, at.z), radius):
			return false
	if trench.on_carve(at):
		return false
	for pit: TankPit in game.pits:
		if is_instance_valid(pit) and pit.carve.grow(0.5 if TankPit.easy_place else 2.0).intersects(rect):
			return false
	var live := rect.grow(-0.5)
	for id in arena._near_boxes(mid, radius, arena.boxes.size()):
		var box: Dictionary = arena.boxes[id]
		if box.dead:
			continue
		var size := Vector2(box.size.x, box.size.z)
		if live.intersects(Rect2(Vector2(box.center.x, box.center.z) - size * 0.5, size)):
			return false
	return not (SupplyNet.trench_rule_on and game.supply._on_trench(rect)) and dig_clear(mask, at, yaw, _team)

func reset_outpost(mask) -> void:
	var g: Node = mask.game
	_outpost_area = Rect2i()
	_outpost_missing = Rect2i()
	_outpost_auto = (mask._ranges.selected == 0 and mask._ranges._ruins.is_empty()
			and g.supply.rts_conquest != null and g.survival == null
			and g.campaign == null and g.trench_mode == null)

# One window per sampler. Keep the native time-sliced walk and upstream check.
func _open_ground(mask: BuildMask, p: Vector2) -> GroundResult:
	var cell := Vector2i(((p - mask._origin) / BuildMask.CELL_M).floor())
	if not _outpost_area.has_point(cell):
		for box: Rect2i in mask._cells:
			if box.has_point(cell):
				var area := box
				if _outpost_missing.has_point(cell):
					area = box.intersection(_outpost_missing)
				if _batch == null:
					_batch = mask.command._bf_placement._range_batch.new()
				var origin := _point(mask, area.position.y * mask._n + area.position.x)
				_outpost_flags = _batch.outpost_clearance(mask.game, origin, BuildMask.CELL_M, area.size, mask._ranges)
				_outpost_ring_water = _batch.outpost_ring_water
				_outpost_area = area
				break
		if not _outpost_area.has_point(cell):
			return GroundResult.NATIVE
	var local := cell - _outpost_area.position
	var index := local.y * _outpost_area.size.x + local.x
	var flags := _outpost_flags[index]
	var water_ring := not _outpost_ring_water.is_empty() and _outpost_ring_water[index] != 0
	# A centre check cannot rule out a cave or a fallen slab on the ring.
	# Box candidates only cover the grid centre and its rounding margin.
	var centre := _point(mask, cell.y * mask._n + cell.x)
	if p.distance_to(centre) >= _batch.EPS * 0.5:
		return GroundResult.WATER_RING
	if flags & _batch.OUTPOST_HOUSE:
		return GroundResult.BLOCKED
	var at := Vector3(p.x, 0, p.y)
	if flags & _batch.ROAD:
		var margin: float = SupplyNet.ROAD_CLEAR + mask._ranges.OUTPOST_FOOT_RADIUS * 0.75
		if not mask.game.supply.off_supply_road(at, margin):
			return GroundResult.BLOCKED
		flags &= ~_batch.ROAD
	if flags & _batch.CHECK_DUG:
		var r: float = mask._ranges.OUTPOST_FOOT_RADIUS
		# Match the native footprint's fixed sampling origin.
		if mask.game.supply._on_trench(Rect2(p.x - r, p.y - r, r * 2, r * 2)):
			return GroundResult.BLOCKED
		flags &= ~_batch.CHECK_DUG
	if flags & _batch.ROCK and Terraces.on and Terraces.cur != null:
		var supply: SupplyNet = mask.game.supply
		if supply.ground_y(at) > 0.1:
			return GroundResult.BLOCKED
		var rocks = _batch.rock_index(mask)
		for pt: Vector2 in supply._ring_points(at, OutpostPlan.PIT_MAX - 0.6):
			if rocks.near(pt, Terraces.FOOT + 0.6):
				return GroundResult.BLOCKED
		flags &= ~_batch.ROCK
	if water_ring:
		# A wet ring sample rules out an unsnapped site even when other
		# obstacles still need review. A dry ring only settles water.
		for pt: Vector2 in mask.game.supply._ring_points(at, OutpostPlan.PIT_MAX - 0.6):
			var result: int = _batch._outpost_water.basin_water(pt)
			if result == 1:
				return GroundResult.BLOCKED
			if result == _batch._outpost_water.FULL_REVIEW:
				return GroundResult.WATER_RING
	if flags != 0:
		# All nominated bank samples passed. RUN can still hide a cave,
		# trench or fallen stone that a centre test would miss.
		return GroundResult.WATER_RING if flags & _batch.RUN else GroundResult.NATIVE
	var water: WaterNet = mask.game.arena.water
	if water != null and water.has_water() and not water.rect_dry(
			Rect2(p, Vector2.ZERO).grow(OutpostPlan.PIT_MAX + 2.0), WaterNet.HULL_KEEP):
		return GroundResult.NATIVE
	return GroundResult.CLEAR

func outpost_clear(c: CommandLayer, cache, at: Vector3, ground_screened := false, full_ring := false) -> bool:
	if CommandLayer.DEFEND_LINE.closed(c.game, at, c.team):
		return false
	var ui = c.op_place()
	var p: Vector3 = ui.snap(at)
	# Keep native eligibility for ruins and explicit links outside the cached candidates.
	if (cache.selected == 0 or cache.links.has(cache.selected)) and Outpost.ruin_at(c.game, at, c.team) == null:
		if not (ground_screened and p == at) and not cache.reachable(p):
			return false
		if OutpostLink.pit_blocked(c.game, p):
			return false
		# Only the automatic ground pass has already screened the rock ring.
		if not full_ring and (ground_screened or not (Terraces.on and Terraces.cur != null)):
			_outpost_ring_at = p
	var clear: bool = ui.why(p) in ["", "NOT ENOUGH SUPPLY"]
	_outpost_ring_at = Vector3.INF
	return clear

func outpost_needs_ring(game: Node, at: Vector3) -> bool:
	if at != _outpost_ring_at:
		return true
	var trench: TrenchNet = game.trench
	const REACH := OutpostPlan.PIT_MAX + 0.01
	if (trench.runs != null and trench.runs.tile_d(at, REACH) < INF) or trench.blocked_at(at, REACH):
		return true
	# blocked_at only looks for a building at its centre, regardless of radius.
	for p: Vector2 in game.supply._ring_points(at, OutpostPlan.PIT_MAX - 0.6):
		if game.arena.building_at(Vector3(p.x, 0, p.y)) != null:
			return true
	return false
