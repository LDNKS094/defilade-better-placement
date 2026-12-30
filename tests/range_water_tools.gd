func split_setup(api) -> bool:
	return api.where() == "battle"

var _wet_rows := []
const PIT_CLIP := false

func probe() -> String:
	var c = g.command
	if PIT_CLIP:
		return await _wet_pit_clip(c)
	var centre := Vector3(-489.4, 0, -153.4)
	g.look_at_ground(centre)
	c._test_ground = centre
	var failures := []
	for tool in [CommandLayer.Tool.TANKPIT, CommandLayer.Tool.TRENCH, CommandLayer.Tool.WIRE, CommandLayer.Tool.TANKTRAP, CommandLayer.Tool.HESCO, CommandLayer.Tool.MINE, CommandLayer.Tool.CWALL, CommandLayer.Tool.HMG]:
		if not c.tool_available(tool):
			print("PROBE P610 locked tool=",tool)
			continue
		c.tool = tool
		c.build_mode = true
		var row := await _wet_case(c, centre)
		if row != "":
			failures.append(row)
		if tool == CommandLayer.Tool.TANKPIT:
			var worker := await _wet_pit_worker(c, c.build_mask, centre)
			if worker != "":
				failures.append(worker)
	var shores := [Vector3(-381.4, 0, 182.6)]
	if CityCanal.here == null or CityCanal.here.runs.is_empty():
		failures.append("Missing native canal witness")
	else:
		var selected: Array = CityCanal.here.runs[0]
		for run: Array in CityCanal.here.runs:
			if float(run[2]) < float(selected[2]):
				selected = run
		var canal: Vector2 = (selected[0] + selected[1]) * 0.5
		print("PROBE P610 narrow canal mid=",canal," half_width=",selected[2])
		shores.append(Vector3(canal.x,0,canal.y))
	for shore: Vector3 in shores:
		g.look_at_ground(shore)
		c._test_ground = shore
		for tool in [CommandLayer.Tool.TANKPIT, CommandLayer.Tool.TRENCH, CommandLayer.Tool.WIRE,
				CommandLayer.Tool.TANKTRAP, CommandLayer.Tool.HESCO, CommandLayer.Tool.MINE,
				CommandLayer.Tool.CWALL, CommandLayer.Tool.HMG]:
			if not c.tool_available(tool):
				continue
			c.tool = tool
			c.build_mode = true
			var error := await _wet_case(c, shore)
			if not error.is_empty():
				failures.append("%s: %s" % [shore,error])
			if tool == CommandLayer.Tool.TANKPIT:
				error = await _wet_pit_worker(c, c.build_mask, shore)
				if not error.is_empty():
					failures.append("%s: %s" % [shore,error])
	var lifecycle := await _wet_pit_lifecycle(c)
	if lifecycle != "":
		failures.append(lifecycle)
	var out := FileAccess.open("user://p610-differences.json",FileAccess.WRITE)
	out.store_string(JSON.stringify(_wet_rows))
	out.close()
	return "; ".join(failures)

func _wet_native(c, b, p: Vector3) -> bool:
	if c.tool == CommandLayer.Tool.TANKPIT:
		return c._area_error(p, TankPit._yaw_for(g, p, c.team)) in ["", "NOT ENOUGH SUPPLY"]
	if c.tool == CommandLayer.Tool.HMG:
		var nest: Dictionary = c.trench.nest_lip(p, c.team)
		return (c._can_place(c.trench.cell_of(p)) and c._open_nest_ok(c.trench.cell_of(p))) if nest.is_empty() else nest.ok
	if c.tool in [CommandLayer.Tool.MINE, CommandLayer.Tool.CWALL]:
		return c._can_place(c.trench.cell_of(p))
	var handler = c.trench.line_handler(c._line_job()) if c.tool in [CommandLayer.Tool.WIRE, CommandLayer.Tool.TANKTRAP, CommandLayer.Tool.HESCO] else null
	match c.tool:
		CommandLayer.Tool.WIRE:
			return handler.check(PackedVector2Array([Vector2(p.x,p.z)]), c.team)[0] == 0
		CommandLayer.Tool.TANKTRAP:
			return handler._ground_ok(Vector2(p.x,p.z), PackedVector3Array(), 0, PackedByteArray())
		CommandLayer.Tool.HESCO:
			return handler._ground_ok(Vector2(p.x,p.z), 0.0, 0, {"spots": PackedVector3Array()})
	if not TrenchBrush.is_line(b._brush_kind):
		return c._stamp_ok(c._stamp_at(Vector2(p.x,p.z)))
	var r := TrenchBrush.width_of(b._brush_kind) * 0.5 + 0.15
	if CommandLayer.DEFEND_LINE.closed(g,p,c.team) or maxf(absf(p.x),absf(p.z)) > c.trench.half - TrenchBrush.EDGE:
		return false
	return not c.trench.blocked_at(p,r)

func _wet_visible_witness(b, witness: int) -> int:
	var cell := Vector2i(witness % b._n, witness / b._n)
	var grid := _wet_clip_grid(b)
	var texture: Texture2D
	if grid.z > 0:
		texture = b._mat.get_shader_parameter("bp_detail")
		cell = (cell - Vector2i(grid.x, grid.y)) * 2
	else:
		texture = b._mat.get_shader_parameter("mask")
	if texture == null or cell.x < 0 or cell.y < 0 or cell.x >= texture.get_width() or cell.y >= texture.get_height():
		return -1
	return int(texture.get_image().get_pixelv(cell).r > 0.0)

func _wet_case(c, centre: Vector3, previous_key := -1, require_shore := true, previous_window := Rect2i(), witness := -1, expected := false) -> String:
	var b = c.build_mask
	var tool: int = c.tool
	var begin := Time.get_ticks_usec()
	var begin_frame := Engine.get_process_frames()
	var first := -1
	var peak := 0
	var old_frames := 0
	var first_old_us := -1
	var last_old_us := -1
	for frame in 600:
		await RenderingServer.frame_post_draw
		var now := Time.get_ticks_usec()
		var visible: bool = b._tool == tool and b._pass.is_visible_in_tree() and b._fade > 0.0
		if b._tool == tool and b._idle_frame >= begin_frame:
			peak = maxi(peak, b._range_us)
		if visible and first < 0:
			first = now - begin
		# An offscreen change may advance the key without scheduling an upload.
		var moved: bool = not previous_window.has_area() or (not b._cells.is_empty() and b._cells[0] != previous_window)
		if visible and moved and b._key != previous_key and _range_uploaded(b):
			print("PROBE P610 phase tool=", tool, " frames=", frame+1, " centre=", centre,
					" first_us=", first, " elapsed_us=", now-begin, " peak_range_us=", peak)
			var witness_error := ""
			if witness >= 0:
				print("PROBE P610 PIT ", "removal" if expected else "addition",
						" old_frames=", old_frames, " first_old_us=", first_old_us, " last_old_us=", last_old_us)
				if _wet_visible_witness(b, witness) != int(expected):
					witness_error = "PIT witness disagreed in the first complete upload"
			if tool == CommandLayer.Tool.TANKPIT:
				for box: Rect2i in b._cells:
					for y in range(box.position.y, box.end.y):
						for x in range(box.position.x, box.end.x):
							var k: int = y * b._n + x
							if b._cand[k] and not b._asked[k]:
								return "PIT published with an unresolved base cell at %s" % Vector2i(x, y)
			var parity := _wet_compare(c, b, centre, require_shore)
			return parity if witness_error == "" else witness_error + " " + parity
		if visible and b._fade > 0.0 and witness >= 0 and _wet_visible_witness(b, witness) == int(not expected):
			old_frames += 1
			if first_old_us < 0:
				first_old_us = now - begin
			last_old_us = now - begin
		await get_tree().process_frame
	return "range did not settle for %d" % tool

func _wet_compare(c, b, centre: Vector3, require_shore: bool) -> String:
	var cell := Vector2i(((Vector2(centre.x,centre.z)-b._origin)/BuildMask.CELL_M).floor())
	var counts := [0,0,0,0,0,0,0,0]
	var nest_lip := [0,0]
	var examples := []
	var reasons := {}
	var grid := _wet_clip_grid(b)
	var base: Texture2D = b._mat.get_shader_parameter("mask")
	if base == null:
		return "Range base texture is missing after completion"
	var base_data := base.get_image().get_data()
	if base_data.size() != b._n * b._n:
		return "Range base texture does not match the base grid"
	var data := PackedByteArray()
	if b._detail != null:
		var texture: Texture2D = b._mat.get_shader_parameter("bp_detail")
		if texture == null or texture != b._detail._texture or Vector2i(grid.x, grid.y) != b._cells[0].position or int(grid.z) != texture.get_width():
			return "Range detail texture or grid is from a different window"
		data = texture.get_image().get_data()
		if data != b._detail._pixels:
			return "Range detail upload differs from its completed pixel buffer"
	for y in range(cell.y-12,cell.y+13):
		for x in range(cell.x-12,cell.x+13):
			var k: int = y*b._n+x
			if b._cand[k] == 0 or b._asked[k] == 0:
				continue
			var p: Vector2 = b._origin+(Vector2(x,y)+Vector2.ONE*0.5)*BuildMask.CELL_M
			var at := Vector3(p.x,0,p.y)
			var wet := OasisPool.by(at,0.5)
			counts[int(not wet)] += 1
			var native := _wet_native(c,b,at)
			var fast: bool = b._asked[k] == 2
			counts[6] += int(native)
			counts[7] += int(fast)
			if c.tool == CommandLayer.Tool.HMG:
				var lip: Dictionary = c.trench.nest_lip(at,c.team)
				if not lip.is_empty():
					nest_lip[int(lip.ok)] += 1
			var reason: String = c._area_error(at, TankPit._yaw_for(g, at, c.team)) if c.tool == CommandLayer.Tool.TANKPIT else ""
			if c.tool == CommandLayer.Tool.TANKPIT:
				reasons[reason] = reasons.get(reason,0)+1
			if (base_data[k] > 0) != fast or base_data[k] != b._px[k]:
				return "Range base upload differs from its completed cell at %s" % at
			if fast != native:
				counts[2+int(not fast)] += 1
				if examples.size()<4:
					_record_wet(c,b,at,"base",fast,native,reason)
					examples.append([p,wet,fast,native,reason])
			var ix := (x-int(grid.x))*2+1
			var iy := (y-int(grid.y))*2+1
			var width := int(grid.z)
			if ix >= 0 and iy >= 0 and ix < width and iy < width and iy*width+ix < data.size():
				counts[4] += 1
				var half_at := at + Vector3(1,0,1)
				var half_fast := data[iy*width+ix] > 0
				var half_native := _wet_native(c,b,half_at)
				if half_fast != half_native:
					counts[5] += 1
					var half_why: String = c._area_error(half_at,TankPit._yaw_for(g,half_at,c.team)) if c.tool == CommandLayer.Tool.TANKPIT else ""
					_record_half_witness(c,b,half_at,k,half_fast,half_native,half_why)
	print("PROBE P610 tool=",c.tool," brush=",b._brush_kind," wet,dry,green,red,half,half_diff,native_clear,fast_clear=",counts," nest_lip_rejected_accepted=",nest_lip," reasons=",reasons," examples=",examples)
	var covered: bool = counts[0] > 0 and counts[1] > 0 if require_shore else counts[0] + counts[1] > 0
	if c.tool == CommandLayer.Tool.TANKPIT and c._bf_range_fade:
		covered = covered and counts[4] == counts[0] + counts[1]
	elif PIT_CLIP:
		covered = covered and counts[4] == 0
	elif not require_shore:
		covered = covered and counts[4] > 0
	return "" if covered and counts[2]+counts[3]+counts[5]==0 else "tool %d water parity %s" % [c.tool,counts]

func _record_wet(c,b,at: Vector3,sample: String,fast: bool,native: bool,reason: String) -> void:
	var tr: TrenchNet = c.trench
	var radius := TrenchNet.CELL * 0.5
	var pos := at
	if c.tool == CommandLayer.Tool.TRENCH and TrenchBrush.is_line(b._brush_kind):
		radius = TrenchBrush.width_of(b._brush_kind)*0.5+0.15
	elif c.tool in [CommandLayer.Tool.MINE, CommandLayer.Tool.CWALL]:
		pos = tr.centre_of(tr.cell_of(at))
	var row := {"tool":c.tool,"sample":sample,"at":[at.x,at.z],"native":native,"fast":fast,"reason":reason,
		"banks":OasisPool.by(pos,radius+0.3),"hall":tr.hall_shut(pos,radius),"rock":Terraces.on and Terraces.rock_near(pos,radius)}
	if c.tool == CommandLayer.Tool.TANKPIT and reason == "CANNOT BE DUG HERE":
		row.failed_dig = _failed_dig_cells(c,at)
	_wet_rows.append(row)

func _wet_pit_worker(c, b, centre: Vector3) -> String:
	var worker = c._bf_placement._range_worker.new()
	var zones: Array[Vector3] = []
	worker.capture(b,zones)
	var mid := Vector2i(((Vector2(centre.x,centre.z)-b._origin)/BuildMask.CELL_M).floor())
	var atlas = c._bf_placement._atlas.new()
	var empty: Array[Rect2] = []
	atlas.reset(b,empty)
	atlas._codes = worker.get_script()
	var tile: Vector2i = mid / atlas.SIDE
	var box: Rect2i = atlas._bounds(tile)
	var worker_time := [0]
	var tiles := {tile: box}
	var task := WorkerThreadPool.add_task(func():
		var before := Time.get_ticks_usec()
		worker.run(tiles)
		worker_time[0] = Time.get_ticks_usec() - before
	)
	if task < 0:
		return "Pit worker did not start"
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if worker.can_query or not worker.refresh_pit_query() or not worker.can_query:
		return "PIT published tile did not make the snapshot readable before import"
	var data: PackedByteArray = worker.drain().get(tile,PackedByteArray())
	if data.size() != box.get_area():
		return "Pit worker tile was incomplete"
	var count := [0,0,0,0,0]
	for y in range(box.position.y,box.end.y):
		for x in range(box.position.x,box.end.x):
			var offset := (y-box.position.y)*box.size.x+x-box.position.x
			var p: Vector2 = b._origin+(Vector2(x,y)+Vector2.ONE*0.5)*BuildMask.CELL_M
			var at := Vector3(p.x,0,p.y)
			var expected := _wet_native(c,b,at)
			if _wet_pending(worker,data[offset]):
				count[0] += 1
			else:
				count[1] += int(data[offset] == worker.CLEAR and not expected)
				count[2] += int(data[offset] == worker.BLOCKED and expected)
				if (data[offset] == worker.CLEAR) != expected and count[1]+count[2] <= 4:
					_record_wet(c,b,at,"worker_base",data[offset] == worker.CLEAR,expected,c._area_error(at,TankPit._yaw_for(g,at,c.team)))
			if worker._scale == 2:
				var half: int = worker.edge_answer(Vector2i(x,y)*2+Vector2i.ONE,true)
				var point := Vector2i(x,y)*2+Vector2i.ONE
				var resolved: bool = atlas.edge_clear(b,point,half) if _wet_pending(worker,half) else half == worker.CLEAR
				var half_at := at+Vector3(1,0,1)
				var half_native := _wet_native(c,b,half_at)
				if resolved != half_native:
					count[3] += 1
					_record_wet(c,b,half_at,"worker_half_resolved",resolved,half_native,c._area_error(half_at,TankPit._yaw_for(g,half_at,c.team)))
			var yaw := deg_to_rad(45.0)
			var reason: String = c._bf_placement._pit.check_site(c,at,yaw,c._bf_placement._collision.solid_boxes)
			count[4] += int(reason == "NO ROOM" and OasisPool._by_banks(at,0.5))
	print("PROBE P610 worker review,green,red,half_diff,oblique_wet_no_room=",count)
	if count[0] == data.size():
		return "Pit worker returned only REVIEW"
	var walker = b.get_script().new()
	walker.game = g
	walker.command = c
	walker._ranges = b._ranges
	walker._background = true
	walker._tool = c.tool
	walker._team = c.team
	walker._sampling = c._bf_placement._sampling.new()
	walker._scheduler = {"houses":null}
	walker._alloc()
	atlas._ready[tile] = data
	atlas._pending[tile] = true
	var start := Time.get_ticks_usec()
	var imported: bool = atlas._import_tile(tile,walker._asked)
	var import_us := Time.get_ticks_usec()-start
	var review_count: int = atlas._remaining.get(tile, []).size()
	atlas._queue.append(tile)
	var peak := 0
	var total := 0
	var slices := 0
	var review_done := false
	for frame in maxi(1, review_count):
		var before: int = atlas._remaining.get(tile, []).size()
		start = Time.get_ticks_usec()
		var more: bool = atlas.step(walker)
		var used := Time.get_ticks_usec()-start
		peak = maxi(peak,used)
		total += used
		slices += 1
		var remaining: int = atlas._remaining.get(tile, []).size()
		if not more and remaining == 0:
			review_done = true
			break
		if remaining >= before or not more:
			walker.free()
			return "Pit worker review did not advance: tile=%s slice=%d remaining=%d→%d more=%s" % [tile, slices, before, remaining, more]
		await get_tree().process_frame
	var mismatches := 0
	for y in range(box.position.y,box.end.y):
		for x in range(box.position.x,box.end.x):
			var p: Vector2 = atlas._at(Vector2i(x,y))
			var at := Vector3(p.x,0,p.y)
			var native := _wet_native(c,b,at)
			var value: int = walker._asked[y*walker._n+x]
			if value != (2 if native else 1):
				mismatches += 1
				if mismatches <= 4:
					_record_wet(c,b,at,"worker_resolved",value == 2,native,"unresolved" if value == 0 else "")
	var shared := _wet_dig_sharing(c, b, walker, atlas, mid)
	walker.free()
	if shared != "":
		return shared
	print("PROBE P610 imported tile=",tile," reviews=",review_count," worker_wall_us=",worker_time[0]," import_us=",import_us," review_slices=",slices," review_total_us=",total," review_peak_us=",peak," final_differences=",mismatches)
	if not imported or not review_done or review_count != count[0] or mismatches != 0:
		return "Pit worker import/review parity failed"
	if count[1]+count[2]+count[3] != 0:
		return "Pit worker water parity %s" % [count]
	if worker._scale == 2:
		return _wet_pit_edge_lifetime(c, worker, tile, box, atlas.SIDE)
	return ""

func _wet_pit_edge_lifetime(c, worker, tile: Vector2i, box: Rect2i, stride: int) -> String:
	var detail = c._bf_placement._edge_warm.new()
	detail.begin(worker)
	for y in range(box.position.y * 2, box.end.y * 2):
		var point := Vector2i(box.end.x * 2, y)
		var code: int = worker.foreground_pit_code(point)
		if code == 0:
			continue
		detail._retain_pit_source()
		worker.cancel()
		detail.retire_source()
		if worker.refresh_pit_query() or detail.foreground_pit_code(tile, point, stride) != code:
			return "PIT retirement lost an unaffected fenced snapshot or reopened the cancelled worker"
		detail.invalidate(point / (2 * stride))
		if detail.foreground_pit_code(tile, point, stride) != 0:
			return "PIT edge reused a revoked neighbour"
		detail.reset()
		if detail._retained_pit != null:
			return "PIT full reset kept a detached snapshot"
		print("PROBE P610 PIT early read and retired neighbour PASS ", tile)
		return ""
	return "PIT worker fixture had no half-cell crossing the adjacent tile"

func _wet_pending(worker, code: int) -> bool:
	return code == worker.REVIEW or code == worker.DIG_ONLY

func _record_half_witness(c,b,at: Vector3,k: int,texture: bool,native: bool,why: String) -> void:
	var n: int = b._n
	var corners := [b._px[k],b._px[k+1],b._px[k+n],b._px[k+n+1]]
	var point := Vector2(at.x,at.z)
	var origin := Vector2i(k%n,k/n)
	var half := origin*2+Vector2i.ONE
	var computed: bool
	if c.tool == CommandLayer.Tool.TANKPIT:
		computed = b._visible_atlas.edge_clear(b,half)
	else:
		var pixels := PackedByteArray([0])
		var batch = c._bf_placement._range_batch.new()
		batch.sample_edges(b,PackedInt32Array([0]),pixels,point,1,Rect2i(0,0,1,1))
		computed = pixels[0] > 0
	var nearest: Variant = null
	for box: Rect2i in b._cells:
		var closest = _nearest_colour(b,point,box,texture)
		if closest != null and (nearest == null or closest < nearest):
			nearest = closest
	# The half sample lies between (0,0) and (1,1) relative to origin.
	var d3 = _nearest_colour(b,point,Rect2i(origin-Vector2i.ONE,Vector2i(3,3)).intersection(Rect2i(Vector2i.ZERO,Vector2i.ONE*n)),texture)
	var d4 = _nearest_colour(b,point,Rect2i(origin-Vector2i.ONE,Vector2i(4,4)).intersection(Rect2i(Vector2i.ZERO,Vector2i.ONE*n)),texture)
	var row := {"tool":c.tool,"sample":"half","at":[at.x,at.z],"native":native,"texture":texture,"computed":computed,
		"reason":why,"corners":corners,"same_colour":corners.count(corners[0]) == 4,
		"recent":b._detail != null and b._detail._recent.has(half),"nearest_other_m":nearest,"other_3x3_m":d3,"other_4x4_m":d4}
	if c.tool == CommandLayer.Tool.TANKPIT and why == "CANNOT BE DUG HERE":
		row.failed_dig = _failed_dig_cells(c,at)
	_wet_rows.append(row)

func _nearest_colour(b,point: Vector2,box: Rect2i,colour: bool):
	var nearest := INF
	for y in range(box.position.y,box.end.y):
		for x in range(box.position.x,box.end.x):
			var k: int = y*b._n+x
			if b._cand[k] == 0 or b._asked[k] == 0 or (b._asked[k] == 2) == colour:
				continue
			var at: Vector2 = b._origin+(Vector2(x,y)+Vector2.ONE*0.5)*BuildMask.CELL_M
			nearest = minf(nearest,point.distance_to(at))
	return nearest if is_finite(nearest) else null

func _failed_dig_cells(c,at: Vector3) -> Array:
	var tr: TrenchNet = c.trench
	var yaw := TankPit._yaw_for(g,at,c.team)
	var dims := TankPit.dims_for(c.team,g)
	var out := []
	for cell: Vector2i in TankPit._site_plan(tr,at,yaw,dims):
		if tr.can_place(cell):
			continue
		var w := tr.centre_of(cell)
		var half := TrenchNet.CELL*0.5
		var flags := {"bounds":not tr.in_bounds(cell),"dug":tr.cells.has(cell),"work":tr.works.has(cell),
			"map_edge":maxf(absf(w.x),absf(w.z))>tr.half-TrenchNet.CELL,
			"rock":Terraces.on and Terraces.rock_near(w,half),"water":OasisPool.by(w,half+TrenchNet.DRY),
			"hall":tr.hall_shut(w,half),"carve":tr._carve_near(w,half),"road":tr._on_way(w),
			"point":tr._on_point(w,half),"monument":StoneMonuments.stone_lies(g.arena,w,half+0.3),
			"box":tr._box_near(w,half+0.3)}
		out.append({"cell":[cell.x,cell.y],"at":[w.x,w.z],"gates":flags})
	return out

func _wet_pit_clip(c) -> String:
	if not c.tool_available(CommandLayer.Tool.TANKPIT):
		return "PIT clip tool unavailable"
	var near := Vector3(-459.4, 0, -153.4)
	c.tool = CommandLayer.Tool.TANKPIT
	c.build_mode = true
	c._test_ground = near
	g.look_at_ground(near)
	var error := await _wet_case(c, near)
	if error != "":
		return error
	var b = c.build_mask
	var witness := _wet_pit_open_cell(b, near)
	if witness < 0 or _wet_visible_witness(b, witness) != 1:
		return "PIT clip needs an already-published green witness"
	var at := _wet_clip_world(b, witness)
	var width: int = b._n
	var reference := -1
	for cell: Rect2i in b._cells:
		for y in range(cell.position.y, cell.end.y):
			for x in range(cell.position.x, cell.end.x):
				var k := y * width + x
				var point := _wet_clip_world(b, k)
				if b._asked[k] != 2 or not b._cand[k] or point.distance_to(at) < 18.0:
					continue
				if c._bf_range_fade and Vector2(point.x, point.z).distance_to(Vector2(near.x, near.z)) >= b.RADIUS_M - 4.0:
					continue
				if _wet_visible_witness(b, k) == 1 and _wet_native(c, b, point):
					reference = k
					break
			if reference >= 0:
				break
		if reference >= 0:
			break
	if reference < 0:
		return "PIT clip needs an unrelated visible green witness"

	# An add and removal in the same frame must not black out the other witness.
	var transient: int = g.arena.add_box(_wet_clip_world(b, reference), Vector3(6, 3, 6), null, {})
	if transient < 0:
		return "PIT transient box could not be added"
	g.arena.remove_box(transient)
	error = await _wet_clip_edit(c, near, witness, reference, false)
	if error != "":
		return error
	return await _wet_clip_edit(c, near, witness, reference, true)

func _wet_clip_world(b, k: int) -> Vector3:
	var p: Vector2 = b._origin + (Vector2(k % b._n, k / b._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	return Vector3(p.x, 0, p.y)

func _wet_clip_grid(b) -> Vector3:
	return b._mat.get_shader_parameter("bp_grid") if b.command._bf_range_fade else Vector3.ZERO

func _wet_clip_image(b) -> Image:
	var name := &"bp_detail" if _wet_clip_grid(b).z > 0 else &"mask"
	var texture: Texture2D = b._mat.get_shader_parameter(name)
	return texture.get_image() if texture != null else null

func _wet_clip_edit(c, near: Vector3, witness: int, reference: int, moving: bool) -> String:
	var b = c.build_mask
	var at := _wet_clip_world(b, witness)
	var old: Rect2i = b._cells[0]
	var grid := _wet_clip_grid(b)
	var before := _wet_clip_image(b)
	if before == null or _wet_visible_witness(b, witness) != 1 or _wet_visible_witness(b, reference) != 1:
		return "PIT clip witnesses are not both green before the edit"
	var centre := near
	if moving:
		centre += Vector3(105, 0, 0)
		c._test_ground = centre
		g.look_at_ground(centre)
		# Start the real move synchronously so the box arrives before B2 can publish.
		b._move_region(b._sample_disc(Vector3(centre.x, centre.z, b.RADIUS_M)))
		var cell := Vector2i(witness % b._n, witness / b._n)
		if b._cells[0] == old or b._cells[0].has_point(cell) or not b._walking or _wet_clip_grid(b) != grid:
			return "PIT move fixture needs the B1 upload and an unfinished B2 outside the witness"
	var key: int = b._key
	var id: int = g.arena.add_box(at, Vector3(6, 3, 6), null, {})
	if id < 0:
		return "PIT clip box could not be added"
	# Run the normal key refresh before pre-draw can replace the displayed image.
	b._key_t = 0.0
	var started := Time.get_ticks_usec()
	b.tick(0.0)
	var refresh_us := Time.get_ticks_usec() - started
	var clip_us: int = b.get_meta("test_pit_clip_us", -1)
	var early := _wet_clip_early(c, b, witness, reference, grid, before)
	var result := ""
	if early == "":
		if moving:
			result = await _wet_case(c, centre, key, false, old)
			if result == "":
				var settled: Rect2i = b._cells[0]
				await wait_frames(6)
				await RenderingServer.frame_post_draw
				if b._cells[0] != settled or not _range_uploaded(b):
					result = "PIT B2 upload did not stay complete"
				else:
					result = _wet_compare(c, b, centre, false)
		else:
			result = await _wet_obstacle_transition(c, near, at, key, witness, false)
	else:
		result = early
	print("PROBE P622 ", "move" if moving else "stationary", " key_refresh_us=", refresh_us,
			" clip_us=", clip_us, " mode=", "detail" if c._bf_range_fade else "base")
	key = b._key
	var abandoned: Rect2i = b._cells[0]
	g.arena.remove_box(id)
	if result != "":
		return result
	if moving:
		c._test_ground = near
		g.look_at_ground(near)
		result = await _wet_case(c, near, key, true, abandoned)
		if result != "":
			return "PIT clip return to B1: " + result
	return await _wet_obstacle_transition(c, near, at, -1 if moving else key, witness, true)

func _wet_clip_early(c, b, witness: int, reference: int, grid: Vector3, before: Image) -> String:
	if _range_uploaded(b) or _wet_clip_grid(b) != grid:
		return "PIT clip must edit the old GPU upload while the next upload is incomplete"
	if _wet_visible_witness(b, witness) != 0 or _wet_visible_witness(b, reference) != 1:
		return "PIT clip must remove the blocked green and preserve the unrelated green"
	if _wet_native(c, b, _wet_clip_world(b, witness)) or not _wet_native(c, b, _wet_clip_world(b, reference)):
		return "PIT clip witnesses disagree with native placement"
	var after := _wet_clip_image(b)
	if after == null or after.get_size() != before.get_size():
		return "PIT clip changed the dimensions of the displayed upload"
	var prior := before.get_data()
	var shown := after.get_data()
	var width := before.get_width()
	var step := BuildMask.CELL_M * (0.5 if grid.z > 0 else 1.0)
	var origin: Vector2 = b._origin + (Vector2(grid.x, grid.y) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	var cleared := 0
	for i in prior.size():
		if shown[i] == prior[i]:
			continue
		if prior[i] == 0 or shown[i] != 0:
			return "PIT clip changed a pixel without removing green"
		var point := origin + Vector2(i % width, i / width) * step
		if _wet_native(c, b, Vector3(point.x, 0, point.y)):
			return "PIT clip removed a legal green pixel at %s" % point
		cleared += 1
	print("PROBE P622 changed_pixels=", cleared, " grid=", grid, " unrelated_green=true")
	return "" if cleared > 0 else "PIT clip did not change the displayed upload"

func _wet_pit_lifecycle(c) -> String:
	var shore := Vector3(-489.4, 0, -153.4)
	var near := shore + Vector3(30, 0, 0)
	var b = c.build_mask
	c._test_ground = shore
	g.look_at_ground(shore)
	c.tool = CommandLayer.Tool.TANKPIT
	c.build_mode = true
	var error := await _wet_case(c, shore)
	if error != "":
		return error
	error = _wet_dig_order(c, b)
	if error != "":
		return error
	error = await _wet_pit_suspend(c, shore)
	if error != "":
		return error
	var old: Rect2i = b._cells[0]
	c._test_ground = near
	error = await _wet_case(c, near, -1, true, old)
	if error != "" or b._cells[0] == old:
		return "PIT warm move did not settle in a new window: " + error

	if not await _wet_pit_pending(c, b):
		return "PIT switch did not start with queued base work"
	var atlas = b._visible_atlas
	c.tool = CommandLayer.Tool.WIRE
	error = await _wet_case(c, near)
	if error != "" or atlas._pit_view_key != null or b._sampling.windows_pending() or not b._sampling._large._pit_groups.is_empty():
		return "PIT switch did not release queued work and foreground ownership: " + error
	if atlas.detail != null and atlas.detail._retained_pit != null:
		return "PIT switch kept a detached snapshot"
	error = await _wet_dig_invalidation(c, b, near, atlas)
	if error != "":
		return error
	c.tool = CommandLayer.Tool.TANKPIT
	error = await _wet_case(c, near)
	if error != "":
		return error

	# These controlled world changes use the real obstacle revision and range reset.
	if not await _wet_pit_pending(c, b):
		return "PIT offscreen change did not start with queued base work"
	var key: int = b._key
	var far: int = g.arena.add_box(near + Vector3(180, 0, 0), Vector3(6, 3, 6), null, {})
	if far < 0:
		return "PIT offscreen obstacle could not be added"
	error = await _wet_case(c, near, key)
	key = b._key
	g.arena.remove_box(far)
	if error != "":
		return "PIT offscreen change: " + error
	error = await _wet_case(c, near, key)
	if error != "":
		return "PIT offscreen removal: " + error

	var witness := _wet_pit_open_cell(b, near)
	if witness < 0:
		return "PIT in-view change has no legal base cell"
	var p: Vector2 = b._origin + (Vector2(witness % b._n, witness / b._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	if not b._pass.is_visible_in_tree() or b._fade <= 0.0 or not _range_uploaded(b) or _wet_visible_witness(b, witness) != 1:
		return "PIT in-view change requires an already-published green witness"
	key = b._key
	var inside: int = g.arena.add_box(Vector3(p.x, 0, p.y), Vector3(6, 3, 6), null, {})
	if inside < 0:
		return "PIT in-view obstacle could not be added"
	var at := Vector3(p.x, 0, p.y)
	error = await _wet_obstacle_transition(c, near, at, key, witness, false)
	key = b._key
	g.arena.remove_box(inside)
	var restored := await _wet_obstacle_transition(c, near, at, key, witness, true)
	if error != "" or restored != "":
		return "PIT in-view obstacle: %s %s" % [error, restored]

	old = b._cells[0]
	var edge: Vector2 = b._origin + Vector2(old.end.x, old.get_center().y) * BuildMask.CELL_M
	var across := Vector3(edge.x + BuildMask.CELL_M, 0, edge.y)
	c._test_ground = across
	g.look_at_ground(across)
	error = await _wet_case(c, across, -1, false, old)
	if error != "" or b._cells[0] == old:
		return "PIT cross-boundary move did not settle: " + error
	print("PROBE P610 PIT lifecycle PASS")
	return ""

func _wet_obstacle_transition(c, centre: Vector3, at: Vector3, previous_key: int, witness: int, expected: bool) -> String:
	var b = c.build_mask
	var native := _wet_native(c, b, at)
	var stage := "removal" if expected else "addition"
	print("PROBE P610 PIT ", stage, " witness=", at, " native_clear=", native, " reason=", c._area_error(at, TankPit._yaw_for(g, at, c.team)))
	if native != expected:
		return "PIT %s did not change the native witness" % stage
	var first := await _wet_case(c, centre, previous_key, true, Rect2i(), witness, expected)
	await wait_frames(6)
	await RenderingServer.frame_post_draw
	var stable := _wet_compare(c, b, centre, true)
	if first != "" or stable != "" or not _range_uploaded(b) or b._asked[witness] != (2 if expected else 1) or _wet_visible_witness(b, witness) != int(expected):
		return "PIT %s: first=%s stable=%s" % [stage, first, stable]
	print("PROBE P610 PIT ", stage, " stable six frames PASS")
	return ""

func _wet_pit_pending(c, b) -> bool:
	b._ranges.answers.erase(b._round_slot)
	b._new_round(true)
	for i in 180:
		await get_tree().process_frame
		if b._tool == c.tool and b._walking and not b._sampling._window_cells.is_empty():
			return true
	return false

func _wet_pit_open_cell(b, near: Vector3) -> int:
	var local := Vector2i(((Vector2(near.x, near.z) - b._origin) / BuildMask.CELL_M).floor())
	for y in range(local.y - 12, local.y + 13):
		for x in range(local.x - 12, local.x + 13):
			var k: int = y * b._n + x
			if b._cand[k] and b._asked[k] == 2:
				return k
	return -1

func _wet_pit_suspend(c, near: Vector3) -> String:
	var b = c.build_mask
	var bp = c._bf_placement
	var atlas = b._visible_atlas
	for i in 240:
		if atlas != null and atlas.detail != null and atlas.detail._source != null and atlas.detail._source.live_pit_snapshot():
			break
		await wait_frames(1)
	if atlas == null or atlas.detail == null:
		return "PIT drag fixture has no visible snapshot"
	atlas.detail._retain_pit_source()
	if atlas.detail._retained_pit == null:
		return "PIT drag fixture did not hold a readable snapshot"

	# Exercise the preview's drag gate without sending a placement command.
	bp._anchor = near
	bp._direction = Vector3.BACK
	if not c._bf_has_anchor():
		bp._end_drag()
		return "PIT drag fixture did not enter the same-tool anchor path"
	b.tick(0.0)
	var released: bool = not b._active and atlas._pit_view_key == null and atlas.detail._retained_pit == null
	bp._end_drag()
	if not released or c.tool != CommandLayer.Tool.TANKPIT or not c.build_mode:
		return "PIT drag did not release foreground ownership without switching tools"
	var error := await _wet_case(c, near)
	if error == "":
		print("PROBE P610 PIT same-tool drag release and resume PASS")
	return error

func _wet_dig_order(c, b) -> String:
	var forward := {Vector2i(1, 2): true, Vector2i(3, 4): true}
	var reverse := {Vector2i(3, 4): true, Vector2i(1, 2): true}
	var works: Dictionary = c.trench.works
	var original := works.duplicate()
	var cache = b._ranges.get_script().new()
	var stamps: Array[int] = []
	var keys: Array[int] = []
	# Restore the live work orders before yielding a frame.
	for ordered: Dictionary in [forward, reverse]:
		works.clear()
		works.merge(ordered)
		cache.capture(c, CommandLayer.Tool.TANKPIT)
		stamps.append(cache._dig_stamp)
		keys.append(cache.key(CommandLayer.Tool.TANKPIT))
	works.clear()
	works.merge(original)
	print("PROBE P610 PIT work order dict=", [hash(forward), hash(reverse)],
			" wrapped=", [hash([forward]), hash([reverse])], " dig=", stamps, " key=", keys)
	if stamps[0] != stamps[1] or keys[0] != keys[1]:
		return "PIT excavation signature changed when only work insertion order changed"
	return ""

func _wet_dig_sharing(c, b, walker, atlas, cell: Vector2i) -> String:
	var p: Vector2 = atlas._at(cell)
	var at := Vector3(p.x, 0, p.y)
	var side: int = atlas._team
	var yaw := TankPit._yaw_for(g, at, side)
	var plan = TankPit._site_plan(c.trench, at, yaw, TankPit.dims_for(side, g))
	if plan.is_empty():
		return "PIT shared-dig fixture needs a snapped trench cell"
	var first = plan[0]
	var accepted: bool = c.trench.can_place(first)
	var failed := 0
	for trench_cell in plan:
		failed += int(not c.trench.can_place(trench_cell))
	var cache: Dictionary = b._ranges.dig_cells
	cache.erase(first)
	if b._sampling.dig_clear(b, at, yaw) != (failed <= 1) or cache.get(first) != accepted:
		return "PIT foreground did not populate the shared excavation cell"
	cache.erase(first)
	# An atlas review can run using a mask for a different tool or side.
	walker._team = (side + 1) % 2
	var answer: bool = atlas.edge_clear(walker, cell * 2, atlas._codes.DIG_ONLY)
	walker._team = side
	if answer != (failed <= 1) or cache.get(first) != accepted:
		return "PIT background did not use the atlas side and shared excavation cell"
	var original := {}
	var forced := failed > 1
	for trench_cell in plan:
		if not original.has(trench_cell):
			original[trench_cell] = cache.get(trench_cell, null)
		cache[trench_cell] = forced
	var front_hit: bool = b._sampling.dig_clear(b, at, yaw)
	var back_hit: bool = atlas.edge_clear(walker, cell * 2, atlas._codes.DIG_ONLY)
	for trench_cell in original:
		if original[trench_cell] == null:
			cache.erase(trench_cell)
		else:
			cache[trench_cell] = original[trench_cell]
	if front_hit != forced or back_hit != forced:
		return "PIT foreground or atlas recomputed cells marked in the shared cache"
	print("PROBE P610 PIT shared foreground/background dig cache hit PASS ", cell)
	return ""

func _wet_dig_invalidation(c, b, near: Vector3, atlas) -> String:
	var cache = b._ranges
	var scheduler = b._scheduler
	var slot := Vector2i(CommandLayer.Tool.TANKPIT, c.team)
	var cell := Vector2i(((Vector2(near.x, near.z) - b._origin) / BuildMask.CELL_M).floor())
	var ready := false
	for i in 300:
		if atlas.detail != null and atlas._task < 0 and not atlas.detail.pending(atlas):
			atlas.detail.changed()
		var last: int = scheduler._edge_last
		scheduler._edge_last = CommandLayer.Tool.FOB
		ready = scheduler.edge_slot(c) == slot
		scheduler._edge_last = last
		if ready:
			break
		await wait_frames(1)
	if not ready:
		return "PIT off-tool fixture never had a ready edge slot"
	atlas.edge_clear(b, cell * 2, atlas._codes.DIG_ONLY)
	if cache.dig_cells.is_empty():
		return "PIT excavation cache was not populated before the off-tool edit"
	# The marker cannot be repopulated by another background tile.
	const MARKER := &"water_test_dig_revision"
	cache.dig_cells[MARKER] = true
	var stamp: int = cache._dig_stamp
	var id: int = g.arena.add_box(near + Vector3(180, 0, 0), Vector3(6, 3, 6), null, {})
	if id < 0:
		cache.dig_cells.erase(MARKER)
		return "PIT off-tool obstacle could not be added"
	cache.capture(c, c.tool)
	var last: int = scheduler._edge_last
	scheduler._edge_last = CommandLayer.Tool.FOB
	var blocked: bool = scheduler.edge_slot(c) != slot
	scheduler._edge_last = last
	var immediate: bool = cache._dig_stamp != stamp and not cache.dig_cells.has(MARKER) and atlas.dig_stamp == stamp
	var recovered := false
	for i in 480:
		await wait_frames(1)
		var current = scheduler._maps.get(slot)
		if current == null or current.dig_stamp != cache._dig_stamp:
			continue
		if current.detail != null and current._task < 0 and not current.detail.pending(current):
			current.detail.changed()
		last = scheduler._edge_last
		scheduler._edge_last = CommandLayer.Tool.FOB
		recovered = scheduler.edge_slot(c) == slot
		scheduler._edge_last = last
		if recovered:
			break
	var cleared: bool = cache._dig_stamp != stamp and not cache.dig_cells.has(MARKER)
	cache.dig_cells.erase(MARKER)
	g.arena.remove_box(id)
	if not immediate or not blocked:
		return "PIT off-tool capture failed to clear the cache or block the stale edge slot in the same frame"
	if not cleared or c.tool != CommandLayer.Tool.WIRE:
		return "PIT obstacle change did not invalidate excavation while WIRE stayed selected"
	if not recovered:
		return "PIT off-tool atlas did not resynchronize and reenter the edge slot"
	print("PROBE P610 PIT off-tool capture blocked stale edge slot and resynchronized PASS")
	return ""
