extends RefCounted

# The low five bits describe top, left, centre, right and bottom. A mixed
# cell with five blocked samples must remain distinct from a uniform cell.
const OFFSETS := [Vector2i(1, 0), Vector2i(0, 1), Vector2i.ONE, Vector2i(2, 1), Vector2i(1, 2)]
const MIXED := 32
const REVIEW_US := 900

var _source
var _changed := false
var _stale := {}
var _task := -1
var _stop: Semaphore
var _tiles := []
var _reviewed := {}

class Tile:
	var id: Vector2i
	var ticket: RefCounted
	var box: Rect2i
	var stale := false
	var bits := PackedByteArray()
	var pending := PackedInt32Array()

func begin(worker) -> void:
	_source = worker
	_stale.clear()
	_changed = true

# The base walker retains a partial snapshot after local edits. Its other
# tiles are still usable, but these points need live placement checks.
func invalidate(id: Vector2i) -> void:
	_stale[id] = true
	_changed = true

func reset() -> void:
	if _task >= 0:
		_stop.post()
	_reviewed.clear()
	_stale.clear()
	_source = null
	_changed = false

func close() -> void:
	reset()
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	_tiles.clear()

func changed() -> void:
	_changed = true

# Read the worker's terrain caches only after its base raster job exits.
func tick(atlas, mask, answers: PackedByteArray) -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if not _tiles.is_empty():
		_review(atlas, mask)
	if not _tiles.is_empty() or not _changed or atlas._task >= 0 or answers.is_empty():
		return
	_changed = false
	var n: int = atlas._side
	var count := ceili(float(n) / atlas.SIDE)
	var done := 0
	for id: Vector2i in atlas.levels:
		if atlas.levels[id] != atlas.STRIDES.size():
			continue
		done += 1
		if atlas.edges.has(id):
			continue
		var ready := true
		for step: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			var adjacent := id + step
			if adjacent.x < count and adjacent.y < count and atlas.levels.get(adjacent, 0) != atlas.STRIDES.size():
				ready = false
				break
		if ready:
			var tile := Tile.new()
			tile.id = id
			tile.stale = _source == null or _stale.has(id)
			tile.box = atlas._bounds(id)
			if atlas.partial_edges.has(id):
				tile.bits = atlas.partial_edges[id].duplicate()
			tile.ticket = atlas.request_edge(id)
			_tiles.append(tile)
	if not _tiles.is_empty():
		_tiles.reverse() # Review earlier imports first.
		_stop = Semaphore.new()
		_task = WorkerThreadPool.add_task(_sample.bind(_source, answers.duplicate(), n, atlas.SIDE), false, "Placement edges")
	if done == count * count:
		_source = null

func _sample(worker, answers: PackedByteArray, n: int, stride: int) -> void:
	for tile: Tile in _tiles:
		if _stop.try_wait():
			return
		var start := tile.box.position
		var end := tile.box.end.min(Vector2i.ONE * (n - 1))
		tile.bits.resize(stride * stride)
		for y in range(start.y, end.y):
			for x in range(start.x, end.x):
				var k := y * n + x
				var a := answers[k]
				if a == answers[k + 1] and a == answers[k + n] and a == answers[k + n + 1]:
					continue
				var local := (y - start.y) * stride + x - start.x
				if tile.bits[local]:
					continue
				var bits := MIXED
				for i in OFFSETS.size():
					if tile.stale:
						tile.pending.append((local << 6) | (i << 3))
						continue
					var code: int = worker.edge_answer(Vector2i(x, y) * 2 + OFFSETS[i])
					if code == worker.CLEAR:
						bits |= 1 << i
					elif code != worker.BLOCKED:
						tile.pending.append((local << 6) | (i << 3) | code)
				tile.bits[local] = bits

func _review(atlas, mask) -> void:
	var until := Time.get_ticks_usec() + REVIEW_US
	var plan = mask.game.arena.plan
	var batch: bool = atlas._tool == CommandLayer.Tool.TANKPIT and plan != null and not plan._batch_on
	if batch:
		plan.batch_begin()
	while not _tiles.is_empty():
		var tile: Tile = _tiles.back()
		if not is_same(atlas.edges.get(tile.id), tile.ticket):
			_tiles.pop_back()
			_reviewed.clear()
			continue
		while not tile.pending.is_empty():
			var item := tile.pending[tile.pending.size() - 1]
			tile.pending.resize(tile.pending.size() - 1)
			var k := item >> 6
			var i := (item >> 3) & 7
			var cell := tile.box.position + Vector2i(k % atlas.SIDE, k / atlas.SIDE)
			var point: Vector2i = cell * 2 + OFFSETS[i]
			if not _reviewed.has(point):
				_reviewed[point] = atlas.edge_clear(mask, point, item & 7)
			if _reviewed[point]:
				tile.bits[k] |= 1 << i
			if Time.get_ticks_usec() >= until:
				break
		if not tile.pending.is_empty():
			break
		atlas.publish_edge(tile.id, tile.ticket, tile.bits)
		_tiles.pop_back()
		_reviewed.clear()
		if Time.get_ticks_usec() >= until:
			break
	if batch:
		plan.batch_end()
