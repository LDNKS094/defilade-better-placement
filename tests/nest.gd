const HMG = CommandLayer.Tool.HMG

func probe():
	var c = g.command
	var b = c.build_mask
	var tr = g.trench
	c.build_mode = true
	c.tool = HMG
	await wait_frames(6)
	var cam = g.camera
	var eye = cam.global_position
	var centre = eye - cam.global_basis.z * eye.y / cam.global_basis.z.y
	var at = Vector2(centre.x, centre.z)
	var pts := PackedVector2Array()
	for x in range(-55, 56, 2):
		pts.append(at + Vector2(x, sin(x * 0.09) * 8))
	tr.dig_stroke_now(tr.plan_stroke(pts, 0, Vector2.DOWN, c.team))
	var target = null
	var saved = null
	var pivot = -1
	var times := []
	var cache = b._ranges
	var nest = b._nest
	var mid = Vector2i(((at - b._origin) / BuildMask.CELL_M).floor())
	var samples := PackedInt32Array()
	for y in range(mid.y - 25, mid.y + 26):
		for x in range(mid.x - 25, mid.x + 26):
			samples.append(y * b._n + x)
	for phase in 4:
		if phase == 1:
			tr.nests[target] = self
		if phase == 2:
			tr.nests.erase(target)
		if phase == 3:
			var q = b._sampling._point(b, pivot)
			var cross_line := PackedVector2Array()
			for y in range(-18, 19, 2):
				cross_line.append(q + Vector2(0, y))
			tr.dig_stroke_now(tr.plan_stroke(cross_line, 0, Vector2.RIGHT, c.team))
		var start = Time.get_ticks_usec()
		cache.capture(c, HMG)
		nest.refresh(c, cache, cache.key(HMG))
		for k in samples:
			if nest.answers[k] == 0:
				nest.answer(c, k)
		times.append(Time.get_ticks_usec() - start)
		if tr.has_meta("bp_nest_preview"):
			return "preview scope leaked"
		for k in samples:
			var p = b._sampling._point(b, k)
			var site = tr.nest_lip(Vector3(p.x, 0, p.y), c.team)
			var expected = nest.OPEN if site.is_empty() else (2 if site.ok else 1)
			if nest.answers[k] != expected:
				return "nest mismatch phase %d sample %d" % [phase, k]
			if phase == 0 and expected == 2 and (pivot < 0 or p.distance_to(at) < b._sampling._point(b, pivot).distance_to(at)):
				target = site.cell
				pivot = k
		if phase == 0:
			if pivot < 0 or not nest._geometry.has(pivot):
				return "missing cached lip"
			saved = nest._geometry[pivot]
		elif phase == 3:
			if is_same(saved, nest._geometry.get(pivot)):
				return "crossing retained old lip"
		elif not is_same(saved, nest._geometry.get(pivot)) or nest.answers[pivot] != phase:
			return "occupation should only change validity"
	print("PROBE nest refresh us ", times)
	return ""
