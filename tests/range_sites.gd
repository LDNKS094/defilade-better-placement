# Run against the real local supply or the SoloSplit battle and its window replica.
func _site_action(request: Dictionary) -> void:
	var world: Node = range_api.get_game()
	var net: SupplyNet = world.supply
	var team: int = world.command.team
	if request.has("finish"):
		for base: Fob in net.fobs:
			if base.team == team and not base.built and base.global_position.distance_to(request.finish) < 1.0:
				var keys: Array = [base.site_cell]
				world.trench.works[base.site_cell].done = true
				NetWorks.root(world, world.trench.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])
				return
		push_error("Missing blueprint to complete")
		return
	net.credit(team, 1000.0)
	for distance: float in [0.0, 62.0, 78.0, 100.0, 124.0]:
		for i in 16:
			var at: Vector3 = request.at + Vector3(cos(i * TAU / 16.0), 0, sin(i * TAU / 16.0)) * distance
			if net.can_place(at, team) and is_instance_valid(net.build_fob(at, team)):
				return
	push_error("Could not place FOB blueprint")

func _site_send(request: Dictionary) -> bool:
	if range_api.where() == "both":
		_site_action(request)
		return true
	return range_api.in_battle("range_site", request)

func _site_priority(c, first: Fob, second: Fob) -> String:
	var b = c.build_mask
	var sites = c._bf_placement._facility_sites.new()
	var tools := [CommandLayer.Tool.FACTORY, CommandLayer.Tool.BARRACKS]
	# Control progress only during this synchronous test. Neither replica advances.
	var work: Dictionary = g.trench.works[second.site_cell]
	var previous = work.done
	sites.sync(c, tools)
	if sites._pending.is_empty() or sites._pending.front()[0].stage != sites.Stage.BUILT:
		return "Ready bases did not take the first turn"
	while sites.pending() and sites._pending.front()[0].stage == sites.Stage.BUILT:
		sites._advance(b, 9223372036854775807)
	var a = sites._sites[first.get_instance_id()]
	var z = sites._sites[second.get_instance_id()]
	if not sites.pending() or sites._pending.front()[0] != a:
		return "First blueprint never received a turn"
	sites._advance(b, 0)
	var retained = a.jobs[tools[0]]
	# Give the job a real slice after initializing its terrain raster.
	sites._advance(b, Time.get_ticks_usec() + 500)
	var cursor: int = retained.cursor
	var heading: int = retained.heading
	if cursor == 0 or not a.jobs.has(tools[0]):
		return "Expected a partially sampled blueprint"
	work.done = 0.25
	sites.sync(c, tools)
	work.done = previous
	if sites._pending.front()[0] != z or z.stage != sites.Stage.BUILDING:
		return "Construction did not preempt the unfinished blueprint"
	sites._advance(b, 9223372036854775807)
	sites._advance(b, 9223372036854775807)
	if retained.cursor != cursor or retained.heading != heading:
		return "Preemption changed the suspended terrain cursor"
	if not sites.pending() or sites._pending.front()[0] != a or a.jobs[tools[0]] != retained:
		return "Preempted blueprint did not resume at its missing tool"
	sites._advance(b, 9223372036854775807)
	sites._advance(b, 9223372036854775807)
	if a.grids[tools[0]] != retained.grid or sites.pending():
		return "Preemption replaced a completed terrain grid"
	g.trench.works.erase(second.site_cell)
	sites.sync(c, tools)
	g.trench.works[second.site_cell] = work
	if sites._sites.has(second.get_instance_id()):
		return "Withdrawn work retained a blueprint"
	return ""

func _facility_sites(c) -> String:
	var b = c.build_mask
	var plans: Array[Fob] = []
	for at in [Vector3(-190, 0, 280), Vector3(252, 0, 279)]:
		if not _site_send({"at": at}):
			return "Blueprint request failed"
		var count := plans.size()
		for frame in 300:
			await wait_frames(1)
			for base: Fob in g.supply.fobs:
				if base.team == c.team and not base.built and not plans.has(base):
					plans.append(base)
			if plans.size() > count:
				break
		if plans.size() == count:
			return "Blueprint not replayed"
	var error := _site_priority(c, plans[0], plans[1])
	if error != "":
		return error
	var s = b._scheduler
	var id := plans[0].get_instance_id()
	var factory := CommandLayer.Tool.FACTORY
	for frame in 600:
		if s.sites._sites.has(id) and s.sites._sites[id].grids.has(factory):
			break
		await wait_frames(1)
	if not s.sites._sites.has(id) or not s.sites._sites[id].grids.has(factory) or plans[0].built:
		return "No live factory prewarm before construction"
	var retained = s.sites._sites[id].grids[factory]
	var factory_clear: int = retained._flags.count(c._bf_placement._facility_range.DEFAULT_CLEAR) + retained._flags.count(c._bf_placement._facility_range.RIGHT_CLEAR)
	if factory_clear == 0 or retained.get_meta("test_reads", 0) != 0:
		return "Expected unpublished terrain results for this blueprint"
	print("PROBE blueprint precomputed=", factory_clear, " blocked=", retained._flags.count(1))
	var centre := plans[0].global_position
	c._test_ground = centre
	c.tool = factory
	c.build_mode = true
	await wait_frames(3)
	for disc in b._discs:
		if Vector2(disc.x, disc.y).distance_to(Vector2(centre.x, centre.z)) < 1.0:
			return "Unfinished FOB opened a placement disc"
	c.build_mode = false
	await wait_frames(2)
	if not _site_send({"finish": centre}):
		return "Completion request failed"
	for frame in 300:
		if plans[0].built:
			break
		await wait_frames(1)
	if not plans[0].built:
		return "Missing completion"
	var started := Time.get_ticks_usec()
	c.build_mode = true
	error = await _wait_facility(c, "on_completion", -1, true)
	if not error.is_empty():
		return error
	if b._discs.size() != 2 or retained.get_meta("test_reads",0) == 0:
		return "Fresh factory window did not consume the blueprint grid"
	c.build_mode = false
	await wait_frames(2)
	var tools := [factory, CommandLayer.Tool.BARRACKS, CommandLayer.Tool.RESEARCH, CommandLayer.Tool.MEDIC_TENT]
	for frame in 1400:
		await wait_frames(1)
		if not s.sites._sites.has(id) or s.sites._sites[id].stage != s.sites.Stage.BUILT:
			continue
		var ready := true
		for tool in tools:
			if c.tool_available(tool) and not s._warmed.has(Vector2i(tool, c.team)):
				ready = false
		if ready:
			break
	if s.sites._sites[id].grids[factory] != retained:
		return "Completion lost warmed terrain"
	print("PROBE factory reused=",retained.get_meta("test_reads"), " cells=",factory_clear)
	print("PROBE sites built after_us=", Time.get_ticks_usec() - started, " grids=",s.sites._sites[id].grids.keys())
	for tool in tools:
		if not c.tool_available(tool):
			continue
		var slot := Vector2i(tool, c.team)
		if not s._warmed.has(slot):
			return "Missing warm facility " + str(tool)
		c.tool = tool
		c.build_mode = true
		var start := Time.get_ticks_usec()
		for frame in 300:
			await RenderingServer.frame_post_draw
			if b._tool != tool or b._walking or not b._pass.is_visible_in_tree():
				continue
			var cells := _facility_visible_cells(b)
			if cells.is_empty() or b._discs.size() != 2:
				return "Wrong completed host count"
			for k in cells:
				if b._asked[k] == 0:
					return "Incomplete published facility"
			print("PROBE sites warm tool=",tool," frames=",frame+1," us=",Time.get_ticks_usec()-start," cells=",cells.size())
			var diff := _facility_single_slice(b)
			if diff != "":
				return diff
			break
		if b._walking or b._tool != tool or not b._pass.is_visible_in_tree():
			return "Warm tool failed to publish"
	return ""
