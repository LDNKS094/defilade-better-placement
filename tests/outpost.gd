const Tool = CommandLayer.Tool

var outpost_failures: Array[String] = []
var outpost_previous := {}
var outpost_denied := 0
var outpost_nearest := Vector3.INF

func outpost_refresh(b):
	var key: int = b._key_now()
	if key != b._key:
		b._key = key
		b._new_round(false)

func outpost_case(b, label: String, update: Callable, keep_cell := -1):
	var before: PackedByteArray = b._asked.duplicate()
	var start := Time.get_ticks_usec()
	update.call()
	var update_us := Time.get_ticks_usec() - start

	var cells := PackedInt32Array()
	var cleared := 0
	var pending := 0
	for box in b._cells:
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var i: int = y * b._n + x
				if b._cand[i] == 0:
					continue
				cells.append(i)
				if b._asked[i] == 0:
					pending += 1
					cleared += int(before[i] != 0)
	if keep_cell >= 0 and (not cells.has(keep_cell) or before[keep_cell] == 0
			or b._asked[keep_cell] != before[keep_cell]):
		outpost_failures.append(label + " cleared the cached cell away from the second upstream")

	start = Time.get_ticks_usec()
	for step in 300:
		if not b._walking:
			break
		b.idle_step(true)
	var scan_us := Time.get_ticks_usec() - start

	# The native sweep and all counters stay outside the range timings.
	var ui = b.command.op_place()
	var current := {}
	var changed := 0
	var overlap := 0
	var diff := 0
	outpost_denied = 0
	var first := ""
	var closest := INF
	outpost_nearest = Vector3.INF
	for i in cells:
		@warning_ignore("integer_division")
		var xy: Vector2 = b._origin + (Vector2(i % b._n, i / b._n) + Vector2.ONE * 0.5) * b.CELL_M
		var at := Vector3(xy.x, 0, xy.y)
		var reason: String = ui.why(ui.snap(at))
		if reason == "ON A TRENCH" and b._ranges.reachable(at):
			outpost_denied += 1
		var allowed := reason in ["", "NOT ENOUGH SUPPLY"]
		current[i] = allowed
		if outpost_previous.has(i):
			overlap += 1
			changed += int(outpost_previous[i] != allowed)
		if allowed and xy.distance_squared_to(b._cursor) < closest:
			closest = xy.distance_squared_to(b._cursor)
			outpost_nearest = at
		if b._asked[i] != (2 if allowed else 1) or b._px[i] != (255 if allowed else 0):
			diff += 1
			if first.is_empty():
				first = " at=%s why=%s asked=%d px=%d" % [at, reason, b._asked[i], b._px[i]]
	outpost_previous = current
	print("PROBE outpost %s points=%d pending=%d cleared=%d overlap=%d changed=%d diff=%d update_us=%d scan_us=%d%s"
			% [label, cells.size(), pending, cleared, overlap, changed, diff, update_us, scan_us, first])
	if diff != 0 or cells.is_empty() or b._walking:
		outpost_failures.append(label + " did not match native")
	if (label == "cold" and pending != cells.size()) or (label == "hot" and pending != 0) or (
			label == "move12" and (pending == 0 or pending == cells.size())):
		outpost_failures.append(label + " cache coverage")
	if label in ["far_add", "far_remove", "behind28_add", "behind28_remove",
			"manual_far_add", "manual_far_remove", "ruin_far_add", "ruin_far_remove"] and cleared != 0:
		outpost_failures.append(label + " cleared %d current cells" % cleared)
	if label in ["auto_reuse", "manual_reentry"] and pending != 0:
		outpost_failures.append("%s missed %d cached cells" % [label, pending])
	if label == "auto_after_manual_obstacle" and (pending == 0 or pending == cells.size()):
		outpost_failures.append("Automatic window did not reuse the unaffected subset after the manual obstacle")
	if label in ["manual", "ruin", "ruin_move", "ruin_clear"] and pending != cells.size():
		outpost_failures.append(label + " did not invalidate the whole window")
	if label in ["near_add", "near_remove", "failure_add", "failure_remove",
			"manual_failure_add", "manual_failure_remove"]:
		if cleared == 0 or cleared == cells.size() or changed == 0:
			outpost_failures.append(label + " did not invalidate a changed subset")

func outpost_obstacles(b, near: Vector3, fob: Fob):
	for edit in [["far", Vector3(320, 0, 180)], ["near", near],
			["behind28", fob.global_position + Vector3(0, 0, 28)]]:
		outpost_box_edit(b, edit[0], edit[1])

func outpost_add_box(at: Vector3) -> int:
	return g.arena.add_box(at, Vector3(5, 2, 5), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})

func outpost_box_edit(b, label: String, at: Vector3):
	var id := outpost_add_box(at)
	outpost_case(b, label + "_add", outpost_refresh.bind(b))
	g.arena.remove_box(id)
	outpost_case(b, label + "_remove", outpost_refresh.bind(b))

func outpost_failure_record(c, b, label := "failure"):
	if not outpost_nearest.is_finite():
		outpost_failures.append("No allowed cell for an Outpost failure record")
		return
	var ui = c.op_place()
	var at: Vector3 = ui.snap(outpost_nearest)
	ui._why_frame = -1
	var original: String = ui.why(at)
	var base = ui.base_for(at)
	var facing = ui.facing_at(at)
	if original not in ["", "NOT ENOUGH SUPPLY"] or not is_instance_valid(base):
		outpost_failures.append("Outpost failure fixture lacks an allowed cell with an upstream")
		return
	ui._look(at, facing, base)
	if ui.search == null or not ui._is_for(at, facing, base):
		ui.search = null
		ui._why_frame = -1
		outpost_failures.append("Native Outpost search did not match the fixture")
		return
	const FAILED := "NO WAY FOR ITS TRENCH"
	ui.search.done = true
	ui.search.ok = false
	ui.search.why = FAILED
	ui._why_frame = -1
	if ui.why(at) == FAILED:
		outpost_case(b, label + "_add", outpost_refresh.bind(b))
		if c._op_base == null:
			# A failed trench search must still block its cell during a cold automatic sweep.
			outpost_case(b, "failure_cold", func():
				b._asked.fill(0)
				b._move_region(b._sample_disc(b._disc())))
	else:
		outpost_failures.append("Native Outpost did not read the failure record")

	ui.search = null
	ui._why_frame = -1
	if ui.why(at) == original:
		outpost_case(b, label + "_remove", outpost_refresh.bind(b))
	else:
		outpost_failures.append("Native Outpost did not recover after clearing the failure record")

func outpost_construction(c, b):
	var tr = c.trench
	var at: Vector2 = b._cursor
	for i in 3:
		var start := at + Vector2(-18 + 12 * i, 0)
		var line := PackedVector2Array([start, start + Vector2(12, 0)])
		var stroke = tr.plan_stroke(line, 0, Vector2.DOWN, c.team)
		tr.dig_stroke_now(stroke)
		outpost_case(b, "build%d" % (i + 1), outpost_refresh.bind(b))

func outpost_ruin(c, b, fob: Fob):
	var sample := outpost_nearest
	var at := sample
	if at.is_finite():
		var ui = c.op_place()
		at = ui.snap(at)
		var post = g.supply.build_outpost(at, c.team, Vector2.DOWN, fob)
		if is_instance_valid(post) and is_instance_valid(post.outpost):
			post.outpost.ruin = true
			if Outpost.ruin_at(g, at, c.team) != null:
				outpost_case(b, "ruin", outpost_refresh.bind(b))
				outpost_box_edit(b, "ruin_far", Vector3(320, 0, 180))
				c._op_base = fob
				outpost_case(b, "manual_ruin", outpost_refresh.bind(b))
				var witness := outpost_cell(b, sample)
				if (b._ranges.selected != fob.get_instance_id() or not outpost_previous.has(witness)
						or Outpost.ruin_at(g, sample, c.team) == null):
					outpost_failures.append("Manual Outpost sweep did not cover the native ruin")
				c._op_base = null
				outpost_case(b, "auto_ruin", outpost_refresh.bind(b))
				post.global_position += Vector3(4, 0, 0)
				outpost_case(b, "ruin_move", outpost_refresh.bind(b))
				post.outpost.ruin = false
				outpost_case(b, "ruin_clear", outpost_refresh.bind(b))
				return
	outpost_failures.append("No native ruin at fixture point")

func outpost_cell(b, at: Vector3) -> int:
	var world := Vector2(at.x, at.z)
	var cell := Vector2i(((world - b._origin) / b.CELL_M).floor())
	return cell.y * b._n + cell.x


func outpost_switch_upstream(c, b, fob: Fob) -> void:
	var automatic := outpost_previous
	c._op_base = fob
	outpost_case(b, "manual", outpost_refresh.bind(b))
	if b._ranges.selected != fob.get_instance_id():
		outpost_failures.append("manual upstream did not take effect")
	outpost_box_edit(b, "manual_far", Vector3(320, 0, 180))
	outpost_failure_record(c, b, "manual_failure")
	c._op_base = null
	outpost_case(b, "auto_reuse", outpost_refresh.bind(b))
	if b._ranges.selected != 0 or outpost_previous != automatic:
		outpost_failures.append("reused automatic window differs from the original")

	var at := outpost_nearest
	if not at.is_finite():
		outpost_failures.append("No allowed automatic cell for the manual obstacle case")
		return
	var witness := outpost_cell(b, at)
	c._op_base = fob
	outpost_case(b, "manual_reentry", outpost_refresh.bind(b))
	if b._ranges.selected != fob.get_instance_id():
		outpost_failures.append("manual upstream did not resume before the obstacle")
	var id := outpost_add_box(at)
	outpost_case(b, "manual_near_add", outpost_refresh.bind(b))

	c._op_base = null
	outpost_case(b, "auto_after_manual_obstacle", outpost_refresh.bind(b))
	if (b._ranges.selected != 0 or automatic.get(witness) != true
			or outpost_previous.get(witness) != false):
		outpost_failures.append("Automatic window did not reject the former allowed cell with the obstacle present")
	g.arena.remove_box(id)
	outpost_case(b, "auto_obstacle_removed", outpost_refresh.bind(b))
	if outpost_previous != automatic:
		outpost_failures.append("Automatic window did not recover after removing the manual obstacle")


func outpost_build_fob(c, bp, at: Vector3) -> Fob:
	var fob := Fob.new()
	bp._tool = Tool.FOB
	g.supply.add_child(fob)
	bp._on_added(fob, g.supply, Basis(Vector3.UP, PI / 4).z)
	fob.setup(g, g.supply, c.team, at)
	g.supply.fobs.append(fob)
	fob.on_cell_built(Vector2i.ZERO)
	bp._tool = -1
	return fob


func outpost_multiple_upstreams(c, b, bp, first: Fob) -> void:
	var at := first.global_position + Vector3(0, 0, -55)
	var centre := Vector2(at.x, at.z)
	b._cursor = centre
	outpost_case(b, "auto_upstream_before_add", func(): b._move_region(b._sample_disc(b._disc())))
	# West of the first base, but still inside the former 170.65 m invalidation.
	var keep_cell := outpost_cell(b, at + Vector3(-16, 0, 0))
	var second := outpost_build_fob(c, bp, first.global_position + Vector3(140, 0, 0))
	var second_id := second.get_instance_id()
	outpost_case(b, "auto_upstream_add", outpost_refresh.bind(b), keep_cell)
	if b._ranges.selected != 0 or not b._ranges.links.has(second_id):
		outpost_failures.append("Second upstream did not join the automatic candidates")
	b._cursor = Vector2(first.global_position.x + 70, first.global_position.z - 55)
	b._move_region(b._sample_disc(b._disc()))

	var first_answers := {}
	var index := 0
	for selected: Fob in [first, second]:
		index += 1
		c._op_base = selected
		outpost_case(b, "manual_upstream_%d" % index, outpost_refresh.bind(b))
		var ui = c.op_place()
		if (b._ranges.selected != selected.get_instance_id() or not b._ranges.links.has(selected.get_instance_id())
				or not outpost_nearest.is_finite() or ui.base_for(ui.snap(outpost_nearest)) != selected):
			outpost_failures.append("Manual upstream %d did not supply an allowed cell" % index)
		if index == 1:
			first_answers = outpost_previous
	var second_answers := outpost_previous
	c._op_base = null
	b._cursor = centre
	outpost_case(b, "auto_upstream_before_remove", outpost_refresh.bind(b))
	g.supply.on_fob_lost(second, true)
	outpost_case(b, "auto_upstream_remove", outpost_refresh.bind(b), keep_cell)
	if b._ranges.selected != 0 or b._ranges.links.has(second_id):
		outpost_failures.append("Second upstream did not leave the automatic candidates")

	for cell in first_answers:
		if second_answers.has(cell) and first_answers[cell] != second_answers[cell]:
			return
	outpost_failures.append("Switching manual upstreams did not change any common sampled cell")


func outpost_clear_batch(b) -> String:
	var n: int = b._n
	var slot := Vector2i(-1, -1)
	if n < 64 or b._trench_update != null or not b._scheduler.previous_cells(slot).is_empty():
		return "Missing the Outpost batch-clear fixture"
	var saved: PackedByteArray = b._asked
	var saved_slot: Vector2i = b._round_slot
	b._asked = PackedByteArray()
	b._asked.resize(n * n)
	for k in n * n:
		b._asked[k] = k % 3
	var expected: PackedByteArray = b._asked.duplicate()
	var regions: Array[Rect2] = []
	# Fractional edges, overlap and clipping on opposite sides of the grid.
	for rect: Rect2 in [Rect2(-0.5, 0.25, n * 0.75, n * 0.75),
			Rect2(n * 0.25 + 0.75, n * 0.25 + 0.5, n, n)]:
		regions.append(Rect2(b._origin + rect.position * b.CELL_M, rect.size * b.CELL_M))
		for y in range(floori(rect.position.y), mini(n, ceili(rect.end.y))):
			for x in range(maxi(0, floori(rect.position.x)), mini(n, ceili(rect.end.x))):
				expected[y * n + x] = 0

	b._round_slot = slot
	b._clear_regions(regions)
	var matches: bool = b._asked == expected
	b._asked = saved
	b._round_slot = saved_slot
	return "" if matches else "Outpost batch clear differs from the per-cell reference"


func outpost_dense_trenches(c, b, bp) -> void:
	var centre := Vector2(220, -200)
	var source := outpost_build_fob(c, bp, Vector3(220, 0, -125))
	var tr: TrenchNet = c.trench
	for y in range(-40, 41, 20):
		var at := centre + Vector2(-43, y)
		var line := PackedVector2Array([at, at + Vector2(40, 0), at + Vector2(86, 0)])
		var id := tr.plan_stroke(line, 0, Vector2.DOWN, c.team)
		if id == 0 or not tr.strokes.has(id):
			outpost_failures.append("Dense Outpost trench was not planned")
			return
		tr.dig_stroke_now(id)
		if tr.strokes[id].dug_count() == 0:
			outpost_failures.append("Dense Outpost trench was not dug")
			return

	var ui = c.op_place()
	ui.search = null
	ui._why_frame = -1
	b._cursor = centre
	outpost_case(b, "dense_trenches", func():
		outpost_refresh(b)
		b._asked.fill(0)
		b._move_region(b._sample_disc(b._disc())))
	if (b._ranges.selected != 0 or not b._ranges._ruins.is_empty()
			or not b._ranges.links.has(source.get_instance_id()) or tr.runs == null):
		outpost_failures.append("Dense Outpost window lacks automatic supply or contains ruins")
		return

	if outpost_denied < 64 or outpost_previous.size() < 2500 or not outpost_nearest.is_finite():
		outpost_failures.append("Insufficient allowed cells or dug-trench coverage in the dense Outpost window")


const OUTPOST_ROCKS := false

func outpost_rocks(c, bp) -> String:
	var b = c.build_mask
	var hills: TerraceSet = Terraces.cur
	if hills == null or hills.ramps.is_empty():
		return "Missing desert ramp"
	var dug := 0
	for index in mini(hills.ramps.size(), 5):
		var ramp: TerraceSet.Ramp = hills.ramps[index]
		var centre: Vector2 = ramp.head + ramp.n_out * (ramp.run_perp + 4)
		var base: Vector2 = centre + ramp.n_out * 82
		outpost_build_fob(c, bp, Vector3(base.x, 0, base.y))
		c.build_mode = true
		c.tool = Tool.OUTPOST
		c._op_base = null
		b.tick(0.31)
		b._cursor = centre
		b._key = b._key_now()
		b._new_round(false)
		c.op_place()._why_frame = -1
		outpost_case(b, "ramp%d" % index, func():
			b._asked.fill(0)
			b._move_region(b._sample_disc(b._disc())))
		if not b._sampling._outpost_auto or not outpost_nearest.is_finite():
			return "No automatic Outpost coverage at ramp %d" % index
		if index != 0:
			continue
		var step: Vector2 = ramp.n_out.orthogonal() * 12
		for i in range(-2, 2):
			var start := centre + step * i
			var line := PackedVector2Array([start, start + step])
			var id: int = c.trench.plan_stroke(line, 0, Vector2.DOWN, c.team)
			if not c.trench.strokes.has(id):
				continue
			c.trench.dig_stroke_now(id)
			if c.trench.strokes[id].dug_count() > 0:
				dug += 1
				c.op_place()._why_frame = -1
				outpost_case(b, "slope%d" % dug, outpost_refresh.bind(b))
	if dug == 0:
		return "No trench dug along desert ramp"
	return ", ".join(outpost_failures)

func probe():
	var c = g.command
	var bp = c.get("_bf_placement")
	if not is_instance_valid(bp):
		return "Missing Better Placement command layer"
	if OUTPOST_ROCKS:
		return outpost_rocks(c, bp)
	var fob := outpost_build_fob(c, bp, Vector3(-80, 0, -25))

	c.build_mode = true
	c.tool = Tool.OUTPOST
	c._op_base = null
	var b = c.build_mask
	b.tick(0.31)
	var clear_error := outpost_clear_batch(b)
	if not clear_error.is_empty():
		return clear_error
	var near := fob.global_position + Vector3(0, 0, -60)
	if not b._ranges.reachable(near):
		return "Missing Outpost upstream"
	b._cursor = Vector2(near.x, near.z)
	if b._disc().z != 54.0 or b._sample_disc(b._disc()).z != 62.0:
		return "Unexpected Outpost sampling radius"
	var disc: Vector3 = b._sample_disc(b._disc())
	outpost_case(b, "cold", func():
		b._asked.fill(0)
		b._move_region(disc))
	if not outpost_nearest.is_finite():
		return "No allowed Outpost cell in cold window"
	outpost_case(b, "hot", func(): b._move_region(disc))
	outpost_case(b, "move12", func():
		b._cursor += Vector2(12, 0)
		b._follow(b._disc()))
	if not outpost_nearest.is_finite():
		return "No allowed Outpost cell in moved window"
	outpost_obstacles(b, outpost_nearest, fob)
	outpost_failure_record(c, b)

	outpost_switch_upstream(c, b, fob)
	outpost_construction(c, b)
	outpost_ruin(c, b, fob)
	outpost_multiple_upstreams(c, b, bp, fob)
	outpost_dense_trenches(c, b, bp)
	c.build_mode = false
	b.tick(0.016)
	return ", ".join(outpost_failures)
