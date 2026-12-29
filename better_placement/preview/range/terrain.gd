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
const TOP_MASK := TerraceSet.B_LEVEL | TerraceSet.B_LIP | TerraceSet.B_FLANK | TerraceSet.B_RAMP
var _columns := {}
var _front_columns := {}
var _top_y := PackedFloat32Array()
var _top_x := PackedFloat32Array()
var _top_samples := PackedVector2Array()

var _rocks: RockIndex
var _front_rocks: RockIndex

func _init(mask, pit: bool) -> void:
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
			_prepare_top_samples()

# Preserve the native sample positions and float rounding on both axes.
func _prepare_top_samples() -> void:
	var nx := ceili(_base.size.x / 3.0)
	var ny := ceili(_base.size.y / 3.0)
	for x in nx + 1:
		_top_x.append(_base.size.x * x / nx)
	for y in ny + 1:
		_top_y.append(_base.size.y * y / ny)
	for dy in _top_y:
		for dx in _top_x:
			_top_samples.append(Vector2(dx, dy))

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

# Capture-time only. OasisPool.in_way samples inside base_ground, with a
# reach of half the sample spacing diagonal. _by_banks first bounds each
# pool by its centre and radius. Review that conservative area on the main
# thread so the native shore shape and causeway rules remain authoritative.
func pool_review_regions() -> Array[Rect2]:
	var regions: Array[Rect2] = []
	if _hills == null or OasisPool.all.is_empty():
		return regions
	var count := (_base.size / 3.0).ceil().max(Vector2.ONE)
	var reach := (_base.size / count).length() * 0.5
	for pool: OasisPool in OasisPool.all:
		var half := maxf(pool.half.x, pool.half.y)
		# Cover either interpretation of the native 1.6 margin.
		var radius := maxf(half * 1.6, half + 1.6) + reach
		var extent := Vector2.ONE * radius
		regions.append(Rect2(pool.mid - extent - _base.end, extent * 2.0 + _base.size))
	return regions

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

func _rock(r: Rect2, foreground := false) -> bool:
	var rocks := _front_rocks if foreground else _rocks
	if _hills._px == 0:
		return false
	var pad := 0.5 + Terraces.FOOT
	if not rocks.near(r.get_center(), pad + r.size.length() * 0.5):
		return false
	if _old_rect:
		return true
	var cells := Vector2i((r.size / 3.0).ceil())
	var step := r.size / Vector2(cells)
	var reach := pad + step.length() * 0.5
	for j in cells.y:
		for i in cells.x:
			if rocks.near(r.position + Vector2(i+0.5, j+0.5) * step, reach):
				return true
	return false

func pit_blocked(foot: Rect2) -> bool:
	return (not _water.is_empty() and _wet(foot, Arena.WATER_MARGIN)) or (_hills != null and _rock(foot))

# Neighbouring footprints with the same x reuse most sampled raster rows.
# Each row stores its common masked height, or zero if the samples disagree.
class TopColumn:
	const UNKNOWN := 255
	var indices := PackedInt32Array()
	var levels := PackedByteArray()

func _room(rect: Rect2, top: TerraceSet.Terrace, foreground: bool) -> bool:
	var columns := _front_columns if foreground else _columns
	var column: TopColumn = columns.get(rect.position.x)
	if column == null:
		column = TopColumn.new()
		for dx in _top_x:
			var x := (rect.position + Vector2(dx, 0)).x
			var col := floori((x - _hills._lo.x) / TerraceSet.CELL)
			if col < 0 or col >= _hills._px:
				return false
			column.indices.append(col)
		column.levels.resize(_hills._px)
		column.levels.fill(TopColumn.UNKNOWN)
		columns[rect.position.x] = column
	for dy in _top_y:
		var y := (rect.position + Vector2(0, dy)).y
		var j := floori((y - _hills._lo.y) / TerraceSet.CELL)
		if j < 0 or j >= _hills._px:
			return false
		if column.levels[j] == TopColumn.UNKNOWN:
			var off := j * _hills._px
			var level: int = _hills._r[off + column.indices[0]] & TOP_MASK
			for col in column.indices:
				if (_hills._r[off + col] & TOP_MASK) != level:
					level = 0
					break
			column.levels[j] = level
		if column.levels[j] != top.level:
			return false
	return true

# Project the whole footprint onto both ramp axes before testing individual samples.
func _blocks_lane(rect: Rect2, top: TerraceSet.Terrace) -> bool:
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
		for offset in _top_samples:
			if RiverRoads.road_lane(ramp, rect.position + offset):
				return true
	return false

# 0 needs live road connectivity, 1 blocked, 2 clear.
func fob(at: Vector2, half: float, foreground := false) -> int:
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
		return 1 if _rock(rect, foreground) else 2
	if not _reachable[top.id]:
		return 1
	if not _room(rect, top, foreground) or _blocks_lane(rect, top):
		return 1
	for site in _ruins:
		if site[0] == top.id and site[1].intersects(rect):
			return 1
	return 0
