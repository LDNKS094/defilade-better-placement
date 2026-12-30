extends RefCounted

# Only immutable terrain can cross the construction boundary. Roads, doors,
# occupancy and host selection stay with the live facility sampler.
const Tool = CommandLayer.Tool
const STEP := BuildMask.CELL_M
enum Stage { BUILT, BUILDING, BLUEPRINT }

class Site:
	var centre: Vector2
	var radius: float
	var stage: int
	var grids := {}
	var jobs := {}

class Job:
	var grid
	var cursor := 0
	var headings := PackedVector2Array()
	var heading := 0
	var probe

var _sites := {}
var _team := -1
var _pending: Array = []

func clear() -> void:
	_pending.clear()
	_sites.clear()

static func available(c: CommandLayer, tool: int) -> bool:
	if not c.tool_available(tool):
		return false
	if tool == Tool.DOCKS:
		var water: WaterNet = c.game.arena.water
		return DocksVisual.enabled() and water != null and not water.rivers.is_empty()
	if tool in [Tool.HELIPAD, Tool.SILO]:
		return c.game.supply.tech_open(c.team) and (tool != Tool.SILO or NukeStrike.offered())
	return true

func sync(c: CommandLayer, tools: Array) -> void:
	if c.team != _team:
		clear()
		_team = c.team
	var net: SupplyNet = c.game.supply
	var force_id := net.ally_force(_team)
	var live := {}
	for f: Fob in net.fobs:
		if not is_instance_valid(f) or f.team != _team or f.hp <= 0 or not SupplyNet.counts_for(int(f.force), force_id):
			continue
		if not f.built and not c.trench.works.has(f.site_cell):
			continue
		var id := f.get_instance_id()
		var site: Site = _sites.get(id)
		var at := Vector2(f.global_position.x, f.global_position.z)
		var radius: float = Facility.NEAR_BASE + 0.01 + Facility.house_more(f)
		if site == null or site.centre != at or site.radius != radius:
			site = Site.new()
			site.centre = at
			site.radius = radius
		site.stage = Stage.BUILT if f.built else Stage.BLUEPRINT
		if not f.built and (f.builders > 0 or c.trench.work_progress(f.site_cell) > 0.0):
			site.stage = Stage.BUILDING
		live[id] = site
	_sites = live
	# Each (site, tool) is one resumable unit. Reorder only unfinished work.
	_pending.clear()
	for priority in [Stage.BUILT, Stage.BUILDING, Stage.BLUEPRINT]:
		for site: Site in _sites.values():
			if site.stage != priority:
				continue
			for tool: int in tools:
				if tool != Tool.DOCKS and not site.grids.has(tool) and available(c, tool):
					_pending.append([site, tool])

func pending() -> bool:
	return not _pending.is_empty()

func step(mask: BuildMask, until: int) -> void:
	if mask.game._idle_spent() or Time.get_ticks_usec() >= until:
		return
	_advance(mask, until)

func _advance(mask: BuildMask, until: int) -> void:
	var item: Array = _pending.front()
	var site: Site = item[0]
	var tool: int = item[1]
	var kind: int = CommandLayer.TOOL_FACILITY[tool]
	var job: Job = site.jobs.get(tool)
	if job == null:
		job = Job.new()
		job.grid = _terrain_grid(mask, site, kind)
		if tool == Tool.FACTORY:
			var bp = mask.command._bf_placement
			job.headings = bp._coverage.new(mask, bp).directions
			job.probe = bp._facility_range.factory_banks(mask, job.grid, Facility.shed_ground(Vector3.ZERO, kind))
		site.jobs[tool] = job
	var grid = job.grid
	var flags: PackedByteArray = grid._flags
	var width: int = grid._width
	var sampler = mask.command._bf_placement._facility_range
	# These flags belong only to terrain. A clear default heading can
	# discharge terrain review, never a live obstacle or host requirement.
	if not Terraces.on or not SupplyNet.rock_rule_on or Terraces.cur == null:
		job.cursor = flags.size()
	while job.cursor < flags.size():
		if Time.get_ticks_usec() >= until:
			return
		var k := job.cursor
		if not flags[k]:
			job.cursor += 1
			continue
		var p: Vector2 = grid._origin + Vector2(k % width, k / width) * STEP
		if site.centre.distance_squared_to(p) > site.radius * site.radius or Terraces.cur.terrace_at(p) != null:
			job.cursor += 1
			continue
		var at := Vector3(p.x, 0, p.y)
		var ground := Facility.shed_ground(at, kind)
		var parts := Facility.top_parts(at, kind)
		if tool != Tool.FACTORY:
			flags[k] = 0 if SupplyNet.rock_error(at, ground, parts).is_empty() else sampler.BLOCK
		else:
			# Use exactly the coverage headings. Only a failure of every
			# heading proves rejection independently of future exits.
			var checks = mask.command._bf_placement._checks
			var viable := false
			while job.heading < job.headings.size():
				if Time.get_ticks_usec() >= until:
					return
				var front := job.headings[job.heading]
				var turn := Transform2D(front.orthogonal(), front, Vector2.ZERO)
				var frame: Transform2D = checks.geometry.around(at, turn)
				if checks.terrace.check(at, ground, parts, frame, checks.geometry, job.probe).is_empty():
					viable = true
					if front.is_equal_approx(Vector2.DOWN):
						flags[k] = sampler.DEFAULT_CLEAR
					elif front == Vector2.RIGHT:
						flags[k] = sampler.RIGHT_CLEAR
					break
				job.heading += 1
			if not viable:
				flags[k] = sampler.BLOCK
			job.heading = 0
			job.probe.hit = Vector2.INF
		job.cursor += 1
	site.grids[tool] = grid
	site.jobs.erase(tool)
	_pending.pop_front()

func _terrain_grid(mask: BuildMask, site: Site, kind: int):
	var shed := Facility.shed_ground(Vector3.ZERO, kind)
	var reach := maxf(Facility.exit_lane(Vector3.ZERO).end.length(), shed.end.length())
	var bp = mask.command._bf_placement
	var grid = bp._range_batch.new()
	var origin := -Vector2.ONE * (float(mask.game.arena.half) + 8.0)
	var corner := ((site.centre - origin - Vector2.ONE * site.radius) / STEP).floor()
	var size := ceili(site.radius * 2.0 / STEP) + 3
	grid._window(origin + (corner + Vector2.ONE * 0.5) * STEP, STEP, Vector2i(size, size))
	bp._facility_range.new().mark_terrain(mask, grid, reach, shed)
	return grid

func apply(mask: BuildMask, grid, reach: float, shed: Rect2, sampler) -> void:
	for site: Site in _sites.values():
		# Unvisited cells still have their conservative terrain flags.
		var job: Job = site.jobs.get(mask._tool)
		var source = job.grid if job != null else site.grids.get(mask._tool)
		if source == null:
			continue
		var offset := Vector2i(((grid._origin - source._origin) / STEP).round())
		var dst: PackedByteArray = grid._flags
		var src: PackedByteArray = source._flags
		var width: int = grid._width
		var height := dst.size() / width
		if offset.x < 0 or offset.y < 0 or offset.x + width > source._width or offset.y + height > src.size() / source._width:
			continue
		for row in height:
			var start: int = (offset.y + row) * source._width + offset.x
			for x in width:
				dst[row * width + x] |= src[start + x]
		return
	sampler.mark_terrain(mask, grid, reach, shed)
