extends RefCounted

# One progress map per team/tool. Exact answers live only in BuildMask._asked.
const Tool = CommandLayer.Tool
const SIDE := 32
const CELL := BuildMask.CELL_M
const STRIDES := [4, 2, 1]
var levels := {}
var _worker
var _task := -1
var _pending := {}
var _queue: Array[Vector2i] = []
var _tile := Rect2i()
var _stride := 0
var _next := Vector2i.ZERO
var _side := 0
var _origin := Vector2.ZERO
var _team := -1
var _tool := -1

func reset(mask, changes: Array[Rect2]) -> void:
	_side = mask._n
	_origin = mask._origin
	_team = mask._team
	_tool = mask._tool
	if changes.is_empty():
		levels.clear()
		_pending.clear()
		if _task >= 0:
			_worker.cancel()
	for rect in changes:
		var a := Vector2i(((rect.position - _origin) / (CELL * SIDE)).floor()).max(Vector2i.ZERO)
		var b := Vector2i(((rect.end - _origin) / (CELL * SIDE)).ceil())
		var count := ceili(float(_side) / SIDE)
		for j in range(a.y, mini(b.y, count)):
			for i in range(a.x, mini(b.x, count)):
				levels.erase(Vector2i(i, j))
				_pending.erase(Vector2i(i, j))

func _bounds(id: Vector2i) -> Rect2i:
	var start := id * SIDE
	return Rect2i(start, Vector2i(SIDE, SIDE).min(Vector2i(_side, _side) - start))

func _at(cell: Vector2i) -> Vector2:
	return _origin + (Vector2(cell) + Vector2.ONE * 0.5) * CELL

# Native spacing applies to FOB only. House sites precede the spacing checks.
func _zones(c: CommandLayer) -> Array[Vector3]:
	var circles: Array[Vector3] = []
	var net = c.game.supply
	if _tool != Tool.FOB or FrontFobsAnywhere.battle_on(net) or not net.rule_on("--nofobspacing"):
		return circles
	for f in net.fobs:
		if not is_instance_valid(f) or f.hp <= 0 or (f.team != _team and not f.built):
			continue
		var radius: float = net.own_spacing() if f.team == _team else net.enemy_spacing()
		var p: Vector3 = f.global_position
		if radius > absf(p.y):
			circles.append(Vector3(p.x, p.z, sqrt(radius * radius - p.y * p.y)))
	return circles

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
	var zones := _zones(c)
	if _tool == Tool.FOB and not FrontFobsAnywhere.battle_on(net) and net._has_base(_team) and gate.is_finite() and gate != Vector3.ZERO:
		var depot: float = edge if net.rule_on("--nofobspacing") else net.own_depot_clear()
		if depot > absf(gate.y):
			zones.append(Vector3(home.x, home.y, sqrt(depot * depot - gate.y * gate.y)))
	var jobs := PackedInt64Array()
	var answers: PackedByteArray = mask._asked
	_queue.clear()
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
				levels[id] = STRIDES.size()
				for y in range(box.position.y, box.end.y):
					for x in range(box.position.x, box.end.x):
						if answers[y * _side + x] == 0:
							answers[y * _side + x] = 1
				continue
			var score := _score(_at(box.get_center()), c.game.camera, home, flags, edge)
			# Native integer sort. Low digits identify the tile, high digits order passes.
			for pass_id in range(level, STRIDES.size()):
				jobs.append(-roundi(score + pass_id * 160) * total + j * count + i)
	jobs.sort()
	for job in jobs:
		var index := posmod(job, total)
		_queue.append(Vector2i(index % count, index / count))

	_start(mask, zones)

# A reset removes permission to import old tiles, even if the task finishes later.
func _start(mask, zones: Array[Vector3]) -> void:
	if _worker != null or _queue.is_empty():
		return
	var net = mask.game.supply
	if _tool == Tool.FOB and ((SupplyNet.zone_check.is_valid() and net.campaign_rules()) or FrontFobsAnywhere.battle_on(net)):
		return
	var tiles := {}
	for index in range(_queue.size() - 1, -1, -1):
		var id := _queue[index]
		if not levels.has(id) and not tiles.has(id):
			tiles[id] = _bounds(id)
			_pending[id] = true
	if tiles.is_empty():
		return
	_worker = mask.command._bf_placement._range_worker.new()
	_worker.capture(mask, zones)
	_task = WorkerThreadPool.add_task(_worker.run.bind(tiles), false, "Better Placement range")

func poll() -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _task < 0 and _pending.is_empty():
		_worker = null

func close() -> void:
	if _task >= 0:
		_worker.cancel()
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	_worker = null
	_pending.clear()

func _import_tile(id: Vector2i, answers: PackedByteArray) -> bool:
	var data: PackedByteArray = _worker.take(id)
	if data.is_empty():
		return false
	_pending.erase(id)
	var box := _bounds(id)
	var index := 0
	var complete := true
	for y in range(box.position.y, box.end.y):
		var row := y * _side
		for x in range(box.position.x, box.end.x):
			if answers[row + x] == 0:
				answers[row + x] = data[index]
				if data[index] == 0:
					complete = false
			index += 1
	levels[id] = STRIDES.size() if complete else 0
	return true

func step(mask) -> bool:
	var start := Time.get_ticks_usec()
	var answers: PackedByteArray = mask._asked
	var plan = mask.game.arena.plan
	if plan != null:
		plan.batch_begin()
	var n := 0
	while _stride != 0 or not _queue.is_empty():
		if _stride == 0:
			var id: Vector2i = _queue.back()
			if _pending.has(id):
				if not _import_tile(id, answers):
					break
				if Time.get_ticks_usec() - start >= BuildMask.IDLE_US or mask.game._idle_spent():
					break
			_queue.pop_back()
			if levels.get(id, 0) == STRIDES.size():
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

func _sample(mask, k: int) -> int:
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
			_stride = 0
