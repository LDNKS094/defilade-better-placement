extends RefCounted

# The same obstacle pass targets either BuildMask samples or native surface cells.
# Grid cells carry two answers. A wall box can block mines without blocking walls.
const Tool = CommandLayer.Tool
const MINE := 1
const WALL := 2
const BLOCK := MINE | WALL
const POINT := 4
const ROAD := 8
const ROCK := 16
const RUN := 32
const SLAB := 64 # Line windows only.
const KNOWN := 64
const OUTPOST_HOUSE := KNOWN # Confirmed house overlap at the sampled Outpost cell centre.
const CHECK_DUG := 128
const BANK := 128 # Only in surface and line windows.
const EPS := 0.001

var _origin: Vector2
var _step: float
var _width: int
var _bounds: Rect2
var _flags := PackedByteArray()
var _surface := PackedByteArray()
var _stamp := -1
var _line_rocks
var _hall_area := Rect2()
var _axis := PackedInt32Array()
var outpost_ring_water := PackedByteArray()
var _outpost_water_regions: Array[Rect2] = []
var _outpost_water

func rock_index(mask: BuildMask):
	if not Terraces.on or Terraces.cur == null:
		return null
	if _line_rocks == null or _line_rocks._hills != Terraces.cur:
		# Share candidates across query radii. Each test keeps its own radius.
		_line_rocks = mask.command._bf_placement._range_terrain.RockIndex.new(Terraces.cur, Terraces.FOOT + TrenchNet.CELL * 0.75)
	return _line_rocks

func _window(start: Vector2, step: float, size: Vector2i) -> void:
	_origin = start
	_step = step
	_width = size.x
	_bounds = Rect2(start, Vector2(size) * step)
	_flags.resize(size.x * size.y)
	_flags.fill(0)

# Conservative bounds only. The final test keeps each native inclusion rule.
func _clip(rect: Rect2) -> Rect2i:
	if not _bounds.intersects(rect.grow(EPS)):
		return Rect2i()
	var lo := Vector2i(((rect.position - _origin - Vector2.ONE * EPS) / _step).ceil()).max(Vector2i.ZERO)
	var hi := Vector2i(((_bounds.end.min(rect.end + Vector2.ONE * EPS) - _origin) / _step).floor()) + Vector2i.ONE
	hi = hi.min(Vector2i(_width, _flags.size() / _width))
	return Rect2i(lo, hi - lo)

func _mark(rect: Rect2, bit: int) -> void:
	var q := _clip(rect)
	for y in range(q.position.y, q.end.y):
		for k in range(y * _width + q.position.x, y * _width + q.end.x):
			_flags[k] |= bit

func _rectangle(rect: Rect2) -> void:
	var q := _clip(rect)
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			if rect.has_point(_origin + Vector2(x, y) * _step):
				_flags[y * _width + x] |= BLOCK

# CHECK_DUG nominates a trench check. OUTPOST_HOUSE confirms overlap at the cell centre.
func outpost_clearance(game: Node, origin: Vector2, step: float, size: Vector2i, cache) -> PackedByteArray:
	_window(origin, step, size)
	var arena: Arena = game.arena
	var net: SupplyNet = game.supply
	var tr: TrenchNet = game.trench
	const REACH := OutpostPlan.PIT_MAX + 2.0
	var rock_pad := maxf(REACH, OutpostPlan.PIT_MAX + Terraces.FOOT)
	_obstacles(game, REACH, REACH, rock_pad, Tool.OUTPOST, cache)
	if SupplyNet.shut_posts:
		for rect: Rect2 in cache.shut_regions:
			if rect.has_area():
				_mark(rect.grow(cache.OUTPOST_FOOT_RADIUS), RUN)
	for cell in nearby_cells(tr, tr.cells, _bounds.grow(REACH + TrenchNet.CELL)):
		var at := tr.centre_of(cell)
		_mark(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(REACH + TrenchNet.CELL), RUN)
	for rect: Rect2 in tr.holes:
		_mark(rect.grow(REACH), BLOCK)
	for rect: Rect2 in tr.carves:
		_mark(rect.grow(REACH), BLOCK)
	if Terraces.on and Terraces.cur != null:
		for top in Terraces.cur.terraces:
			_mark(top.bounds.grow(REACH), ROCK)

	for house in arena.buildings:
		if not house.fallen:
			_mark(house.rect.grow(cache.OUTPOST_CLEARANCE), BLOCK)
			# Native foot intersects the house grown by 0.8 m. Leave room for _clip's EPS.
			_mark(house.rect.grow(cache.OUTPOST_FOOT_RADIUS + 0.8 - 2 * EPS), OUTPOST_HOUSE)
	var facility_margin := REACH + Facility.exit_lane(Vector3.ZERO).end.length()
	for facility: Facility in net.facilities:
		if is_instance_valid(facility):
			_mark(facility.footprint_rect().grow(facility_margin), BLOCK)
	var team: int = game.command.team
	for base: Fob in net.dug_hosts():
		if not is_instance_valid(base):
			continue
		var centre := Vector2(base.global_position.x, base.global_position.z)
		var rotation := Transform2D(-base.global_rotation.y, centre)
		var footprint := base.traffic_rect().grow(1.0)
		footprint.position -= centre
		_mark((rotation * footprint).grow(REACH), BLOCK)
		if base.team != team or base.outpost != null:
			var at := base.global_position
			_mark(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(OutpostLink.ENEMY_M), BLOCK)
	for gate: Vector3 in net.gates:
		if gate.is_finite():
			_mark(Rect2(Vector2(gate.x, gate.z), Vector2.ZERO).grow(REACH + SupplyNet.GRADE_W), BLOCK)

	var plan := arena.plan
	if plan != null:
		var road_margin := REACH + SupplyNet.ROAD_CLEAR
		for id in plan._batch_near(_bounds.grow(road_margin + plan._batch_max_w * 0.5)):
			# SupplyNet.off_supply_road ignores the map road prefix.
			if id < net._base_roads:
				continue
			var road: TownPlan.Road = plan.roads[id]
			_mark(Rect2(road.a, road.b - road.a).abs().grow(road_margin + road.width * 0.5), ROAD)

	var limit := arena.half - (OutpostPlan.PIT_MAX + 4.0)
	var extent := _bounds.position.abs().max(_bounds.end.abs())
	if maxf(extent.x, extent.y) >= limit:
		for y in size.y:
			var z := origin.y + y * step
			for x in size.x:
				if maxf(absf(origin.x + x * step), absf(z)) >= limit:
					_flags[y * _width + x] |= BLOCK
	var halls := _hall_window(REACH)
	if halls.has_area():
		_mark(halls, RUN)
	for stone: Rect2 in cache.lying_stones:
		_mark(stone.grow(REACH), RUN)
	var clearance := _flags
	_capture_outpost_ring_water(game, clearance.size())
	_flags = PackedByteArray()
	return clearance

# Use native ring points for exact queries. Rectangles only nominate centres.
func _capture_outpost_ring_water(game: Node, count: int) -> void:
	if _outpost_water == null:
		_outpost_water = game.command._bf_placement._range_terrain.new(null, false)
		_outpost_water_regions = _outpost_water.capture_ring_water(0.6 + TrenchNet.DRY)
	outpost_ring_water = PackedByteArray()
	for water: Rect2 in _outpost_water_regions:
		var region := water.grow(OutpostPlan.PIT_MAX)
		var q := _clip(region.grow(EPS))
		if not q.has_area():
			continue
		if outpost_ring_water.is_empty():
			outpost_ring_water.resize(count)
		for y in range(q.position.y, q.end.y):
			for k in range(y * _width + q.position.x, y * _width + q.end.x):
				outpost_ring_water[k] = 1

func _obstacles(game: Node, radius: float, road_pad: float, rock_pad: float, tool: int, cache = null) -> void:
	var arena: Arena = game.arena
	var grid := tool == Tool.MINE or tool == Tool.CWALL or tool == Tool.HMG
	if tool != Tool.HMG:
		# Outpost ring centres reach PIT_MAX - 0.6 and test 0.6 m boxes.
		# The independent pit clearance also reaches exactly PIT_MAX.
		_boxes(arena, OutpostPlan.PIT_MAX + EPS if tool == Tool.OUTPOST else radius, tool, grid)
	if game.supply.points != null:
		for post in game.supply.points.points:
			var at := Vector2(post.at.x, post.at.z)
			_mark(Rect2(at, Vector2.ZERO).grow(CapturePost.FOOT_R + radius), POINT)
	if arena.way != null and arena.way.live():
		# Only supply roads can clear ROAD for Outpost. Map roads still need native review.
		for seg in arena.way.segs:
			var reach: float = seg.w * 0.5 + road_pad
			if reach > 0.0:
				_mark(Rect2(seg.a, seg.b - seg.a).abs().grow(reach), BLOCK if tool == Tool.OUTPOST else ROAD)
	if Terraces.on and Terraces.cur != null:
		_rocks(Terraces.cur, rock_pad)
	var runs: TrenchRuns = game.trench.runs
	if runs != null:
		var run_pad := radius if grid or tool == Tool.OUTPOST else 0.0
		var area := _bounds.grow(run_pad)
		var base := Vector2.ONE * runs.half
		var lo := Vector2i(((area.position + base) / TrenchRuns.TILE).floor())
		var hi := Vector2i(((area.end + base) / TrenchRuns.TILE).floor())
		var check_dug := (tool == Tool.OUTPOST and cache != null
				and SupplyNet.trench_rule_on and SupplyNet.run_rule_on)
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				var id := Vector2i(x, y)
				if not runs._f.has(id):
					continue
				if check_dug:
					# Keep the native ring check for candidates near a dug strip.
					for band: Rect2 in cache.run_strips(runs, id):
						_mark(band.grow(cache.OUTPOST_FOOT_RADIUS), CHECK_DUG | RUN)
				else:
					var tile := Rect2(Vector2(id) * TrenchRuns.TILE - base, Vector2.ONE * TrenchRuns.TILE)
					_mark(tile.grow(run_pad), RUN)

func _boxes(arena: Arena, radius: float, tool: int, grid: bool) -> void:
	var half := 0.85 if tool == Tool.HESCO else radius
	var skip_dead := TrenchNet.dead_box_fix()
	for id in arena.box_indices_in(_bounds.grow(half)):
		var box: Dictionary = arena.boxes[id]
		if skip_dead and box.get("dead", false):
			continue
		if tool == Tool.HESCO and box.get("hesco_line", false):
			continue
		var center: Vector3 = box.center
		var size: Vector3 = box.size
		var rect := Rect2(center.x - size.x * 0.5, center.z - size.z * 0.5, size.x, size.z)
		var q := _clip(rect.grow(half))
		var bit := MINE if grid and box.get("wall", false) else BLOCK
		for y in range(q.position.y, q.end.y):
			for x in range(q.position.x, q.end.x):
				var p := _origin + Vector2(x, y) * _step
				if absf(p.x - center.x) < size.x * 0.5 + half and absf(p.y - center.z) < size.z * 0.5 + half:
					_flags[y * _width + x] |= bit

func _rocks(hills: TerraceSet, radius: float) -> void:
	if hills._px == 0:
		return
	var pad := radius + TerraceSet.CELL
	var area := _bounds.grow(pad)
	var lo := Vector2i(((area.position - hills._lo) / TerraceSet.CCELL).floor()).max(Vector2i.ZERO)
	var hi := Vector2i(((area.end - hills._lo) / TerraceSet.CCELL).floor()).min(Vector2i.ONE * (hills._cpx - 1))
	# Neighbouring coarse cells have overlapping padded footprints. Paint
	# each horizontal run once, keeping gaps between separate runs.
	var size := Vector2.ONE * TerraceSet.CCELL
	for y in range(lo.y, hi.y + 1):
		var x := lo.x
		while x <= hi.x:
			if not hills._c[y * hills._cpx + x]:
				x += 1
				continue
			var first := x
			x += 1
			while x <= hi.x and hills._c[y * hills._cpx + x]:
				x += 1
			var tile := Rect2(hills._lo + Vector2(first, y) * size, size)
			tile.size.x *= x - first
			_mark(tile.grow(pad), ROCK)

func _sync_surface(mask: BuildMask, tr: TrenchNet) -> void:
	if _surface.is_empty():
		_surface.resize(tr.gn * tr.gn)
	if _stamp != mask._key:
		_stamp = mask._key
		_surface.fill(0)

# A thin obstruction or a gap between two obstacles can lie entirely
# between equal base samples. Mark the local cells that might straddle one.
func line_detail(mask, box: Rect2i) -> PackedByteArray:
	var start: Vector2 = mask._origin + (Vector2(box.position) + Vector2.ONE) * BuildMask.CELL_M
	_window(start, BuildMask.CELL_M, box.size)
	var arena: Arena = mask.game.arena
	var reach := 0.95
	if mask._tool == Tool.TRENCH:
		reach = TrenchBrush.width_of(mask._brush_kind) * 0.5 + 0.15
	var pad := reach + BuildMask.CELL_M * 0.5
	for id in arena.box_indices_in(_bounds.grow(pad)):
		var rect: Rect2 = mask._ranges._box_rects[id]
		if rect.has_area():
			_mark(rect.grow(pad), BLOCK)
	for stone: Rect2 in mask._ranges.lying_stones:
		_mark(stone.grow(pad * sqrt(2.0)), BLOCK)
	_mark_banks(mask.game, pad + TrenchNet.DRY)
	return _flags

func _mark_banks(game: Node, radius: float) -> void:
	if CityCanal.here == null and DesertStream.here == null and OasisPool.all.is_empty():
		return
	var terrain = game.command._bf_placement._range_terrain.new(null, false)
	for region: Rect2 in terrain.point_water_regions(_bounds, radius):
		_mark(region, BANK)

# hall_shut tests the centre and four corners. Only query mountains whose
# floor or rock raster overlaps the window, including the corner reach.
func _hall_window(radius: float) -> Rect2:
	var area := Rect2()
	if TrenchNet.hall_works_on:
		for m in HollowMountain.live:
			var size := Vector2(m._tw, m._th).max(Vector2(m._w, m._h) * m._px)
			var region := Rect2(m.mid + Vector2(m._x0, m._z0), size).grow(radius + EPS)
			if region.intersects(_bounds, true):
				area = area.merge(region) if area.has_area() else region
	return area

func _grid_window(mask: BuildMask, tr: TrenchNet, first: Vector2i, end: Vector2i) -> void:
	var w := tr.centre_of(first)
	var half := TrenchNet.CELL * 0.5
	_window(Vector2(w.x, w.z), TrenchNet.CELL, end - first)
	_obstacles(mask.game, half, half, TrenchNet.CELL * 0.75, mask._tool)
	_mark_banks(mask.game, half + 0.3)
	_hall_area = _hall_window(half)

# BuildMask samples and TrenchNet cells are aligned to different grids.
# Cache their axis conversion once per match, without rounding cell boundaries.
func _grid(mask: BuildMask, box: Rect2i, pending: PackedInt32Array) -> void:
	var tr: TrenchNet = mask.game.trench
	if _axis.is_empty():
		_axis.resize(mask._n)
		for i in mask._n:
			var pos := mask._origin.x + (i + 0.5) * BuildMask.CELL_M
			_axis[i] = tr.cell_of(Vector3(pos, 0, pos)).x
	_sync_surface(mask, tr)
	var nest := mask._tool == Tool.HMG
	var snap_enabled := nest and MgNest.lip_on and tr.runs != null
	var first := Vector2i(_axis[box.position.x], _axis[box.position.y]).max(Vector2i.ZERO)
	var end := Vector2i(_axis[box.end.x - 1] + 1, _axis[box.end.y - 1] + 1).min(Vector2i.ONE * tr.gn)
	var built := false
	var bit := WALL if mask._tool == Tool.CWALL else MINE
	for k in pending:
		if snap_enabled:
			var snap: int = mask._nest.answers[k]
			if snap == 0:
				snap = mask._nest.answer(mask.command, k)
			if snap != mask._nest.OPEN:
				mask._asked[k] = snap
				mask._px[k] = 255 if snap == 2 else 0
				continue
		var x := _axis[k % mask._n]
		var y := _axis[k / mask._n]
		var answer := 1
		if x >= 0 and y >= 0 and x < tr.gn and y < tr.gn:
			var id := y * tr.gn + x
			if _surface[id] == 0:
				if not built:
					_grid_window(mask, tr, first, end)
					built = true
				var flags := _flags[(y - first.y) * _width + x - first.x]
				var cell := Vector2i(x, y)
				_surface[id] = KNOWN | _surface_bits(mask, tr, cell, flags)
			if not (_surface[id] & bit):
				answer = 2
		mask._asked[k] = answer
		mask._px[k] = 255 if answer == 2 else 0

# Surface tools test the snapped trench cell, not the cursor sample.
func _surface_bits(mask, tr: TrenchNet, cell: Vector2i, flags: int) -> int:
	if mask._ranges.defense != null:
		var w := tr.centre_of(cell)
		if mask._ranges.defense.closed(Vector2(w.x, w.z)):
			return BLOCK
	return _nest_bits(tr, cell, flags) if mask._tool == Tool.HMG else _grid_bits(mask, tr, cell, flags)

# TrenchNet.can_place_nest checks roads and parapets but ignores ordinary boxes.
func _nest_bits(tr: TrenchNet, cell: Vector2i, flags: int) -> int:
	# Native nest placement distinguishes ramps and hollow mountain floors.
	if flags & ROCK:
		return 0 if tr.can_place_nest(cell) else BLOCK
	if tr.works.has(cell) or tr.wire.has(cell) or tr.mines.has(cell) or tr.traps.has(cell) or tr.nests.has(cell):
		return BLOCK
	var w := tr.centre_of(cell)
	if maxf(absf(w.x), absf(w.z)) > tr.half - TrenchNet.CELL:
		return BLOCK
	if TrenchNet.hall_works_on and ((flags & BANK and OasisPool.by(w, TrenchNet.CELL * 0.5 + 0.3)) or (_hall_area.has_point(Vector2(w.x, w.z)) and tr.hall_shut(w, TrenchNet.CELL * 0.5))):
		return BLOCK
	if (flags & ROAD and tr._on_way(w)) or (flags & POINT and tr._on_point(w, TrenchNet.CELL * 0.5)):
		return BLOCK
	if (tr.cells.has(cell) or flags & RUN) and tr.nest_over_channel(cell):
		return BLOCK
	return BLOCK if tr.parapet_near(w, 1.4) != null else 0

func _grid_bits(mask, tr: TrenchNet, cell: Vector2i, flags: int) -> int:
	if (flags & BLOCK) == BLOCK or tr.cells.has(cell) or tr.works.has(cell):
		return BLOCK
	if tr.wire.has(cell) or tr.mines.has(cell) or tr.traps.has(cell):
		return BLOCK
	var w := tr.centre_of(cell)
	var half := TrenchNet.CELL * 0.5
	if maxf(absf(w.x), absf(w.z)) > tr.half - TrenchNet.CELL or tr._carve_near(w, half):
		return BLOCK
	if flags & POINT and tr._on_point(w, half):
		return BLOCK
	if flags & ROCK and rock_index(mask).near(Vector2(w.x, w.z), TrenchNet.CELL * 0.75 + Terraces.FOOT):
		return BLOCK
	if (flags & BANK and OasisPool.by(w, half + 0.3)) or (_hall_area.has_point(Vector2(w.x, w.z)) and tr.hall_shut(w, half)):
		return BLOCK
	if flags & RUN and not _clear_tile(tr.runs, w) and not tr._runs_clear(cell, TrenchNet.RUNS_SURFACE_CLEAR):
		return BLOCK
	var bits := flags & BLOCK
	if flags & ROAD and tr._on_way(w):
		bits |= WALL if tr.mines_on_road else BLOCK
	if tr.game.walls == null or tr.game.walls.has(cell):
		bits |= WALL
	return bits

# Each bilinear sample is bounded by the four nodes in its own tile.
# Include both copies of a seam. Only uncertain cells need the native 9 x 9 test.
func _clear_tile(runs: TrenchRuns, w: Vector3) -> bool:
	var half := TrenchNet.CELL * 0.5 + EPS
	var p := Vector2(w.x, w.z) + Vector2.ONE * runs.half
	var lo := Vector2i(((p - Vector2.ONE * half) / TrenchRuns.RES).floor()).max(Vector2i.ZERO)
	var hi := Vector2i(((p + Vector2.ONE * half) / TrenchRuns.RES).ceil())
	var first := lo / TrenchRuns.TN
	var last := hi / TrenchRuns.TN
	for j in range(first.y, last.y + 1):
		for i in range(first.x, last.x + 1):
			var tile := Vector2i(i, j)
			if not runs._f.has(tile):
				continue
			var field: PackedFloat32Array = runs._f[tile]
			var off := tile * TrenchRuns.TN
			var a := (lo - off).max(Vector2i.ZERO)
			var b := (hi - off).min(Vector2i.ONE * TrenchRuns.TN)
			for y in range(a.y, b.y + 1):
				var row := y * TrenchRuns.NODES
				for k in range(row + a.x, row + b.x + 1):
					if field[k] < TrenchNet.RUNS_SURFACE_CLEAR + EPS:
						return false
	return true

func sample(mask: BuildMask, pending: PackedInt32Array, box: Rect2i) -> void:
	mask._walking = false
	mask.asked += pending.size()
	if pending.is_empty():
		return
	if mask._tool == Tool.MINE or mask._tool == Tool.CWALL or mask._tool == Tool.HMG:
		_grid(mask, box, pending)
		return
	var start := mask._origin + (Vector2(box.position) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	_window(start, BuildMask.CELL_M, box.size)
	_sample_lines(mask, pending, mask._px, mask._n, box.position)

func sample_edges(mask: BuildMask, pending: PackedInt32Array, pixels: PackedByteArray, start: Vector2, width: int, box: Rect2i) -> void:
	if mask._tool == Tool.MINE or mask._tool == Tool.CWALL:
		var tr: TrenchNet = mask.game.trench
		_sync_surface(mask, tr)
		var bit := WALL if mask._tool == Tool.CWALL else MINE
		var built := false
		var first := Vector2i.ZERO
		for k in pending:
			var p := start + Vector2(k % width, k / width)
			var cell := tr.cell_of(Vector3(p.x, 0, p.y))
			if not tr.in_bounds(cell):
				pixels[k] = 0
				continue
			var id := cell.y * tr.gn + cell.x
			var bits := _surface[id]
			if bits == 0:
				if not built:
					var lo := start + Vector2(box.position)
					var hi := start + Vector2(box.end - Vector2i.ONE)
					first = tr.cell_of(Vector3(lo.x, 0, lo.y)).max(Vector2i.ZERO)
					var end := (tr.cell_of(Vector3(hi.x, 0, hi.y)) + Vector2i.ONE).min(Vector2i.ONE * tr.gn)
					_grid_window(mask, tr, first, end)
					built = true
				var local := cell - first
				bits = KNOWN | _surface_bits(mask, tr, cell, _flags[local.y * _width + local.x])
				_surface[id] = bits
			pixels[k] = 255 if not (bits & bit) else 0
		return
	_window(start + Vector2(box.position), 1.0, box.size)
	_sample_lines(mask, pending, pixels, width, box.position)

func _sample_lines(mask: BuildMask, pending: PackedInt32Array, pixels: PackedByteArray, stride: int, offset: Vector2i) -> void:
	var tr: TrenchNet = mask.game.trench
	var _timing = mask.command._bf_placement._measure(&"line_ground" if _step == BuildMask.CELL_M else &"line_edge")
	var brush := mask._tool == Tool.TRENCH
	var stamp := brush and not TrenchBrush.is_line(mask._brush_kind)
	var crossing: bool = brush and mask.command._bf_crossing_brush(mask._brush_kind)
	var crossing_window = tr._bf_crossing_window(_bounds) if crossing else null
	var stamp_r: float = mask._ranges.stamp_radius(mask._brush_kind) if stamp else 0.0
	var hesco := mask._tool == Tool.HESCO
	var trap := mask._tool == Tool.TANKTRAP
	var radius: float
	var edge: float
	var channel := 0.0
	if brush:
		# Before dragging, both brushes test ground at the sample centre.
		radius = (stamp_r if stamp else TrenchBrush.width_of(mask._brush_kind) * 0.5) + 0.15
		edge = tr.half - TrenchBrush.EDGE
		_ground(tr, radius, mask._tool)
	else:
		var handler = tr.line_handler(mask.command._line_job())
		channel = 0.85 if hesco else (handler.CORE * 0.5 if trap else 0.45)
		radius = 0.95 if hesco else channel + (0.35 if trap else 0.15)
		edge = tr.half - handler.FIELD_LINES.EDGE
		_ground(tr, radius, mask._tool)
		_line_ground(tr, channel, mask._ranges)
		_lines(tr, handler, mask._tool, mask._ranges._lines)
	var bank_radius := radius if hesco else radius + TrenchNet.DRY
	_mark_banks(mask.game, bank_radius)
	if not hesco:
		for stone: Rect2 in mask._ranges.lying_stones:
			_mark(stone.grow(radius * sqrt(2.0)), SLAB)
	var halls := Rect2() if hesco else _hall_window(radius)
	var rocks = rock_index(mask)
	var road_pad := radius - TrenchNet.WAY_SHOULDER
	var water: WaterNet = mask.game.arena.water if hesco else null
	for k in pending:
		var x := k % stride - offset.x
		var y := k / stride - offset.y
		var flags := _flags[y * _width + x]
		var ok := not (flags & BLOCK)
		if ok:
			var p := _origin + Vector2(x, y) * _step
			var w := Vector3(p.x, 0, p.y)
			ok = maxf(absf(p.x), absf(p.y)) <= edge
			if ok and mask._ranges.defense != null:
				ok = not mask._ranges.defense.closed(p)
			if ok and flags & POINT:
				ok = not tr._on_point(w, radius)
			if ok and flags & ROAD and tr._on_way(w, road_pad):
				ok = crossing and not crossing_window.shut(tr.game, p, radius)
			if ok and flags & ROCK:
				ok = not rocks.near(p, radius + Terraces.FOOT)
			if ok and flags & BANK:
				ok = not OasisPool.by(w, bank_radius)
			if ok and flags & SLAB:
				ok = not StoneMonuments.stone_lies(mask.game.arena, w, radius)
			if ok and halls.has_point(p):
				ok = not tr.hall_shut(w, radius)
			if ok and stamp:
				var dist: float = tr.runs.sdf(p.x, p.y)
				ok = dist >= stamp_r + TrenchBrush.EARTH or dist < stamp_r - 0.4
			if ok and not brush and flags & RUN:
				ok = tr.runs.sdf(p.x, p.y) >= channel + TrenchNet.RUNS_SURFACE_CLEAR
			if ok and water != null and not water._sd.is_empty():
				ok = water.edge_at(p) >= 1.2
		if _step == BuildMask.CELL_M:
			mask._asked[k] = 2 if ok else 1
		pixels[k] = 255 if ok else 0

func _ground(tr: TrenchNet, radius: float, tool: int) -> void:
	_obstacles(tr.game, radius, radius - TrenchNet.WAY_SHOULDER, radius, tool)
	for rect in tr.carves:
		_rectangle(rect.grow(radius))
	for rect in tr.holes:
		_rectangle(rect.grow(radius))
	for house in tr.game.arena.buildings:
		if house.fallen or not _bounds.intersects(house.rect):
			continue
		if house.wings.is_empty():
			_rectangle(house.rect)
		else:
			for wing in house.wings:
				_rectangle(wing)

# Work dictionaries also contain synthetic keys for distant line sections.
# Bound cell lookups by the current window, including cells touching its edges.
func nearby_cells(tr: TrenchNet, cells: Dictionary, area: Rect2) -> Array:
	if cells.is_empty():
		return []
	var lo := tr.cell_of(Vector3(area.position.x, 0, area.position.y))
	var hi := tr.cell_of(Vector3(area.end.x, 0, area.end.y))
	var window := Rect2i(lo, hi - lo + Vector2i.ONE).grow(1)
	var found := []
	if cells.size() < window.get_area():
		for cell: Vector2i in cells:
			if window.has_point(cell):
				found.append(cell)
	else:
		for y in range(window.position.y, window.end.y):
			for x in range(window.position.x, window.end.x):
				var cell := Vector2i(x, y)
				if cells.has(cell):
					found.append(cell)
	return found

func _line_ground(tr: TrenchNet, channel: float, cache) -> void:
	for cell in nearby_cells(tr, tr.cells, _bounds):
		_mark_cell(tr, cell)
	for cell in nearby_cells(tr, tr.works, _bounds):
		if String(tr.job_at(cell)).is_empty() and tr.works[cell].get("meta", {}).is_empty():
			_mark_cell(tr, cell)

	var reach := channel + 1.2
	var area := _bounds.grow(reach + EPS)
	for stroke in tr.strokes.values():
		if cache.stroke_bounds.has(stroke.id) and not area.intersects(cache.stroke_bounds[stroke.id], true):
			continue
		for k in stroke.spans.size():
			if not tr.works.has(TrenchNet.section_key(stroke.id, k)):
				continue
			if not TrenchBrush.is_line(stroke.kind):
				_planned_segment(stroke.mid(0), stroke.mid(0), reach)
				continue
			var span: Vector2 = stroke.spans[k]
			var shape := TrenchBrush.piece(stroke.line, stroke.arc, span.x, span.y)
			for i in range(1, shape.size()):
				_planned_segment(shape[i - 1], shape[i], reach)

func _mark_cell(tr: TrenchNet, cell: Vector2i) -> void:
	if not tr.in_bounds(cell):
		return
	var w := tr.centre_of(cell)
	var q := _clip(Rect2(Vector2(w.x, w.z), Vector2.ZERO).grow(TrenchNet.CELL * 0.5))
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			var p := _origin + Vector2(x, y) * _step
			if tr.cell_of(Vector3(p.x, 0, p.y)) == cell:
				_flags[y * _width + x] |= BLOCK

func _planned_segment(a: Vector2, b: Vector2, reach: float) -> void:
	var q := _clip(Rect2(a, b - a).abs().grow(reach))
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			if FrontWorks._seg_dist(_origin + Vector2(x, y) * _step, a, b) < reach:
				_flags[y * _width + x] |= BLOCK

func _lines(tr: TrenchNet, handler, tool: int, lines: Dictionary) -> void:
	if tool == Tool.HESCO:
		for col in handler._cols_near(_bounds.get_center(), _bounds.size.length() * 0.5 + handler.FOOT * 1.5):
			_column(col.at, col.yaw, handler)
		for spot in handler._staked_spots(0, true):
			_column(Vector2(spot.x, spot.y), spot.z, handler)

	for line in tr.lines.values():
		if tool == Tool.TANKTRAP and line.job == TrenchNet.JOB_TRAPS:
			_traps(line, tr, handler.GAP_MIN + handler.CORE_REACH - 0.05)
		var reach := 0.0
		if tool == Tool.WIRE:
			reach = handler.CROWD
		elif line.job == TrenchNet.JOB_WIRE:
			reach = 1.15 if tool == Tool.HESCO else handler.CORE * 0.5 + 1.0
		elif tool == Tool.HESCO and line.job == TrenchNet.JOB_TRAPS:
			reach = 1.6
		elif tool == Tool.HESCO and line.job == DitchLine.JOB:
			reach = 3.0
		if reach > 0 and (not lines.has(line.id) or _bounds.grow(reach).intersects(lines[line.id][0], true)):
			_crowding(line, tr, reach)

func _crowding(line, tr: TrenchNet, reach: float) -> void:
	for i in range(1, line.line.size()):
		var a: Vector2 = line.line[i - 1]
		var b: Vector2 = line.line[i]
		var q := _clip(Rect2(a, b - a).abs().grow(reach))
		for y in range(q.position.y, q.end.y):
			for x in range(q.position.x, q.end.x):
				var p := _origin + Vector2(x, y) * _step
				var foot := Geometry2D.get_closest_point_to_segment(p, a, b)
				if foot.distance_to(p) >= reach:
					continue
				var k := tr._line_section_at(line, line.arc[i - 1] + foot.distance_to(a))
				if k >= 0 and (line.laid[k] == 1 or tr.works.has(TrenchNet.line_key(line.id, k))):
					_flags[y * _width + x] |= BLOCK

func _column(at: Vector2, yaw: float, handler) -> void:
	var q := _clip(Rect2(at, Vector2.ZERO).grow(handler.FOOT * 1.5))
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			var p := _origin + Vector2(x, y) * _step
			if handler._overlap(p, 0.0, at, yaw) > handler.OVERLAP_SLACK:
				_flags[y * _width + x] |= BLOCK

func _traps(line, tr: TrenchNet, reach: float) -> void:
	var spots: PackedVector3Array = line.data.get("spots", PackedVector3Array())
	var sections: Dictionary = line.data.get("by_k", {})
	var cut: Dictionary = line.data.get("cut", {})
	for k: int in sections:
		if k < 0 or k >= line.laid.size():
			continue
		if line.laid[k] == 0 and not tr.works.has(TrenchNet.line_key(line.id, k)):
			continue
		for j: int in sections[k]:
			if cut.has(j):
				continue
			var p := Vector2(spots[j].x, spots[j].y)
			var q := _clip(Rect2(p, Vector2.ZERO).grow(reach))
			for y in range(q.position.y, q.end.y):
				for x in range(q.position.x, q.end.x):
					if p.distance_to(_origin + Vector2(x, y) * _step) < reach:
						_flags[y * _width + x] |= BLOCK
