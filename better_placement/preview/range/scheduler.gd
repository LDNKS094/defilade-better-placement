extends RefCounted

# One job uses the native BuildMask walker while the foreground is idle.
const Tool = CommandLayer.Tool
const FOCUS_STEP_M := 40.0
var tool := -1
var started := false
var _timer := BuildMask.KEY_EVERY
var _centre := Vector2.ZERO
var _signature := 0
var _warmed := {}
var _cache
var _mask
var _maps := {}
var _job
var houses
var _last := Tool.TANKPIT

func global_job(t: int) -> bool:
	return t == Tool.TANKPIT or (t == Tool.FOB and _cache.stake_free)

func reset_tiles(slot: Vector2i, changes: Array[Rect2]) -> void:
	if global_job(slot.x):
		if not _maps.has(slot):
			_maps[slot] = _mask.command._bf_placement._atlas.new()
		_maps[slot].reset(_mask, changes)

func _init(mask: BuildMask, cache) -> void:
	_mask = mask
	_cache = cache
	mask.tree_exiting.connect(close, CONNECT_ONE_SHOT)
	mask.command._bf_placement.stop_range_jobs.connect(close, CONNECT_ONE_SHOT)

func close() -> void:
	for atlas in _maps.values():
		atlas.close()
	finish(false)
	_maps.clear()

func invalidate(slot: Vector2i) -> void:
	_warmed.erase(slot)

func finish(complete: bool) -> void:
	if started:
		if complete:
			_warmed[Vector2i(tool, _mask._team)] = _signature
		_mask._save_answers()
		_mask._tool = -1
		_mask._walking = false
	houses = null
	_job = null
	started = false
	tool = -1

func interrupt(c: CommandLayer) -> void:
	for atlas in _maps.values():
		atlas.poll()
	if tool >= 0 and (c.build_mode or c.spectating or c.get_tree().paused or (started and c.team != _mask._team)):
		finish(false)

func _eligible(c: CommandLayer, t: int) -> bool:
	if not c.tool_available(t):
		return false
	if t == Tool.OUTPOST:
		return not _cache.links.is_empty() and _cache.selected == 0
	return t != Tool.FOB or not _cache.at_cap

func _stamp(c: CommandLayer, t: int, key: int) -> int:
	if t == Tool.FOB and not _cache.stake_free:
		var men = _mask._merge(c.game.supply.stakers(c.team), (BuildMask.MEN_PAD - 0.5) * 0.7)
		return hash([key, men])
	return key

func _current(c: CommandLayer) -> bool:
	_cache.capture(c, tool)
	return _eligible(c, tool) and _signature == _stamp(c, tool, _cache.key(tool))

func schedule(c: CommandLayer, delta: float) -> void:
	if _mask._active or _mask._fade > 0.0 or c.build_mode or c.spectating or c.get_tree().paused:
		return
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = BuildMask.KEY_EVERY
	if started:
		# Keep a partial house search across time slices while its inputs match.
		var pending_house: bool = houses != null and houses.pending >= 0
		if (_job == null or pending_house) and _current(c):
			return
		finish(false)
	var cam: Camera3D = c.game.camera
	var eye := cam.global_position
	var back := cam.global_basis.z
	var focus := eye - back * (eye.y / back.y)
	_centre = Vector2(focus.x, focus.z).snapped(Vector2.ONE * FOCUS_STEP_M)
	_cache.capture(c)
	tool = -1
	var order: Array = _cache.BASE + _cache.FOLLOW
	if _last == Tool.FOB:
		order = _cache.BASE + [Tool.OUTPOST, Tool.TANKPIT, Tool.FOB]
	for t in order:
		if _eligible(c, t) and _warmed.get(Vector2i(t, c.team)) != _stamp(c, t, _cache.key(t)):
			tool = t
			break

func step(c: CommandLayer) -> bool:
	if c.build_mode or c.get_tree().paused or c.game._idle_spent():
		return false
	if not started:
		if _mask._n <= 0:
			_mask._alloc()
		started = true
		if tool == Tool.FOB and FobHouse.enabled:
			houses = c._bf_placement._house_range.new()
		_mask._begin(tool, c.team)
		_signature = _stamp(c, tool, _mask._key)
		if global_job(tool):
			_last = tool
			_job = _maps[Vector2i(tool, c.team)]
			_job.prepare(_mask)
		if c.game._idle_spent():
			return true
	if _job != null:
		if not _job.step(_mask):
			finish(_current(c))
		return true
	_mask._active = true
	var worked: bool = _mask._sample_step(false)
	_mask._active = false
	if not _mask._walking:
		finish(_current(c))
	return worked

func regions() -> Array[Vector3]:
	var discs: Array[Vector3] = []
	if tool == Tool.OUTPOST:
		for ring: Vector4 in _cache.links.values():
			discs.append(Vector3(ring.x, ring.y, ring.w))
		discs.sort_custom(func(a, b):
			return _centre.distance_squared_to(Vector2(a.x, a.y)) < _centre.distance_squared_to(Vector2(b.x, b.y)))
	return discs
