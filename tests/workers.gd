# Verify a worker snapshot without advancing the world during the comparison.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var scheduler = b._scheduler
	scheduler.finish(false)
	get_tree().paused = true
	if b._n <= 0:
		b._alloc()
	for tool in [Tool.FOB, Tool.TANKPIT]:
		var slot := Vector2i(tool, c.team)
		scheduler.started = true
		scheduler.tool = tool
		b._ranges.capture(c, tool)
		b._begin(tool, c.team)
		var changes: Array[Rect2] = []
		scheduler.reset_tiles(slot, changes)
		var atlas = scheduler._maps[slot]
		b._asked.fill(0)
		atlas.prepare(b)
		if atlas._task < 0:
			return "Missing worker"
		# The foreground has already sampled this cell. No tile may replace it.
		var prefilled: int = b._asked.size() - b._asked.count(0)
		var first = atlas._pending.keys()[0]
		var cell = atlas._bounds(first).position
		var key = cell.y * b._n + cell.x
		b._asked[key] = 3
		while atlas._task >= 0:
			atlas.poll()
			await wait_frames(1)
		for id in atlas._pending.keys():
			if not atlas._import_tile(id, b._asked):
				return "Missing result"
		atlas.poll()
		if b._asked[key] != 3 or atlas._worker != null:
			return "Stale tile or retained job"
		b._asked[key] = 0
		var wrong := 0
		g.arena.plan.batch_begin()
		for k in b._asked.size():
			if b._asked[k] == 0:
				continue
			var p = b._origin + Vector2(k % b._n + 0.5, int(k / b._n) + 0.5) * BuildMask.CELL_M
			var at := Vector3(p.x, 0, p.y)
			var ok = c.ground_error(tool, at, c.team).is_empty() if tool == Tool.FOB else b._sampling._pit_clear(g, c.team, at)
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
	var all_tiles: Array[Rect2] = []
	atlas.reset(b, all_tiles)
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
	if atlas._task >= 0 or atlas._worker != null:
		return "Unreaped worker"
	print("PROBE interruption, road invalidation and shutdown passed")
	get_tree().paused = false
	return ""

func check_pit_change(c, b, atlas) -> String:
	var bp = c._bf_placement
	var at := Vector3(320, 0, 0)
	var cell := Vector2i(((Vector2(at.x, at.z) - b._origin) / BuildMask.CELL_M).floor())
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
