# EA fixture. Freeze simulation and drive one native mask slice per rendered frame.
const Tool = CommandLayer.Tool
const STAMP := FrontWorks.Kind.PIT
const LINE := 0
const STEP_M := 24.0
const FOLLOW_GROUND := Vector3(1.458, 0.0, 534.85)
const FOLLOW_EDITS := false
const MOVE_FRAMES := 8
const DELTA := 1.0 / 60.0
const EPS := 0.01
# Exclusive range scopes on the main thread, including synchronous scheduler review.
const COSTS := [
	&"range_tick", &"range_idle", &"range_upload", &"range_cache", &"range_samples",
	&"invalidation", &"snapshot", &"line_ground", &"line_edge", &"footprints",
	&"edge", &"edge_upload", &"background_review"
]
func follow_path(b) -> String:
	if not b._active:
		return "-"
	if not b._cursor.is_finite():
		return "native-region"
	var path := "cursor-walk"
	if b._visible_atlas != null:
		path = "atlas+large"
	elif b._quick:
		path = "large-batch" if b._tool in b._ranges.LARGE else "batch"
	if b._tool == Tool.HMG and MgNest.lip_on and b.command.trench.runs != null:
		path += "+lip"
	if b._projects_cursor():
		path += "+projection"
	return path + ("+edge" if b._detail != null else "")
func follow_box(at: Vector2, width: float) -> int:
	return g.arena.add_box(Vector3(at.x, 0, at.y), Vector3(width, 2, width), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
func follow_has_radar(c) -> bool:
	for unit in c.game.vehicles:
		if unit is Vehicle and unit.team == c.team and not unit.dead and unit.radar != null:
			return true
	return false
func follow_nest_site(b, at: Vector3) -> Dictionary:
	var tr: TrenchNet = b.command.trench
	if MgNest.lip_on and tr.runs != null:
		return tr.nest_lip(at, b._team, Vector3.ZERO, b._nest.NO_BAY)
	return {}
func follow_native_clear(b, at: Vector3) -> bool:
	var c = b.command
	if b._tool == Tool.HMG:
		var site := follow_nest_site(b, at)
		return c.trench.can_place_nest(c.trench.cell_of(at)) if site.is_empty() else site.ok
	return c._area_error(at) in ["", "NOT ENOUGH SUPPLY"]
func follow_add_near(b, at: Vector3) -> Variant:
	match b._tool:
		Tool.BUNKER_FORT:
			var fac := Facility.new()
			g.supply.add_child(fac)
			fac.game = g
			fac.net = g.supply
			fac.kind = Facility.Kind.BARRACKS
			fac.built = true
			fac.hp = 100
			fac.team = b._team
			fac.global_position = at
			g.supply.facilities.append(fac)
			return fac
		Tool.HMG:
			var site := follow_nest_site(b, at)
			var cell: Vector2i = b.command.trench.cell_of(at) if site.is_empty() else site.cell
			if b.command.trench.nests.has(cell):
				return null
			b.command.trench.nests[cell] = self
			return cell
	return follow_box(Vector2(at.x, at.z), 6.0)
func follow_remove_near(tool: int, obstacle: Variant) -> void:
	match tool:
		Tool.BUNKER_FORT:
			g.supply.facilities.erase(obstacle)
			obstacle.free()
		Tool.HMG:
			g.trench.nests.erase(obstacle)
		_:
			g.arena.remove_box(obstacle)
func follow_witness(b, target: Vector2) -> int:
	var best := -1
	var distance := 32.0 * 32.0
	var box: Rect2i = b._cells[0]
	for y in range(box.position.y, box.end.y):
		for x in range(box.position.x, box.end.x):
			var k: int = y * b._n + x
			if b._cand[k] == 0 or b._asked[k] != 2 or b._px[k] != 255:
				continue
			var at: Vector2 = b._sampling._point(b, k)
			var d := at.distance_squared_to(target)
			if d < distance:
				if b._tool in [Tool.BUNKER_FORT, Tool.HMG] and not follow_native_clear(b, Vector3(at.x, 0, at.y)):
					continue
				best = k
				distance = d
	return best
func follow_full_scan(b, witness: int) -> Vector4i:
	# Use the same placement rules on a detached mask with no saved answers.
	var ref = b.get_script().new()
	var c = b.command
	var bp = c._bf_placement
	ref.game = b.game
	ref.command = c
	ref._tool = b._tool
	ref._team = b._team
	ref._brush_kind = b._brush_kind
	ref._origin = b._origin
	ref._n = b._n
	ref._cand = b._cand
	ref._asked.resize(b._asked.size())
	ref._px.resize(b._px.size())
	ref._ranges = bp._range_cache.new()
	ref._sampling = bp._sampling.new()
	var box: Rect2i = b._cells[0]
	if b._quick:
		ref._ranges.capture(c, b._tool)
		ref._key = ref._ranges.key(b._tool)
		if b._tool == Tool.HMG and MgNest.lip_on and c.trench.runs != null:
			ref._nest = bp._nest_range.new()
			ref._nest.refresh(c, ref._ranges, ref._key)
		ref._sampling.prepare(ref, box)
	var stamp: bool = b._tool == Tool.TRENCH and not TrenchBrush.is_line(b._brush_kind)
	var differences := 0
	var samples := 0
	var stamp_differences := 0
	for y in range(box.position.y, box.end.y):
		for x in range(box.position.x, box.end.x):
			var k: int = y * b._n + x
			if b._cand[k] == 0:
				continue
			if not b._quick:
				ref._sampling.resolve(ref, k)
			if ref._asked[k] in [1, 2]:
				samples += 1
			if ref._asked[k] == 0 or b._asked[k] != ref._asked[k] or b._px[k] != ref._px[k]:
				differences += 1
			if stamp:
				var p: Vector2 = b._origin + (Vector2(x, y) + Vector2.ONE * 0.5) * BuildMask.CELL_M
				var clear: bool = c._stamp_ok(c._stamp_at(p))
				if (witness < 0 and clear) or b._asked[k] != (2 if clear else 1) or b._px[k] != (255 if clear else 0):
					stamp_differences += 1
	var result := Vector4i(differences, samples, ref._asked[witness] if witness >= 0 else 0, stamp_differences)
	ref.free()
	return result
func follow_curved_stamp(c, b) -> bool:
	var box: Rect2i = b._cells[0]
	var witnesses := Vector3i.ZERO
	var differences := Vector3i.ZERO
	for y in range(box.position.y, box.end.y):
		for x in range(box.position.x, box.end.x):
			var k: int = y * b._n + x
			if b._cand[k] == 0:
				continue
			var point: Vector2 = b._sampling._point(b, k)
			var dist: float = c.trench.runs.sdf(point.x, point.y)
			var band := 0 if dist < FrontWorks.PIT_R - 0.4 else (1 if dist < FrontWorks.PIT_R + TrenchBrush.EARTH else 2)
			var clear: bool = c._stamp_ok(c._stamp_at(point))
			if clear == (band != 1):
				witnesses[band] += 1
			if b._asked[k] != (2 if clear else 1) or b._px[k] != (255 if clear else 0):
				differences[band] += 1
	var ok: bool = b._brush_kind == STAMP and c.brush_active() and witnesses.x > 0 and witnesses.y > 0 and witnesses.z > 0 and differences == Vector3i.ZERO
	print("PROBE curved PIT inside/rim/outside witnesses=", witnesses, " native_diff=", differences, "" if ok else " FAIL")
	return ok

func follow_edge_scan(c, b, detail, native: bool = false) -> Vector2i:
	var box: Rect2i = b._cells[0]
	var width := maxi(box.size.x, box.size.y) * 2
	if detail == null or detail._origin != box.position or detail._width != width or detail._pixels.size() != width * width:
		return Vector2i(-1, 0)
	var n: int = b._n
	var pixels: PackedByteArray = detail._pixels
	var offsets := [Vector2i(1, 0), Vector2i(0, 1), Vector2i.ONE, Vector2i(2, 1), Vector2i(1, 2)]
	var result := Vector2i.ZERO
	for y in range(box.position.y, box.end.y - 1):
		for x in range(box.position.x, box.end.x - 1):
			var k := y * n + x
			if not (b._cand[k] and b._cand[k + 1] and b._cand[k + n] and b._cand[k + n + 1]):
				continue
			var a: int = b._px[k]
			if a == b._px[k + 1] and a == b._px[k + n] and a == b._px[k + n + 1]:
				continue
			var base := Vector2i(x, y) * 2
			for offset: Vector2i in offsets:
				var local := base + offset - box.position * 2
				var p: Vector2 = b._origin + (Vector2(base + offset) * 0.5 + Vector2.ONE * 0.5) * BuildMask.CELL_M
				var cell: Vector2i = c.trench.cell_of(Vector3(p.x, 0, p.y))
				var clear: bool = c._can_place(cell) if native else c._bf_grid_clear(cell)
				result.y += 1
				if pixels[local.y * width + local.x] != (255 if clear else 0):
					result.x += 1
	return result
func follow_edge_cache(c, b) -> Vector4i:
	if b._detail == null:
		return Vector4i(-1, 0, -1, 0)
	var ref = b.get_script().new()
	var bp = c._bf_placement
	ref.game = b.game
	ref.command = c
	ref._tool = b._tool
	ref._key = b._key
	ref._origin = b._origin
	ref._n = b._n
	ref._cells = b._cells
	ref._cand = b._cand
	ref._px = b._px
	ref._mat = b._mat.duplicate()
	ref._sampling = bp._sampling.new()
	ref._sampling._batch = bp._range_batch.new()
	var detail = b._detail.get_script().new()
	detail.publish(ref, null)
	var first := follow_edge_scan(c, b, detail, true)
	# A repeat of the same window must use cached midpoints without touching the batch.
	ref._sampling._batch = bp._range_batch.new()
	detail.publish(ref, null)
	var cached := follow_edge_scan(c, b, detail, true)
	if not ref._sampling._batch._surface.is_empty():
		cached.x = -1
	ref.free()
	return Vector4i(first.x, first.y, cached.x, cached.y)

func follow_pit_anomaly(c, b, tool: int, phase: int, i: int, target: Vector2, visible: bool, overflow: bool) -> Dictionary:
	var candidates := 0
	var resolved := 0
	if not b._cells.is_empty():
		var box: Rect2i = b._cells[0]
		for y in range(box.position.y, box.end.y):
			for k in range(y * b._n + box.position.x, y * b._n + box.end.x):
				if b._cand[k] != 0:
					candidates += 1
					resolved += int(b._asked[k] != 0)
	var hidden_parents: Array[String] = []
	var parent: Node = b._pass.get_parent()
	while parent != null:
		if (parent is CanvasItem or parent is Node3D or parent is CanvasLayer) and not parent.get("visible"):
			hidden_parents.append(str(parent.get_path()))
		parent = parent.get_parent()
	var aligned := {"active": bool(b._active), "tool": b._tool, "expected_tool": tool,
		"team": b._team, "expected_team": c.team, "finite_target": target.is_finite(),
		"cursor_error": b._cursor.distance_to(target)}
	return {"phase": phase, "i": i, "frame": Engine.get_process_frames(),
		"aligned_parts": aligned, "pass_in_tree_visible": b._pass.is_visible_in_tree(),
		"hidden_parents": hidden_parents, "cursor_disc": str(b._disc()),
		"sample_disc": str(b._discs[0]) if not b._discs.is_empty() else "",
		"ground": str(c._test_ground), "target": str(target), "cursor": str(b._cursor),
		"circle": str(b._mat.get_shader_parameter("bp_circle")), "published": str(b._published),
		"visible": visible, "overflow": overflow, "pass_visible": b._pass.visible, "fade": b._fade,
		"walking": b._walking, "project_move": b._project_move, "dirty": b._dirty,
		"queued": RenderingServer.frame_pre_draw.is_connected(b._publish_move),
		"asked_nonzero": resolved, "candidates": candidates}

func follow_case(c, b, monitor, tool: int, brush: int, empty_stamp: bool = false, curved_stamp: bool = false) -> bool:
	await wait_frames(1)
	c.build_mode = false
	b.tick(0.0)
	c.tool = tool
	if tool == Tool.TRENCH:
		c._brush_kind = brush
	c._test_ground = FOLLOW_GROUND
	c.build_mode = true
	var edits := FOLLOW_EDITS
	if edits and tool == Tool.TRENCH and brush in [FrontWorks.Kind.DUGOUT, FrontWorks.Kind.POST]:
		if brush == FrontWorks.Kind.POST and not c.brush_active():
			print("PROBE follow POST SKIP brush_active=false")
			return true
		if TrenchBrush.is_line(brush):
			print("PROBE follow FAIL expected nonlinear stamp kind=", brush)
			return false
	var check_edges: bool = edits and c._bf_range_fade and tool in [Tool.MINE, Tool.CWALL]
	var first := 0
	var cold_us := 0
	var stop := 0
	var moved := 0
	var hidden := 0
	var stop_hidden := 0
	var pit_anomalies: Array[Dictionary] = []
	var overflow := 0
	var error := -1.0
	var peak_us := -1
	var peak_step := ""
	var peak_step_us := 0
	var move_costs := PackedInt64Array()
	var edit_costs := PackedInt64Array([-1, -1, -1, -1])
	var settling_us := Vector2i(0, -1)
	var stopped_us := Vector2i(0, -1)
	var offset := 0.0
	var direction := 1.0
	var start := Vector2.INF
	var previous := Vector2.INF
	var motion_frames := 0
	var max_travel := 0.0
	var settle := 0
	var cold_ready := false
	var witness := -1
	var near: Variant = null
	var witness_at := Vector3.INF
	var far_id := -1
	var distant := Vector2.ZERO
	var far_stage := 0
	var before_edit := 0
	var observed := false
	var scans: Array[Vector4i] = []
	var edge_scans: Array[Vector2i] = []
	var edge_cache_scans: Array[Vector4i] = []
	var native_answers := PackedInt32Array()
	var answers := PackedInt32Array()
	var poll_frames := ceili(BuildMask.KEY_EVERY / DELTA) + 2 if edits else 0
	var limits := [72, MOVE_FRAMES, 36]
	if edits:
		limits = [72, 3 * poll_frames + 2 * MOVE_FRAMES, 36, poll_frames + MOVE_FRAMES, 36]
	for phase in limits.size():
		var moving := phase == 1 or phase == 3
		var limit: int = limits[phase]
		for i in limit:
			await wait_frames(1)
			if moving:
				motion_frames += 1
				if edits:
					# Repeat the same route so each edit can span a natural key poll.
					var step: int = (i + 1) % MOVE_FRAMES
					offset = direction * STEP_M * mini(step, MOVE_FRAMES - step)
				else:
					offset += direction * STEP_M
			c._test_ground = FOLLOW_GROUND + Vector3.RIGHT * offset
			var at: Vector3 = c._area_at() if c.area_tool() else c._ground_under_mouse()
			var target := Vector2(at.x, at.z)
			if edits and phase == 1:
				if far_stage == 0:
					far_id = follow_box(distant, 3.0)
					before_edit = b._key
					far_stage = 1
				elif far_stage == 2:
					g.arena.remove_box(far_id)
					far_id = -1
					before_edit = b._key
					far_stage = 3
				elif far_stage == 4 and near == null and i % MOVE_FRAMES == 0:
					near = follow_add_near(b, witness_at)
					if near == null:
						print("PROBE edits HMG FAIL witness already occupied")
						break
					before_edit = b._key
					observed = false
			elif edits and phase == 3 and i == 0:
				follow_remove_near(tool, near)
				near = null
				before_edit = b._key
				observed = false
			# Subtract work before this tick, including any detached scan.
			var tick_costs: Dictionary = monitor._costs
			var baseline := tick_costs.duplicate()
			b.tick(DELTA)
			b.idle_step(true)
			# The publication callback is connected before this pre_draw wait.
			# A previous post_draw may already have rotated the bucket.
			await RenderingServer.frame_pre_draw
			var draw_costs: Dictionary = monitor._costs
			var rotated := not is_same(tick_costs, draw_costs)
			var us := 0
			var hottest_step := ""
			var hottest_us := 0
			for key in COSTS:
				var cost := int(tick_costs.get(key, 0)) - int(baseline.get(key, 0))
				if rotated:
					cost += int(draw_costs.get(key, 0))
				us += cost
				if cost > hottest_us:
					hottest_step = String(key)
					hottest_us = cost
			await RenderingServer.frame_post_draw
			if us > peak_us:
				peak_us = us
				peak_step = hottest_step
				peak_step_us = hottest_us
			if phase == 0 and first == 0:
				cold_us += us
			var aligned: bool = b._active and b._tool == tool and b._team == c.team and target.is_finite() and b._cursor.distance_to(target) <= EPS
			var visible: bool = aligned and b._published.is_finite() and b._pass.is_visible_in_tree() and b._fade > 0.0
			var centre: Vector2 = b._published
			if visible and c._bf_range_fade:
				var circle: Vector3 = b._mat.get_shader_parameter("bp_circle")
				visible = circle.z == b.RADIUS_M
				centre = Vector2(circle.x, circle.y)
			var deviation := centre.distance_to(target) if visible else INF
			var pending: bool = b._walking or (b._detail != null and b._detail.waiting)
			pending = pending or RenderingServer.frame_pre_draw.is_connected(b._publish_move)
			pending = pending or (edits and b._dirty)
			if phase == 0 and visible and first == 0:
				first = i + 1
			if phase == 0 and visible and (not edits or (deviation <= EPS and not pending)):
				if curved_stamp:
					return follow_curved_stamp(c, b)
				if empty_stamp:
					var scan := follow_full_scan(b, -1)
					var matches: bool = scan.x == 0 and scan.y > 0 and scan.w == 0 and b._brush_kind == brush and c.brush_active()
					print("PROBE edits empty ", FrontWorks.Kind.find_key(brush), " cold(diff,samples,unused,stamp_diff)=", scan, "" if matches else " FAIL")
					return matches
				cold_ready = true
				start = target
				previous = target
				direction = -1.0 if start.x > 0.0 else 1.0
				if edits:
					witness = follow_witness(b, start)
					if witness >= 0:
						var point: Vector2 = b._sampling._point(b, witness)
						witness_at = Vector3(point.x, 0, point.y)
					elif tool == Tool.RADAR:
						if follow_has_radar(c):
							print("PROBE edits RADAR FAIL allied truck present, no open witness; native cursor reason=", c._area_error(at))
						else:
							print("PROBE edits RADAR SKIP no open witness and no live allied radar truck; native cursor reason=", c._area_error(at))
							edits = false
							limits[1] = MOVE_FRAMES
					var far := float(g.arena.half) - 12.0
					distant = Vector2(far * direction, -far if start.y > 0.0 else far)
				break
			var out_of_buffer: bool = visible and c._bf_range_fade and b._published.distance_to(target) > b.BUFFER_M
			if phase > 0 and tool == Tool.TANKPIT and (not visible or out_of_buffer):
				pit_anomalies.append(follow_pit_anomaly(c, b, tool, phase, i, target, visible, out_of_buffer))
			if phase > 0 and visible:
				error = maxf(error, deviation)
				if out_of_buffer:
					overflow += 1
			if moving:
				var edit_index := -1
				if aligned and target.distance_to(previous) > 0.05:
					moved += 1
				previous = target
				if not visible:
					hidden += 1
				if target.is_finite():
					max_travel = maxf(max_travel, start.distance_to(target))
				if edits:
					if target.distance_to(distant) <= b.RADIUS_M + b.BUFFER_M + 40.0:
						break
					if b._key != before_edit:
						if phase == 1 and far_stage in [1, 3]:
							edit_index = 0 if far_stage == 1 else 1
							far_stage += 1
						elif not observed and (phase == 3 or near != null):
							edit_index = 2 if phase == 1 else 3
							observed = true
				if edit_index >= 0:
					edit_costs[edit_index] = us
				else:
					move_costs.append(us)
				if edits and observed and offset == 0.0:
					break
			elif phase > 0:
				settling_us.x += us
				if not visible:
					stop_hidden += 1
				if deviation <= EPS and target.distance_to(previous) <= EPS and not pending and (not edits or observed):
					settle = i + 1
					settling_us.y = us
					if edits:
						answers.append(b._asked[witness] if b._cand[witness] != 0 else 0)
						scans.append(follow_full_scan(b, witness))
						if check_edges:
							edge_scans.append(follow_edge_scan(c, b, b._detail))
							edge_cache_scans.append(follow_edge_cache(c, b))
						if tool in [Tool.BUNKER_FORT, Tool.HMG]:
							native_answers.append(2 if follow_native_clear(b, witness_at) else 1)
					break
				previous = target
		if phase == 0 and (not cold_ready or (edits and witness < 0)):
			break
		if edits and moving and (not observed or offset != 0.0):
			break
		if phase == 2:
			stop = settle
			stopped_us = settling_us
			settle = 0
			settling_us = Vector2i(0, -1)
			if stop == 0 or not edits:
				break
	if far_id >= 0:
		g.arena.remove_box(far_id)
	if near != null:
		follow_remove_near(tool, near)
	var label: String = Tool.find_key(tool)
	if tool == Tool.TRENCH:
		label = "STAMP" if brush == STAMP else ("TRENCH_LINE" if brush == LINE else FrontWorks.Kind.find_key(brush))
	var ok: bool = first > 0 and moved == motion_frames and motion_frames >= MOVE_FRAMES
	ok = ok and max_travel > b.BUFFER_M * 2.0 and stop > 0 and hidden == 0 and stop_hidden == 0
	if edits:
		ok = ok and far_stage == 4 and settle > 0 and answers == PackedInt32Array([1, 2])
		ok = ok and scans.size() == 2
		for i in scans.size():
			var scan: Vector4i = scans[i]
			ok = ok and scan.x == 0 and scan.y > 0 and scan.z == i + 1 and scan.w == 0
		if check_edges:
			var edge_ok := edge_scans.size() == 2
			if edge_ok:
				edge_ok = edge_scans[0].x == 0 and edge_scans[1].x == 0 and edge_scans[0].y + edge_scans[1].y > 0
			for i in edge_cache_scans.size():
				var edge: Vector4i = edge_cache_scans[i]
				edge_ok = edge_ok and edge.x == 0 and edge.z == 0 and edge.y == edge.w and edge.y == edge_scans[i].y
			ok = ok and edge_ok
			print("PROBE edits ", label, " edge(diff,samples)=", edge_scans,
					" first/cache(native_diff,samples)=", edge_cache_scans, "" if edge_ok else " FAIL")
		if tool in [Tool.BUNKER_FORT, Tool.HMG]:
			ok = ok and b._quick and native_answers == PackedInt32Array([1, 2])
		print(("PROBE edits %s far=%d/4 witness=%d live=%s native=%s cold(diff,samples,witness,stamp_diff)=%s"
				+ " edit_us(far_add/far_del/near_add/near_del)=%d/%d/%d/%d stop_after_del=%df/%d/%d") %
				[label, far_stage, witness, str(answers), str(native_answers), str(scans),
				edit_costs[0], edit_costs[1], edit_costs[2], edit_costs[3], settle, settling_us.x, settling_us.y])
	if c._bf_range_fade:
		ok = ok and error >= 0.0 and error <= EPS and overflow == 0
	if tool == Tool.TRENCH:
		ok = ok and b._brush_kind == brush and c.brush_active()
	if edits and not ok:
		print("PROBE follow input ", label, " ground=", c._test_ground,
				" start=", start, " cursor=", b._cursor, " published=", b._published, " offset=", offset,
				" walking=", b._walking, " dirty=", b._dirty, " edge_wait=", b._detail != null and b._detail.waiting)
	for anomaly in pit_anomalies:
		print("PROBE follow PIT anomaly ", JSON.stringify(anomaly))
	move_costs.sort()
	var p95 := -1
	var move_peak := -1
	if not move_costs.is_empty():
		p95 = move_costs[ceili(move_costs.size() * 0.95) - 1]
		move_peak = move_costs[-1]
	print(("PROBE follow %s %s first=%df/%d move=%d@%.1fm err=%.2fm hide=%d overflow=%d"
			+ " stop=%df/%d/%d hide=%d move_us(p95/peak)=%d/%d peak_us=%d step=%s/%d%s") %
			[label, follow_path(b), first, cold_us if first > 0 else -1, moved, max_travel, error, hidden, overflow,
			stop, stopped_us.x, stopped_us.y, stop_hidden, p95, move_peak, peak_us, peak_step, peak_step_us, "" if ok else " FAIL"])
	return ok

func _follow_ready() -> String:
	var tree := get_tree()
	var viewport := get_viewport()
	var deadline := Time.get_ticks_msec() + 150000
	var state := {}
	while Time.get_ticks_msec() < deadline:
		var command := g.command as CommandLayer
		var scene: bool = not g._menu_backdrop and not g.match_over and is_instance_valid(command) and is_instance_valid(g.camera) and g.camera.is_current()
		var loading := g.get_node_or_null("Loading") as CanvasLayer
		var outgoing := g.get_node_or_null("LoadingGoing") as CanvasLayer
		var clear := not (loading != null and loading.visible) and not (outgoing != null and outgoing.visible)
		var unlocked: bool = not g._noinput and not tree.paused
		var visible := is_instance_valid(command) and command.is_visible_in_tree()
		state = {"scene": scene, "loading_clear": clear, "input_unlocked": unlocked, "command_visible": visible}
		if scene and clear and unlocked and visible:
			var at := viewport.get_visible_rect().get_center()
			command.stage_pointer = at
			var event := InputEventMouseMotion.new()
			event.position = at
			event.global_position = at
			viewport.push_input(event, true)
			if viewport.gui_get_hovered_control() == null:
				print("PROBE follow ready frame=", Engine.get_process_frames(), " ", state)
				return ""
			state["viewport_unblocked"] = false
		await tree.process_frame
	return "Follow fixture did not become playable: " + str(state)

func probe():
	var problem := await _follow_ready()
	if not problem.is_empty():
		return problem
	if TrenchBrush.is_line(STAMP) or not TrenchBrush.is_line(LINE) or TrenchBrush.width_of(LINE) <= 0.0:
		return "Unexpected native stamp/line classification"
	var c = g.command
	var b = c.build_mask
	if not b.has_method("_bf_locate"):
		return "Range extension missing"
	var bp = c._bf_placement
	bp._api.set_setting("diagnostics", true)
	var monitor = bp._diagnostics
	if monitor == null:
		return "Range timings unavailable"
	var tree := get_tree()
	var paused := tree.paused
	var original: int = c._brush_kind
	tree.paused = true
	print("PROBE follow fade=", c._bf_range_fade, " edits=", FOLLOW_EDITS, " step_m=", STEP_M, " stamp/line=3/0 first=frames/us stop=frames/total_us/settled_us missing=-1")
	var failed := PackedStringArray()
	var tools := [Tool.HMG, Tool.TOWER, Tool.RADAR, Tool.TANKPIT, Tool.BUNKER_FORT,
			Tool.MINE, Tool.CWALL, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO]
	if FOLLOW_EDITS:
		tools = [Tool.TANKPIT, Tool.BUNKER_FORT, Tool.MINE, Tool.CWALL, Tool.HMG, Tool.RADAR, Tool.WIRE]
	for tool in tools:
		if tool == Tool.TOWER and not c.tool_available(Tool.TOWER):
			print("PROBE follow TOWER SKIP tool_available=false (unavailable in this match)")
			continue
		if not await follow_case(c, b, monitor, tool, -1):
			failed.append(Tool.find_key(tool))
	for brush in [STAMP, LINE]:
		if not await follow_case(c, b, monitor, Tool.TRENCH, brush):
			failed.append("STAMP" if brush == STAMP else "TRENCH_LINE")
	if FOLLOW_EDITS:
		for empty: bool in [true, false]:
			if not empty:
				c.build_mode = false
				b.tick(0.0)
				var pts := PackedVector2Array()
				for x in range(-55, 56, 2):
					pts.append(Vector2(FOLLOW_GROUND.x + x, FOLLOW_GROUND.z + sin(x * 0.09) * 8.0))
				g.trench.dig_stroke_now(g.trench.plan_stroke(pts, LINE, Vector2.DOWN, c.team))
				print("PROBE trench fixture at=", FOLLOW_GROUND, " tiles=", g.trench.runs._f.size())
				if not await follow_case(c, b, monitor, Tool.TRENCH, STAMP, false, true):
					failed.append("STAMP curved")
			for brush in [FrontWorks.Kind.DUGOUT, FrontWorks.Kind.POST]:
				if not await follow_case(c, b, monitor, Tool.TRENCH, brush, empty):
					failed.append(str(FrontWorks.Kind.find_key(brush)) + (" empty" if empty else ""))
	await wait_frames(1)
	c.build_mode = false
	b.tick(0.0)
	c._brush_kind = original
	c._test_ground = Vector3.INF
	tree.paused = paused
	bp._api.set_setting("diagnostics", false)
	return "" if failed.is_empty() else "Follow coverage failed: " + ", ".join(failed)
