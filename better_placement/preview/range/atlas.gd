extends RefCounted

# One progress map per team/tool. Exact answers live only in BuildMask._asked.
const Tool = CommandLayer.Tool
const SIDE := 32
const CELL := BuildMask.CELL_M
const STRIDES := [4, 2, 1]
var levels := {}
# A tile holds either its pending request or the completed edge bytes.
var edges := {}
var partial_edges := {}
# Display only. Retain the last known values across local map edits.
var prior_edges := {}
var detail
var distant := false
var ready_turn := false
var awaiting_refresh := false
var dig_stamp := -1
var defense
var _near := {}
var _recheck := {}
var _worker
var _task := -1
var _pending := {}
# Completed payloads can outlive the task that produced them.
var _ready := {}
var _retiring := false
var _dispatch_pending := false
var _visible: Array[Vector2i] = []
var _review_tiles := {}
var _remaining := {}
var _housing
var _codes: Script
var _door_frame := -1
var _obstacles: Array
var _offsets: Array[Vector3]
var _queue: Array[Vector2i] = []
var _tile := Rect2i()
var _stride := 0
var _next := Vector2i.ZERO
var _side := 0
var _origin := Vector2.ZERO
var _team := -1
var _tool := -1

func request_edge(id: Vector2i) -> RefCounted:
	var ticket := RefCounted.new()
	edges[id] = ticket
	return ticket

func publish_edge(id: Vector2i, ticket: RefCounted, bits: PackedByteArray) -> bool:
	if not is_same(edges.get(id), ticket):
		return false
	partial_edges.erase(id)
	prior_edges.erase(id)
	edges[id] = bits
	return true

func reset(mask, changes: Array[Rect2]) -> void:
	if _team != mask._team or _tool != mask._tool or changes.is_empty():
		release_pit_view()
	awaiting_refresh = false
	ready_turn = false
	_side = mask._n
	defense = mask._ranges.defense
	_origin = mask._origin
	_team = mask._team
	_tool = mask._tool
	if _tool == Tool.TANKPIT:
		dig_stamp = mask._ranges._dig_stamp
	_housing = null
	_door_frame = -1
	if changes.is_empty():
		prior_edges.clear()
		levels.clear()
		edges.clear()
		partial_edges.clear()
		_recheck.clear()
		_review_tiles.clear()
		_remaining.clear()
		_dispatch_pending = _task >= 0 or not _pending.is_empty()
		_pending.clear()
		_ready.clear()
		_visible.clear()
		cancel()
	for rect in changes:
		var a := Vector2i(((rect.position - _origin) / (CELL * SIDE)).floor()).max(Vector2i.ZERO)
		var b := Vector2i(((rect.end - _origin) / (CELL * SIDE)).ceil())
		var count := ceili(float(_side) / SIDE)
		# Each edge cell belongs to its top-left base sample. Only the previous
		# cell on either axis can also depend on a changed base sample.
		if detail != null or not edges.is_empty() or not partial_edges.is_empty():
			var lo := Vector2i(((rect.position - _origin) / CELL).floor()) - Vector2i.ONE
			var hi := Vector2i(((rect.end - _origin) / CELL).ceil())
			var first := lo.max(Vector2i.ZERO) / SIDE
			var dirty := Rect2i(lo, hi - lo)
			for y in range(first.y, mini(b.y, count)):
				for x in range(first.x, mini(b.x, count)):
					var id := Vector2i(x, y)
					_invalidate_edge(id, dirty, mask._trench_update)
		for j in range(a.y, mini(b.y, count)):
			for i in range(a.x, mini(b.x, count)):
				if levels.has(Vector2i(i, j)):
					_recheck[Vector2i(i, j)] = true
				levels.erase(Vector2i(i, j))
				_pending.erase(Vector2i(i, j))
				_ready.erase(Vector2i(i, j))
				_review_tiles.erase(Vector2i(i, j))
				_remaining.erase(Vector2i(i, j))

	if not changes.is_empty():
		_dispatch_pending = true
		if _task >= 0 and not _retiring:
			if _pit_view_key != null and detail != null:
				detail._retain_pit_source()
			_retiring = true
			_worker.cancel()
		_housing = null

# Keep the unaffected mixed cells even when a new tile job supersedes the old one.
func _invalidate_edge(id: Vector2i, dirty: Rect2i, update) -> void:
	var tile = edges.get(id)
	edges.erase(id)
	if detail != null:
		detail.invalidate(id)
	if not tile is PackedByteArray:
		tile = partial_edges.get(id)
		if tile == null:
			return
	if _tool == Tool.FOB and not prior_edges.has(id):
		prior_edges[id] = tile.duplicate()
	if update != null and not update.edges.has(id):
		update.edges[id] = tile.duplicate()
	var box := _bounds(id)
	if dirty.encloses(box):
		partial_edges.erase(id)
		return
	var cut := box.intersection(dirty)
	for y in range(cut.position.y, cut.end.y):
		var row := (y - box.position.y) * SIDE - box.position.x
		for x in range(cut.position.x, cut.end.x):
			tile[row + x] = 0
	partial_edges[id] = tile

func _complete(id: Vector2i) -> void:
	levels[id] = STRIDES.size()
	if detail != null:
		detail.changed()

func _bounds(id: Vector2i) -> Rect2i:
	var start := id * SIDE
	return Rect2i(start, Vector2i(SIDE, SIDE).min(Vector2i(_side, _side) - start))

func _at(cell: Vector2i) -> Vector2:
	return _origin + (Vector2(cell) + Vector2.ONE * 0.5) * CELL

static func zones(c: CommandLayer) -> Array[Vector3]:
	var circles: Array[Vector3] = []
	var net = c.game.supply
	if FrontFobsAnywhere.battle_on(net):
		return circles
	var spaced: bool = net.rule_on("--nofobspacing")
	var own: float = net.own_spacing() if spaced else 0.0
	for f in net.fobs:
		if not is_instance_valid(f) or f.hp <= 0 or (f.team != c.team and not f.built):
			continue
		var radius: float = own if f.team == c.team else net.enemy_spacing()
		var p: Vector3 = f.global_position
		if radius > absf(p.y):
			circles.append(Vector3(p.x, p.z, sqrt(radius * radius - p.y * p.y)))
	if net._has_base(c.team) and c.team < net.gates.size():
		var gate: Vector3 = net.gates[c.team]
		var depot: float = own if spaced else net.own_depot_clear()
		if gate.is_finite() and gate != Vector3.ZERO and depot > absf(gate.y):
			circles.append(Vector3(gate.x, gate.z, sqrt(depot * depot - gate.y * gate.y)))
	return circles

# Rasterize once per spacing change. Candidate pixels still use exact cell centres.
static func mark_spacing(mask) -> void:
	var cache = mask._ranges
	var circles := zones(mask.command)
	var key := hash([circles, cache._fallen])
	if cache.spacing_key == key:
		return
	cache.spacing_key = key
	cache.circles = circles
	var n: int = mask._n
	var start: Vector2 = mask._origin + Vector2.ONE * CELL * 0.5
	var image := Image.create_empty(n, n, false, Image.FORMAT_R8)
	image.fill(Color.BLACK)
	for z in circles:
		var centre := (Vector2(z.x, z.y) - start) / CELL
		var radius := z.z / CELL
		for y in range(maxi(0, floori(centre.y - radius) + 1), mini(n, ceili(centre.y + radius))):
			var hw := sqrt(maxf(0.0, radius * radius - (y - centre.y) * (y - centre.y)))
			var left := maxi(0, floori(centre.x - hw) + 1)
			var right := mini(n, ceili(centre.x + hw))
			if right > left:
				image.fill_rect(Rect2i(left, y, right - left, 1), Color.WHITE)
	cache.excluded = image.get_data()

	if not FobHouse.enabled:
		return
	# Only buildings crossing a spacing boundary can disagree with the ground mask.
	for building in mask.game.arena.buildings:
		if not FobHouse.eligible(building):
			continue
		var rect: Rect2 = building.rect
		var centre := rect.get_center()
		var half := rect.size.length() * 0.5
		var boundary := false
		var denied := false
		for z in circles:
			var gap := centre.distance_to(Vector2(z.x, z.y)) - z.z
			boundary = boundary or absf(gap) <= half
			denied = denied or gap < 0.0
		if not boundary:
			continue
		var lo := Vector2i(((rect.position - start) / CELL).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((rect.end - start) / CELL).ceil()).min(Vector2i(n, n))
		for j in range(lo.y, hi.y):
			for i in range(lo.x, hi.x):
				var p := start + Vector2(i, j) * CELL
				if FobHouse.site_of(mask.game, Vector3(p.x, 0, p.y)) == building:
					cache.excluded[j * n + i] = 255 if denied else 0

func _blocked(box: Rect2i, limit: Vector2, zones: Array[Vector3], arena: Arena) -> bool:
	var lo := _at(box.position)
	var hi := _at(box.end - Vector2i.ONE)
	if lo.x > limit.x or lo.y > limit.y or hi.x < -limit.x or hi.y < -limit.x:
		return true
	for zone in zones:
		var p := Vector2(zone.x, zone.y)
		if (lo - p).abs().max((hi - p).abs()).length_squared() < zone.z * zone.z:
			# A house tests its own centre, which can lie outside this tile.
			if FobHouse.enabled:
				for building in arena.buildings:
					if building.rect.intersects(Rect2(lo, hi - lo), true):
						return false
			return true
	return false

func _score(at: Vector2, cam: Camera3D, home: Vector2, flags: PackedVector2Array, edge: float) -> float:
	var distance := maxf(0.0, at.distance_to(home) - edge)
	var near := 0.0
	for flag in flags:
		near = maxf(near, 1.0 - at.distance_to(flag) / 192.0)
	var score := distance * (1.0 - 0.65 * near) - near * 128.0
	if cam.is_position_in_frustum(Vector3(at.x, 0, at.y)):
		score -= 100000.0
	return score

# Reorder at a time-slice boundary. Interrupted tiles resume by skipping exact cells.
func prepare(mask) -> void:
	var c: CommandLayer = mask.command
	var net = c.game.supply
	var flags := PackedVector2Array()
	if net.points != null:
		for point in net.points.points:
			flags.append(Vector2(point.at.x, point.at.z))
	var gate: Vector3 = net.gates[_team] if _team < net.gates.size() else Vector3.INF
	var home := Vector2(gate.x, gate.z) if gate.is_finite() else Vector2.ZERO
	var edge: float = net.own_spacing() if _tool == Tool.FOB else 0.0
	var limit: Vector2 = Vector2.ONE * (c.game.arena.half - 6.0)
	if _tool == Tool.FOB:
		limit.x = c.game.arena.half - Fob.foot_half(mask._ranges._main) - 4.4
		limit.y = c.game.arena.half - Fob.door_off(mask._ranges._main) - 3.0
	var zones: Array[Vector3] = []
	if _tool == Tool.FOB:
		zones = mask._ranges.circles
	var jobs := PackedInt64Array()
	var answers: PackedByteArray = mask._asked
	_queue.clear()
	_near.clear()
	distant = false
	_stride = 0
	var count := ceili(float(_side) / SIDE)
	var total := count * count
	for j in count:
		for i in count:
			var id := Vector2i(i, j)
			var level: int = levels.get(id, 0)
			if level == STRIDES.size():
				continue
			var box := _bounds(id)
			if _blocked(box, limit, zones, c.game.arena):
				_complete(id)
				for y in range(box.position.y, box.end.y):
					for x in range(box.position.x, box.end.x):
						if answers[y * _side + x] == 0:
							answers[y * _side + x] = 1
				continue
			var score := _score(_at(box.get_center()), c.game.camera, home, flags, edge)
			# Native integer sort. Low digits identify the tile, high digits order passes.
			if _recheck.has(id):
				score -= 200000.0
			if score < 0:
				_near[id] = true
			for pass_id in range(level, STRIDES.size()):
				jobs.append(-roundi(score + pass_id * 160) * total + j * count + i)
	jobs.sort()
	for job in jobs:
		var index := posmod(job, total)
		_queue.append(Vector2i(index % count, index / count))

	_dispatch_pending = true
	_start(mask)

# A reset removes permission to import old tiles, even if the task finishes later.
func _start(mask) -> void:
	if not _dispatch_pending or _task >= 0:
		return
	_dispatch_pending = false
	var net = mask.game.supply
	if _tool == Tool.FOB and ((SupplyNet.zone_check.is_valid() and net.campaign_rules()) or FrontFobsAnywhere.battle_on(net)):
		return
	var tiles := {}
	for index in range(_queue.size() - 1, -1, -1):
		var id := _queue[index]
		if not levels.has(id) and not _pending.has(id) and not tiles.has(id):
			tiles[id] = _bounds(id)
	var front: BuildMask = mask._scheduler._front
	var visible: Array[Vector2i] = []
	if front._tool == _tool and front._team == _team:
		for box: Rect2i in front._cells:
			var lo := box.position / SIDE
			var hi := (box.end + Vector2i.ONE * (SIDE - 1)) / SIDE
			for y in range(lo.y, hi.y):
				for x in range(lo.x, hi.x):
					var id := Vector2i(x, y)
					if not levels.has(id) and not _pending.has(id):
						tiles[id] = _bounds(id)
					if tiles.has(id) and not visible.has(id):
						visible.append(id)
	if tiles.is_empty():
		return
	_worker = mask.command._bf_placement._range_worker.new()
	_codes = _worker.get_script()
	var zones: Array[Vector3] = []
	if _tool == Tool.FOB:
		zones = mask._ranges.circles
	_worker.capture(mask, zones)
	if not visible.is_empty():
		_focus(front._cells[0], visible)
	if mask.command._bf_range_fade:
		if detail == null:
			detail = mask.command._bf_placement._edge_warm.new()
		if _pit_view_key != null and front.command.build_mode and front.command.tool == _tool and front.command.team == _team:
			detail._retain_pit_source()
		detail.begin(_worker)
	# The worker owns and mutates tiles after submission.
	var queued := tiles.keys()
	if _tool == Tool.TANKPIT and mask._background and detail != null:
		var visible_pit: bool = front.command.build_mode and front.command.tool == _tool and front.command.team == _team
		if not visible_pit:
			_worker.queue_pit_edges(queued, _recheck, SIDE)
	_task = WorkerThreadPool.add_task(_worker.run.bind(tiles), false, "Better Placement range")
	if _task < 0:
		_worker = null
		if detail != null:
			detail.retire_source()
		return
	for id in queued:
		_pending[id] = true
	for id in visible:
		if not _visible.has(id):
			_visible.append(id)
	if _tool == Tool.FOB and FobHouse.enabled:
		_housing = mask.command._bf_placement._house_range.new()
		_housing.queue_sites(mask, mask._scheduler._centre)

func poll() -> void:
	if _task < 0:
		if _pending.is_empty():
			_housing = null
		return
	if not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	var results: Dictionary = _worker.drain()
	for id in results:
		if _pending.has(id):
			_ready[id] = results[id]
			ready_turn = true
	if _retiring:
		# Finished, unaffected payloads keep their import permission.
		for id in _pending.keys():
			if not _ready.has(id):
				_pending.erase(id)
		if detail != null:
			detail.retire_source()
	_retiring = false
	_task = -1
	_worker = null

func cancel() -> void:
	if detail != null:
		detail.reset()
	if _task >= 0 and not _retiring:
		_retiring = true
		_worker.cancel()

func close() -> void:
	cancel()
	if detail != null:
		detail.close()
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	_worker = null
	_pending.clear()
	_ready.clear()

# A completed tile may still be waiting behind the background review queue.
# Only _pending retains permission to consume it after local invalidation.
func import_visible(boxes: Array, answers: PackedByteArray) -> void:
	_visible.clear()
	if _pending.is_empty():
		return
	for box: Rect2i in boxes:
		var lo := box.position / SIDE
		var hi := (box.end + Vector2i.ONE * (SIDE - 1)) / SIDE
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				var id := Vector2i(x, y)
				if _pending.has(id) and not _import_tile(id, answers):
					_visible.append(id)
					if _tool == Tool.FOB and _worker != null and not _retiring and _worker.can_query:
						_worker.mark_fob_obstacles(_bounds(id).intersection(box), answers)
	if _task >= 0 and not _retiring and _tool in [Tool.FOB, Tool.TANKPIT] and not boxes.is_empty():
		_focus(boxes[0], _visible)

func _focus(box: Rect2i, tiles: Array[Vector2i]) -> void:
	var centre: Vector2i = box.get_center() / SIDE
	tiles.sort_custom(func(a, b): return a.distance_squared_to(centre) > b.distance_squared_to(centre))
	_worker.focus(tiles)

func pit_dig_only(mask: BuildMask, k: int) -> bool:
	if not _pit_view_current(mask):
		return false
	var cell := Vector2i(k % _side, k / _side)
	var id := cell / SIDE
	if not _review_tiles.has(id):
		return false
	var data: PackedByteArray = _review_tiles[id]
	var local := cell - id * SIDE
	return data[local.y * _bounds(id).size.x + local.x] == _codes.DIG_ONLY

var _pit_view_key: Variant = null

func bind_pit_view(mask: BuildMask) -> void:
	_pit_view_key = mask._round_key

func release_pit_view() -> void:
	_pit_view_key = null
	if detail != null:
		detail._forget_retained_pit()

func _pit_view_current(mask: BuildMask) -> bool:
	return not _retiring and _pit_view_valid(mask)

func _pit_view_valid(mask: BuildMask) -> bool:
	return not awaiting_refresh and _tool == mask._tool and _team == mask._team and _pit_view_key != null and _pit_view_key == mask._round_key and _pit_view_key == mask._key

func prepare_pit_base_view(mask: BuildMask) -> bool:
	if not _pit_view_valid(mask) or detail == null:
		return false
	detail.refresh_pit_query()
	return detail.has_pit_snapshot()

func pit_base_code(k: int) -> int:
	var cell := Vector2i(k % _side, k / _side)
	return detail.foreground_pit_code(cell / SIDE, cell * 2, SIDE)

func retrack_pit_view(boxes: Array) -> void:
	_visible.clear()
	for box: Rect2i in boxes:
		var lo := box.position / SIDE
		var hi := (box.end + Vector2i.ONE * (SIDE - 1)) / SIDE
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				var id := Vector2i(x, y)
				if _pending.has(id) and not _visible.has(id):
					_visible.append(id)
	if _task >= 0 and not _retiring and not _visible.is_empty():
		_focus(boxes[0], _visible)

func collect_pit_ready(mask: BuildMask, until: int, paused: bool) -> void:
	if not _pit_view_current(mask):
		return
	# The pending dispatch from reset belongs to this view. Use an existing idle turn.
	if not paused and _task < 0 and _dispatch_pending:
		_start(mask)
		return
	# No capture, dispatch or wait on the foreground budget. Use the normal permission checks.
	for i in range(_visible.size() - 1, -1, -1):
		if Time.get_ticks_usec() >= until or (not paused and mask.game._idle_spent()):
			return
		var id := _visible[i]
		if not _pending.has(id):
			_visible.remove_at(i)
		elif _import_tile(id, mask._asked, mask):
			_visible.remove_at(i)

func collect_visible(mask: BuildMask) -> void:
	_start(mask)
	for i in range(_visible.size() - 1, -1, -1):
		var id := _visible[i]
		if not _pending.has(id) or _import_tile(id, mask._asked, mask):
			_visible.remove_at(i)

func _import_tile(id: Vector2i, answers: PackedByteArray, visible: BuildMask = null) -> bool:
	if not _pending.has(id):
		return false
	var data: PackedByteArray = _ready.get(id, PackedByteArray())
	if not data.is_empty():
		_ready.erase(id)
	elif _worker != null and not _retiring:
		data = _worker.take(id)
	if data.is_empty():
		return false
	_pending.erase(id)
	var box := _bounds(id)
	var index := 0
	# Only completed background samples can bypass pixel updates and review bookkeeping.
	var partial := data.has(_codes.ROAD_ONLY) or data.has(_codes.DOOR_ONLY) or data.has(_codes.DIG_ONLY)
	if visible == null and box.size.x % 8 == 0 and not partial and not data.has(_codes.REVIEW):
		for y in range(box.position.y, box.end.y):
			var start := y * _side + box.position.x
			for offset in range(start, start + box.size.x, 8):
				if answers.decode_u64(offset) == 0:
					answers.encode_u64(offset, data.decode_u64(index))
				else:
					for i in 8:
						if answers[offset + i] == 0:
							answers[offset + i] = data[index + i]
				index += 8
		_complete(id)
		return true
	var missing: Array[int] = []
	var clear: int = _codes.CLEAR
	for y in range(box.position.y, box.end.y):
		var row := y * _side
		for x in range(box.position.x, box.end.x):
			if answers[row + x] == 0:
				var value := data[index]
				answers[row + x] = 0 if value > clear else value
				if answers[row + x] == 0:
					missing.append(row + x)
				elif visible != null and visible._cand[row + x]:
					visible._px[row + x] = 255 if value == clear else 0
					visible._dirty = true
			index += 1
	if missing.is_empty():
		_complete(id)
	else:
		levels[id] = 0
		_remaining[id] = missing
		if partial:
			_review_tiles[id] = data
	return true

func step(mask) -> bool:
	var start := Time.get_ticks_usec()
	_start(mask)
	var answers: PackedByteArray = mask._asked
	var plan = mask.game.arena.plan
	if plan != null:
		plan.batch_begin()
	var n := 0
	while _stride != 0 or not _queue.is_empty():
		if _stride == 0:
			var id: Vector2i = _queue.back()
			distant = not _near.has(id)
			if _pending.has(id):
				if not _import_tile(id, answers):
					if _housing != null and not _housing.warm(mask, start + BuildMask.IDLE_US):
						_housing = null
					break
				if Time.get_ticks_usec() - start >= BuildMask.IDLE_US or mask.game._idle_spent():
					break
			# Imported tiles already have exact answers at every other cell.
			# Retain the unfinished cell across time slices and tool switches.
			if _remaining.has(id):
				var missing: Array = _remaining[id]
				while not missing.is_empty():
					var cell: int = missing.back()
					if answers[cell] == 0:
						_next = Vector2i(cell % _side, cell / _side)
						answers[cell] = _sample(mask, cell)
						if answers[cell]:
							n += 1
					if answers[cell]:
						missing.pop_back()
					if Time.get_ticks_usec() - start >= BuildMask.IDLE_US or mask.game._idle_spent():
						break
				if not missing.is_empty():
					break
				_remaining.erase(id)
				_review_tiles.erase(id)
				_complete(id)
			_queue.pop_back()
			_recheck.erase(id)
			if levels.get(id, 0) == STRIDES.size():
				if Time.get_ticks_usec() - start >= BuildMask.IDLE_US or mask.game._idle_spent():
					break
				continue
			_tile = _bounds(id)
			_stride = STRIDES[levels.get(id, 0)]
			_next = _tile.position
		var k := _next.y * _side + _next.x
		if answers[k] == 0:
			answers[k] = _sample(mask, k)
			if answers[k] != 0:
				n += 1
		if answers[k] != 0:
			_advance()
		if Time.get_ticks_usec() - start >= BuildMask.IDLE_US or mask.game._idle_spent():
			break
	if plan != null:
		plan.batch_end()
	mask.asked += n
	mask.spent_us += Time.get_ticks_usec() - start
	return _stride != 0 or not _queue.is_empty()

# Only use hints owned by the current tile generation. Zero asks the normal
# walker to run its complete placement test.
func finish_ground(mask, cell: Vector2i) -> int:
	var id := cell / SIDE
	var code: int
	var p := _at(cell)
	if mask._trench_update != null:
		var update = mask._trench_update
		var old: int = update.cells.get(cell.y * _side + cell.x, 0)
		if old:
			return update.answer(mask.game, p, old)
	if _review_tiles.has(id):
		var data: PackedByteArray = _review_tiles[id]
		var local := cell - id * SIDE
		code = data[local.y * _bounds(id).size.x + local.x]
		if code <= _codes.CLEAR:
			return 0
	elif _tool == Tool.FOB and _pending.has(id) and not _ready.has(id) and _worker != null and not _retiring and _worker.can_query:
		# Only a still-authorized tile may use the in-flight snapshot.
		code = _worker.fob_answer(p, _worker.base_index(cell), true)
		if code <= _codes.CLEAR:
			return code
	else:
		return 0
	return _review_ground(mask, p, code)

func edge_clear(mask, point: Vector2i, code := 0, previous := 0, front_tile := Vector2i(-1, -1), view = null) -> bool:
	var p := _origin + (Vector2(point) + Vector2.ONE) * (CELL * 0.5)
	var at := Vector3(p.x, 0, p.y)
	if _tool == Tool.TANKPIT:
		if front_tile.x >= 0 and detail != null:
			var probe: int = detail.foreground_pit_code(front_tile, point, SIDE)
			if probe == _codes.BLOCKED:
				return false
			if probe == _codes.CLEAR:
				return true
			if probe == _codes.DIG_ONLY:
				return mask._sampling.dig_clear(mask, at, INF, _team)
		if code and code == _codes.DIG_ONLY:
			return mask._sampling.dig_clear(mask, at, INF, _team)
		if view != null:
			return view.pit_fallback(mask, point, at)
		return mask._sampling._pit_clear(mask, at, _team)
	if previous:
		var reused: int = mask._trench_update.answer(mask.game, p, previous)
		if reused:
			return reused == 2
	if code:
		var answer := _review_ground(mask, p, code)
		if answer:
			return answer == 2
	var site = FobHouse.site_of(mask.game, at) if FobHouse.enabled else null
	# A live conversion site keeps its native placement rules.
	if site == null and _tool == Tool.FOB and front_tile.x >= 0 and detail != null:
		if detail.foreground_blocked(front_tile, point, SIDE):
			return false
	var plans: Dictionary = mask._ranges.house_plans[_team]
	var planned := site != null and plans.has(site)
	if planned:
		mask.game.set_meta(&"bp_range_house", plans[site])
	var ok: bool = mask.command.ground_error(_tool, at, _team).is_empty()
	if planned:
		mask.game.remove_meta(&"bp_range_house")
	return ok

func _review_ground(mask, p: Vector2, code: int) -> int:
	var w := Vector3(p.x, 0, p.y)
	var net: SupplyNet = mask.game.supply
	if code == _codes.DIG_ONLY:
		return 2 if mask._sampling.dig_clear(mask, w, INF, _team) else 1
	if code == _codes.ROAD_ONLY:
		return 2 if net._road_up_error(w, _team).is_empty() else 1
	# Same offsets as FobDoors.any_open_at, sharing the obstacle list for
	# this frame. Keep the native check for water, cliffs and map bounds.
	if _door_frame != Engine.get_process_frames():
		_door_frame = Engine.get_process_frames()
		_obstacles = net._obstacles()
		var main: bool = mask._ranges._main
		var d := Fob.door_off(main)
		var x := HescoPlan.gate_x(main) if HescoFob.on else 0.0
		_offsets = [Vector3(x, 0, d), Vector3(d, 0, 0), Vector3(-x, 0, -d), Vector3(-d, 0, 0)]
	for offset in _offsets:
		if SupplyNet.FOB_DOORS.open(net, w, w + offset, _obstacles):
			return 2
	return 0

func _sample(mask, k: int) -> int:
	if not _review_tiles.is_empty():
		var answer := finish_ground(mask, _next)
		if answer:
			return answer
	if mask._scheduler.houses != null:
		return mask._scheduler.houses.sample(mask, k)
	var p := _at(_next)
	var at := Vector3(p.x, 0, p.y)
	if _tool == Tool.FOB:
		return 2 if mask.command.ground_error(_tool, at, _team).is_empty() else 1
	return 2 if mask._sampling.query(mask, at) else 1

func _advance() -> void:
	_next.x += _stride
	if _next.x >= _tile.end.x:
		_next.x = _tile.position.x
		_next.y += _stride
		if _next.y >= _tile.end.y:
			var id := _tile.position / SIDE
			levels[id] = levels.get(id, 0) + 1
			if levels[id] == STRIDES.size():
				if detail != null:
					detail.changed()
				_review_tiles.erase(id)
			_stride = 0
