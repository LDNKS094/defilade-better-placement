func split_setup(api) -> bool:
	return api.where() == "battle"

var _wet_rows := []

func probe() -> String:
	var c = g.command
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

func _wet_case(c, centre: Vector3) -> String:
	var b = c.build_mask
	var tool: int = c.tool
	var begin := Time.get_ticks_usec()
	var peak := 0
	for frame in 600:
		await RenderingServer.frame_post_draw
		peak = maxi(peak,b._range_us)
		if b._tool == tool and not b._walking and b._pass.is_visible_in_tree() and (b._detail == null or not b._detail.waiting):
			print("PROBE P610 phase tool=",tool," frames=",frame+1," centre=",centre," elapsed_us=",Time.get_ticks_usec()-begin," peak_range_us=",peak)
			return _wet_compare(c,b,centre)
		await get_tree().process_frame
	return "range did not settle for %d" % tool

func _wet_compare(c, b, centre: Vector3) -> String:
	var cell := Vector2i(((Vector2(centre.x,centre.z)-b._origin)/BuildMask.CELL_M).floor())
	var counts := [0,0,0,0,0,0,0,0]
	var nest_lip := [0,0]
	var examples := []
	var reasons := {}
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
			if fast != native:
				counts[2+int(not fast)] += 1
				if examples.size()<4:
					_record_wet(c,b,at,"base",fast,native,reason)
					examples.append([p,wet,fast,native,reason])
			var grid: Vector3 = b._mat.get_shader_parameter("bp_grid")
			var data: PackedByteArray = b.get_meta("test_edge_pixels", PackedByteArray())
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
	return "" if counts[0]>0 and counts[1]>0 and counts[2]+counts[3]+counts[5]==0 else "tool %d water parity %s" % [c.tool,counts]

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
	for frame in 480:
		start = Time.get_ticks_usec()
		var more: bool = atlas.step(walker)
		var used := Time.get_ticks_usec()-start
		peak = maxi(peak,used)
		total += used
		slices += 1
		if not more:
			break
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
	walker.free()
	print("PROBE P610 imported tile=",tile," reviews=",review_count," worker_wall_us=",worker_time[0]," import_us=",import_us," review_slices=",slices," review_total_us=",total," review_peak_us=",peak," final_differences=",mismatches)
	if not imported or review_count != count[0] or mismatches != 0:
		return "Pit worker import/review parity failed"
	return "" if count[1]+count[2]+count[3] == 0 else "Pit worker water parity %s" % [count]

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
