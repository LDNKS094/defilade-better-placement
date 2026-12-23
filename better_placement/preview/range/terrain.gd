extends RefCounted

# Detached numerical fields only. WaterNet and Terraces are scene nodes.
var _water := PackedFloat32Array()
var _origin: float
var _width: int
var _hills: TerraceSet
var _old_rect: bool
var _ruins := []
var _apron: Vector2
var _base: Rect2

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

# rock_near also tests polygons and ramp geometry after its grid lookup.
func _copy_hills(source: TerraceSet) -> void:
	_old_rect = UserArgs.args.has("--oldrockrect")
	_hills = TerraceSet.new()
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
		_hills.terraces.append(copy)
	for ramp in source.ramps:
		var copy := TerraceSet.Ramp.new()
		for key in ["head", "n_out", "t_ch", "shear", "run", "run_perp", "hw_foot", "hw", "lip_v_min"]:
			copy.set(key, ramp.get(key))
		_hills.ramps.append(copy)
	for site in source.sites:
		_ruins.append([site.terrace, site.rect().grow(2.0)])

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

func _rock(r: Rect2) -> bool:
	var pad := 0.5 + Terraces.FOOT
	if not _hills.rock_near(r.get_center(), pad + r.size.length() * 0.5):
		return false
	if _old_rect:
		return true
	var cells := Vector2i((r.size / 3.0).ceil())
	var step := r.size / Vector2(cells)
	var reach := pad + step.length() * 0.5
	for j in cells.y:
		for i in cells.x:
			if _hills.rock_near(r.position + Vector2(i+0.5, j+0.5) * step, reach):
				return true
	return false

func pit_blocked(foot: Rect2) -> bool:
	return (not _water.is_empty() and _wet(foot, Arena.WATER_MARGIN)) or (_hills != null and _rock(foot))

# 0 needs live road connectivity, 1 blocked, 2 clear.
func fob(at: Vector2, half: float) -> int:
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
		return 1 if _rock(rect) else 2
	var nx := ceili(rect.size.x / 3.0)
	var ny := ceili(rect.size.y / 3.0)
	for j in ny + 1:
		for i in nx + 1:
			var p := rect.position + Vector2(rect.size.x * i / nx, rect.size.y * j / ny)
			if (_hills.byte_at(p) & TerraceSet.B_LEVEL) != top.level or not _hills.top_roomy(p):
				return 1
	for site in _ruins:
		if site[0] == top.id and site[1].intersects(rect):
			return 1
	return 0
