# Verify a worker snapshot without advancing the world during the comparison.
const Tool = CommandLayer.Tool

# Exercise short rows, overlapping final groups and clipping on an unaligned grid.
func check_paint(worker) -> String:
	worker._side = 23
	worker._origin = Vector2.ZERO
	worker._cell = 1.0
	var layer := PackedByteArray()
	layer.resize(23 * 23)
	layer.fill(5)
	for width in range(25):
		for left in [-2, 0, 3, 19, 24]:
			var got := layer.duplicate()
			worker._paint(got, Rect2(left, 1, width, 2), 16)
			var expected := layer.duplicate()
			for y in [1, 2]:
				for x in range(maxi(0, left), mini(23, left + width)):
					expected[y * 23 + x] |= 16
			if got != expected:
				return "Range paint mismatch at x=%d width=%d" % [left, width]
	# At y=4.5 the footprint touches the first reservation at x=2.5
	# and x=7.5. Only strict overlaps with non-parks can bypass review.
	worker._blocked.resize(23 * 23)
	worker._review.resize(23 * 23)
	worker._spawn = Vector2(0, -100)
	worker._reservations[Rect2(3.5, 3.5, 3, 3)] = false
	worker._reservations[Rect2(11.5, 3.5, 3, 3)] = true
	worker._reservations[Rect2(19.5, 4.5, 0, 0)] = false
	worker._mark_reservations(Rect2(-1, -1, 2, 2), 0)
	for x in range(23):
		var k := 4 * 23 + x
		if worker._blocked[k] != int(x >= 3 and x <= 6):
			return "Unexpected reservation block at x=%d" % x
		if worker._review[k] != int((x >= 2 and x <= 7) or (x >= 10 and x <= 15) or (x >= 18 and x <= 20)):
			return "Missing reservation edge or park review at x=%d" % x
	return ""

# Inject packed results into the real worker mailbox and compare against a scalar import.
func check_tile_import(bp) -> String:
	var patterns: Array[PackedByteArray] = [
		PackedByteArray([1]), PackedByteArray([2]), PackedByteArray([1, 2, 2]),
		PackedByteArray([0]), PackedByteArray([3]), PackedByteArray([4]), PackedByteArray([1, 2, 0, 3, 4]),
	]
	for id: Vector2i in [Vector2i.ZERO, Vector2i.ONE]:
		for pattern in patterns:
			var atlas = bp._atlas.new()
			var worker = bp._range_worker.new()
			var side: int = atlas.SIDE + 13
			atlas._side = side
			atlas._worker = worker
			atlas._codes = worker.get_script()
			var box: Rect2i = atlas._bounds(id)
			var answers := PackedByteArray()
			answers.resize(side * side)
			var expected := answers.duplicate()
			var missing: Array[int] = []
			var data := PackedByteArray()
			for y in range(box.position.y, box.end.y):
				for x in range(box.position.x, box.end.x):
					var code := pattern[data.size() % pattern.size()]
					var cell := y * side + x
					if data.size() % 11 == 0:
						# An existing foreground answer wins even if the worker disagrees.
						answers[cell] = 1 if code == 2 else 2
					expected[cell] = answers[cell] if answers[cell] != 0 else (code if code <= 2 else 0)
					if expected[cell] == 0:
						missing.append(cell)
					data.append(code)

			var label := "Tile import %s width=%d codes=%s" % [id, box.size.x, pattern]
			atlas._pending[id] = true
			worker._ready[id] = data
			if not atlas._import_tile(id, answers) or answers != expected:
				return label + " did not publish the expected answers"
			if atlas._pending.has(id) or worker._ready.has(id):
				return label + " left a consumed result pending"
			if missing.is_empty():
				if (atlas.levels.get(id) != atlas.STRIDES.size()
						or atlas._remaining.has(id) or atlas._review_tiles.has(id)):
					return label + " left a complete tile in review"
			elif (atlas.levels.get(id) != 0 or atlas._remaining.get(id) != missing
					or atlas._review_tiles.get(id) != (data if data.has(3) or data.has(4) else null)):
				return label + " queued the wrong cells or review codes"
	return ""


# Isolate the causeway review band from other water sources. A centre in the
# next bucket can still touch the stone through the outermost footprint sample.
func check_causeway_buckets(bp) -> String:
	var foot := Rect2(-6, -6, 12, 12)
	var terrain = bp._range_terrain.new(null, false, foot)
	terrain.prioritize_fort_hits()
	var original: Vector2 = terrain._water_offsets[0]
	var wet: Vector2 = terrain._water_offsets[1]
	var rock: Vector2 = terrain._fort_rock_offsets[2]
	terrain._wet_hit(terrain._water_offsets, wet)
	var samples: PackedVector2Array = terrain._fort_rock_offsets
	terrain._prefer(samples, rock)
	if terrain._water_offsets[0] != wet or terrain._water_offsets[1] != original \
			or terrain._fort_rock_offsets[0] != rock or terrain._fort_rock_offsets[2] != original:
		return "Fort sample hints did not persist independently"
	var eps: float = terrain.WATER_EPS
	var stones: Array[Rect2] = []
	for side: int in [-1, 1]:
		var corner: Vector2 = Vector2.ONE * (side * terrain.WATER_BUCKET + 4.5)
		var stone := Rect2(corner, Vector2(3, 3))
		stones.append(stone)
		var centres: Rect2 = terrain._review_centres(stone, terrain._water_samples)
		terrain._index_water(terrain._causeways, centres.grow(eps), stone.grow(eps))
	var hits := 0
	var checks := 0
	for stone in stones:
		for corner: Vector2 in [stone.position, stone.end]:
			for offset: Vector2 in terrain._water_offsets:
				for delta: float in [-2.0, -0.5, 0.0, 0.5, 2.0]:
					var at: Vector2 = corner - foot.position - offset + Vector2.ONE * (delta * eps)
					var expected := 2
					for sample: Vector2 in terrain._water_offsets:
						var point := (at + foot.position) + sample
						for other in stones:
							if other.grow(eps).has_point(point):
								expected = terrain.FULL_REVIEW
					if terrain.basin_water(at) != expected:
						return "Causeway bucket mismatch at " + str(at)
					checks += 1
					if expected == terrain.FULL_REVIEW:
						hits += 1
	if hits == 0 or hits == checks:
		return "Missing causeway boundary coverage"
	return ""

func probe():
	var c = g.command
	var bp = c._bf_placement
	var bucket_error := check_causeway_buckets(bp)
	if not bucket_error.is_empty():
		return bucket_error
	var import_error := check_tile_import(bp)
	if not import_error.is_empty():
		return import_error
	var paint_error := check_paint(bp._range_worker.new())
	if not paint_error.is_empty():
		return paint_error
	var scheduler = c.build_mask._scheduler
	var b = scheduler._mask
	scheduler.finish(false)
	get_tree().paused = true
	# This test submits fresh snapshots, independent of the opening jobs.
	for opening in scheduler._maps.values():
		opening.cancel()
		opening.close()
	if b._n <= 0:
		b._alloc()
	for tool in [Tool.FOB, Tool.TANKPIT]:
		var slot := Vector2i(tool, c.team)
		scheduler.started = true
		scheduler.tool = tool
		b._ranges.capture(c, tool)
		b._begin(tool, c.team)
		var changes: Array[Rect2] = []
		scheduler.reset_tiles(b, slot, changes)
		var atlas = scheduler._maps[slot]
		b._asked.fill(0)
		var refresh: Vector2i = Vector2i.ONE * (b._n / (2 * atlas.SIDE))
		var prefetch: bool = tool == Tool.TANKPIT and c._bf_range_fade
		if prefetch:
			atlas._recheck[refresh] = true
		atlas.prepare(b)
		if atlas._task < 0:
			return "Missing worker"
		# The foreground has already sampled this cell. No tile may replace it.
		var prefilled: int = b._asked.size() - b._asked.count(0)
		var first = atlas._pending.keys()[0]
		var cell = atlas._bounds(first).position
		var key = cell.y * b._n + cell.x
		b._asked[key] = 3
		# poll() drains the payloads and releases the query snapshot. Let
		# import_visible take one tile while the snapshot is still attached.
		while not WorkerThreadPool.is_task_completed(atlas._task):
			await wait_frames(1)
		# Select a distant completed tile before the normal queue reaches it.
		var last = atlas._pending.keys()[-1]
		var visible: Rect2i = atlas._bounds(last)
		var queued: int = atlas._pending.size()
		scheduler.import_visible(b, [Rect2i(visible.end - Vector2i.ONE, Vector2i.ONE)])
		if atlas._pending.has(last) or atlas._pending.size() != queued - 1:
			return "Failed to take exactly the visible tile"
		# Read the published obstacle layers before importing their remaining tiles.
		var early := {}
		for id in atlas._pending.keys():
			if tool == Tool.FOB:
				var centre: Vector2i = atlas._bounds(id).get_center()
				var answer: int = atlas.finish_ground(b, centre)
				if answer:
					early[centre.y * b._n + centre.x] = answer
			if not atlas._import_tile(id, b._asked):
				return "Missing result"
		var source = atlas._worker
		if not source._edge_live.is_empty():
			return "Half-grid hints visible before join"
		atlas.poll()
		if prefetch:
			var hint_error := check_pit_hints(bp, source, refresh, atlas.SIDE)
			if not hint_error.is_empty():
				return hint_error
		elif not source._edge_live.is_empty():
			return "Unexpected half-grid hints"
		if b._asked[key] != 3 or atlas._worker != null:
			return "Stale tile or retained job"
		b._asked[key] = 0
		if b._asked.has(atlas._codes.ROAD_ONLY) or b._asked.has(atlas._codes.DOOR_ONLY) or b._asked.has(atlas._codes.DIG_ONLY):
			return "Internal road marker reached the foreground"
		for id in atlas._review_tiles:
			var box: Rect2i = atlas._bounds(id)
			var data: PackedByteArray = atlas._review_tiles[id]
			for i in data.size():
				if data[i] > atlas._codes.CLEAR:
					atlas._next = box.position + Vector2i(i % box.size.x, i / box.size.x)
					var index: int = atlas._next.y * b._n + atlas._next.x
					b._asked[index] = atlas._sample(b, index)
		if tool == Tool.FOB and early.is_empty():
			return "No early FOB answers"
		for index in early:
			if early[index] != b._asked[index]:
				return "Early FOB answer disagrees with imported tile"
		var wrong := 0
		g.arena.plan.batch_begin()
		for k in b._asked.size():
			if b._asked[k] == 0:
				continue
			var p = b._origin + Vector2(k % b._n + 0.5, int(k / b._n) + 0.5) * BuildMask.CELL_M
			var at := Vector3(p.x, 0, p.y)
			var ok = c.ground_error(tool, at, c.team).is_empty() if tool == Tool.FOB else b._sampling._pit_clear(b, at)
			if b._asked[k] != (2 if ok else 1):
				wrong += 1
				if wrong <= 3:
					print("PROBE mismatch ", tool, " ", p, " got ", b._asked[k])
		g.arena.plan.batch_end()
		var compared: int = b._asked.size() - b._asked.count(0)
		if compared <= prefilled:
			return "No worker answers to compare"
		print("PROBE tool ", tool, " compared ", compared, " worker ", compared - prefilled, " wrong ", wrong)
		if wrong:
			return "Worker and native checks disagree"
		scheduler.finish(false)

	# Reopen a mask while the old task still owns a road tile.
	var slot := Vector2i(Tool.TANKPIT, c.team)
	var atlas = scheduler._maps[slot]
	scheduler.started = true
	scheduler.tool = Tool.TANKPIT
	b._begin(Tool.TANKPIT, c.team)
	var edge_error: String = await check_edge_batch(c._bf_placement)
	if edge_error != "":
		return edge_error
	edge_error = check_edge_reset(b, atlas)
	if edge_error != "":
		return edge_error
	atlas.prepare(b)
	var at := Vector2(312,310)
	var cell := Vector2i(((at - b._origin) / BuildMask.CELL_M).floor())
	var id := cell / 32
	var key: int = cell.y * b._n + cell.x
	if not atlas._pending.has(id):
		return "Road tile missing"
	b._asked[key] = 2
	scheduler.interrupt(c)
	g.arena.way.add(PackedVector2Array([at, Vector2(390,364)]), 8.8, [], false)
	scheduler.started = true
	scheduler.tool = Tool.TANKPIT
	b._begin(Tool.TANKPIT, c.team)
	if atlas._pending.has(id) or b._asked[key] != 0 or atlas._pending.is_empty():
		return "Road edit did not invalidate just its region"
	var error = check_pit_change(c, b, atlas)
	if error != "":
		return error
	scheduler.close()
	if c._bf_placement.stop_range_jobs.is_connected(scheduler.close):
		return "Closed scheduler still subscribed to range shutdown"
	if atlas._task >= 0 or atlas._worker != null:
		return "Unreaped worker"
	print("PROBE interruption, road invalidation and shutdown passed")
	get_tree().paused = false
	c.build_mask.tick(0.31)
	if c.build_mask.due() or c.build_mask.idle_step() or scheduler.tool >= 0:
		return "Range work resumed after shutdown"
	return ""

func check_pit_hints(bp, source, id: Vector2i, stride: int) -> String:
	if source._edge_live.size() != 1 or not source._edge_live.has(id):
		return "Expected one refreshed pit tile"
	var warm = bp._edge_warm.new()
	warm.begin(source)
	var start := id * (2 * stride)
	for y in 2 * stride:
		for x in 2 * stride:
			var point := start + Vector2i(x, y)
			if warm.foreground_pit_code(id, point, stride) != source.edge_answer(point, true):
				return "Cached half-grid answer differs at " + str(point)
	var left := id - Vector2i.RIGHT
	var seam := start + Vector2i.DOWN
	warm.invalidate(id)
	if warm.foreground_pit_code(left, seam, stride) != 0:
		return "Invalidated neighbour supplied a half-grid answer"
	warm.begin(source)
	warm.invalidate(left)
	if warm.foreground_pit_code(left, seam, stride) != 0:
		return "Invalidated owner accepted a half-grid answer"
	var cancelled = bp._range_worker.new()
	cancelled._edge_built[id] = source._edge_live[id]
	cancelled.cancel()
	cancelled.drain()
	if not cancelled._edge_live.is_empty() or not cancelled._edge_built.is_empty():
		return "Cancelled tile exposed or retained half-grid hints"
	return ""

func check_pit_change(c, b, atlas) -> String:
	var bp = c._bf_placement
	# Verify the starting cell before requiring removal to restore it.
	var at := Vector3.INF
	var cell := Vector2i.ZERO
	for x in range(320, -321, -16):
		cell = Vector2i(((Vector2(x, 0) - b._origin) / BuildMask.CELL_M).floor())
		var p: Vector2 = atlas._at(cell)
		var here := Vector3(p.x, 0, p.y)
		if atlas._pending.has(cell / atlas.SIDE) and b._sampling._pit_clear(b, here):
			at = here
			break
	if not at.is_finite():
		return "No clear pit test cell"
	var key: int = cell.y * b._n + cell.x
	var tile: Vector2i = cell / atlas.SIDE
	var far := Vector2i(2, 2)
	var distant: Vector2i = atlas._bounds(far).position
	var far_key: int = distant.y * b._n + distant.x
	if not atlas._pending.has(tile) or not atlas._pending.has(far):
		return "Missing test tiles"
	b._asked[far_key] = 2
	b._asked[key] = 2
	var pit = bp._pit.new().place(g, c.team, at, PI / 4, bp._collision.solid_boxes)
	for removed in [false, true]:
		if removed:
			g.pits.erase(pit)
			pit.release()
		var stamp = b._key_now()
		if stamp == b._key:
			return "Pit edit did not change cache key"
		b._key = stamp
		b._new_round(false)
		if atlas._pending.has(tile) or b._asked[key] != 0:
			return "Stale pit tile"
		if not atlas._pending.has(far) or b._asked[far_key] != 2:
			return "Pit invalidated distant tile"
		atlas._next = cell
		b._asked[key] = atlas._sample(b, key)
		if b._asked[key] != (2 if removed else 1):
			return "Wrong pit answer after edit"
	return ""

func check_edge_reset(b, atlas) -> String:
	var joint := Vector2i(2, 2)
	var boundary: Vector2 = b._origin + Vector2(joint) * atlas.SIDE * BuildMask.CELL_M
	var dirty: Array[Rect2] = [Rect2(boundary, Vector2.ONE)]
	var far := Vector2i.ZERO
	var old = atlas.request_edge(joint)
	var retained = atlas.request_edge(far)
	for offset in [Vector2i.LEFT, Vector2i.UP, Vector2i(-1, -1)]:
		var id: Vector2i = joint + offset
		var bits := PackedByteArray()
		bits.resize(atlas.SIDE * atlas.SIDE)
		bits.fill(32)
		atlas.publish_edge(id, atlas.request_edge(id), bits)
	atlas.reset(b, dirty)
	for id in atlas.partial_edges:
		var bits = atlas.partial_edges[id]
		if bits.count(0) != 1 or bits.count(32) != bits.size() - 1:
			return "Corner invalidated unrelated mixed cells"
	if atlas.partial_edges.size() != 3:
		return "Missing partial edge tiles"
	if atlas.edges.size() != 1 or not atlas.publish_edge(far, retained, PackedByteArray([32])):
		return "Changed corner must invalidate only its four owners"
	var fresh = atlas.request_edge(joint)
	if atlas.publish_edge(joint, old, PackedByteArray([33])):
		return "Stale edge result replaced a new request"
	if not atlas.publish_edge(joint, fresh, PackedByteArray([34])) or atlas.publish_edge(joint, old, PackedByteArray([35])):
		return "Stale edge result replaced a completed tile"
	var all_tiles: Array[Rect2] = []
	atlas.reset(b, all_tiles)
	return "" if atlas.edges.is_empty() and atlas.partial_edges.is_empty() else "Full reset retained edge tiles"

class EdgeBudget:
	var checks_left := 0
	var arena := {"plan": null}

	func _idle_spent() -> bool:
		if checks_left == 0:
			return true
		checks_left -= 1
		return false

	func _pit_clear(_mask, _at: Vector3, _team: int) -> bool:
		return true

# Use a mixed cell that crosses both tile boundaries after the base snapshot is gone.
func check_edge_batch(bp) -> String:
	var atlas = bp._atlas.new()
	atlas._side = atlas.SIDE + 1
	atlas._tool = Tool.TANKPIT
	var warm = bp._edge_warm.new()
	atlas.detail = warm
	var error: String = await check_edge_slices(atlas, warm)
	warm.close()
	return error

func check_edge_slices(atlas, warm) -> String:
	var budget := EdgeBudget.new()
	var mask := {"game": budget, "_sampling": budget}
	var answers := PackedByteArray()
	answers.resize(atlas._side * atlas._side)
	answers.fill(1)
	answers[answers.size() - 1] = 2
	for id in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
		atlas._complete(id)
	budget.checks_left = 100
	warm.tick(atlas, mask, answers, Time.get_ticks_usec())
	if warm._task >= 0 or not atlas.edges.is_empty() or not warm.pending(atlas):
		return "Expired edge deadline consumed dispatch work"

	# Let the admission check and exactly one scan entry through.
	budget.checks_left = 2
	warm.tick(atlas, mask, answers, Time.get_ticks_usec() + 1000000)
	if warm._task < 0 or warm._scan_index != 1 or atlas.edges.size() != 1:
		return "Edge dispatch did not stop at the idle limit"
	while not WorkerThreadPool.is_task_completed(warm._task):
		await wait_frames(1)
	var tile = warm._tiles[0]
	var local: int = atlas.SIDE * atlas.SIDE - 1
	if tile.pending.size() != 5 or tile.bits[local] != warm.MIXED:
		return "Missing live edge checks for the mixed cell across tile boundaries"
	warm.tick(atlas, mask, answers, Time.get_ticks_usec())
	if tile.pending.size() != 5 or not is_same(atlas.edges.get(tile.id), tile.ticket) or not warm.pending(atlas):
		return "Expired edge deadline consumed review work"

	budget.checks_left = 3
	warm.tick(atlas, mask, answers, Time.get_ticks_usec() + 1000000)
	if tile.pending.is_empty() or tile.pending.size() >= 5 or not is_same(atlas.edges.get(tile.id), tile.ticket):
		return "Edge review did not preserve partial progress"
	budget.checks_left = 100
	warm.tick(atlas, mask, answers, Time.get_ticks_usec() + 1000000)
	var published = atlas.edges.get(tile.id)
	if not published is PackedByteArray or published[local] != (warm.MIXED | 31):
		return "Resumed edge review did not publish the completed tile"
	if warm._task < 0 or warm._scan_index != 0 or atlas.edges.size() != 4:
		return "Edge dispatch did not finish its interrupted scan"
	while not WorkerThreadPool.is_task_completed(warm._task):
		await wait_frames(1)

	# A cancelled sample must stop before it touches the first tile.
	atlas.cancel()
	var remaining = warm._tiles[0]
	remaining.bits.clear()
	warm._sample(null, atlas._side, atlas.SIDE)
	if not remaining.bits.is_empty():
		return "Cancelled edge sampling continued"
	return ""
