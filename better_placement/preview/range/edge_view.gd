extends RefCounted

# The local texture starts at the first base centre. Even pixels reproduce
# the old samples. Line tools also resolve narrow gaps between equal corners.
var _texture: ImageTexture
var pit_image: Image
var pit_origin := Vector2i.ZERO
var _origin := Vector2i.ZERO
var _width := 0
var _pixels := PackedByteArray()
var _pending := PackedInt32Array()
var _local := PackedInt32Array()
var _local_box := Rect2i()
var _local_index := 0
var _pit_sampler
var _pit_test: Callable
var _pit_misses := 0
var _pit_scanned := 0
var _recent := {}
var _used := {}
var waiting := false

func invalidate(changes: Array, origin: Vector2) -> void:
	_clear_pit_test()
	# Point keys lie on the one-metre grid between base sample centres.
	if changes.is_empty():
		_recent.clear()
		_used.clear()
		return
	for rect: Rect2 in changes:
		var local := Rect2(rect.position - origin - Vector2.ONE, rect.size).grow(BuildMask.CELL_M)
		for cache in [_recent, _used]:
			for point: Vector2i in cache.keys():
				if local.has_point(Vector2(point)):
					cache.erase(point)

func _clear_pit_test() -> void:
	_pit_test = Callable()
	_pit_sampler = null
	_pit_misses = 0
	_pit_scanned = 0

func reset() -> void:
	_clear_pit_test()
	if not _local.is_empty():
		_used.clear()
	_local.clear()
	_local_index = 0
	waiting = false
	_pending.clear()

# Project the cached world cells immediately. Only the exact pass writes answers.
func snapshot(mask, atlas) -> bool:
	var _timing = mask.command._bf_placement._measure(&"edge")
	_build(mask, atlas)
	waiting = true
	if _pending.is_empty() and not mask._walking:
		return false
	var n: int = mask._n
	for k in _pending:
		if atlas == null or atlas.prior_edges.is_empty():
			break
		var pos := Vector2i(k % n, k / n)
		var old = atlas.prior_edges.get(pos / atlas.SIDE)
		if old != null:
			var bits: int = old[(pos.y % atlas.SIDE) * atlas.SIDE + pos.x % atlas.SIDE]
			if bits:
				_write(pos.x, pos.y, bits)
	_upload_texture(mask)
	if mask._walking:
		reset()
	return true

func publish(mask, atlas) -> bool:
	var _timing = mask.command._bf_placement._measure(&"edge")
	if not waiting:
		_build(mask, atlas)
	if atlas == null:
		if not _local_edges(mask):
			waiting = true
			return false
	elif not _pending.is_empty():
		_sample(mask, atlas)
		if not _pending.is_empty():
			waiting = true
			return false
	waiting = false
	_clear_pit_test()
	_upload_texture(mask)
	_recent = _used
	_used = {}
	return true

func _upload_texture(mask) -> void:
	var _upload = mask.command._bf_placement._measure(&"edge_upload")
	var image := Image.create_from_data(_width, _width, false, Image.FORMAT_R8, _pixels)
	if _texture == null or _texture.get_width() != _width:
		_texture = ImageTexture.create_from_image(image)
	else:
		_texture.update(image)
	if mask._tool == CommandLayer.Tool.TANKPIT:
		pit_image = image
		pit_origin = _origin
	mask._mat.set_shader_parameter("bp_detail", _texture)
	mask._mat.set_shader_parameter("bp_grid", Vector3(_origin.x, _origin.y, _width))

# A snapped site plan can open a narrow gap one cell inside a boundary.
func _near_edge(source: PackedByteArray, k: int, n: int) -> bool:
	var x := k % n
	if x == 0 or x + 2 >= n or k < n or k >= n * (n - 2):
		return true
	var a := source[k]
	for row in range(k - n, k + 3 * n, n):
		if source[row - 1] != a or source[row + 2] != a:
			return true
		if source[row] != a or source[row + 1] != a:
			return true
	return false

func _build(mask, atlas) -> void:
	var box: Rect2i = mask._cells[0]
	var n: int = mask._n
	_origin = box.position
	_width = maxi(box.size.x, box.size.y) * 2
	var base := Image.create_from_data(n, n, false, Image.FORMAT_R8, mask._px)
	var crop := Image.create_empty(_width / 2, _width / 2, false, Image.FORMAT_R8)
	crop.blit_rect(base, box, Vector2i.ZERO)
	crop.resize(_width, _width, Image.INTERPOLATE_NEAREST)
	_pixels = crop.get_data()
	var source: PackedByteArray = mask._px
	var active: PackedByteArray = mask._cand
	var stride: int = atlas.SIDE if atlas != null else n
	var end := box.end - Vector2i.ONE
	const Tool = CommandLayer.Tool
	var lines: bool = mask._tool in [Tool.TRENCH, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO]
	var pit: bool = mask._tool == Tool.TANKPIT
	var defense = mask._ranges.defense
	var radius := BuildMask.CELL_M * 0.5
	if mask._tool in [Tool.MINE, Tool.CWALL]:
		radius += TrenchNet.CELL * 0.5
	var extra := PackedByteArray()
	if lines:
		extra = mask.command._bf_placement._range_batch.new().line_detail(mask, box)
	for ty in range(box.position.y / stride, end.y / stride + 1):
		for tx in range(box.position.x / stride, end.x / stride + 1):
			var id := Vector2i(tx, ty)
			var tile = atlas.edges.get(id) if atlas != null else null
			var warm := tile is PackedByteArray
			if not warm and atlas != null:
				tile = atlas.partial_edges.get(id)
			var lo := (id * stride).max(box.position)
			var hi := (id * stride + Vector2i.ONE * stride).min(end)
			for y in range(lo.y, hi.y):
				var row := y * n
				var local := (y - ty * stride) * stride - tx * stride
				for x in range(lo.x, hi.x):
					var k := row + x
					var bits: int = 0
					if tile != null:
						bits = tile[local + x]
					if not bits:
						var a := source[k]
						if a == source[k + 1] and a == source[k + n] and a == source[k + n + 1]:
							var thin := lines and extra[(y - box.position.y) * box.size.x + x - box.position.x] != 0
							if not thin and defense != null:
								var center: Vector2 = mask._origin + Vector2(x + 1, y + 1) * BuildMask.CELL_M
								thin = defense.crosses(center, radius)
							if not thin and (not (lines or pit) or not _near_edge(source, k, n)):
								continue
							if warm and atlas.partial_edges.has(id):
								bits = atlas.partial_edges[id][local + x]
					if not active[k] or not active[k + 1] or not active[k + n] or not active[k + n + 1]:
						continue
					if bits:
						_write(x, y, bits)
					else:
						_pending.append(k)

# Only evaluate new midpoints. Keep one window of exact answers.
func _local_edges(mask) -> bool:
	var first := _origin * 2
	if _local.is_empty():
		_queue_local(mask, first)
	if _local.is_empty():
		return true
	var start: Vector2 = mask._origin + Vector2(first) + Vector2.ONE
	var end: int = mask._sampling.sample_edges(mask, _local, _pixels, start, _width, _local_box, _local_index)
	for i in range(_local_index, end):
		var k := _local[i]
		_used[first + Vector2i(k % _width, k / _width)] = _pixels[k]
	_local_index = end
	if end < _local.size():
		return false
	_local.clear()
	_local_index = 0
	return true

func _queue_local(mask, first: Vector2i) -> void:
	var n: int = mask._n
	var lo := Vector2i.ONE * _width
	var hi := Vector2i.ZERO
	var offsets: Array = mask.command._bf_placement._edge_warm.OFFSETS
	for cell in _pending:
		var base := Vector2i(cell % n, cell / n) * 2
		for off: Vector2i in offsets:
			var point := base + off
			if _used.has(point):
				continue
			var local := point - first
			var index := local.y * _width + local.x
			if _recent.has(point):
				_pixels[index] = _recent[point]
			else:
				_local.append(index)
				lo = lo.min(local)
				hi = hi.max(local)
			_used[point] = _pixels[index]
	_local_box = Rect2i(lo, hi - lo + Vector2i.ONE)
	_pending.clear()

func _write(x: int, y: int, bits: int) -> void:
	var k := ((y - _origin.y) * _width + x - _origin.x) * 2
	_pixels[k + 1] = 255 if bits & 1 else 0
	_pixels[k + _width] = 255 if bits & 2 else 0
	_pixels[k + _width + 1] = 255 if bits & 4 else 0
	_pixels[k + _width + 2] = 255 if bits & 8 else 0
	_pixels[k + _width * 2 + 1] = 255 if bits & 16 else 0

func pit_fallback(mask, point: Vector2i, at: Vector3) -> bool:
	_pit_misses += 1
	return mask._sampling._pit_clear(mask, at, mask._team)

func _sample(mask, atlas) -> void:
	var plan = mask.game.arena.plan
	var batch: bool = mask._tool == CommandLayer.Tool.TANKPIT and plan != null and not plan._batch_on
	var until: int = Time.get_ticks_usec() + (mask.VISIBLE_US if mask._tool == CommandLayer.Tool.TANKPIT else BuildMask.IDLE_US)
	if mask._tool == CommandLayer.Tool.TANKPIT and atlas.detail != null:
		atlas.detail.refresh_pit_query()
	if batch:
		plan.batch_begin()
	# Wait for evidence of repeated snapshot misses before building a grid.
	if _pit_misses >= maxi(12, _pit_scanned) and _pit_sampler == null and _pending.size() >= 16:
		_pit_sampler = mask.command._bf_placement._large_range.new()
		_pit_test = _pit_sampler.pit_edge_test(mask, _pending)
	var n: int = mask._n
	var offsets: Array = mask.command._bf_placement._edge_warm.OFFSETS
	var remaining := _pending.size()
	var local_pit := _pit_test.is_valid()
	while not _pending.is_empty() and Time.get_ticks_usec() < until:
		var k := _pending[_pending.size() - 1]
		_pending.resize(_pending.size() - 1)
		var pos := Vector2i(k % n, k / n)
		var id: Vector2i = pos / atlas.SIDE
		var tile = atlas.edges.get(id)
		var index: int = (pos.y % atlas.SIDE) * atlas.SIDE + pos.x % atlas.SIDE
		var bits := 0
		if tile is PackedByteArray:
			bits = tile[index]
		if not bits:
			var update = mask._trench_update
			var old: int = update.edges[id][index] if update != null and update.edges.has(id) else 0
			for i in offsets.size():
				var point: Vector2i = pos * 2 + offsets[i]
				if not _used.has(point):
					if _recent.has(point):
						_used[point] = _recent[point]
					elif local_pit:
						# This exact grid covers all remaining points in one sector.
						_used[point] = _pit_test.call(point.y * (2 * n) + point.x)
					else:
						var previous := (2 if old & (1 << i) else 1) if old else 0
						_used[point] = atlas.edge_clear(mask, point, 0, previous, id, self)
				if _used[point]:
					bits |= 1 << i
			# Retain exact foreground work across moves and tool switches.
			if not atlas.partial_edges.has(id):
				var partial := PackedByteArray()
				partial.resize(atlas.SIDE * atlas.SIDE)
				atlas.partial_edges[id] = partial
			atlas.partial_edges[id][index] = bits | mask.command._bf_placement._edge_warm.MIXED
		_write(pos.x, pos.y, bits)
	_pit_scanned += remaining - _pending.size()
	if batch:
		plan.batch_end()
