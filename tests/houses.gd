# Isolated FOB warm-up. Exercise both walkers on the same building cells.
const FOB = CommandLayer.Tool.FOB

func probe():
	var c = g.command
	var b = c.build_mask
	var scheduler = b._scheduler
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
	var first = cells.keys()[0]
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
	scheduler.schedule(c, 1.0)
	if scheduler.houses != search or search.pending != first:
		return "House progress lost at rotation"
	c.build_mode = true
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
	scheduler.finish(false)
	if g.has_meta("bp_range_house") or FobHouse.hatch_searches != before:
		return "Warm-up touched live planning"
	for k in cells:
		var ok = c.ground_error(FOB, cells[k], c.team).is_empty()
		if expected[k] != (2 if ok else 1):
			return "House mismatch at " + str(cells[k])
	print("PROBE house cells ", cells.size(), " native searches ", FobHouse.hatch_searches - before)
	return ""
