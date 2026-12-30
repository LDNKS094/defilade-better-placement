extends RefCounted

# A native mask may have several separate circles. Work on one missing box at a time.
const Tool = CommandLayer.Tool
const STEP := BuildMask.CELL_M
const BLOCK := 1
const CELL := 2
const BANK := 8
const ROCK := 16
const TURN := 32
const DEFAULT_CLEAR := 64
const RIGHT_CLEAR := 128
var _r
var _origin: Vector2
var _width: int
var _flags: PackedByteArray

var _box: Rect2i
var _mode := BLOCKED
var _near: Array = []
var _single: Fob
var _solo: bool
var _water_review: bool
var _terrain
var _banks_ready := false
var _banks
var _min_side: float
var _reach: float
var _arena_half: float
var _force_id: int
enum { BLOCKED, DOCKS, FACILITY }

func prepare(mask: BuildMask, raster, box: Rect2i) -> void:
	var _timing = mask.command._bf_placement._measure(&"footprint_setup")
	_r = raster
	_flags = raster._flags
	_origin = raster._origin
	_width = raster._width
	_box = box
	_prepare(mask)
	_r = null

func _circle(at: Vector3, radius: float) -> void:
	var q: Rect2i = _r._clip(Rect2(Vector2(at.x, at.z), Vector2.ZERO).grow(radius))
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			var p := _origin + Vector2(x, y) * STEP
			if at.distance_to(Vector3(p.x, 0, p.y)) < radius:
				_flags[y * _width + x] |= BLOCK

func _common(mask: BuildMask, half: float, road_pad: float) -> void:
	var arena: Arena = mask.game.arena
	var net: SupplyNet = mask.game.supply
	var grid = _r._grid
	if net.points != null:
		for post in net.points.points:
			var p := Vector2(post.at.x, post.at.z)
			var q: Rect2i = _r._clip(Rect2(p, Vector2.ZERO).grow(CapturePost.FOOT_R + half))
			for y in range(q.position.y, q.end.y):
				for x in range(q.position.x, q.end.x):
					var w := _origin + Vector2(x, y) * STEP
					if CapturePoints.ground_error(mask.game, Vector3(w.x, 0, w.y), half) != "":
						_flags[y * _width + x] |= BLOCK
	var plan := arena.plan
	if plan != null:
		for id in range(net._base_roads, plan.roads.size()):
			var road = plan.roads[id]
			var pad: float = road.width * 0.5 + road_pad
			var q: Rect2i = _r._clip(Rect2(road.a, road.b - road.a).abs().grow(pad))
			for y in range(q.position.y, q.end.y):
				for x in range(q.position.x, q.end.x):
					if plan._seg_distance(_origin + Vector2(x, y) * STEP, road.a, road.b) < pad:
						_flags[y * _width + x] |= BLOCK

# A factory can use any tested heading. The inscribed circle blocks all of
# them. Keep uncertain corners and cells with all cardinal exits blocked.
var _exits := PackedByteArray()
var _lanes: Array[Rect2] = []

func _start_factory(lane: Rect2) -> void:
	_exits.resize(_flags.size())
	_exits.fill(0)
	_lanes.clear()
	for d in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
		var half: Vector2 = (d.abs() * lane.size.y + d.orthogonal().abs() * lane.size.x) * 0.5
		_lanes.append(Rect2(d * lane.get_center().y - half, half * 2).grow(0.001))

func _lane_block(rect: Rect2) -> void:
	if not Facility.lane_on:
		return
	for i in 4:
		var q: Rect2i = _r._overlap(rect, _lanes[i])
		for y in range(q.position.y, q.end.y):
			for k in range(y * _width + q.position.x, y * _width + q.end.x):
				_exits[k] |= 1 << i

func _pad_block(rect: Rect2, h: float) -> void:
	var q: Rect2i = _r._clip(rect.grow(h))
	for y in range(q.position.y, q.end.y):
		for x in range(q.position.x, q.end.x):
			var p := _origin + Vector2(x, y) * STEP
			var d := p.distance_squared_to(p.clamp(rect.position, rect.end))
			_flags[y * _width + x] |= BLOCK if d < h * h else TURN

func _factory_obstacle(other: Node3D, rect: Rect2, checks, h: float, pad: bool) -> void:
	if other.has_meta("bp_tool") and checks._oblique(other):
		_r._grid._mark(rect.grow(rect.size.length() + _lanes[0].end.length()), TURN)
		return
	_lane_block(rect)
	if pad:
		_pad_block(rect.grow(1.0), h)

func _prepare(mask: BuildMask) -> void:
	var g = mask.game
	var net: SupplyNet = g.supply
	var arena: Arena = g.arena
	var tool := mask._tool
	var team := mask._team
	_mode = BLOCKED
	_near.clear()
	_single = null
	if tool == Tool.DOCKS:
		if DocksVisual.enabled() and arena.water != null and not arena.water.rivers.is_empty():
			_mode = DOCKS
		return
	if (tool in [Tool.HELIPAD, Tool.SILO] and not net.tech_open(team)) or (tool == Tool.SILO and not NukeStrike.offered()):
		return
	var factory := tool == Tool.FACTORY
	var kind: int = CommandLayer.TOOL_FACILITY[tool]
	var h: float = Facility.PAD[kind] * 0.5
	var foot := Rect2(-h, -h, 2 * h, 2 * h)
	var clear := foot.grow(SupplyNet.BASE_CLEAR + 1.0)
	var lane := Facility.exit_lane(Vector3.ZERO)
	var grid = _r._grid
	var reach := maxf(lane.end.length(), Facility.shed_ground(Vector3.ZERO, kind).end.length())
	var checks = mask.command._bf_placement._checks
	if factory:
		_start_factory(lane)
	if Facility.shed_ground_on:
		_r._trenches(g.trench, foot.grow(1.0), mask._ranges)
		if factory:
			for k in _flags.size():
				if _flags[k] != 0:
					_flags[k] = TURN
	var extent: Rect2 = _r._bounds.grow(reach)
	for house in arena.buildings:
		if house.fallen or not extent.intersects(house.rect):
			continue
		_near.append(house)
		if factory:
			_lane_block(house.rect)
			if Facility.shed_ground_on:
				_pad_block(house.rect.grow(1.0), h)
		elif Facility.shed_ground_on:
			_r._block(house.rect.grow(1.0), foot)
	_common(mask, h, SupplyNet.ROAD_CLEAR + h)
	var shed := Facility.shed_ground(Vector3.ZERO, kind)
	_terrain = null
	_banks_ready = false
	mask._scheduler.sites.apply(mask, grid, reach, shed, self)
	if factory:
		_banks = factory_banks(mask, grid, shed)
	for rect: Rect2 in mask._ranges.shut_regions:
		if rect.has_area():
			grid._mark(Rect2(rect.position - shed.end, rect.size + shed.size), TURN)
	if OldStones.on and Facility.shed_ground_on:
		var stand := foot.merge(shed).grow(OldStones.ROOM)
		for rect: Rect2 in mask._ranges.stone_rects.values():
			grid._mark(Rect2(rect.position - stand.end, rect.size + stand.size), TURN)
	if Facility.shed_ground_on and Facility.STAKED_GROUND.on:
		var stakes := foot.grow(1.0)
		for rect: Rect2 in mask._ranges.staked_regions:
			grid._mark(Rect2(rect.position - stakes.end, rect.size + stakes.size), TURN)
	var force_id := net.ally_force(team)
	var hosts: Array[Fob] = []
	var host_area: Rect2 = _r._bounds.grow(Facility.NEAR_BASE + STEP)
	var doors := tool in [Tool.BARRACKS, Tool.MEDIC_TENT] and Fob.fix_on()
	var local: bool = checks._needs_local_axes(net, tool)
	for base: Fob in net.fobs:
		if not is_instance_valid(base):
			continue
		var at := base.global_position
		if base.team == team and base.built and base.hp > 0 and SupplyNet.counts_for(int(base.force), force_id):
			if host_area.grow(Facility.house_more(base)).has_point(Vector2(at.x, at.z)):
				hosts.append(base)
		var rect := Facility.base_ground(base)
		var dp := base.delivery_point()
		if factory:
			_factory_obstacle(base, rect, checks, h, Facility.shed_ground_on and base.hp > 0)
			_pad_block(Rect2(Vector2(dp.x, dp.z), Vector2.ZERO), clear.size.x * 0.5)
		elif local:
			grid._mark(rect.grow(reach * 1.5), TURN)
			grid._mark(Rect2(Vector2(dp.x, dp.z), Vector2.ZERO).grow(clear.size.x), TURN)
		else:
			if Facility.shed_ground_on and base.hp > 0:
				_r._block(rect.grow(1.0), foot)
			_r._point(Vector2(dp.x, dp.z), clear)
			if doors:
				var blocked := base.traffic_rect().grow(2.0)
				blocked.position.y -= h + 4.0
				grid._rectangle(blocked)
	if factory:
		for post in net.posts:
			if is_instance_valid(post):
				_factory_obstacle(post, post.traffic_rect(), checks, h, false)
	for other: Facility in net.facilities:
		if not is_instance_valid(other):
			continue
		if other.kind == Facility.Kind.DOCKS:
			grid._rectangle(other.footprint_rect().grow(h + 3.0))
		else:
			_circle(other.global_position, (Facility.PAD[kind] + Facility.PAD[other.kind]) * 0.5 + 3)
		if factory:
			_factory_obstacle(other, other.footprint_rect(), checks, h, false)
		if other.kind == Facility.Kind.FACTORY:
			grid._mark(other.footprint_rect().grow(reach + h * 1.5), TURN)
	_solo = Facility.stands_alone(kind)
	if hosts.is_empty() and not _solo:
		return
	_single = hosts[0] if hosts.size() == 1 else null
	if _single != null and not _has_house_room(_single):
		_circle(_single.global_position, _single.pad() * 0.5 + h + 3)
	# The native WaterNet distance-field path also checks factory exit lanes.
	_water_review = Facility.shed_water_on and arena.water != null and arena.water.has_water()
	_min_side = arena.half - 8.0
	_arena_half = arena.half
	_reach = reach
	_force_id = force_id
	_mode = FACILITY

func _has_house_room(host: Fob) -> bool:
	return Facility.house_room and host.house != null and host.house.b != null

# Keep this independent of the per-cell flags. A blocked exit can require
# testing other headings even when one heading already passed preheating.
static func factory_banks(mask: BuildMask, grid, shed: Rect2):
	var bp = mask.command._bf_placement
	var probe = bp._checks.terrace.BankProbe.new(bp._range_terrain)
	var rivers: WaterNet = mask.game.arena.water
	if not Terraces.on or not SupplyNet.rock_rule_on or Terraces.cur == null or (rivers != null and rivers.has_water()):
		return probe
	var radius := shed.position.abs().max(shed.end.abs()).length()
	var bounds: Rect2 = grid._bounds.grow(radius + STEP * 0.5)
	probe.bounds = bounds
	var water = bp._range_terrain.new(null, false, Rect2(-0.5, -0.5, 1, 1))
	for area: Rect2 in water.capture_facility_water(bounds):
		if area.intersects(bounds, true):
			probe.areas.append(area)
	return probe

func mark_terrain(mask: BuildMask, grid, reach: float, shed: Rect2) -> void:
	if not Terraces.on or not SupplyNet.rock_rule_on or Terraces.cur == null:
		return
	grid._rocks(Terraces.cur, reach + Terraces.FOOT + 0.5)
	for top in Terraces.cur.terraces:
		grid._mark(top.bounds, ROCK)
	var rivers: WaterNet = mask.game.arena.water
	if Facility.shed_water_on and rivers != null and rivers.has_water():
		return
	if CityCanal.here == null and OasisPool.all.is_empty() and DesertStream.here == null and DesertStream.brooks.is_empty():
		return
	# rock_error takes shed_ground. Enclose all headings, including the
	# factory coverage headings and footprints rotated by a local base.
	var corner := shed.position.abs().max(shed.end.abs())
	var radius := corner.length() + 0.1
	var envelope := Rect2(-Vector2.ONE * radius, Vector2.ONE * (2.0 * radius))
	var water = mask.command._bf_placement._range_terrain.new(null, false, envelope)
	for rect: Rect2 in water.capture_facility_water(grid._bounds.grow(0.05)):
		grid._mark(rect.grow(0.05), BANK)

func step(mask: BuildMask, pending: PackedInt32Array, index: int, until: int, paused: bool) -> int:
	var _timing = mask.command._bf_placement._measure(&"footprint_cells")
	var g = mask.game
	var tool := mask._tool
	var team := mask._team
	var factory := tool == Tool.FACTORY
	var kind: int = CommandLayer.TOOL_FACILITY[tool]
	var h: float = Facility.PAD[kind] * 0.5 if _mode == FACILITY else 0.0
	var previous_buildings = g.get_meta("bp_mask_buildings", null) if g.has_meta("bp_mask_buildings") else null
	var previous_turn = g.get_meta("bp_facility_turn", null) if g.has_meta("bp_facility_turn") else null
	var scoped := false
	if _mode == FACILITY:
		g.set_meta("bp_mask_buildings", _near)
		if factory:
			g.set_meta("bp_facility_turn", mask._angles)
		else:
			scoped = mask.command._bf_placement._checks.begin_sample(g, tool)
	while index < pending.size() and Time.get_ticks_usec() < until and (paused or not g._idle_spent()):
		var k := pending[index]
		var ok := false
		if _mode == FACILITY:
			ok = _answer(mask, k, factory, kind, h)
		elif _mode == DOCKS:
			var p: Vector2 = mask._sampling._point(mask, k)
			ok = (mask._ranges.defense == null or not mask._ranges.defense.closed(p)) and DocksVisual.placement_error(g, Vector3(p.x, 0, p.y), team).is_empty()
		mask._asked[k] = 2 if ok else 1
		mask._px[k] = 255 if ok else 0
		index += 1
	if _mode == FACILITY:
		g.set_meta("bp_mask_buildings", previous_buildings)
		if factory or scoped:
			g.set_meta("bp_facility_turn", previous_turn)
	return index

func _answer(mask: BuildMask, k: int, factory: bool, kind: int, h: float) -> bool:
	var x := k % mask._n - _box.position.x
	var y := k / mask._n - _box.position.y
	var offset := y * _width + x
	var flags := _flags[offset]
	if flags & BLOCK:
		return false
	var p := _origin + Vector2(x, y) * STEP
	if mask._ranges.defense != null and mask._ranges.defense.closed(p):
		return false
	var w := Vector3(p.x, 0, p.y)
	var edge := maxf(absf(p.x), absf(p.y))
	if kind == Facility.Kind.HELIPAD and Terraces.on and SupplyNet.ground_y(w) > 0.1:
		return false
	if edge > _min_side:
		return false
	var review := _water_review or _solo or (flags & (CELL | TURN)) != 0
	if not _solo:
		var host := _single if is_instance_valid(_single) else Facility.host_for(mask.game, w, mask._team, Facility.NEAR_BASE, _force_id)
		if host == null or Facility.base_gap(host, w) > Facility.NEAR_BASE:
			return false
		if w.distance_to(host.global_position) < host.pad() * 0.5 + h + 3:
			if not _has_house_room(host):
				return false
			# Native placement applies the house clearance exception and door checks.
			review = true
	if factory:
		# A cached heading must still have its corresponding exit.
		if ((flags & DEFAULT_CLEAR) and (_exits[offset] & 2)) or ((flags & RIGHT_CLEAR) and (_exits[offset] & 1)):
			review = true
		review = review or _exits[offset] == 15 or edge + _reach >= _arena_half
	if not review and flags & (ROCK | BANK):
		# A single, unturned lowland pad only has its terrain gate left.
		# Tops require the native room, slope and access checks.
		if not factory and Terraces.on and SupplyNet.rock_rule_on and Terraces.cur != null and Terraces.cur.terrace_at(p) == null:
			var ground := Facility.shed_ground(w, kind)
			if _terrain == null:
				var shed := Facility.shed_ground(Vector3.ZERO, kind)
				_terrain = mask.command._bf_placement._range_terrain.new(null, false, shed)
			if flags & BANK:
				if not _banks_ready:
					_terrain.capture_basin_water()
					_banks_ready = true
				var water: int = _terrain.basin_water(p)
				if water == 1 or (water == _terrain.FULL_REVIEW and OasisPool.in_way(ground, 0.5)):
					return false
			return not (flags & ROCK) or not _terrain.ground_rock(ground)
		review = true
	if not review:
		return true
	return mask._angles.query(w, mask, _banks) if factory else Facility.placement_error(mask.game, w, mask._team, kind).is_empty()
