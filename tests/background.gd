const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var scheduler = b._scheduler
	var snapshot_error := _line_snapshot(c)
	if not snapshot_error.is_empty():
		return snapshot_error
	var strips_error := _trench_strips(c)
	if not strips_error.is_empty():
		return strips_error
	c.build_mode = true
	c.tool = Tool.MINE
	b.tick(0.016)
	var slot = Vector2i(Tool.FACTORY, c.team)
	var seen := false
	for frame in 360:
		await wait_frames(1)
		if not c.build_mode or b._tool != Tool.MINE:
			return "foreground tool changed " + str(b._tool)
		if scheduler._warmed.has(slot) and not b._walking:
			print("PROBE mine active, factory warm at frame ", frame)
			seen = true
			break
	if not seen:
		return "factory did not warm during construction"
	var original = b._discs[0]
	var before = b._px.duplicate()
	var at = b._cursor

	var fac = Facility.new()
	g.supply.add_child(fac)
	fac.game = g
	fac.net = g.supply
	fac.kind = Facility.Kind.BARRACKS
	fac.built = true
	fac.hp = 100
	fac.team = c.team
	fac.global_position = Vector3(-360 if at.x > 0 else 360, 0, 0)
	var old = scheduler._warmed[slot]
	# A new facility should wake the active mask even just after a periodic check.
	var mine_key: int = b._key
	b._key_t = BuildMask.KEY_EVERY
	g.supply.facilities.append(fac)
	await wait_frames(2)
	if b._key == mine_key:
		return "facility addition waited for the periodic foreground check"
	for frame in 360:
		await wait_frames(1)
		if scheduler._warmed.has(slot) and scheduler._warmed[slot] != old:
			print("PROBE factory rewritten at frame ", frame, " tool ", b._tool)
			# Opening camera motion moves the pointer in world space.
			b._move_region(original)
			if b._tool != Tool.MINE or b._px != before:
				return "background leaked to foreground"
			g.supply.facilities.erase(fac)
			fac.free()
			return ""
	return "no background invalidation"

func _line_snapshot(c: CommandLayer) -> String:
	var cache = c._bf_placement._range_cache.new()
	cache.capture(c, Tool.WIRE)
	var slot := Vector2i(Tool.WIRE, c.team)
	var points := PackedVector2Array([Vector2.ZERO, Vector2(4, 1), Vector2(8, 4)])
	var line := {"id": 1, "line": points, "laid": PackedByteArray([0]), "data": {"cut": {}}}
	var lines := {1: line}
	cache._capture_lines(lines)
	var stamp: int = cache.key(slot.x)
	cache.changes(slot)
	cache._capture_lines(lines)
	if cache.key(slot.x) != stamp or not cache.changes(slot).is_empty():
		return "unchanged line invalidated the range"

	points[1] = Vector2(4, 3)
	line.line = points
	cache._capture_lines(lines)
	var moved: int = cache.key(slot.x)
	var regions: Array[Rect2] = cache.changes(slot)
	if moved == stamp or regions.size() != 2 or regions[0] != regions[1]:
		return "same-bounds line edit did not invalidate both snapshots"

	line.laid = PackedByteArray([1])
	cache._capture_lines(lines)
	var laid: int = cache.key(slot.x)
	if laid == moved or cache.changes(slot).is_empty():
		return "laid line did not invalidate the range"

	line.data.cut[0] = true
	cache._capture_lines(lines)
	var cut: int = cache.key(slot.x)
	if cut == laid or cache.changes(slot).is_empty():
		return "cut line did not invalidate the range"

	lines.erase(1)
	cache._capture_lines(lines)
	if cache.key(slot.x) == cut or cache.changes(slot).size() != 1:
		return "removed line lost its old invalidation bounds"
	return ""

func _trench_strips(c: CommandLayer) -> String:
	var cache = c._bf_placement._range_cache.new()
	var live: TrenchRuns = c.trench.runs
	var runs := TrenchRuns.new()
	runs.half = c.trench.half

	# Prefer a native dug field; edits below affect only the independent copy.
	var seed := PackedFloat32Array()
	if live != null and not live._f.is_empty():
		var field: PackedFloat32Array = live._f.values()[0]
		seed = field.duplicate()
	else:
		seed.resize(TrenchRuns.NODES * TrenchRuns.NODES)
		seed.fill(SupplyNet.RUN_STEP)
	seed[0] = 0.0

	var near := Vector2i(1, 1)
	var far := Vector2i(8, 1)
	runs._f[near] = seed
	runs._f[far] = seed.duplicate()
	cache._reclaim_strips(runs, 0, false)
	var near_before: Array = cache.run_strips(runs, near)
	var far_before: Array = cache.run_strips(runs, far)
	if near_before.is_empty() or far_before.is_empty():
		return "Missing trench bands in the isolated fixture"

	var far_field: PackedFloat32Array = runs._f[far]
	far_field.fill(SupplyNet.RUN_STEP)
	if runs._f[far][0] < SupplyNet.RUN_STEP * 0.75:
		return "Fixture did not write through to the shared native field array"
	cache._reclaim_strips(runs, 1, true)
	var far_after: Array = cache.run_strips(runs, far)
	if not is_same(cache.run_strips(runs, near), near_before):
		return "A distant trench change rebuilt unchanged local bands"
	if not far_after.is_empty() or is_same(far_after, far_before):
		return "An in-place field write reused the previously read bands"
	if not is_same(cache.run_strips(runs, far), far_after):
		return "An unchanged empty band list was rebuilt"
	runs._f[near] = seed.duplicate()
	if not is_same(cache.run_strips(runs, near), near_before):
		return "Replacing a field with identical data rebuilt its bands"

	runs._f.erase(far)
	cache._reclaim_strips(runs, 1, false)
	if cache._strips.has(far) or not is_same(cache.run_strips(runs, near), near_before):
		return "Removing a trench partition did not reclaim only the missing bands"
	print("PROBE trench strips retained, refreshed and reclaimed")
	return ""
