extends RefCounted

# Index the same two-metre lattice as BuildMask. Only trench tiles need warming.
const Tool = CommandLayer.Tool
const STEP := BuildMask.CELL_M
const TILE := TrenchRuns.TILE
const SIDE := int(TILE / STEP)
const SLICE_US := 400
const OPEN := 3
# An off-map cell skips GunBay.plan without ignoring any actual work or gun.
const NO_BAY := Vector2i(-2, -2)

var _stamp := -1
var _team := -1
var _defense
var _shape_key := -1
var _geometry := {}
var _sample: int
var _origin: Vector2
var _n: int
var answers := PackedByteArray()
var _queue: Array[Vector2i] = []
var _progress := {}

func refresh(c: CommandLayer, cache, stamp: int) -> void:
	if _stamp == stamp:
		return
	_stamp = stamp
	_team = c.team
	_defense = cache.defense
	# Separate snapshot so warming cannot consume the visible mask's changes.
	var regions: Array[Rect2] = cache.changes(Vector2i(Tool.HMG, -1))
	var runs: TrenchRuns = c.trench.runs
	var reshaped: bool = cache.trench_shape_key != _shape_key
	_shape_key = cache.trench_shape_key
	if regions.is_empty():
		if reshaped:
			_geometry.clear()
		var half := float(c.game.arena.half) + 8.0
		_origin = -Vector2.ONE * half
		_n = clampi(ceili(2.0 * half / STEP), 64, 1024)
		answers.resize(_n * _n)
		answers.fill(OPEN)
		_queue.clear()
		_progress.clear()
		for tile: Vector2i in runs._f:
			var corner := _corner(tile, runs)
			_clear(corner, corner + Vector2i.ONE * SIDE)
			_enqueue(tile)
		return
	for rect in regions:
		var lo := Vector2i(((rect.position - _origin) / STEP).floor())
		var hi := Vector2i(((rect.end - _origin) / STEP).ceil())
		var a := Vector2i(((rect.position + Vector2.ONE * runs.half) / TILE).floor())
		var b := Vector2i(((rect.end + Vector2.ONE * runs.half) / TILE).floor())
		for y in range(a.y, b.y + 1):
			for x in range(a.x, b.x + 1):
				var tile := Vector2i(x, y)
				var corner := _corner(tile, runs)
				var active := runs._f.has(tile)
				_clear(lo.max(corner), hi.min(corner + Vector2i.ONE * SIDE), 0 if active else OPEN, reshaped)
				if active:
					_enqueue(tile)

func _clear(lo: Vector2i, hi: Vector2i, value := 0, reshaped := false) -> void:
	lo = lo.max(Vector2i.ZERO)
	hi = hi.min(Vector2i.ONE * _n)
	for y in range(lo.y, hi.y):
		for k in range(y * _n + lo.x, y * _n + hi.x):
			answers[k] = value
			if reshaped:
				_geometry.erase(k)

func _corner(tile: Vector2i, runs: TrenchRuns) -> Vector2i:
	var start := Vector2(tile) * TILE - Vector2.ONE * runs.half
	return Vector2i(((start - _origin) / STEP - Vector2.ONE * 0.5).ceil())

func _enqueue(tile: Vector2i) -> void:
	if not _progress.has(tile):
		_queue.append(tile)
	_progress[tile] = 0

func pending() -> bool:
	return not _queue.is_empty()

func warm(c: CommandLayer) -> void:
	if _team != c.team:
		return
	var until := Time.get_ticks_usec() + SLICE_US
	var runs: TrenchRuns = c.trench.runs
	while pending():
		var tile: Vector2i = _queue.back()
		var corner := _corner(tile, runs)
		var index: int = _progress[tile]
		while index < SIDE * SIDE:
			var x := corner.x + index % SIDE
			var y := corner.y + index / SIDE
			index += 1
			var k := y * _n + x
			if x >= 0 and x < _n and y >= 0 and y < _n and answers[k] == 0:
				answer(c, k)
			if Time.get_ticks_usec() >= until:
				_progress[tile] = index
				return
		_queue.pop_back()
		_progress.erase(tile)

func answer(c: CommandLayer, k: int) -> int:
	var p := _origin + (Vector2(k % _n, k / _n) + Vector2.ONE * 0.5) * STEP
	var runs: TrenchRuns = c.trench.runs
	var result := OPEN
	if runs.sdf(p.x, p.y) < TrenchRuns.GUN_LIP_REACH:
		_sample = k
		c.trench.set_meta("bp_nest_preview", self)
		var site := c.trench.nest_lip(Vector3(p.x, 0, p.y), c.team, Vector3.ZERO, NO_BAY)
		c.trench.remove_meta("bp_nest_preview")
		if not site.is_empty():
			result = 2 if site.ok and (_defense == null or not _defense.closed(Vector2(site.at.x, site.at.z))) else 1
	answers[k] = result
	return result

# Called synchronously from TrenchNet.nest_lip only during the query above.
func lip_site(runs: TrenchRuns, p: Vector2, prefer: Vector2) -> Dictionary:
	if not _geometry.has(_sample):
		_geometry[_sample] = runs.lip_site(p, prefer)
	return _geometry[_sample]
