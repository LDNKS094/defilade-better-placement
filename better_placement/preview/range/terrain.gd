extends RefCounted

# Detached numerical fields only. WaterNet and Terraces are scene nodes.
var _water := PackedFloat32Array()
var _origin: float
var _width: int
var _hills: TerraceSet
var _old_rect: bool
var _ruins := []
var _reachable := {}
var _apron: Vector2
var _base: Rect2

const FULL_REVIEW := 3
const WATER_EPS := 0.003
const WATER_BUCKET := 32.0
var _water_offsets := PackedVector2Array()
var _pit_origins := PackedVector2Array()
var _pit_offsets: Array[PackedVector2Array] = []
var _pit_canals: Array[Array] = []
var pit_candidates: Array[Rect2] = []
var dig_candidates: Array[Rect2] = []
var _water_samples: Rect2
var _pool_reach: float
var _rock_sample_reach: float
var _stream_reach: float
var _ponds := {}
var _causeways := {}
var _fort_rock_offsets := PackedVector2Array()
var _stream_bins := {}
var _stream_centres := {}
var _stream_points := PackedVector2Array()
var _stream_normals := PackedVector2Array()
var _stream_widths := PackedFloat32Array()
var _brook_segments := {}
var _canals: Array[Rect2] = []
var _canal_cuts: Array[Rect2] = []
const TOP_MASK := TerraceSet.B_LEVEL | TerraceSet.B_FLANK | TerraceSet.B_RAMP
var _top_parts: Array[TopPart] = []

var _rocks: RockIndex
var _front_rocks: RockIndex

func _init(mask, pit: bool, water_foot := Rect2()) -> void:
	if water_foot.has_area():
		_base = water_foot
		_prepare_water_samples()
		return
	if mask == null:
		return
	var game = mask.game
	var water: WaterNet = game.arena.water
	if water != null and water.has_water() and (pit or game.supply.river != null):
		_water = water._sd.duplicate()
		_origin = water._origin
		_width = water._n
		if not pit:
			var at: Vector3 = game.supply._apron_at(Vector3.ZERO, mask._team)
			_apron = Vector2(at.x, at.z)
	if Terraces.on and (pit or SupplyNet.rock_rule_on):
		_copy_hills(Terraces.cur)
		if not pit:
			_base = game.supply.base_ground(Vector3.ZERO, mask._team)
			if SupplyNet.top_room_on:
				for part: Array in game.supply.base_parts(Vector3.ZERO, mask._team):
					_prepare_top_part(part[0], 0.0 if part[1] else SupplyNet.TOP_EDGE, 2.0, part[1])
			else:
				_prepare_top_part(_base, 0.0, 3.0, true)
			_prepare_water_samples()

func _prepare_water_samples(pad := 0.5) -> void:
	var count := Vector2i((_base.size / 3.0).ceil().max(Vector2.ONE))
	var step := _base.size / Vector2(count)
	_pool_reach = step.length() * 0.5 + pad
	_rock_sample_reach = 0.5 + Terraces.FOOT + step.length() * 0.5
	_stream_reach = _pool_reach + 0.5
	for y in count.y:
		for x in count.x:
			_water_offsets.append((Vector2(x, y) + Vector2.ONE * 0.5) * step)
	_water_samples = Rect2(_base.position + _water_offsets[0], _water_offsets[-1] - _water_offsets[0])
	# Try a real sample near the middle first. The native result is an OR.
	var middle := (count.y / 2) * count.x + count.x / 2
	var first := _water_offsets[0]
	_water_offsets[0] = _water_offsets[middle]
	_water_offsets[middle] = first

class TopPart:
	var footprint: Rect2
	var padding: float
	var mask: int
	var xs := PackedFloat32Array()
	var ys := PackedFloat32Array()
	var samples := PackedVector2Array()
	var columns := {}
	var front_columns := {}

# Keep the native spacing and rounding for each footprint independently.
func _prepare_top_part(footprint: Rect2, padding: float, step: float, roomy: bool) -> void:
	var part := TopPart.new()
	part.footprint = footprint
	part.padding = padding
	part.mask = TOP_MASK | (TerraceSet.B_LIP if roomy else 0)
	var size := footprint.grow(padding).size
	var nx := maxi(2, ceili(size.x / step) + 1)
	var ny := maxi(2, ceili(size.y / step) + 1)
	for x in nx:
		part.xs.append(size.x * float(x) / float(nx - 1))
	for y in ny:
		part.ys.append(size.y * float(y) / float(ny - 1))
	for dy in part.ys:
		for dx in part.xs:
			part.samples.append(Vector2(dx, dy))
	_top_parts.append(part)

# rock_near also tests polygons and ramp geometry after its grid lookup.
func _copy_hills(source: TerraceSet) -> void:
	_old_rect = UserArgs.args.has("--oldrockrect")
	_hills = TerraceSet.new()
	_rocks = RockIndex.new(_hills)
	_front_rocks = RockIndex.new(_hills)
	_hills._px = source._px
	_hills._lo = source._lo
	_hills._cpx = source._cpx
	_hills._r = source._r.duplicate()
	_hills._c = source._c.duplicate()
	_hills.shut = source.shut.duplicate(true)
	for t in source.terraces:
		var copy := TerraceSet.Terrace.new()
		copy.bounds = t.bounds
		copy.outline = t.outline.duplicate()
		copy.level = t.level
		copy.id = t.id
		copy.ramps.assign(t.ramps)
		_reachable[t.id] = source.reachable(t)
		_hills.terraces.append(copy)
	for ramp in source.ramps:
		var copy := TerraceSet.Ramp.new()
		for key in ["head", "n_out", "t_ch", "shear", "run", "run_perp", "hw_foot", "hw", "lip_v_min"]:
			copy.set(key, ramp.get(key))
		_hills.ramps.append(copy)
	for site in source.sites:
		_ruins.append([site.terrace, site.rect().grow(2.0)])

# Only capture methods touch scene water. The worker and foreground read
# the same immutable geometry, with no shared mutable query cache.
func capture_fob_water(net: SupplyNet, team: int, half: float) -> Array[Rect2]:
	var regions: Array[Rect2] = []
	if _hills != null:
		regions.append_array(capture_basin_water())
	if SupplyNet.canal_roads_on and not net.game.arena.canal_cuts.is_empty():
		var foot := Rect2(-Vector2.ONE * half, Vector2.ONE * half * 2.0)
		var stand := net.base_ground(Vector3.ZERO, team).merge(foot)
		for cut: Rect2 in net.game.arena.canal_cuts:
			_canal_cuts.append(_review_centres(cut, stand))
		regions.append_array(_canal_cuts)
	return regions

# OasisPool.in_way uses this geometry regardless of the caller’s terrain gate.
func capture_facility_water(bounds: Rect2) -> Array[Rect2]:
	# A facility can rotate its sample grid. Bound its reach by the native
	# maximum for a three-metre step on each axis before pruning stream bins.
	_pool_reach = 0.5 + Vector2(3.0, 3.0).length() * 0.5
	_stream_reach = _pool_reach + 0.5
	_water_samples = _base
	return capture_basin_water(bounds)

# OasisPool.by tests one point and an unshrunk canal square. Only
# nominate cells here, leaving the actual shore test to the live query.
func point_water_regions(bounds: Rect2, radius: float) -> Array[Rect2]:
	_pool_reach = radius
	_stream_reach = radius + 0.5
	_water_samples = Rect2()
	var regions := _capture_pools(true)
	regions.append_array(_capture_stream(bounds))
	regions.append_array(_capture_canals(bounds, Rect2().grow(radius)))
	return regions

# TrenchNet.blocked_at tests a point against banks and an unshrunk canal square.
func capture_ring_water(radius: float, include_canals := true) -> Array[Rect2]:
	_pool_reach = radius
	_stream_reach = radius + 0.5
	_water_offsets.append(Vector2.ZERO)
	var regions := _capture_pools(false)
	regions.append_array(_capture_stream(Rect2()))
	if include_canals:
		regions.append_array(_capture_canals(Rect2(), Rect2().grow(radius)))
	return regions

func capture_basin_water(bounds := Rect2()) -> Array[Rect2]:
	var regions: Array[Rect2] = []
	regions.append_array(_capture_pools(bounds.has_area()))
	regions.append_array(_capture_stream(bounds))
	regions.append_array(_capture_canals(bounds, _base.grow(-0.1)))
	return regions

func _capture_canals(bounds: Rect2, ground: Rect2) -> Array[Rect2]:
	var regions: Array[Rect2] = []
	if CityCanal.here != null:
		var box := _review_centres(CityCanal.box, ground)
		var feeder := _review_centres(CityCanal.feeder.grow(16.0), ground)
		for run: Array in CityCanal.here.runs:
			var water := Rect2(run[0], Vector2.ZERO).expand(run[1]).grow(float(run[2]) + CityCanal.KERB)
			var candidate := _review_centres(water, ground)
			if bounds.has_area():
				# A rotated shed can touch the canal and its broad-phase
				# box at different points. Keep the entire run for previews.
				regions.append(candidate)
				continue
			for limit in [box, feeder]:
				var region: Rect2 = candidate.intersection(limit)
				if region.has_area():
					_canals.append(region)
	regions.append_array(_canals)
	return regions

# A quarter turn swaps the grid axes but preserves the sampling radius.
# Share one bank index over the union of the four sample windows.
func capture_pit_water(grounds: Array[Rect2]) -> void:
	# The digging grid snaps to trench centres and needs a wider dry bank.
	# Use the full water buckets even when a bucket is dry for the smaller pad.
	var cover := grounds[0]
	for ground in grounds:
		cover = cover.merge(ground)
	cover = cover.grow(TrenchNet.CELL * 0.5)
	_pool_reach = TrenchNet.CELL * 0.5 + TrenchNet.DRY
	_stream_reach = _pool_reach + 0.5
	_water_samples = cover
	dig_candidates = _capture_pools(true)
	dig_candidates.append_array(_capture_stream(Rect2(), true))
	dig_candidates.append_array(_capture_canals(Rect2(), cover.grow(_pool_reach)))
	_canals = []
	if TrenchNet.hall_works_on:
		for m in HollowMountain.live:
			# floor_at uses one-metre texels, wet_or_rock uses m._px.
			var extent := Vector2(m._tw, m._th).max(Vector2(m._w, m._h) * m._px)
			var hall := Rect2(m.mid + Vector2(m._x0, m._z0), extent)
			dig_candidates.append(_review_centres(hall.grow(TrenchNet.CELL * 0.5), cover))
	var samples := Rect2()
	for ground in grounds:
		_base = ground
		_water_offsets = PackedVector2Array()
		# Arena.ground_free(r, 0) calls OasisPool.in_way(r, 0.3).
		_prepare_water_samples(0.3)
		samples = _water_samples if _pit_offsets.is_empty() else samples.merge(_water_samples)
		_pit_origins.append(ground.position)
		_pit_offsets.append(_water_offsets)
		_canals = []
		pit_candidates.append_array(_capture_canals(Rect2(), ground.grow(-0.1)))
		_pit_canals.append(_canals)
	_water_samples = samples
	pit_candidates.append_array(_capture_pools(false))
	pit_candidates.append_array(_capture_stream(Rect2()))

func pit_water(at: Vector2, rot: int) -> int:
	return _sample_banks(at, _pit_origins[rot], _pit_offsets[rot], _pit_canals[rot])

func _capture_pools(regions_only: bool) -> Array[Rect2]:
	var regions: Array[Rect2] = []
	var samples := _water_samples
	for pool: OasisPool in OasisPool.all:
		if pool.ground < 1.0:
			var radius := maxf(pool.half.x, pool.half.y) * 1.6 + _pool_reach
			var region := _review_centres(Rect2(pool.mid, Vector2.ZERO).grow(radius), samples)
			if not regions_only:
				_index_water(_ponds, region, [pool.mid, pool.half, pool._c(), pool.basin, pool.bay.duplicate(), radius])
			regions.append(region)
		if pool is OasisLake and absf(pool.ground) < 1.5:
			for stone: Rect2 in (pool as OasisLake).stone:
				var causeway := stone.grow(1.5)
				var centres := _review_centres(causeway, samples)
				if not regions_only:
					_index_water(_causeways, centres.grow(WATER_EPS), causeway.grow(WATER_EPS))
				regions.append(centres)
	return regions

func _capture_stream(bounds: Rect2, candidates_only := false) -> Array[Rect2]:
	var regions_only := candidates_only or bounds.has_area()
	var regions: Array[Rect2] = []
	var stream := DesertStream.here
	if stream == null and OasisPool.all.is_empty():
		return regions
	var samples := _water_samples
	var square := Vector2.ONE * DesertStream.SQUARE
	if stream != null and candidates_only:
		for key: Vector2i in stream._squares:
			regions.append(_review_centres(Rect2(Vector2(key) * square, square), samples))
	elif stream != null and regions_only:
		# The native lookup only considers the bucket at the sample point.
		# Mark occupied buckets conservatively without building answer data.
		var sample_bounds := Rect2(bounds.position + samples.position, bounds.size + samples.size).grow(WATER_EPS)
		var first := Vector2i((sample_bounds.position / square).floor())
		var last := Vector2i((sample_bounds.end / square).floor())
		for y in range(first.y, last.y + 1):
			for x in range(first.x, last.x + 1):
				var key := Vector2i(x, y)
				if stream._squares.has(key):
					regions.append(_review_centres(Rect2(Vector2(key) * square, square), samples))
	elif stream != null:
		_stream_points = stream.line.duplicate()
		_stream_widths = stream.half.duplicate()
		for i in _stream_points.size():
			var down: Vector2 = stream.down(i)
			_stream_normals.append(Vector2(-down.y, down.x))
		for key: Vector2i in stream._squares:
			var origin := Vector2(key) * square
			var bucket = _stream_square(stream._squares[key], origin + square * 0.5)
			if bucket is int and bucket == 2:
				continue
			_stream_bins[key] = bucket
			var region := _review_centres(Rect2(origin, square), samples)
			regions.append(region)
			# _main_stream also examines adjacent squares at floating-point ties.
			var margin := Vector2.ONE * (2.0 * WATER_EPS)
			var lo := Vector2i(((region.position - margin) / WATER_BUCKET).floor())
			var hi := Vector2i(((region.end + margin) / WATER_BUCKET).floor())
			for y in range(lo.y, hi.y + 1):
				for x in range(lo.x, hi.x + 1):
					_stream_centres[Vector2i(x, y)] = true
	for brook: Array in DesertStream.brooks:
		if not brook[3]:
			continue
		var brook_bounds: Rect2 = (brook[0] as Rect2).grow(_stream_reach)
		if bounds.has_area() and not _review_centres(brook_bounds, samples).intersects(bounds, true):
			continue
		var line: PackedVector2Array = brook[1]
		var widths: PackedVector2Array = brook[2]
		for i in range(line.size() - 1):
			var a := line[i]
			var b := line[i + 1]
			var delta := (b - a).abs()
			var span := maxi(1, ceili(minf(delta.x, delta.y) / DesertStream.SQUARE))
			var radius := widths[i].x + _stream_reach
			for j in span:
				var start := a.lerp(b, float(j) / span)
				var end := a.lerp(b, float(j + 1) / span)
				var strip := Rect2(start, Vector2.ZERO).expand(end).grow(radius).intersection(brook_bounds)
				if strip.has_area():
					var region := _review_centres(strip, samples)
					if not regions_only:
						_index_water(_brook_segments, region, [a, b, radius, brook_bounds])
					regions.append(region)
	return regions

func _review_centres(water: Rect2, footprint: Rect2) -> Rect2:
	return Rect2(water.position - footprint.end, water.size + footprint.size)

func _index_water(index: Dictionary, region: Rect2, value: Variant) -> void:
	var lo := Vector2i(((region.position - Vector2.ONE * WATER_EPS) / WATER_BUCKET).floor())
	var hi := Vector2i(((region.end + Vector2.ONE * WATER_EPS) / WATER_BUCKET).floor())
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			var key := Vector2i(x, y)
			if not index.has(key):
				index[key] = []
			index[key].append(value)

func _rect_water(at: Vector2, regions: Array[Rect2]) -> int:
	var result := 2
	for region in regions:
		if region.grow(-WATER_EPS).has_point(at):
			return 1
		if region.grow(WATER_EPS).has_point(at):
			result = FULL_REVIEW
	return result

# Squared-distance differences are affine. Discard a sample only if the
# centre winner is closer throughout the square, with a margin for ties.
# Preserve the native index order for all remaining samples.
func _stream_square(members: PackedInt32Array, centre: Vector2) -> Variant:
	var nearest := -1
	var distance := INF
	for i in members:
		var d := centre.distance_squared_to(_stream_points[i])
		if d < distance:
			distance = d
			nearest = i
	var keep := PackedInt32Array()
	var all_wet := true
	var all_dry := true
	for i in members:
		var delta := (_stream_points[i] - _stream_points[nearest]).abs()
		var swing := (delta.x + delta.y) * DesertStream.SQUARE
		if centre.distance_squared_to(_stream_points[i]) - distance > swing + 0.1:
			continue
		keep.append(i)
		var normal := _stream_normals[i]
		var span := (absf(normal.x) + absf(normal.y)) * DesertStream.SQUARE * 0.5
		var middle := absf((centre - _stream_points[i]).dot(normal))
		var limit := _stream_widths[i] + _stream_reach
		all_wet = all_wet and middle + span < limit - WATER_EPS
		all_dry = all_dry and middle - span > limit + WATER_EPS
	if all_wet:
		return 1
	if all_dry:
		return 2
	return keep

func _main_stream(at: Vector2) -> int:
	var scaled := at / DesertStream.SQUARE
	var cell := Vector2i(scaled.floor())
	# The closest point is chosen within the native square only.
	var round_off := WATER_EPS / DesertStream.SQUARE
	var lo := Vector2i((scaled - Vector2.ONE * round_off).floor())
	var hi := Vector2i((scaled + Vector2.ONE * round_off).floor())
	if lo != hi:
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				if _stream_bins.has(Vector2i(x, y)):
					return FULL_REVIEW
	var members = _stream_bins.get(cell)
	if members == null:
		return 2
	if members is int:
		return members
	var best := -1
	var distance := INF
	var second := INF
	for i: int in members:
		var d := at.distance_squared_to(_stream_points[i])
		if d < distance:
			second = distance
			distance = d
			best = i
		elif d < second:
			second = d
	var shore := absf((at - _stream_points[best]).dot(_stream_normals[best])) - _stream_widths[best] - _stream_reach
	if absf(shore) <= WATER_EPS or second - distance <= 0.08:
		return FULL_REVIEW
	return 1 if shore < 0.0 else 2

func _pool_shore(p: Vector2, pool: Array) -> float:
	var d: Vector2 = p - pool[0]
	var axis: Vector2 = pool[2]
	var half: Vector2 = pool[1]
	var q := Vector2(d.dot(axis), d.dot(Vector2(-axis.y, axis.x)))
	if pool[3]:
		var e := q.abs() - half
		return e.max(Vector2.ZERO).length() + minf(maxf(e.x, e.y), 0.0)
	var u := q / half
	var rho := u.length()
	var a := atan2(u.y, u.x)
	var edge := 1.0
	var bay: PackedVector2Array = pool[4]
	for i in bay.size():
		edge += bay[i].x * sin(a * float(i + 2) + bay[i].y)
	return (rho - edge) * (q.length() / rho if rho > 0.001 else minf(half.x, half.y))

func basin_water(at: Vector2) -> int:
	return _sample_banks(at, _base.position, _water_offsets, _canals)

# Only the main-thread fort sampler may reorder samples. The two tests
# favour different offsets and never reuse a verdict at a new position.
func prioritize_fort_hits() -> void:
	_fort_rock_offsets = _water_offsets.duplicate()

func _prefer(offsets: PackedVector2Array, hit: Vector2) -> void:
	if hit != offsets[0]:
		var i := offsets.find(hit)
		offsets[i] = offsets[0]
		offsets[0] = hit

func _wet_hit(offsets: PackedVector2Array, hit: Vector2) -> int:
	if not _fort_rock_offsets.is_empty():
		_prefer(offsets, hit)
	return 1

func _sample_banks(at: Vector2, origin: Vector2, offsets: PackedVector2Array, canals: Array[Rect2]) -> int:
	var result := _rect_water(at, canals)
	if result == 1:
		return result
	var key := Vector2i((at / WATER_BUCKET).floor())
	var ponds: Array = _ponds.get(key, [])
	var brooks: Array = _brook_segments.get(key, [])
	var causeways: Array = _causeways.get(key, [])
	var stream_near := _stream_centres.has(key)
	if not stream_near and ponds.is_empty() and brooks.is_empty() and causeways.is_empty():
		return result
	var start := at + origin
	for offset in offsets:
		var p := start + offset
		if stream_near:
			var stream := _main_stream(p)
			if stream == 1:
				return _wet_hit(offsets, offset)
			if stream == FULL_REVIEW:
				result = FULL_REVIEW
		for brook: Array in brooks:
			var bounds: Rect2 = brook[3]
			if not bounds.grow(WATER_EPS).has_point(p):
				continue
			var shore := Geometry2D.get_closest_point_to_segment(p, brook[0], brook[1]).distance_to(p) - float(brook[2])
			if shore < -WATER_EPS and bounds.grow(-WATER_EPS).has_point(p):
				return _wet_hit(offsets, offset)
			if shore <= WATER_EPS:
				result = FULL_REVIEW
		for pool: Array in ponds:
			var radial := p.distance_to(pool[0]) - float(pool[5])
			if radial > WATER_EPS:
				continue
			var shore := _pool_shore(p, pool) - _pool_reach
			if maxf(radial, shore) < -WATER_EPS:
				return _wet_hit(offsets, offset)
			if shore <= WATER_EPS:
				result = FULL_REVIEW
		for causeway: Rect2 in causeways:
			if causeway.has_point(p):
				result = FULL_REVIEW
	return result

func _edge(p: Vector2) -> float:
	var x := (p.x - _origin) / WaterNet.CELL - 0.5
	var z := (p.y - _origin) / WaterNet.CELL - 0.5
	var i := floori(x)
	var j := floori(z)
	if i < 0 or j < 0 or i >= _width - 1 or j >= _width - 1:
		return WaterNet.SD_RANGE
	var k := j * _width + i
	return lerpf(lerpf(_water[k], _water[k+1], x-i),
			lerpf(_water[k+_width], _water[k+_width+1], x-i), z-j)

func _wet(r: Rect2, pad: float) -> bool:
	return _edge(r.position) < pad or _edge(r.end) < pad or _edge(r.get_center()) < pad \
			or _edge(Vector2(r.end.x, r.position.y)) < pad or _edge(Vector2(r.position.x, r.end.y)) < pad

class RockIndex:
	var _hills: TerraceSet
	# Edge distance varies by at most the tile half-diagonal. All radii include FOOT.
	const TILE := 10.0
	const DIAG := TILE * 0.707107 + 0.001 # Half-diagonal plus rounding margin
	const FULL := [true]
	var _empty := [false, PackedVector2Array(), []]
	var _tiles := {}
	var _shared_reach: float

	func _init(hills: TerraceSet, shared_reach := 0.0) -> void:
		_shared_reach = shared_reach
		_hills = hills

	func _tile(id: Vector2i, radius: float) -> Array:
		var c := (Vector2(id) + Vector2.ONE * 0.5) * TILE
		var outer := (radius + DIAG) * (radius + DIAG)
		var minimum := Terraces.FOOT if _shared_reach > 0.0 else radius
		var inner := (minimum - DIAG) * (minimum - DIAG)
		var edges := PackedVector2Array()
		for t in _hills.terraces:
			if not t.bounds.grow(radius + DIAG).has_point(c):
				continue
			if Geometry2D.is_point_in_polygon(c, t.outline):
				return FULL
			var a := t.outline[-1]
			for b in t.outline:
				var d := c.distance_squared_to(Geometry2D.get_closest_point_to_segment(c, a, b))
				if d < inner:
					return FULL
				if d <= outer:
					edges.append(a)
					edges.append(b)
				a = b
		var ramps := []
		for r in _hills.ramps:
			var v := r.v_of(c)
			if v < r.lip_v_min - radius - DIAG or v > r.run_perp + radius + DIAG:
				continue
			if absf(r.u_of(c)) <= maxf(r.hw_foot, r.hw) + radius + DIAG * (1 + absf(r.shear)):
				ramps.append(r)
		return _empty if edges.is_empty() and ramps.is_empty() else [false, edges, ramps]

	func near(p: Vector2, radius: float) -> bool:
		var id := Vector2i((p / TILE).floor())
		var reach := maxf(radius, _shared_reach)
		var key := Vector3(id.x, id.y, reach)
		if not _tiles.has(key):
			_tiles[key] = _tile(id, reach)
		var tile: Array = _tiles[key]
		if tile[0]:
			return true
		var edges: PackedVector2Array = tile[1]
		for i in range(0, edges.size(), 2):
			if p.distance_squared_to(Geometry2D.get_closest_point_to_segment(p, edges[i], edges[i + 1])) < radius * radius:
				return true
		for r: TerraceSet.Ramp in tile[2]:
			if r.contains(p, radius):
				return _coarse(p, radius)
		for poly in _hills.shut:
			if Geometry2D.is_point_in_polygon(p, poly):
				return _coarse(p, radius)
		return false

	# A padded ramp can reach beyond its rasterized slot. Keep the native grid gate.
	func _coarse(p: Vector2, radius: float) -> bool:
		var pad := Vector2.ONE * (radius + TerraceSet.CELL)
		var hi := _hills._cpx - 1
		var lo := Vector2i(((p - pad - _hills._lo) / TerraceSet.CCELL).floor()).clampi(0, hi)
		var end := Vector2i(((p + pad - _hills._lo) / TerraceSet.CCELL).floor()).clampi(0, hi)
		for j in range(lo.y, end.y + 1):
			for i in range(lo.x, end.x + 1):
				if _hills._c[j * _hills._cpx + i]:
					return true
		return false

# The live range sampler stays on the main thread. Bind the live terrain once per
# arena instead of copying its rasters for each base and edge window.
func ground_rock(r: Rect2) -> bool:
	if not Terraces.on or Terraces.cur == null:
		return false
	if _hills != Terraces.cur:
		_hills = Terraces.cur
		_old_rect = UserArgs.args.has("--oldrockrect")
		_rocks = RockIndex.new(_hills)
	return _rock(r)

func _rock(r: Rect2, foreground := false) -> bool:
	var rocks := _front_rocks if foreground else _rocks
	if _hills._px == 0:
		return false
	var pad := 0.5 + Terraces.FOOT
	if not rocks.near(r.get_center(), pad + r.size.length() * 0.5):
		return false
	if _old_rect:
		return true
	if _rock_sample_reach > 0.0 and r.size == _base.size and _pit_offsets.is_empty():
		# The fixed footprint uses the same 3 m subdivision and 0.5 m clearance.
		var samples := _water_offsets if _fort_rock_offsets.is_empty() else _fort_rock_offsets
		for offset in samples:
			if rocks.near(r.position + offset, _rock_sample_reach):
				if not _fort_rock_offsets.is_empty():
					_prefer(samples, offset)
				return true
		return false
	var cells := Vector2i((r.size / 3.0).ceil())
	var step := r.size / Vector2(cells)
	var reach := pad + step.length() * 0.5
	for j in cells.y:
		for i in cells.x:
			if rocks.near(r.position + Vector2(i+0.5, j+0.5) * step, reach):
				return true
	return false

func pit_blocked(foot: Rect2, foreground := false) -> bool:
	return (not _water.is_empty() and _wet(foot, Arena.WATER_MARGIN)) or (_hills != null and _rock(foot, foreground))

# Neighbouring footprints with the same x reuse most sampled raster rows.
# Each row stores its common masked height, or zero if the samples disagree.
class TopColumn:
	const UNKNOWN := 255
	var indices := PackedInt32Array()
	var levels := PackedByteArray()

func _room(part: TopPart, rect: Rect2, top: TerraceSet.Terrace, foreground: bool) -> bool:
	var columns := part.front_columns if foreground else part.columns
	var column: TopColumn = columns.get(rect.position.x)
	if column == null:
		column = TopColumn.new()
		for dx in part.xs:
			var x := (rect.position + Vector2(dx, 0)).x
			var col := floori((x - _hills._lo.x) / TerraceSet.CELL)
			if col < 0 or col >= _hills._px:
				return false
			column.indices.append(col)
		column.levels.resize(_hills._px)
		column.levels.fill(TopColumn.UNKNOWN)
		columns[rect.position.x] = column
	for dy in part.ys:
		var y := (rect.position + Vector2(0, dy)).y
		var j := floori((y - _hills._lo.y) / TerraceSet.CELL)
		if j < 0 or j >= _hills._px:
			return false
		if column.levels[j] == TopColumn.UNKNOWN:
			var off := j * _hills._px
			var level: int = _hills._r[off + column.indices[0]] & part.mask
			for col in column.indices:
				if (_hills._r[off + col] & part.mask) != level:
					level = 0
					break
			column.levels[j] = level
		if column.levels[j] != top.level:
			return false
	return true

# Project the whole footprint onto both ramp axes before testing individual samples.
func _blocks_lane(part: TopPart, rect: Rect2, top: TerraceSet.Terrace) -> bool:
	var c := rect.get_center()
	var half := rect.size * 0.5
	for ri: int in top.ramps:
		var ramp: TerraceSet.Ramp = _hills.ramps[ri]
		var v := ramp.v_of(c)
		var reach := half.dot(ramp.n_out.abs()) + 0.01
		if v + reach < -RiverRoads.LANE_OUT or v - reach > ramp.run_perp + RiverRoads.LANE_OUT:
			continue
		var width := maxf(ramp.hw, ramp.hw_foot) + maxf(0.0, v + reach) * absf(ramp.shear)
		if absf((c - ramp.head).dot(ramp.t_ch)) > half.dot(ramp.t_ch.abs()) + width + 0.01:
			continue
		for offset in part.samples:
			if RiverRoads.road_lane(ramp, rect.position + offset):
				return true
	return false

# 0 needs live road connectivity, 1 blocked, 2 clear, FULL_REVIEW needs native placement.
func fob(at: Vector2, half: float, foreground := false, check_water := false) -> int:
	if check_water:
		var cut := _rect_water(at, _canal_cuts)
		if cut != 2:
			return cut
	if not _water.is_empty():
		var foot := Rect2(at - Vector2.ONE * half, Vector2.ONE * half * 2)
		if _wet(foot, WaterNet.HULL_KEEP) or _edge(at + _apron) < RiverRoads.KEEP:
			return 1
	if _hills == null:
		return 2
	var rect := _base
	rect.position += at
	var top = _hills.terrace_at(at)
	if top == null:
		if check_water:
			var water := basin_water(at)
			if water != 2:
				return water
		return 1 if _rock(rect, foreground) else 2
	if not _reachable[top.id]:
		return 1
	for part in _top_parts:
		var footprint := part.footprint
		footprint.position += at
		var sample := footprint.grow(part.padding)
		if not _room(part, sample, top, foreground) or _blocks_lane(part, sample, top):
			return 1
		for site in _ruins:
			if site[0] == top.id and site[1].intersects(footprint):
				return 1
	return 0
