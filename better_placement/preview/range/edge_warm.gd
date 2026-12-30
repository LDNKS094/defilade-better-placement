extends RefCounted

# The low five bits describe top, left, centre, right and bottom. A mixed
# cell with five blocked samples must remain distinct from a uniform cell.
const OFFSETS := [Vector2i(1, 0), Vector2i(0, 1), Vector2i.ONE, Vector2i(2, 1), Vector2i(1, 2)]
const MIXED := 32

var _source
var _retained_pit
var _retained_stale := {}

func _forget_retained_pit() -> void:
	_retained_pit = null
	_retained_stale.clear()

func _retain_pit_source() -> void:
	if _source != null and _source.live_pit_snapshot():
		_retained_pit = _source
		_retained_stale = _stale.duplicate()
var _changed := false
var _stale := {}
var _task := -1
var _stop: Semaphore
var _tiles := []
var _reviewed := {}
var _scan := []
var _scan_index := 0
var _scan_done := 0

class Tile:
	var id: Vector2i
	var ticket: RefCounted
	var box: Rect2i
	var stale := false
	var answers := PackedByteArray()
	var width := 0
	var bits := PackedByteArray()
	var pending := PackedInt32Array()

func begin(worker) -> void:
	_source = worker
	_stale.clear()
	_changed = true

func retire_source() -> void:
	_source = null
	_changed = true

# The base walker retains a partial snapshot after local edits. Its other
# tiles are still usable, but these points need live placement checks.
func invalidate(id: Vector2i) -> void:
	if _retained_pit != null:
		_retained_stale[id] = true
	_stale[id] = true
	_changed = true

func refresh_pit_query() -> void:
	if _source == null:
		return
	_source.refresh_pit_query()

func has_pit_snapshot() -> bool:
	return (_source != null and _source.live_pit_snapshot()) or _retained_pit != null

func foreground_pit_code(id: Vector2i, point: Vector2i, stride: int) -> int:
	var neighbour := point / (2 * stride)
	if _source != null and _source.live_pit_snapshot():
		if _retained_pit != null:
			_forget_retained_pit()
		if _stale.has(id) or _stale.has(neighbour):
			return 0
		return _source.foreground_pit_code(point)
	if _retained_pit != null and not (_retained_stale.has(id) or _retained_stale.has(neighbour)):
		return _retained_pit.foreground_pit_code(point, true)
	return 0

func foreground_blocked(id: Vector2i, point: Vector2i, stride: int) -> bool:
	if _source == null or _stale.has(id) or _stale.has(point / (2 * stride)):
		return false
	return _source.foreground_edge_blocked(point)

func reset() -> void:
	_forget_retained_pit()
	if _task >= 0:
		_stop.post()
	_reviewed.clear()
	_scan.clear()
	_scan_index = 0
	_scan_done = 0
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
func pending(atlas) -> bool:
	if _task >= 0:
		return WorkerThreadPool.is_task_completed(_task)
	return not _tiles.is_empty() or (atlas._task < 0 and (_changed or _scan_index < _scan.size()))

func tick(atlas, mask, answers: PackedByteArray, until: int) -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if not _tiles.is_empty():
		_review(atlas, mask, until)
	if _tiles.is_empty() and atlas._task < 0 and Time.get_ticks_usec() < until and not mask.game._idle_spent():
		_dispatch(atlas, mask, answers, until)

func _dispatch(atlas, mask, answers: PackedByteArray, until: int) -> void:
	if _scan_index == _scan.size():
		if not _changed:
			return
		_changed = false
		_scan = atlas.levels.keys()
		_scan_index = 0
		_scan_done = 0
	var n: int = atlas._side
	var count := ceili(float(n) / atlas.SIDE)
	while _scan_index < _scan.size() and Time.get_ticks_usec() < until and not mask.game._idle_spent():
		var id: Vector2i = _scan[_scan_index]
		_scan_index += 1
		if atlas.levels.get(id, 0) != atlas.STRIDES.size():
			continue
		_scan_done += 1
		if atlas.edges.has(id):
			continue
		var ready := true
		for step: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			var adjacent := id + step
			if adjacent.x < count and adjacent.y < count and atlas.levels.get(adjacent, 0) != atlas.STRIDES.size():
				ready = false
				break
		if not ready:
			continue
		var tile := Tile.new()
		tile.id = id
		tile.stale = _source == null or _stale.has(id)
		tile.box = atlas._bounds(id)
		# The worker owns a copy of the tile plus the right and bottom samples.
		var end := (tile.box.end + Vector2i.ONE).min(Vector2i.ONE * n)
		tile.width = end.x - tile.box.position.x
		for y in range(tile.box.position.y, end.y):
			var row := y * n + tile.box.position.x
			tile.answers.append_array(answers.slice(row, row + tile.width))
		if atlas.partial_edges.has(id):
			tile.bits = atlas.partial_edges[id].duplicate()
		tile.ticket = atlas.request_edge(id)
		_tiles.append(tile)
	if not _tiles.is_empty():
		_tiles.reverse() # Review earlier imports first.
		_stop = Semaphore.new()
		_task = WorkerThreadPool.add_task(_sample.bind(_source, n, atlas.SIDE), false, "Placement edges")
		if _task < 0:
			# No worker owns these tickets. Never publish their uninitialized buffers.
			for tile: Tile in _tiles:
				if is_same(atlas.edges.get(tile.id), tile.ticket):
					atlas.edges.erase(tile.id)
			_tiles.clear()
			_scan.clear()
			_scan_index = 0
			_scan_done = 0
			_changed = true
			push_error("Better Placement could not schedule edge sampling")
			return
	if _scan_index == _scan.size() and not _changed:
		_scan.clear()
		_scan_index = 0
		_release_if_complete(atlas)

func _sample(worker, n: int, stride: int) -> void:
	for tile: Tile in _tiles:
		if _stop.try_wait():
			return
		var start := tile.box.position
		var end := tile.box.end.min(Vector2i.ONE * (n - 1))
		tile.bits.resize(stride * stride)
		for y in range(start.y, end.y):
			for x in range(start.x, end.x):
				var k := (y - start.y) * tile.width + x - start.x
				var a := tile.answers[k]
				if a == tile.answers[k + 1] and a == tile.answers[k + tile.width] and a == tile.answers[k + tile.width + 1]:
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
		tile.answers.clear()

func _review(atlas, mask, until: int) -> void:
	if Time.get_ticks_usec() >= until or mask.game._idle_spent():
		return
	var plan = mask.game.arena.plan
	var batch: bool = atlas._tool == CommandLayer.Tool.TANKPIT and plan != null and not plan._batch_on
	if batch:
		plan.batch_begin()
	while not _tiles.is_empty() and Time.get_ticks_usec() < until and not mask.game._idle_spent():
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
			if Time.get_ticks_usec() >= until or mask.game._idle_spent():
				break
		if not tile.pending.is_empty():
			break
		atlas.publish_edge(tile.id, tile.ticket, tile.bits)
		_tiles.pop_back()
		_reviewed.clear()
	if batch:
		plan.batch_end()
	_release_if_complete(atlas)

# Keep the snapshot available until the last tickets have been reviewed.
func _release_if_complete(atlas) -> void:
	if _tiles.is_empty() and _scan.is_empty() and not _changed:
		var count := ceili(float(atlas._side) / atlas.SIDE)
		if _scan_done == count * count:
			_forget_retained_pit()
			_source = null
