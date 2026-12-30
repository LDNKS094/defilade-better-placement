func paused_range(c):
	c.build_mode = false
	var b = c.build_mask
	if b._scheduler.tool < 0: b._scheduler.tool = Tool.FOB
	get_tree().paused = true
	b.tick(0.016)
	check(not b._scheduler.started and b._scheduler.tool == -1, "paused takeover")
	var initial_pass = b._pass
	check(is_instance_valid(initial_pass) and not initial_pass.visible, "range pass must be preallocated and hidden")
	c.build_mode = true
	for tool in [Tool.FACTORY, Tool.BARRACKS, Tool.MEDIC_TENT, Tool.RESEARCH, Tool.HELIPAD, Tool.SILO, Tool.DOCKS, Tool.MINE]:
		b._ranges.answers.erase(Vector2i(tool, c.team))
		var before = b.asked
		c.tool = tool
		b.tick(0.016)
		if tool == Tool.FACTORY:
			check(is_instance_valid(b._pass) and b._pass == initial_pass, "first tool replaced the preallocated range pass")
		if b._sampling.windows_pending():
			check(not b._pass.visible, "partial paused range " + Tool.find_key(tool))
			finish_mask(b)
		check(not b._walking, "unfinished paused range " + Tool.find_key(tool))
		check(b._px.count(255) == b._asked.count(2), "incomplete first upload " + Tool.find_key(tool))
		check(b._active and b._tool == tool and b.asked > before, "paused samples " + str(tool))
		check(c._bf_sampling == null, "sampling context leaked")
		check(not g.has_meta("bp_facility_turn") and not g.has_meta("bp_mask_buildings"), "facility scope leaked")
	get_tree().paused = false
	c.build_mode = false

func publish_complete(b):
	var grid = b._mat.get_shader_parameter("bp_grid")
	var previous = b._detail._texture.get_image().get_data() if grid.z > 0 else null
	var queued := RenderingServer.frame_pre_draw.is_connected(b._publish_move)
	for step in 300:
		if not queued:
			break
		b._publish_move()
		queued = RenderingServer.frame_pre_draw.is_connected(b._publish_move)
		if not queued:
			break
		if previous == null:
			check(not b._pass.visible, "partial first edge texture visible")
		else:
			check(b._pass.visible and b._mat.get_shader_parameter("bp_grid") == grid, "detail dropped mid-update")
			check(b._detail._texture.get_image().get_data() == previous, "partial edge upload")
	check(queued or b._detail == null or not b._detail.waiting, "missing edge continuation")
	check(not queued, "edge publication did not finish")
	var local = b._tool in [Tool.MINE, Tool.CWALL, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO, Tool.BUNKER_FORT]
	local = local or (b._tool == Tool.TRENCH and TrenchBrush.is_line(b._brush_kind))
	var detailed = (b._visible_atlas != null or local) and b.command._bf_range_fade
	check((b._mat.get_shader_parameter("bp_grid").z > 0.0) == detailed, "wrong detail binding")
	if not detailed:
		return
	var view = b._detail
	check(not view.waiting and view._texture != null, "edge texture did not finish")
	var pixels = view._texture.get_image().get_data()
	check(pixels == view._pixels, "edge texture upload mismatch")
	var box = b._cells[0]
	for y in range(box.position.y, box.end.y, 3):
		for x in range(box.position.x, box.end.x, 3):
			var j = ((y - box.position.y) * view._width + x - box.position.x) * 2
			if pixels[j] != b._px[y * b._n + x]:
				check(false, "base centre changed by detail")
				return

# Queued windows don't use the quick sampler's _pending list.
func batch_samples(b) -> PackedInt32Array:
	if b._tool not in b._ranges.LARGE:
		return b._sampling._pending
	var samples := PackedInt32Array()
	for box: Rect2i in b._cells:
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var k: int = y * b._n + x
				if b._cand[k]:
					samples.append(k)
	check(not samples.is_empty(), "missing large window candidates")
	return samples

func finish_mask(b):
	for i in 200:
		if not b._walking: return
		# This synchronous fixture must advance the simulated frame budget.
		if b._sampling.windows_pending():
			b._idle_frame = -1
		b.idle_step(true)
	check(not b._walking, "mask did not finish")

func check_full_scan(b):
	var pixels = b._px.duplicate()
	b._new_round(false)
	finish_mask(b)
	check(b._px == pixels, "local update differs from full scan")

func steady_range(c, b):
	var pixels = b._px.duplicate()
	var roads = g.arena.plan.roads
	for add in [true, false]:
		if add:
			roads.append(roads[0])
		else:
			roads.pop_back()
		b._key = b._key_now()
		b._new_round(false)
		check(b._px == pixels, "changed while invalidating " + str(c.tool))
		for i in 200:
			if not b._walking: break
			b._idle_frame = -1
			b.idle_step(true)
			if b._px != pixels:
				check(false, "unstable scan " + str(c.tool))
				break
		check(not b._walking, "unfinished stable scan")

func range_cache(c):
	c.build_mode = true
	var b = c.build_mask
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	b._new_round(false)
	finish_mask(b)
	check(not b._walking, "factory pending after refresh")
	steady_range(c, b)
	var initial = b._px.duplicate()
	print("PROBE factory candidates=",b._cand.count(1)," clear=",b._asked.count(2)," blocked=",b._asked.count(1)," discs=",b._discs.size())
	check(b._asked.has(2), "no valid factory positions")
	check(b._mat.get_shader_parameter("mask") == b._tex, "native texture")
	c.tool = Tool.BARRACKS
	b.tick(0.016)
	finish_mask(b)
	check(not b._ranges.answers.has(Vector2i(Tool.MINE, c.team)), "quick tool retained")
	var start = b.asked
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	check(b.asked == start and b._px == initial, "factory reuse")
	bp._tool = c.tool
	bp._anchor = Vector3.ZERO
	bp._direction = Vector3.RIGHT
	c._dragging = true
	b.tick(0.016)
	check(not b._active and b._fade == 0, "hide rotated range")
	bp._end_drag()
	c._dragging = false
	b.tick(0.016)
	finish_mask(b)
	check(b._active and b.asked == start, "cancel rotation reuse")
	var fac = Facility.new()
	g.supply.add_child(fac)
	fac.game = g
	fac.net = g.supply
	fac.kind = Facility.Kind.BARRACKS
	fac.built = true
	fac.hp = 100
	fac.team = c.team
	var disc = b._discs[0]
	fac.global_position = Vector3(disc.x + 30, 0, disc.y)
	g.supply.facilities.append(fac)
	b.tick(0.31)
	finish_mask(b)
	check(b.asked > start and b.asked - start < b._asked.size() - b._asked.count(0) and b._px != initial, "local build")
	check_full_scan(b)
	c.tool = Tool.BARRACKS
	b.tick(0.016)
	fac.set_meta("bp_tool", Tool.BARRACKS)
	fac.rotation.y = PI / 4
	fac.global_position.x -= 60.0
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	check_full_scan(b)
	g.supply.facilities.erase(fac)
	fac.free()
	b.tick(0.31)
	finish_mask(b)
	check(b._px == initial, "invalidate on removal")
	c.tool = Tool.MINE
	b.tick(0.016)
	finish_mask(b)
	var origin = b._cursor
	var region = b._discs[0]
	var pixels = b._px.duplicate()
	start = b.asked
	b._cursor = origin + Vector2(16, 0)
	b._follow(b._disc())
	finish_mask(b)
	var moved = b.asked
	b._cursor = origin
	b._follow(b._disc())
	finish_mask(b)
	check(moved > start and moved - start < 1000 and b.asked == moved and b._px == pixels, "cursor cache")
	var sample = pixels.find(255)
	check(sample >= 0, "no open mine cell")
	if sample >= 0:
		var p = b._sampling._point(b, sample)
		var cell = c.trench.cell_of(Vector3(p.x, 0, p.y))
		c.trench.mines[cell] = {"team": c.team}
		b.tick(0.31)
		if b._discs[0] != region: b._move_region(region)
		check(not b._walking and b._px[sample] == 0, "mine occupancy stale")
		c.tool = Tool.CWALL
		b.tick(0.016)
		if b._discs[0] != region: b._move_region(region)
		check(not b._walking and b._px[sample] == 0, "wall ignored mine")
		c.trench.mines.erase(cell)
		c.tool = Tool.MINE
		b.tick(0.016)
		if b._discs[0] != region: b._move_region(region)
		check(b._px == pixels, "stale shared grid after mine removed")
	bp._tool = -1
	c.build_mode = false
	b.tick(0.016)

func resume_fob(c):
	c._test_ground = c._ground_under_mouse()
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.FOB
	c._erasing = true
	c._dragging = true
	check(c.mask_tool() < 0, "erase drag showed range")
	c._dragging = false
	check(c.mask_tool() == Tool.FOB and c._erasing, "FOB did not resume after erase")
	c._erasing = false
	b.tick(0.31)
	var pointer = b._pointer()
	check(b._stake_free() and not b._cursor.is_finite() and pointer.is_finite(), "expected free FOB pointer entry")
	var circle = Vector3(pointer.x, pointer.y, 54.0)
	var centre = pointer.snapped(Vector2.ONE * BuildMask.CELL_M)
	var sampled = Vector3(centre.x, centre.y, 62.0)
	check(b._next_circle == circle, "free FOB display radius")
	check(b._discs.size() == 1 and b._discs[0] == sampled, "free FOB fade sample radius")
	var disc = b._sample_disc(Vector3(320, 0, 54.0))
	b._new_round(false)
	b._move_region(disc)
	var anchor = Vector2i((Vector2(disc.x, disc.y) - b._origin) / BuildMask.CELL_M).snapped(Vector2i(4, 4))
	var k = anchor.y * b._n + anchor.x
	b._asked[k] = 2
	b._asked[k + 1] = 1
	b._asked[k + 4] = 1
	c.tool = Tool.MINE
	b.tick(0.016)
	c.tool = Tool.FOB
	b.tick(0.016)
	var before = b.asked
	b._move_region(disc)
	check(b._px[k - 1] == 0 and b._asked[k - 1] == 0, "guessed from neighbour")
	check(b._px[k + 1] == 0 and b._asked[k + 1] == 1, "lost denial")
	check(b.asked == before, "restore ran placement checks")
	var previous = b._img.get_data()
	check(b._walking and not b._pass.visible, "cold range visible")
	b.idle_step(true)
	b._upload()
	b._push_fade()
	check(b._walking and not b._pass.visible and b._img.get_data() == previous, "partial upload")
	finish_mask(b)
	check(RenderingServer.frame_pre_draw.is_connected(b._publish_move), "missing complete upload")
	publish_complete(b)
	check(b._pass.visible and not b._dirty and b._img.get_data() == b._px, "complete range hidden")
	check(b._mat.get_shader_parameter("bp_feather") == 20.0, "FOB fade")
	b._new_round(false)
	b._move_region(disc)
	finish_mask(b)
	var expected = b._px.duplicate()
	check(expected.count(255) > 0, "empty FOB reference")
	b._move_region(Vector3(344, 0, disc.z))
	finish_mask(b)
	b._move_region(disc)
	before = b.asked
	check(not b._walking, "warm revisit deferred")
	finish_mask(b)
	check(b.asked == before and b._px == expected, "FOB revisit")
	# A supply road changes only nearby answers, including after removal.
	var roads = g.arena.plan.roads
	var distant = k - 24 # 48 m west, inside the 62 m sample and away from the road.
	var distant_answer = b._asked[distant]
	check(b._cand[distant] != 0 and distant_answer != 0, "road test needs a sampled distant answer")
	for add in [true, false]:
		var before_edit = b._px[k]
		if add:
			roads.append(TownPlan.Road.new(Vector2(320, 0), Vector2(350, 0), 5.0, false, -1))
		else:
			roads.pop_back()
		b._key = b._key_now()
		b._new_round(false)
		check(b._asked[k] == 0 and b._asked[distant] == distant_answer, "road invalidation")
		check(b._walking and b._pass.visible and b._mat.get_shader_parameter("bp_grid").z > 0, "FOB dropped last complete range")
		b._move_region(Vector3(344, 0, disc.z))
		check(b._walking and RenderingServer.frame_pre_draw.is_connected(b._publish_move), "missing moving FOB projection")
		b._publish_move()
		check(b._published == Vector2(344, 0) and b._pass.visible and b._walking, "FOB stopped during road edit")
		check(b._asked[k] == 0 and b._px[k] == before_edit, "FOB display contaminated answers")
		b._move_region(disc)
		finish_mask(b)
	check(b._px == expected, "removed road retained in FOB preview")
	var sample = b._px.find(255)
	var p = b._origin + (Vector2(sample % b._n, sample / b._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	var f = Fob.new()
	g.supply.add_child(f)
	f.setup(g, g.supply, c.team, Vector3(p.x, 0, p.y))
	g.supply.fobs.append(f)
	c.tool = Tool.MINE
	b.tick(0.016)
	c.tool = Tool.FOB
	b.tick(0.016)
	b._move_region(disc)
	check(b._px[sample] == 0 and b._asked[sample] == 1, "new FOB first frame")
	g.supply.fobs.erase(f)
	f.free()
	b._key = b._key_now()
	b._new_round(false)
	check(b._px[sample] == 0 and b._asked[sample] == 0, "removal needs recheck")
	b._move_region(disc)
	finish_mask(b)
	check(b._px[sample] == 255, "removed FOB blocked")
	b._move_region(sampled + Vector3(24.0, 0.0, 0.0))
	b._cover_pointer()
	check(b._discs.size() == 1 and b._discs[0] == sampled, "free FOB moved sample radius")
	check(b._mat.get_shader_parameter("bp_circle") == circle, "free FOB moved display radius")
	c._test_ground = Vector3.INF
	c.build_mode = false
	b.tick(0.016)

func check_wire_edit(b):
	# A tiny obstacle hits one midpoint without touching any two-metre centres.
	b._cursor = Vector2.ZERO
	b._move_region(b._sample_disc(b._disc()))
	publish_complete(b)
	var point = b._detail._recent.find_key(255)
	if point == null:
		check(false, "missing open wire midpoint")
		return
	var p = b._origin + Vector2(point) + Vector2.ONE
	var base = b._px.duplicate()
	var initial = b._detail._pixels.duplicate()
	var id = g.arena.add_box(Vector3(p.x, 0, p.y), Vector3(0.2, 2, 0.2), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
	for remove in [false, true]:
		if remove:
			g.arena.remove_box(id)
		b._key = b._key_now()
		b._new_round(false)
		publish_complete(b)
		check(b._px == base, "midpoint edit changed wire base grid")
		check(b._detail._recent.get(point) == (255 if remove else 0), "stale wire midpoint")
		check((b._detail._pixels == initial) == remove, "wire edge after obstacle edit")

func check_distant_edit(b):
	var grid = b._mat.get_shader_parameter("bp_grid")
	var distant
	for remove in [false, true]:
		var queued_before = RenderingServer.frame_pre_draw.is_connected(b._publish_move)
		var waiting_before = b._detail.waiting
		var dirty_before = b._dirty
		if remove:
			g.arena.remove_box(distant)
		else:
			distant = g.arena.add_box(Vector3(-320, 0, -180), Vector3(3, 2, 3), null,
					{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
		b._key = b._key_now()
		b._new_round(false)
		var queued_after = RenderingServer.frame_pre_draw.is_connected(b._publish_move)
		var edit = "remove" if remove else "add"
		var detail = " [%s %s, before queued=%s waiting=%s dirty=%s, after queued=%s waiting=%s dirty=%s]" % [
			Tool.find_key(b._tool), edit, queued_before, waiting_before, dirty_before,
			queued_after, b._detail.waiting, b._dirty,
		]
		check(b._pass.visible and grid.z > 0 and b._mat.get_shader_parameter("bp_grid") == grid, "distant edit dropped detail" + detail)
		check(not queued_after, "distant edit queued local redraw" + detail)

func obstacle_removal(c):
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.TANKPIT
	b.tick(0.31)
	# Fixed region avoids relying on the offscreen test window's pointer.
	var centre = Vector2(320, 0)
	b._cursor = centre
	b._new_round(false)
	check(b._walking and b._sampling.windows_pending(), "cold pit queue")
	finish_mask(b)
	check_batch(c, b)
	check_pit_preview(c, b)
	publish_complete(b)
	finish_mask(b)
	check_distant_edit(b)
	# Force a cold redraw without switching tools. Keep the published texture
	# until both the samples and their placement on the map can change together.
	b._detail.invalidate([], b._origin)
	b._visible_atlas.edges.clear()
	b._move_region(b._discs[0])
	finish_mask(b)
	publish_complete(b)
	var sample = b._discs[0]
	var before = b.asked
	b._cursor += Vector2(0.375, -0.125)
	b._follow(b._disc())
	check(b._mat.get_shader_parameter("bp_circle") == b._disc(), "subcell cursor snapped")
	check(b._discs[0] == sample and not b._walking and b.asked == before, "small motion rescanned")
	var cell = b._asked.find(2)
	if cell < 0:
		check(false, "no open pit cell")
		return
	var pos = b._origin + (Vector2(cell % b._n, cell / b._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	var id = g.arena.add_box(Vector3(pos.x, 0, pos.y), Vector3(3, 2, 3), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
	for expected in [1, 2]:
		if expected == 2:
			g.arena.remove_box(id)
		b.tick(0.31)
		b._cursor = centre
		b._follow(b._disc())
		finish_mask(b)
		b._upload()
		publish_complete(b)
		check(b._asked[cell] == expected, "pit cache after obstacle change")
	# Switch with another detail pass queued, before frame_pre_draw runs.
	b._move_region(b._discs[0])
	finish_mask(b)
	check(RenderingServer.frame_pre_draw.is_connected(b._publish_move), "missing queued pit redraw")
	c.tool = Tool.FACTORY
	b.tick(0.016)
	check(not RenderingServer.frame_pre_draw.is_connected(b._publish_move), "late pit redraw on factory")
	check(b._detail == null and b._mat.get_shader_parameter("bp_grid").z == 0.0, "pit detail leaked to factory")
	c.build_mode = false
	b.tick(0.016)

var pit_live := Rect2()

func _bf_near_pit(live: Rect2) -> Array:
	pit_live = live
	return g.command._bf_near_pit(live)

func check_pit_preview(c, b):
	# Observe the patched lookup on a real placement, then straddle its boundary.
	for k in batch_samples(b):
		if b._asked[k] != 2:
			continue
		var p = b._sampling._point(b, k)
		var at := Vector3(p.x, 0, p.y)
		g.set_meta("bp_pit_preview", self)
		var clear = c._area_error(at, 0.0)
		g.remove_meta("bp_pit_preview")
		if not clear.is_empty():
			continue
		check(pit_live.has_area(), "pit lookup patch not reached")
		if not pit_live.has_area():
			return
		var edge := Vector3(pit_live.end.x + 0.5, 0, pit_live.get_center().y)
		var id = g.arena.add_box(edge, Vector3(3, 2, 3), null,
				{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
		c._bf_pit_key.clear()
		c._bf_read_pit_preview = true
		var indexed = c._area_error(at, 0.0)
		c._bf_read_pit_preview = false
		var native = c._area_error(at, 0.0)
		g.arena.remove_box(id)
		check(not native.is_empty() and indexed == native, "pit boundary obstacle mismatch")
		return
	check(false, "no legal pit preview site")

func planned_strokes(c):
	var batch = bp._range_batch.new()
	var cache = bp._range_cache.new()
	var tr = c.trench
	var at := Vector2(320, 4)
	var origin := at - Vector2(16, 16)
	cache.capture(c, Tool.FOB)
	var initial = cache.key(Tool.FOB)
	var slot = Vector2i(Tool.FOB, c.team)
	cache.changes(slot)
	var stroke = tr.plan_stroke(PackedVector2Array([at - Vector2(25, 0), at, at + Vector2(25, 0)]), 0, Vector2.DOWN, c.team)
	var expected := PackedByteArray()
	for distant in [false, true]:
		if distant:
			for j in 6:
				var p := Vector2(-400, j * 15)
				tr.plan_stroke(PackedVector2Array([p, p + Vector2(200, 0)]), 0, Vector2.DOWN, c.team)
		cache.capture(c, Tool.WIRE)
		batch._window(origin, 2.0, Vector2i(17, 17))
		batch._line_ground(tr, 0.45, cache)
		if distant:
			check(batch._flags == expected, "distant planned trenches changed wire clearance")
		else:
			expected = batch._flags.duplicate()
			check(expected.has(batch.BLOCK), "missing local planned trench")
	if SupplyNet.trench_rule_on and SupplyNet.run_rule_on and tr.runs != null:
		check(cache.key(Tool.FOB) == initial, "planned lines invalidated FOB")
		tr.dig_stroke_now(stroke)
		cache.capture(c, Tool.FOB)
		check(cache.key(Tool.FOB) != initial, "dug line did not invalidate FOB")
		cache.changes(slot)
		check(cache.only_new_spans, "pure digging lost reuse")
		var update = bp._trench_update.new(cache._main)
		check(update.answer(g, at, 0) == 0, "uncached cell reused")
		check(update.answer(g, at, 2) == 1, "new trench did not block clear ground")
		check(update.answer(g, at + Vector2(0, 60), 1) == 1, "old denial lost")
		cache.states[slot][4].dug = {}
		cache.states[slot][1] = {-1: [Rect2(Vector2.ZERO, Vector2.ONE), Facility.Kind.BARRACKS, Transform3D.IDENTITY]}
		cache.key(Tool.FOB)
		cache.changes(slot)
		check(not cache.only_new_spans, "mixed facility edit reused")
		cache._dug = {}
		cache.key(Tool.FOB)
		cache.changes(slot)
		check(not cache.only_new_spans, "removed spans reused")

func check_batch(c, b):
	var tr = c.trench
	var line = c.tool in [Tool.WIRE, Tool.HESCO, Tool.TANKTRAP]
	var handler = tr.line_handler(c._line_job()) if line else null
	if c.tool == Tool.TRENCH and c._bf_crossing_brush(c._brush_kind):
		handler = OutpostLink.Ground.new(g, Rect2(Vector2.ONE * -tr.half, Vector2.ONE * (2.0 * tr.half)))
	var mismatches = 0
	if c.tool in b._ranges.LARGE:
		g.arena.plan.batch_begin()
	for k in batch_samples(b):
		var p = b._sampling._point(b, k)
		var ok = reference_sample(c, b, tr, handler, p)
		if ok != (b._px[k] == 255) or b._asked[k] != (2 if ok else 1):
			mismatches += 1
	if b._detail != null and b._visible_atlas == null:
		var view = b._detail
		var points = view._recent.keys()
		for i in range(0, points.size(), 31):
			var point = points[i]
			var p = b._origin + Vector2(point) + Vector2.ONE
			var local = point - view._origin * 2
			var pixel = view._pixels[local.y * view._width + local.x]
			if (pixel == 255) != reference_sample(c, b, tr, handler, p):
				mismatches += 1
	if c.tool in b._ranges.LARGE:
		g.arena.plan.batch_end()
	check(mismatches == 0, "batch " + str(c.tool) + " mismatches " + str(mismatches))

func reference_sample(c, b, tr, handler, p):
	var ok: bool
	match c.tool:
		Tool.TANKPIT, Tool.BUNKER_FORT:
			ok = b._sampling.query(b, Vector3(p.x, 0, p.y))
		Tool.HMG:
			var at := Vector3(p.x, 0, p.y)
			var site = tr.nest_lip(at, c.team)
			var cell = tr.cell_of(at)
			ok = (c._can_place(cell) and c._open_nest_ok(cell)) if site.is_empty() else site.ok
		Tool.TRENCH:
			var r := TrenchBrush.width_of(c._brush_kind) * 0.5 + 0.15
			var at := Vector3(p.x, 0, p.y)
			if maxf(absf(p.x), absf(p.y)) > tr.half - TrenchBrush.EDGE:
				return false
			if handler != null and tr._on_way(at, r - TrenchNet.WAY_SHOULDER):
				return not handler.shut(p, r) and g.arena.building_at(at) == null
			ok = not tr.blocked_at(at, r)
		Tool.WIRE:
			ok = handler.check(PackedVector2Array([p]), c.team)[0] == 0
		Tool.TANKTRAP:
			ok = handler._ground_ok(p, PackedVector3Array(), 0, PackedByteArray())
		Tool.HESCO:
			ok = handler._ground_ok(p, 0.0, 0, {"spots": PackedVector3Array()})
		_:
			ok = c._bf_grid_clear(tr.cell_of(Vector3(p.x, 0, p.y)))
	return ok

func snapshot_edits(c):
	var cache = bp._range_cache.new()
	var fast := Vector2i(Tool.TANKPIT, c.team)
	var idle := Vector2i(Tool.FACTORY, c.team)
	cache.capture(c, Tool.FOB, true)
	var fob = cache.key(Tool.FOB)
	for slot in [fast, idle]:
		cache.key(slot.x)
		cache.changes(slot)
	var a = g.arena
	var id = a.add_box(Vector3(310, 0, 180), Vector3(3, 2, 3), null,
			{"dress": false, "fixed": true, "slots": false, "body": false})
	cache.capture(c, Tool.FOB, true)
	cache.key(fast.x)
	check(cache.changes(fast).size() == 1, "added box")
	check(fob == cache.key(Tool.FOB), "standalone box invalidated FOB")
	a.boxes[id].center.x -= 25.0
	a._reshape(a.boxes[id])
	cache.capture(c, Tool.FOB, true)
	cache.key(fast.x)
	check(cache.changes(fast).size() == 2, "reshaped box")
	a.remove_box(id)
	cache.capture(c, Tool.FOB, true)
	cache.key(fast.x)
	check(cache.changes(fast).size() == 1 and cache._box_rects[id] == Rect2(), "removed box")
	cache.key(idle.x)
	check(cache.changes(idle).size() == 2, "inactive tool lost changes")
	cache.key(idle.x)
	check(cache.changes(idle).is_empty(), "consumed changes repeated")
	var mines = c.trench.mines
	var cell := Vector2i(100, 100)
	mines[cell] = {"team": c.team}
	cache.capture(c, Tool.MINE)
	var before = cache.key(Tool.MINE)
	mines.erase(cell)
	mines[cell + Vector2i.RIGHT] = {"team": c.team}
	cache.capture(c, Tool.MINE)
	check(before != cache.key(Tool.MINE), "equal-count move")
	mines.erase(cell + Vector2i.RIGHT)
