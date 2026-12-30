extends RefCounted

# One native BuildMask walker uses each idle slice. Paused walkers retain their progress.
const Tool = CommandLayer.Tool
const FOCUS_STEP_M := 40.0
var tool := -1
var started := false
var closed := false
var _timer := 0.0
var _world_mark: Array[int] = []
var _quiet_ticks_left := 0
var _world_dirty := false
var _edge_last := -1
var _opening: Array[int] = [Tool.FOB, Tool.TANKPIT]
var _outpost_opened := {}
var _centre := Vector2.ZERO
var _signature := 0
var _warmed := {}
var _cache
var _mask
var _front: BuildMask
var _dirty_slots := {}
var _maps := {}
# World-grid values retained only for display after local invalidation.
var _projection_cells := {}
var _job
var _visible_job := false
var houses
var sites
var _last := Tool.TANKPIT
var _paused := {}
var _served := {}
var _priority_turn := false
var _served_priority := false

class PausedJob:
	var mask
	var signature: int
	var atlas
	var houses

	func _init(walker, stamp: int, tiles, planner) -> void:
		mask = walker
		signature = stamp
		atlas = tiles
		houses = planner

func global_job(t: int) -> bool:
	return t == Tool.TANKPIT or (t == Tool.FOB and _cache.stake_free)

func reset_tiles(source: BuildMask, slot: Vector2i, changes: Array[Rect2]) -> void:
	if global_job(slot.x):
		if not _maps.has(slot):
			_maps[slot] = _front.command._bf_placement._atlas.new()
		_maps[slot].reset(source, changes)

func reset_projection(slot: Vector2i, local: bool, size: int) -> void:
	if not local:
		_projection_cells.erase(slot)
	elif not _projection_cells.has(slot):
		var previous := PackedByteArray()
		previous.resize(size)
		_projection_cells[slot] = previous

func previous_cells(slot: Vector2i) -> PackedByteArray:
	return _projection_cells.get(slot, PackedByteArray())

func import_visible(mask: BuildMask, boxes: Array):
	if not global_job(mask._tool):
		return null
	var atlas = _maps[Vector2i(mask._tool, mask._team)]
	atlas.import_visible(boxes, mask._asked)
	return atlas

func _init(mask: BuildMask, cache) -> void:
	_front = mask
	_cache = cache
	sites = mask.command._bf_placement._facility_sites.new()
	_mask = _new_mask()
	mask.tree_exiting.connect(close, CONNECT_ONE_SHOT)
	mask.command._bf_placement.stop_range_jobs.connect(close, CONNECT_ONE_SHOT)

func close() -> void:
	if closed:
		return
	closed = true
	var stop: Signal = _front.command._bf_placement.stop_range_jobs
	if stop.is_connected(close):
		stop.disconnect(close)
	var _timing = _front.command._bf_placement._measure(&"worker_shutdown")
	_front._stop_range()
	for atlas in _maps.values():
		atlas.cancel()
	for atlas in _maps.values():
		atlas.close()
	finish(false)
	_maps.clear()
	sites.clear()
	_projection_cells.clear()
	for slot: Vector2i in _paused.keys():
		_discard_paused(slot, false)
	if _mask != null:
		_mask.free()
		_mask = null

func invalidate(slot: Vector2i) -> void:
	if slot.x == Tool.OUTPOST and slot.y < 0:
		return
	_warmed.erase(slot)
	_dirty_slots[slot] = true

func release_visible() -> void:
	if _visible_job:
		finish(false)

func finish(complete: bool) -> void:
	if started:
		if tool == Tool.OUTPOST:
			_outpost_opened[_mask._team] = true
		if tool in _cache.base_tools:
			_mask._sampling.cancel_windows()
		if complete:
			var slot := Vector2i(tool, _mask._team)
			_warmed[slot] = _signature
			_dirty_slots.erase(slot)
		if not _visible_job:
			_mask._save_answers()
		_visible_job = false
		_mask._tool = -1
		_mask._walking = false
	houses = null
	_job = null
	started = false
	tool = -1

func interrupt(c: CommandLayer) -> void:
	for atlas in _maps.values():
		atlas.poll()
	for slot: Vector2i in _paused.keys():
		if slot.y != c.team or c.spectating or (c.build_mode and slot.x == c.tool):
			_discard_paused(slot, true)
	if tool < 0:
		return
	var takeover := c.build_mode and c.tool == tool and not _visible_job
	if takeover or c.spectating or c.get_tree().paused or (started and c.team != _mask._team):
		finish(false)

func _eligible(c: CommandLayer, t: int) -> bool:
	if not sites.available(c, t):
		return false
	if t == Tool.OUTPOST:
		return not _cache.links.is_empty() and _cache.selected == 0
	return t != Tool.FOB or not _cache.at_cap

func _stamp(c: CommandLayer, t: int, key: int) -> int:
	if t == Tool.FOB and not _cache.stake_free:
		var men = _front._merge(c.game.supply.stakers(c.team), (BuildMask.MEN_PAD - 0.5) * 0.7)
		return hash([key, men])
	return key

func _current(c: CommandLayer) -> bool:
	_cache.capture(c, tool)
	return _eligible(c, tool) and _signature == _stamp(c, tool, _cache.key(tool))

# Wake at the start of a burst and after quiet only if the last change is still pending.
func _world_wake(mark: Array[int]) -> bool:
	if _world_mark.is_empty():
		_world_mark = mark
		return false
	if mark != _world_mark:
		_world_mark = mark
		var first := _quiet_ticks_left == 0
		_quiet_ticks_left = 2
		_world_dirty = true
		return first
	if _quiet_ticks_left > 0:
		_quiet_ticks_left -= 1
		return _quiet_ticks_left == 0 and _world_dirty
	return false

# Share one snapshot within this synchronous tick only. Idle work can run after edits.
func begin_tick(c: CommandLayer, delta: float) -> bool:
	interrupt(c)
	if c.spectating:
		sites.clear()
		return false
	var game = c.game
	var tr: TrenchNet = game.trench
	var arena: Arena = game.arena
	var supply: SupplyNet = game.supply
	# The departing mask can still tick after the game releases its supply.
	if not is_instance_valid(supply):
		return false
	var plan = arena.plan
	var mark: Array[int] = [tr.rebuild_count, tr.strokes.size(), tr.cells.size(),
		arena.boxes.size(), arena.shape_changes, supply.fobs.size(), supply.posts.size(),
		supply.facilities.size(), plan.roads.size() if plan != null else -1]
	if _world_wake(mark):
		_front._key_t = 0.0
		_timer = 0.0
		_world_dirty = false
		# Let the active mask refresh first. Background capture runs next tick.
		if c.build_mode:
			return false
	if c.get_tree().paused:
		return false
	_timer -= delta
	if _timer > 0.0:
		return false
	_timer = BuildMask.KEY_EVERY
	var previous = _cache.defense
	_cache.capture(c, c.tool if c.build_mode else -1, true)
	if not _cache.defense_matches(previous):
		_front._key_t = 0.0
	sites.sync(c, _cache.base_tools)
	return true

func edge_slot(c: CommandLayer) -> Vector2i:
	if _cache._team != c.team:
		return Vector2i(-1, -1)
	var first := Tool.TANKPIT if _edge_last == Tool.FOB else Tool.FOB
	var second := Tool.FOB if first == Tool.TANKPIT else Tool.TANKPIT
	for t: int in [first, second]:
		var slot := Vector2i(t, c.team)
		var atlas = _maps.get(slot)
		if atlas == null or atlas.awaiting_refresh or atlas.detail == null or not atlas.detail.pending(atlas):
			continue
		if not _cache.defense_matches(atlas.defense):
			continue
		if t == Tool.TANKPIT and (atlas.dig_stamp != _cache._dig_stamp or not _eligible(c, t)):
			continue
		if not _edge_answers(slot).is_empty():
			return slot
	return Vector2i(-1, -1)

func _edge_answers(slot: Vector2i) -> PackedByteArray:
	if _front._tool == slot.x and _front._team == slot.y:
		return _front._asked
	if started and tool == slot.x and _mask._team == slot.y:
		return _mask._asked
	var paused: PausedJob = _paused.get(slot)
	if paused != null:
		return paused.mask._asked
	if _cache.answers.has(slot):
		return _cache.answers[slot][1]
	return PackedByteArray()

func edge_step(c: CommandLayer, slot: Vector2i, until: int) -> void:
	var _timing = c._bf_placement._measure(&"background_review")
	var atlas = _maps[slot]
	var mask: BuildMask = _front
	if (_front._tool != slot.x or _front._team != slot.y) and started and tool == slot.x and _mask._team == slot.y:
		mask = _mask
	elif _paused.has(slot):
		mask = _paused[slot].mask
	_edge_last = slot.x
	atlas.detail.tick(atlas, mask, _edge_answers(slot), until)

func schedule(c: CommandLayer) -> void:
	var _timing = c._bf_placement._measure(&"schedule")
	var cam: Camera3D = c.game.camera
	var eye := cam.global_position
	var back := cam.global_basis.z
	var focus := eye - back * (eye.y / back.y)
	_centre = Vector2(focus.x, focus.z).snapped(Vector2.ONE * FOCUS_STEP_M)
	if MgNest.lip_on and c.trench.runs != null:
		_front._nest.refresh(c, _cache, _cache.key(Tool.HMG))
	# Launch one snapshot per opening tick. The normal idle queue owns all reviews.
	while not _opening.is_empty():
		var t: int = _opening.pop_front()
		if t != _front._tool and global_job(t) and _eligible(c, t):
			tool = t
			_start_job(c)
			finish(false)
			_timer = 0.0
			return
	var next := -1
	var best := 4
	var oldest := Engine.get_process_frames() + 1
	var current := false
	# A regular turn follows a serviced priority turn, even during repeated edits.
	var allow_priority := not _served_priority
	var order: Array = _cache.base_tools + _cache.FOLLOW
	if _last == Tool.FOB:
		order = _cache.base_tools + [Tool.OUTPOST, Tool.TANKPIT, Tool.FOB]
	for t: int in order:
		var slot := Vector2i(t, c.team)
		if not _eligible(c, t):
			_discard_paused(slot, true)
			continue
		var global := global_job(t)
		if t == _front._tool and not global:
			continue
		var key: int = _cache.key(t)
		var stamp := _stamp(c, t, key)
		if t == _front._tool and stamp != _front._key:
			continue
		if t == tool:
			current = _signature == stamp
		if _warmed.get(slot) == stamp:
			continue
		var paused: PausedJob = _paused.get(slot)
		var saved: Array = _cache.answers.get(slot, [])
		var stale := paused != null and paused.signature != stamp
		var changed: bool = stale or (started and t == tool and not current) or (not saved.is_empty() and saved[0] != key)
		if stale:
			_discard_paused(slot, true)
		if _warmed.has(slot) or changed:
			invalidate(slot)
		var atlas = _maps.get(slot)
		if atlas != null:
			atlas.awaiting_refresh = changed
		var rank := 1 if allow_priority and _dirty_slots.has(slot) else 2
		var last: int = _served.get(slot, -1)
		# The first outpost slice retains its opening priority. A paused
		# search is still the same attempt and resumes in the regular queue.
		if allow_priority and t == Tool.OUTPOST and not _outpost_opened.has(c.team) and last < 0:
			rank = 1
		elif allow_priority and global and atlas != null and t != _front._tool and (changed or (atlas.ready_turn and not atlas._ready.is_empty())):
			rank = 0
		elif rank == 2 and atlas != null and atlas.distant:
			rank = 3
		if rank < best or (rank == best and last < oldest):
			best = rank
			oldest = last
			next = t
	_priority_turn = best < 2
	if started:
		if next == tool and current:
			return
		if current and not _visible_job and next >= 0:
			_pause()
		else:
			finish(false)
	tool = next
	if next >= 0:
		_resume(Vector2i(next, c.team))

func _pause() -> void:
	# The paused walker owns its answer buffer, native cursor and planner.
	var slot := Vector2i(tool, _mask._team)
	_paused[slot] = PausedJob.new(_mask, _signature, _job, houses)
	_mask = null
	_job = null
	houses = null
	started = false

func _resume(slot: Vector2i) -> void:
	var paused: PausedJob = _paused.get(slot)
	if paused == null:
		if _mask == null:
			_mask = _new_mask()
		return
	_paused.erase(slot)
	if _mask != null:
		_mask.free()
	_mask = paused.mask
	_signature = paused.signature
	_job = paused.atlas
	houses = paused.houses
	started = true

func _discard_paused(slot: Vector2i, preserve_answers: bool) -> void:
	var paused: PausedJob = _paused.get(slot)
	if paused == null:
		return
	_paused.erase(slot)
	if preserve_answers and not _cache.answers.has(slot):
		_cache.save(slot, paused.mask._round_key, paused.mask._asked, false)
	paused.mask.free()

func _new_mask():
	var mask = _front.get_script().new()
	mask.game = _front.game
	mask.command = _front.command
	mask._background = true
	mask._scheduler = self
	mask._ranges = _cache
	mask._sampling = _front.command._bf_placement._sampling.new()
	return mask

func _start_job(c: CommandLayer) -> void:
	if _mask._n <= 0:
		_mask._alloc()
	started = true
	if tool == Tool.FOB and FobHouse.enabled:
		houses = c._bf_placement._house_range.new()
	# Once the visible disc is exact, its atlas may fill offscreen cells.
	# The atlas never touches the foreground walker or display buffers.
	_visible_job = tool == _front._tool
	if _visible_job:
		_mask._team = c.team
		_signature = _front._key
	else:
		_mask._begin(tool, c.team)
		_signature = _stamp(c, tool, _mask._key)
	if global_job(tool):
		_last = tool
		_job = _maps[Vector2i(tool, c.team)]
		_job.prepare(_front if _visible_job else _mask)

func step(c: CommandLayer, until: int) -> bool:
	var _timing = c._bf_placement._measure(&"background_step")
	if c._bf_placement._diagnostics != null:
		c._bf_placement._diagnostics.background(tool)
	if c.get_tree().paused or c.game._idle_spent():
		return false
	if tool == Tool.OUTPOST and _cache.picked_id(c) != 0:
		finish(false)
		return false
	if not started:
		var start := Time.get_ticks_usec()
		_start_job(c)
		if c.game._idle_spent() or (c.build_mode and Time.get_ticks_usec() - start >= BuildMask.IDLE_US):
			return true
	var slot := Vector2i(tool, c.team)
	_served[slot] = Engine.get_process_frames()
	_served_priority = _priority_turn
	_dirty_slots.erase(slot)
	if _job != null:
		_job.ready_turn = false
		if not _job.step(_front if _visible_job else _mask):
			finish(_current(c))
		return true
	_mask._active = true
	var worked := true
	if tool in _cache.base_tools:
		_mask._sampling.step_windows(_mask, until, false)
		_mask._walking = _mask._sampling.windows_pending()
	else:
		worked = _mask._sample_step(false)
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
