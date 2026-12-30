func _facility_fixture(request: Dictionary) -> void:
	var world: Node = range_api.get_game()
	var net: SupplyNet = world.supply
	var team: int = world.command.team
	net.credit(team, 1000.0)
	var fob: Fob
	for distance: float in [0.0, 62.0, 78.0, 100.0, 124.0]:
		for i in 16:
			var at: Vector3 = request.at + Vector3(cos(i * TAU / 16.0), 0, sin(i * TAU / 16.0)) * distance
			if net.can_place(at, team):
				fob = net.build_fob(at, team)
				break
		if is_instance_valid(fob):
			break
	if not is_instance_valid(fob) or not world.trench.works.has(fob.site_cell):
		push_error("Facility range fixture could not create second FOB")
		return
	var keys: Array = [fob.site_cell]
	world.trench.works[fob.site_cell].done = true
	NetWorks.root(world, world.trench.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])

func _facility_river(c) -> String:
	if g.arena.water == null or not g.arena.water.has_water() or g.arena.water.rivers.is_empty():
		return "River fixture needs an active WaterNet"
	for f: Fob in g.supply.fobs:
		if f.team == c.team and f.built:
			c._test_ground = f.global_position
			break
	for tool in [CommandLayer.Tool.FACTORY, CommandLayer.Tool.BARRACKS, CommandLayer.Tool.DOCKS]:
		if not c.tool_available(tool):
			print("PROBE river locked tool=", tool)
			continue
		_cold_facility(c, tool)
		var error := await _wait_facility(c, "river", -1, true)
		if not error.is_empty():
			return error
	return ""

func _facility_slices(c) -> String:
	c._bf_placement._api.set_setting("diagnostics", true)
	var request := {"at": Vector3(-190, 0, 280)}
	if range_api.where() == "both":
		_facility_fixture(request)
	elif not range_api.in_battle("range_facility_fixture", request):
		return "Second FOB request failed"
	var built := 0
	for frame in 600:
		built = 0
		for base: Fob in g.supply.fobs:
			built += int(base.team == c.team and base.built)
		if built >= 2:
			break
		await wait_frames(1)
	if built < 2:
		return "Expected two completed friendly FOBs"
	var b = c.build_mask
	g.look_at_ground(request.at)
	c._test_ground = request.at
	_cold_facility(c, CommandLayer.Tool.FACTORY)
	var previous := -1
	for frame in 120:
		await get_tree().process_frame
		if b._tool == c.tool and b._sampling.facility_pending() and b._sampling._facility_index > 0:
			previous = b._sampling._facility_cells[0]
			break
	if previous < 0:
		return "Cold factory did not expose unfinished progress"
	var before: int = b._asked.size() - b._asked.count(0)
	get_tree().paused = true
	await get_tree().process_frame
	b.idle_step(true)
	get_tree().paused = false
	if b._asked.size() - b._asked.count(0) <= before:
		return "Paused facility preview did not advance"
	c.tool = CommandLayer.Tool.BARRACKS
	var error := await _wait_facility(c, "switch", -1, false)
	if not error.is_empty():
		return error
	c.tool = CommandLayer.Tool.FACTORY
	error = await _wait_facility(c, "resume", -1, true)
	if not error.is_empty():
		return error
	if b._asked[previous] == 0:
		return "Factory progress was lost on re-entry"
	# Exercise every mapped facility the fixture can actually select.
	for tool in CommandLayer.TOOL_FACILITY.size():
		if tool in [CommandLayer.Tool.FACTORY, CommandLayer.Tool.BARRACKS, CommandLayer.Tool.RESEARCH] or CommandLayer.TOOL_FACILITY[tool] < 0:
			continue
		if not c.tool_available(tool):
			print("PROBE P67 unavailable facility tool=", tool)
			continue
		_cold_facility(c, tool)
		error = await _wait_facility(c, "mapped", -1, true)
		if not error.is_empty():
			return error
	for tool in [CommandLayer.Tool.BARRACKS, CommandLayer.Tool.RESEARCH]:
		_cold_facility(c, tool)
		error = await _wait_facility(c, "cold", -1, true)
		if not error.is_empty():
			return error
	var legal := Vector3.INF
	for cell in _facility_visible_cells(b):
		if b._asked[cell] == 2:
			var at: Vector2 = b._sampling._point(b, cell)
			var point := Vector3(at.x, 0, at.y)
			if Facility.placement_error(g, point, c.team, Facility.Kind.RESEARCH).is_empty():
				legal = point
				break
	if not legal.is_finite():
		return "No legal research control in the published mask"
	error = await _facility_extend(b, legal + Vector3(128.0, 0.0, 0.0))
	if not error.is_empty():
		return error
	var cell := _cell_index(b, legal)
	var key: int = b._key
	CapturePoints.SHUT_GROUND.fountain(Vector2(legal.x, legal.z))
	error = await _wait_facility(c, "local", key, false)
	CapturePoints.SHUT_GROUND.fountain_gone()
	if not error.is_empty():
		return error
	if b._asked[cell] != 1:
		return "Local fountain did not clear an old green"
	key = b._key
	error = await _wait_facility(c, "local_removed", key, false)
	if not error.is_empty():
		return error
	if b._asked[cell] != 2:
		return "Removed fountain left an old rejection"
	var scheduler = b._scheduler
	c.build_mode = false
	var tool := CommandLayer.Tool.FACTORY
	var warmed := 0
	for frame in 600:
		warmed = 0
		for site in scheduler.sites._sites.values():
			warmed += int(site.grids.has(tool))
		if warmed >= 2:
			break
		await wait_frames(1)
	if warmed < 2:
		return "Factory terrain prewarm did not cover both friendly FOBs"
	print("PROBE P67 factory prewarm sites=",warmed)
	c.tool = tool
	c.build_mode = true
	return await _wait_facility(c, "prewarmed", -1, true)

func _cold_facility(c, tool: int) -> void:
	var s = c.build_mask._scheduler
	var slot := Vector2i(tool, c.team)
	s.finish(false)
	s._discard_paused(slot, false)
	s._cache.answers.erase(slot)
	c.tool = tool
	c.build_mode = true

func _wait_facility(c, label: String, prior_key: int, compare: bool) -> String:
	var b = c.build_mask
	var start := Time.get_ticks_usec()
	var peak := 0
	var pending_frames := 0
	for frame in 1200:
		await RenderingServer.frame_post_draw
		if b._tool == c.tool and b._key != prior_key:
			peak = maxi(peak, b._range_us)
			if g.has_meta("bp_facility_turn") or g.has_meta("bp_mask_buildings") or c._bf_sampling != null:
				return "Facility slice left a temporary scope open"
			if b._sampling.facility_pending():
				pending_frames += 1
				if b._pass.is_visible_in_tree():
					return "Facility range displayed an unfinished window"
			elif b._pass.is_visible_in_tree():
				var cells := _facility_visible_cells(b)
				if cells.is_empty():
					return "Facility range has no visible candidates"
				for k in cells:
					if b._asked[k] == 0:
						return "Facility first display had unknown cells"
				print("PROBE P67 ",label," tool=",c.tool," frames=",frame+1," pending=",pending_frames," wall_us=",Time.get_ticks_usec()-start," peak_range_us=",peak," cells=",cells.size())
				return _facility_single_slice(b) if compare else ""
		await get_tree().process_frame
	return "Facility range did not publish: " + label

func _facility_extend(b, point: Vector3) -> String:
	var clip: Vector4 = b._mat.get_shader_parameter("region")
	var extra: Array[Vector3] = [Vector3(point.x, point.z, 18.0)]
	b._extend(extra)
	if not b._sampling.facility_pending():
		return "Facility fixture did not queue an extension"
	for frame in 360:
		await RenderingServer.frame_post_draw
		if not b._pass.is_visible_in_tree():
			return "Facility extension hid the existing mask"
		if not b._sampling.facility_pending():
			print("PROBE P67 extension frames=", frame + 1)
			return ""
		if b._mat.get_shader_parameter("region") != clip:
			return "Facility extension exposed its new clip before publication"
		await get_tree().process_frame
	return "Facility extension never published"

func _facility_visible_cells(b) -> PackedInt32Array:
	var cells := PackedInt32Array()
	for box: Rect2i in b._cells:
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var k: int = y * b._n + x
				if b._cand[k] != 0:
					cells.append(k)
	return cells

func _facility_single_slice(b) -> String:
	var started := Time.get_ticks_usec()
	var answers: PackedByteArray = b._asked.duplicate()
	var pixels: PackedByteArray = b._px.duplicate()
	var raster = b.command._bf_placement._large_range.new()
	var grid = b.command._bf_placement._range_batch.new()
	var cells := _facility_visible_cells(b)
	var differing := 0
	var tool: int = b._tool
	var kind: int = CommandLayer.TOOL_FACILITY[tool]
	var checks = b.command._bf_placement._checks
	var factory := tool == CommandLayer.Tool.FACTORY
	var scoped: bool = not factory and tool != CommandLayer.Tool.DOCKS and checks.begin_sample(g, tool)
	if factory:
		g.set_meta("bp_facility_turn", b._angles)
	for k in cells:
		var at: Vector2 = b._sampling._point(b, k)
		var p := Vector3(at.x, 0, at.y)
		var ok: bool
		if factory:
			ok = b._angles.query(p, b)
		elif tool == CommandLayer.Tool.DOCKS:
			ok = DocksVisual.placement_error(g, p, b._team).is_empty()
		else:
			ok = Facility.placement_error(g, p, b._team, kind).is_empty()
		if answers[k] != (2 if ok else 1) or pixels[k] != (255 if ok else 0):
			differing += 1
	if factory or scoped:
		g.remove_meta("bp_facility_turn")
	var native_us := Time.get_ticks_usec() - started
	# Reproduce the pre-change conservative review gate for this water fixture.
	var before := Time.get_ticks_usec()
	var mismatches := 0
	var sites = b._scheduler.sites
	var live: Dictionary = sites._sites
	sites._sites = {}
	for box: Rect2i in b._cells:
		var pending := PackedInt32Array()
		var lo := box.end
		var hi := box.position
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var k: int = y * b._n + x
				if b._cand[k] == 0:
					continue
				pending.append(k)
				lo = lo.min(Vector2i(x,y))
				hi = hi.max(Vector2i(x,y))
		if pending.is_empty():
			continue
		raster.prepare_facility(b, grid, Rect2i(lo, hi - lo + Vector2i.ONE))
		raster._facilities._water_review = true
		raster._facilities.step(b, pending, 0, 9223372036854775807, true)
		for k in pending:
			if answers[k] != b._asked[k] or pixels[k] != b._px[k]:
				mismatches += 1
	sites._sites = live
	b._asked = answers
	b._px = pixels
	print("PROBE P67 reference tool=", tool, " cells=", cells.size(), " native_us=", native_us, " old_gate_us=", Time.get_ticks_usec()-before, " native_differences=", differing, " old_gate_differences=", mismatches)
	return "" if mismatches == 0 and differing == 0 else "Facility result differs from reference for tool %d: native=%d old=%d" % [tool, differing, mismatches]
