const FACILITY_SWITCH := false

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
	if FACILITY_SWITCH:
		var result := await _factory_switch_pair(c, b, false)
		if not result.is_empty():
			return result
		var sites = b._scheduler.sites
		sites.set_meta("test_freeze_preheat", true)
		for site in sites._sites.values():
			site.grids.clear()
			site.jobs.clear()
		result = await _factory_switch_pair(c, b, true)
		sites.remove_meta("test_freeze_preheat")
		return _factory_canal_reference(b) if result.is_empty() else result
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

func _factory_switch_pair(c, b, cold: bool) -> String:
	var factory := CommandLayer.Tool.FACTORY
	var s = b._scheduler
	var slot := Vector2i(factory, c.team)
	var warm := {}
	for frame in (0 if cold else 900):
		warm.clear()
		for id in s.sites._sites:
			var site = s.sites._sites[id]
			if site.grids.has(factory):
				warm[id] = site.grids[factory]
		if warm.size() >= 2:
			break
		await wait_frames(1)
	if not cold and warm.size() < 2:
		return "Factory pair needs matching prewarmed terrain at two sites"
	var final_answers := {}
	var start_key
	for pass_id in [0, 1]:
		c.build_mode = false
		await wait_frames(2)
		s.finish(false)
		s._discard_paused(slot, false)
		s._cache.answers.erase(slot)
		s._warmed.erase(slot)
		for id in warm:
			if not s.sites._sites.has(id) or s.sites._sites[id].grids.get(factory) != warm[id]:
				return "Factory pair terrain changed"
		var started := Time.get_ticks_usec()
		if cold and not s.sites._sites.values().all(func(site): return site.grids.is_empty() and site.jobs.is_empty()):
			return "Cold pair unexpectedly prewarmed"
		print("PROBE P69 start pass=",pass_id," cold=",cold," ticks=",started)
		c.tool = factory
		c.build_mode = true
		for frame in 120:
			await RenderingServer.frame_post_draw
			if b._tool == factory and b._sampling.facility_pending() and b._sampling._facility_index > 0:
				break
			await get_tree().process_frame
		if b._tool != factory or not b._sampling.facility_pending() or b._sampling._facility_index == 0:
			return "Cold factory pair did not reach partial sampling"
		var count: int = b._asked.size() - b._asked.count(0)
		print("PROBE P69 checkpoint pass=",pass_id," cold=",cold," key=",b._key," answers=",count," ticks=",Time.get_ticks_usec())
		if pass_id == 0:
			start_key = b._key
		elif start_key != b._key:
			return "Factory pair started with different world keys"
		if pass_id == 1:
			c.tool = CommandLayer.Tool.BARRACKS
			await wait_frames(45)
			print("PROBE P69 resume cold=",cold," ticks=",Time.get_ticks_usec())
			c.tool = factory
		var error := await _wait_facility(c, "paired", -1, false)
		if not error.is_empty():
			return error
		var cells := _facility_visible_cells(b)
		for k in cells:
			if pass_id == 0:
				final_answers[k] = b._asked[k]
			elif final_answers.get(k) != b._asked[k]:
				return "Factory pair differs at cell " + str(k)
		print("PROBE P69 done pass=",pass_id," cold=",cold," ticks=",Time.get_ticks_usec()," total_us=",Time.get_ticks_usec()-started)
		if pass_id == 1 and cells.size() != final_answers.size():
			return "Factory pair window changed"
		var difference := _factory_original_reference(b, cells)
		if not difference.is_empty():
			return difference
	return ""

func _factory_original_reference(b, cells: PackedInt32Array) -> String:
	g.set_meta("bp_facility_turn", b._angles)
	var different := 0
	for k in cells:
		var at: Vector2 = b._sampling._point(b, k)
		var ok: bool = b._angles.query(Vector3(at.x, 0, at.y), b)
		if b._asked[k] != (2 if ok else 1) or b._px[k] != (255 if ok else 0):
			different += 1
	g.remove_meta("bp_facility_turn")
	print("PROBE P69 original cells=",cells.size()," differences=",different)
	return "" if different == 0 else "Factory original reference differs at %d cells" % different

func _factory_canal_reference(b: BuildMask) -> String:
	if CityCanal.here == null or CityCanal.here.runs.is_empty():
		return "Factory canal control needs the native canal"
	var bp = b.command._bf_placement
	var shed := Facility.shed_ground(Vector3.ZERO, Facility.Kind.FACTORY)
	var grid = bp._range_batch.new()
	var bounds := CityCanal.box.merge(CityCanal.feeder.grow(16.0))
	var run_rects: Array[Rect2] = []
	for run: Array in CityCanal.here.runs:
		var rect := Rect2(run[0], Vector2.ZERO).expand(run[1]).grow(float(run[2]) + CityCanal.KERB)
		run_rects.append(rect)
		bounds = bounds.merge(rect)
	bounds = bounds.grow(96.0)
	var size := Vector2i((bounds.size / BuildMask.CELL_M).ceil())
	grid._window(bounds.position, BuildMask.CELL_M, size)
	var probe = bp._facility_range.factory_banks(b, grid, shed)
	var outside := 0
	var points := PackedVector2Array()
	for rect in run_rects:
		var expected := rect.grow(0.4)
		if not probe.areas.has(expected) and not probe.areas.any(func(area: Rect2): return area.is_equal_approx(expected)):
			return "Factory canal candidate lost a native run"
		if not CityCanal.box.encloses(rect) and not CityCanal.feeder.grow(16.0).encloses(rect):
			outside += 1
			points.append(rect.get_center())
		elif points.is_empty():
			points.append(rect.get_center())
	if outside == 0:
		return "Factory canal fixture has no extending run"
	var geometry: GDScript = bp._checks.geometry
	var dry := Vector2.INF
	for r in range(24, 88, 4):
		for direction in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
			var candidate: Vector2 = points[0] + direction * r
			var at := Vector3(candidate.x, 0, candidate.y)
			var ground := Facility.shed_ground(at, Facility.Kind.FACTORY)
			var parts := Facility.top_parts(at, Facility.Kind.FACTORY)
			if probe.dry(ground) and Terraces.cur.terrace_at(candidate) == null and bp._checks.terrace.check(at, ground, parts, Transform2D.IDENTITY, geometry).is_empty():
				dry = candidate
				break
		if dry.is_finite():
			break
	if not dry.is_finite():
		return "No dry factory canal control"
	points.append(dry)
	var wet_angles := 0
	var dry_hits := 0
	for point in points:
		var at := Vector3(point.x, 0, point.y)
		var parts := Facility.top_parts(at, Facility.Kind.FACTORY)
		var ground := Facility.shed_ground(at, Facility.Kind.FACTORY)
		for i in 64:
			var frame: Transform2D = geometry.around(at, Transform2D(i * TAU / 64.0, Vector2.ZERO))
			var original: String = bp._checks.terrace.check(at, ground, parts, frame, geometry)
			probe.hit = Vector2.INF
			var optimized: String = bp._checks.terrace.check(at, ground, parts, frame, geometry, probe)
			if original != optimized:
				return "Factory canal angle mismatch at %s heading %d: %s / %s" % [point, i, original, optimized]
			wet_angles += int(point != dry and original == "IN THE WATER")
			dry_hits += int(point == dry and probe.dry(frame * ground) and original.is_empty())
	print("PROBE P69 canal runs=",run_rects.size()," extending=",outside," wet_angles=",wet_angles," dry_angles=",dry_hits)
	return "" if wet_angles > 0 and dry_hits > 0 else "Missing wet or dry factory canal witness"
