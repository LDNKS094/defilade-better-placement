# Isolated FOB warm-up. Exercise both walkers on the same building cells.
const FOB = CommandLayer.Tool.FOB

func probe():
	var c = g.command
	var scheduler = c.build_mask._scheduler
	var b = scheduler._mask
	scheduler.finish(false)
	if b._n <= 0:
		b._alloc()
	b._begin(FOB, c.team)
	var cells := {}
	for building in g.arena.buildings:
		if not FobHouse.eligible(building):
			continue
		var lo := Vector2i(((building.rect.position - b._origin) / BuildMask.CELL_M).floor())
		var hi := Vector2i(((building.rect.end - b._origin) / BuildMask.CELL_M).ceil())
		for y in range(maxi(0, lo.y), mini(b._n, hi.y)):
			for x in range(maxi(0, lo.x), mini(b._n, hi.x)):
				var p: Vector2 = b._origin + Vector2(x + 0.5, y + 0.5) * BuildMask.CELL_M
				var at := Vector3(p.x, 0, p.y)
				if FobHouse.site_of(g, at) == building:
					cells[y * b._n + x] = at
	if cells.is_empty():
		return "No house cells"
	b._asked.fill(0)
	var first := -1
	for k in cells:
		if b._ranges.circles.is_empty() or not b._ranges.excluded[k]:
			first = k
			break
	if first < 0:
		return "No house beyond the spacing limit"
	var before = FobHouse.hatch_searches
	scheduler.houses = c._bf_placement._house_range.new()
	scheduler.tool = FOB
	b._ask(first)
	if b._asked[first] != 0 or b._next_cell() != first:
		return "Partial answer published"
	# A time slice may end between two candidates for the same house.
	var search = scheduler.houses
	scheduler.started = true
	scheduler._signature = scheduler._stamp(c, FOB, b._key)
	scheduler._job = scheduler._maps[Vector2i(FOB, c.team)]
	b._active = false
	b._fade = 0.0
	if scheduler.begin_tick(c, 1.0):
		scheduler.schedule(c)
	if scheduler.houses != search or search.pending != first:
		return "House progress lost at rotation"
	c.build_mode = true
	c.tool = FOB
	scheduler.interrupt(c)
	c.build_mode = false
	if scheduler.houses != null or g.has_meta("bp_range_house"):
		return "House search survived interruption"
	b._begin(FOB, c.team)

	scheduler.houses = c._bf_placement._house_range.new()
	for k in cells:
		b._ask(k)
		while b._asked[k] == 0:
			if b._next_cell() != k:
				return "Skipped pending house"
			b._ask(k)
	var expected = b._asked.duplicate()
	var atlas = c._bf_placement._atlas.new()
	var changes: Array[Rect2] = []
	atlas.reset(b, changes)
	if atlas._side != b._n:
		return "Atlas did not initialize"
	scheduler.houses = c._bf_placement._house_range.new()
	for k in cells:
		b._asked[k] = 0
		atlas._stride = 1
		atlas._next = Vector2i(k % b._n, k / b._n)
		atlas._tile = Rect2i(atlas._next, Vector2i.ONE)
		while atlas.step(b):
			pass
		if b._asked[k] != expected[k]:
			return "FOB walkers disagree at " + str(cells[k])
	var planner = scheduler.houses
	if planner._plan != null or b._ranges.house_plans[c.team].is_empty():
		return "Second walker did not reuse finished plans"
	scheduler.finish(false)
	if g.has_meta("bp_range_house") or FobHouse.hatch_searches != before:
		return "Warm-up touched live planning"
	for k in cells:
		var ok = c.ground_error(FOB, cells[k], c.team).is_empty()
		if expected[k] != (2 if ok else 1):
			return "House mismatch at " + str(cells[k])
	# Keep the same plan across frames, but a live enemy changes eligibility.
	var open := -1
	for k in cells:
		if expected[k] == 2:
			open = k
			break
	if open < 0:
		return "No open house to check occupancy"
	get_tree().paused = true
	await wait_frames(1)
	var soldier = g.soldiers[0]
	var pos = soldier.global_position
	var team = soldier.team
	soldier.team = c.team ^ 1
	soldier.global_position = cells[open]
	var occupied = planner.sample(b, open, true)
	soldier.global_position = pos
	soldier.team = team
	await wait_frames(1)
	get_tree().paused = false
	if occupied != 1 or planner.sample(b, open, true) != 2:
		return "Stale house occupancy across frames"
	var plans: Dictionary = b._ranges.house_plans[c.team]
	var site = FobHouse.site_of(g, cells[open])
	var count := plans.size()
	# Dig along a wall. The new footprint must invalidate the whole house plan.
	var slot := Vector2i(FOB, c.team)
	b._ranges.capture(c, FOB)
	b._ranges.key(FOB)
	b._ranges.changes(slot)
	var wing := FobHouse.main_wing(site)
	var at := wing.get_center() + Vector2(wing.size.x * 0.5 + 1.0, 0)
	var path := PackedVector2Array([at - Vector2(0, 2), at + Vector2(0, 2)])
	c.trench.dig_stroke_now(c.trench.plan_stroke(path, 0, Vector2.RIGHT, c.team))
	b._ranges.capture(c, FOB)
	b._ranges.key(FOB)
	var dirty = b._ranges.changes(slot)
	if dirty.is_empty() or dirty[0].size.x >= 2.0 * (Fob.door_off(b._ranges._main) + SupplyNet.BASE_CLEAR):
		return "Dug span invalidated a full FOB entrance zone"
	b._ranges.invalidate_houses(c.team, dirty)
	if plans.has(site) or not dirty.has(site.rect) or plans.is_empty() or plans.size() >= count:
		return "House invalidation lost locality"
	var update = c._bf_placement._trench_update.new(b._ranges._main)
	if update.answer(g, Vector2(cells[open].x, cells[open].z), 1) != 0:
		return "Reused ground denial on a house"
	var replanned = c._bf_placement._house_range.new()
	var answer = replanned.sample(b, open, true)
	while answer == 0:
		answer = replanned.sample(b, open, true)
	if (answer == 2) != c.ground_error(FOB, cells[open], c.team).is_empty():
		return "House exit differs after digging"
	print("PROBE house cells ", cells.size(), " native searches ", FobHouse.hatch_searches - before)
	return ""
