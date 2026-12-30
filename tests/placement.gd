# Appended to defilade-ea-test's fixture. Runs in a disposable match.
const Tool = CommandLayer.Tool
var bp
var failures := []

func check(ok, label):
	if not ok:
		failures.append(label)
		print("PROBE FAIL ", label)

func contracts():
	var methods = {
		CommandLayer: {"_area_error":3, "_commit_area":0, "_ghost_area":3, "_ghost_spacing":3, "ground_error":3, "_can_place":1},
		BuildMask: {"idle_step":1, "tick":1, "_regions":0},
		SupplyNet: {"_road_between":3, "_way_back":3, "build_facility":3},
		Facility: {"setup":5, "register_departure":1, "vehicle_exit_point":0},
		Vehicle: {"_step_factory_departure":1}, TrenchBrush: {"check_line":7},
		TankPit: {"_site_plan":4}, TrenchNet: {"nav_blocks":0, "walkable_rects":0}
	}
	for script in methods:
		var signature = {}
		for m in script.get_script_method_list():
			signature[m.name] = m.args.size()
			if script == BuildMask and m.name == "idle_step":
				check(m.args.size() == 1 and m.args[0].type == TYPE_BOOL and m.default_args == [false], "BuildMask.idle_step(paused=false)")
		for key in methods[script]:
			check(signature.get(key,-1) == methods[script][key], "%s.%s args=%s" % [script.get_global_name(),key,signature.get(key,"missing")])
	for key in ["_pit_face","_pit_press","_dragging","_ghost","_erasing","build_mask"]:
		check(key in g.command, "CommandLayer." + key)
	for k in ["FACTORY","BARRACKS","HELIPAD","RESEARCH","MEDIC_TENT","SILO","DOCKS"]:
		check(bp._tools.facility_kind(Tool[k]) == Facility.Kind[k], "facility mapping " + k)

func combinations():
	var api = bp._api
	var keys = ["free_rotation","building_ghost","placement_range","range_fade"]
	for bits in range(1 << keys.size()):
		for i in keys.size():
			api.set_setting(keys[i], bool(bits & (1 << i)))
		var c = CommandLayer.new()
		bp._attach_command(c)
		check(c.get("_bf_placement") == bp, "command %d" % bits)
		for pair in [["_bf_oblique_pit",1],["_bf_clear_models",2],["_bf_grid_clear",6]]:
			check(c.has_method(pair[0]) == bool(bits & pair[1]), "%d %s" % [bits,pair[0]])
		check(c._bf_free_rotation == bool(bits & 1), "rotation flag %d" % bits)
		check(("_bf_sampling" in c) == bool(bits & 4), "range %d" % bits)
		if bits & 4:
			check(c._bf_range_fade == bool(bits & 8), "range fade %d" % bits)
		c.free()
	print("PROBE checked 16 command configurations")

# Include ranges.gd

func previews(c):
	c.build_mode = true
	var b = c.build_mask
	check(b.has_method("_bf_locate"), "mask layer")
	check(b._mat.shader.code.contains("float m = bp_mask_at(uv);"), "range filter missing")
	check(g.supply.has_method("_bf_near_gate"), "road layer")
	check(g.map.has_method("_bf_solid"), "navigation layer")
	if not c.has_method("_bf_clear_models"): return
	check(not c._bf_models.is_empty(), "model warmup")
	for tool in [Tool.FOB,Tool.FACTORY,Tool.TANKPIT,Tool.BUNKER_FORT,Tool.CWALL,Tool.MINE,Tool.WIRE,Tool.TANKTRAP,Tool.HESCO,Tool.HMG,Tool.OUTPOST]:
		c.tool = tool
		b.tick(0.016)
		c._refresh_ghost()
		if tool in [Tool.FACTORY, Tool.BARRACKS, Tool.TANKPIT] and c._area_at().is_finite():
			check(bp._preview._model != null and bp._preview._model.visible, "missing area model " + str(tool))
			check(c._ghost.mesh != null, "missing direction arrow " + str(tool))
		check(b._active and b._tool == tool, "mask " + str(tool))
		if b._quick and b._cursor_range():
			check(not b._pass.visible, "partial range visible")
			if tool in b._ranges.LARGE:
				check(b._sampling.windows_pending(), "missing large window queue")
				finish_mask(b)
			else:
				check(not b._walking, "batch missed first frame " + str(tool))
			publish_complete(b)
			check_batch(c, b)
			check(b._pass.visible and b._img.get_data() == b._px, "incomplete quick range")
			if tool == Tool.WIRE:
				check_distant_edit(b)
				check_wire_edit(b)
				var previous = b._img.get_data()
				b._cursor += Vector2(35, 0)
				b._follow(b._disc())
				check(not b._walking and b._img.get_data() == previous, "incomplete wire move")
				publish_complete(b)
				check_batch(c, b)
				check(b._img.get_data() == b._px, "stale wire range")
		if b._active and tool not in [Tool.FOB,Tool.FACTORY]:
			check(b._mat.get_shader_parameter("bp_circle").z == 54.0 and b._discs[0].z == 62.0, "cursor radius " + str(tool))
			check(b._mat.get_shader_parameter("bp_feather") == 20.0, "cursor fade")
		elif tool == Tool.FACTORY:
			check(b._mat.get_shader_parameter("bp_circle") == Vector3.ZERO, "cursor clipping leaked")
		if tool in [Tool.CWALL, Tool.MINE]:
			for i in 16:
				var cell = c.trench.cell_of(Vector3(i*3,0,0))
				check(c._bf_grid_clear(cell) == c._can_place(cell), "grid " + str(tool) + str(cell))
	c.tool = Tool.WIRE
	b.tick(0.31)
	c.tool = Tool.FACTORY
	b.tick(0.016)
	check(not RenderingServer.frame_pre_draw.is_connected(b._publish_move), "wire upload survived factory switch")
	finish_mask(b)
	check(b._pass.visible, "pending wire hid factory")
	c.build_mode = false
	print("PROBE previews models=",c._bf_models.size())
	c.build_mode = true
	c.tool = Tool.HESCO
	c._refresh_ghost()
	b.tick(0.31)
	var house = g.arena.buildings[0].rect.get_center()
	b._move_region(b._sample_disc(Vector3(house.x, house.y, 54.0)))
	check_batch(c, b)
	check(b._active and b._tool == Tool.HESCO and b._asked.has(1), "HESCO cursor mask")
	# The second brush tick must observe the same pointer as the first.
	c._test_ground = c._ground_under_mouse()
	for t in [Tool.WIRE, Tool.TRENCH, Tool.HESCO]:
		c.tool = t
		c._bf_brush_at = Vector3(9999, 0, 9999)
		c._brush_t = CommandLayer.BRUSH_REMAKE
		c._brush_tick(1.0 / 60)
		check(c._bf_brush_at == c._ground_under_mouse(), "brush missed motion " + str(t))
		c._brush_tick(1.0 / 60)
		check(c._brush_t < CommandLayer.BRUSH_REMAKE, "brush redrew at rest " + str(t))
	c._test_ground = Vector3.INF
	c.tool = Tool.TRENCH
	b.tick(0.31)
	check(not b._walking, "trench missed first frame")
	publish_complete(b)
	check_batch(c, b)
	finish_mask(b)
	steady_range(c, b)
	c.build_mode = false
	b.tick(0.016)

func facility_checks():
	var c = g.command
	var pos = Vector3.ZERO
	c.build_mode = true
	for tool in [Tool.FACTORY, Tool.BARRACKS, Tool.MEDIC_TENT]:
		c.tool = tool
		bp._tool = tool
		bp._anchor = pos
		bp._direction = Basis(Vector3.UP,PI/4).z
		check(bp._checks.begin(c), "facility scope %d" % tool)
		var kind = CommandLayer.TOOL_FACILITY[tool]
		var h = Facility.PAD[kind]*0.5
		var block = {"fallen":false,"rect":Rect2(h*1.3,0,0.25,0.25)}
		g.set_meta("bp_mask_buildings",[block])
		check(Facility.shed_ground_error(g,pos,kind) == "ON A BUILDING", "rotated tip %d" % tool)
		block.rect = Rect2(h-0.3,h-0.3,0.25,0.25)
		check(Facility.shed_ground_error(g,pos,kind) != "ON A BUILDING", "old corner %d" % tool)
		g.remove_meta("bp_mask_buildings")
		g.remove_meta("bp_facility_turn")
	bp._end_drag()
	bp._tool = -1
	c.build_mode = false

func factory():
	var f = Facility.new()
	g.supply.add_child(f)
	f.game = g
	f.net = g.supply
	f.kind = Facility.Kind.FACTORY
	f.team = g.command.team
	f.hp = 100
	f.built = true
	f._door_t = 1
	f.global_position = Vector3(10,0,15)
	bp._tool = Tool.FACTORY
	bp._on_added(f,g.supply,Vector3.RIGHT)
	if not f.has_method("_bf_begin_setup"):
		check(false, "factory setup")
		f.free()
		return
	for angle in [0,90,45]:
		f._bf_direction = Basis(Vector3.UP, deg_to_rad(angle)).z
		f._bf_begin_setup()
		var exit_at = f.vehicle_exit_point()
		var local = f.to_local(exit_at)
		check(is_equal_approx(local.z,Facility.FAC_D*0.5+7.5), "exit %d" % angle)
		if angle == 90:
			var front = Rect2(f.global_position.x+18,f.global_position.z-1,2,2)
			var old = Rect2(f.global_position.x-1,f.global_position.z+18,2,2)
			check(Facility.on_lane(f,front) and not Facility.on_lane(f,old), "rotated factory lane")
		var unit = Vehicle.new()
		g.add_child(unit)
		unit.game = g
		unit.map = g.map
		unit.global_position = f.global_position
		unit.begin_factory_departure(f,exit_at)
		f.register_departure(unit)
		for i in 6: unit._step_factory_departure(0.1)
		var moved = f.to_local(unit.global_position)
		check(moved.is_finite() and absf(moved.x)<0.001 and moved.z>0, "departure %d" % angle)
		unit.free()
	f.free()
	bp._tool = -1

func collision():
	var centre = Vector3(7,0,13)
	var dims = Vector3(4,2,10)
	var turn = Basis(Vector3.UP, PI/4)
	var boxes = bp._collision.solid_boxes(centre, Basis(Vector3.UP,PI/2), dims)
	check(boxes.size()==1 and boxes[0].size.is_equal_approx(Vector3(10,2,4)), "quarter-turn footprint")
	boxes = bp._collision.solid_boxes(centre,turn,dims)
	for offset in [Vector3.ZERO,Vector3(1,0,4),Vector3(-1,0,-4)]:
		var point = centre + turn * offset
		check(boxes.any(func(box): return box.has_point(point)), "diagonal coverage")
	var outside = centre + turn.x * 4.0
	check(not boxes.any(func(box): return box.has_point(outside)), "diagonal clearance")

func base_exits():
	var supply = g.supply
	for post in [false, true]:
		var f = Fob.new()
		f.post = post
		bp._tool = Tool.BUNKER_FORT if post else Tool.FOB
		supply.add_child(f)
		bp._on_added(f, supply, Basis(Vector3.UP, PI/4).z)
		f.setup(g, supply, g.command.team, Vector3(80 if post else -80, 0, -25))
		supply.fobs.append(f)
		f.on_cell_built(Vector2i.ZERO)
		if not post:
			compare_facility_samples(g.command)
			outpost_range(g.command, f)
		var head = OutpostLink.heads(f)[0]
		if post:
			var tip = f.dug._pieces[4][0][-1]
			check(head[0].distance_to(tip - head[1]*0.4) < 0.001, "bunker exit")
		else:
			var gate = f.to_global(f.hesco.plan.gates[0])
			check(head[0].distance_to(Vector2(gate.x,gate.z) + head[1]*1.55) < 0.001, "FOB exit")
		var h = f.traffic_rect().size.x * 0.5
		# Outpost link brackets are separate from the dashed spacing square.
		var vertices := PackedVector3Array([Vector3.ZERO])
		g.command.op_place()._mark_base(vertices, PackedVector3Array(), PackedColorArray(), f, Color.WHITE)
		var radius = h + 0.8
		var tip = f.to_global(Vector3(-radius, 0, -radius))
		check(vertices[0] == Vector3.ZERO and Array(vertices.slice(1)).any(func(v): return v.distance_to(tip) < 0.5), "link brackets")
		var centre = f.traffic_rect().get_center()
		check(f._bf_spacing(Rect2(centre + Vector2(h*1.2,0), Vector2.ONE*0.1), 0), "rotated tip")
		check(not f._bf_spacing(Rect2(centre + Vector2.ONE*h*0.9, Vector2.ONE*0.1), 0), "old corner")
	bp._tool = -1

func compare_facility_samples(c):
	var b = c.build_mask
	for t in [Tool.BARRACKS, Tool.MEDIC_TENT]:
		c.build_mode = true
		c.tool = t
		b.tick(0.31)
		b._new_round(false)
		finish_mask(b)
		var expected = b._px.duplicate()
		# A detached batch must keep using its own tool after input switches.
		check(not b._walking and b._asked.has(2), "empty facility reference")
		c.build_mode = false
		c.tool = Tool.MINE
		b._new_round(false)
		var before = b.asked
		b._sampling.step_windows(b, Time.get_ticks_usec() + 1000000, true)
		check(not b._sampling.windows_pending() and b.asked > before and b._px == expected, "facility samples depend on player tool")
	c.build_mode = false
	b.tick(0.016)

func check_link_edits(b, near):
	# Real cells near a valid parent. Compare retained answers to a cold query.
	b._cursor = Vector2(near.x, near.z)
	b._move_region(b._sample_disc(b._disc()))
	var points := {}
	for box in b._cells:
		for y in range(box.position.y, box.end.y, 4):
			for x in range(box.position.x, box.end.x, 4):
				var i = y * b._n + x
				if not b._cand[i]:
					continue
				var p = b._origin + (Vector2(x, y) + Vector2.ONE * 0.5) * b.CELL_M
				points[i] = Vector3(p.x, 0, p.y)
				b._asked[i] = 2 if b._sampling.query(b, points[i]) else 1
	check(not points.is_empty(), "empty link sample")
	for point in [Vector3(320, 0, 180), near]:
		var id = g.arena.add_box(point, Vector3(5, 2, 5), null,
				{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
		for remove in [false, true]:
			if remove:
				g.arena.remove_box(id)
			b._key = b._key_now()
			b._new_round(false)
			var cleared = 0
			for i in points:
				var expected = 2 if b._sampling.query(b, points[i]) else 1
				if not b._asked[i]:
					cleared += 1
				elif b._asked[i] != expected:
					check(false, "stale link after obstacle edit")
					return
				b._asked[i] = expected
			check((cleared > 0) == (point == near), "wrong link invalidation window")

	# Publish a complete window before testing display during a local rescan.
	b._move_region(b._sample_disc(b._disc()))
	finish_mask(b)
	b._upload()
	if RenderingServer.frame_pre_draw.is_connected(b._publish_move):
		b._publish_move()
	var start = b._sample_disc(b._disc())
	check(not b._walking and b._pass.visible and b._published == Vector2(start.x, start.y)
			and b._img.get_data() == b._px, "Outpost initial window incomplete")

	# Use a known allowed cell near the centre, inside both windows.
	var centre = Vector2i((b._cursor - b._origin) / b.CELL_M)
	var sample := -1
	var closest := 15 * 15 + 1
	var search = b._cells[0].intersection(Rect2i(centre - Vector2i(15, 15), Vector2i(31, 31)))
	for y in range(search.position.y, search.end.y):
		for x in range(search.position.x, search.end.x):
			var k = y * b._n + x
			var distance = Vector2i(x, y).distance_squared_to(centre)
			if b._cand[k] and b._asked[k] == 2 and b._px[k] == 255 and distance < closest:
				sample = k
				closest = distance
	check(sample >= 0, "Outpost projection needs a visible allowed cell")
	if sample < 0:
		return
	var at = b._origin + (Vector2(sample % b._n, sample / b._n) + Vector2.ONE * 0.5) * b.CELL_M
	var edit = g.arena.add_box(Vector3(at.x, 0, at.y), Vector3(5, 2, 5), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
	b._key = b._key_now()
	b._new_round(false)
	check(b._walking and b._asked[sample] == 0, "Outpost edit did not invalidate the allowed cell")

	b._cursor += Vector2(12, 0)
	var view = b._disc()
	var target = b._sample_disc(view)
	b._follow(view)
	var scheduled = RenderingServer.frame_pre_draw.is_connected(b._publish_move)
	check(scheduled, "Outpost moving projection was not queued")
	if scheduled:
		b._publish_move()
	check(b._walking and b._pass.visible and b._published == Vector2(target.x, target.y),
			"Outpost window did not move during rescan")
	if b.command._bf_range_fade:
		check(b._mat.get_shader_parameter("bp_circle") == view, "Outpost circle did not follow")
	check(b._cand[sample] and b._img.get_data()[sample] == 255 and b._asked[sample] == 0,
			"Outpost projected pixel was lost or reused as an answer")

	finish_mask(b)
	b._upload()
	if RenderingServer.frame_pre_draw.is_connected(b._publish_move):
		b._publish_move()
	var c = b.command
	var snap = c.op_place().snap(Vector3(at.x, 0, at.y))
	check(c._area_error(snap) not in ["", "NOT ENOUGH SUPPLY"], "Outpost obstacle did not block the sample")
	check(b._asked[sample] == 1 and b._px[sample] == 0, "Outpost retained a blocked pixel")
	var box = b._cells[0]
	var matches := true
	for y in range(box.position.y, box.end.y, 12):
		for x in range(box.position.x, box.end.x, 12):
			var k = y * b._n + x
			if not b._cand[k]:
				continue
			var p = b._origin + (Vector2(x, y) + Vector2.ONE * 0.5) * b.CELL_M
			var expected = c._area_error(c.op_place().snap(Vector3(p.x, 0, p.y))) in ["", "NOT ENOUGH SUPPLY"]
			matches = matches and b._asked[k] == (2 if expected else 1) and b._px[k] == (255 if expected else 0)
	check(matches and not b._walking and b._pass.visible
			and b._published == Vector2(target.x, target.y) and b._img.get_data() == b._px,
			"Outpost settled window disagrees with independent placement")
	g.arena.remove_box(edit)
	b._key = b._key_now()
	b._new_round(false)

func outpost_range(c, f):
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.OUTPOST
	b.tick(0.31)
	var near = f.global_position + Vector3(0, 0, -60)
	check(b._ranges.reachable(near), "missing outpost parent")
	check_link_edits(b, near)
	c._op_base = f
	b.tick(0.016)
	check(b._ranges.selected == f.get_instance_id(), "manual parent selection")
	c._op_base = null
	b.tick(0.016)
	check(b._ranges.selected == 0, "automatic parent selection")
	for dz in range(-40, 41, 4):
		var at = near + Vector3(0, 0, dz)
		var expected = c._area_error(c.op_place().snap(at)) in ["", "NOT ENOUGH SUPPLY"]
		check(b._sampling.query(b, at) == expected, "outpost prefilter")
	c.build_mode = false
	b.tick(0.016)

func probe():
	bp = g.command.get("_bf_placement")
	if not is_instance_valid(bp): return "Missing Better Placement command layer"
	contracts()
	if failures.is_empty():
		combinations()
		paused_range(g.command)
		range_cache(g.command)
		previews(g.command)
		collision()
		facility_checks()
		factory()
		base_exits()
		resume_fob(g.command)
		obstacle_removal(g.command)
		snapshot_edits(g.command)
		planned_strokes(g.command)
	return ", ".join(failures)
