extends RefCounted

const Tool = CommandLayer.Tool
var _grid := {}

func query(mask, at: Vector3) -> bool:
	if mask._tool == Tool.FACTORY:
		mask._dirty = true
		return mask._angles.query(at, mask)
	var c: CommandLayer = mask.command
	var p := Vector2(at.x, at.z)
	if mask._tool in [Tool.MINE, Tool.CWALL, Tool.HMG]:
		var cell := c.trench.cell_of(at)
		if not _grid.has(cell):
			if mask._tool == Tool.HMG:
				_grid[cell] = c._can_place(cell) and c._open_nest_ok(cell)
			else:
				_grid[cell] = c._bf_grid_clear(cell)
		return _grid[cell]
	if mask._tool == Tool.TANKPIT:
		return _pit_clear(mask.game, mask._team, at)
	if mask._tool == Tool.OUTPOST:
		return outpost_clear(c, mask._ranges, at)
	if c.area_tool():
		return c._area_error(at) in ["", "NOT ENOUGH SUPPLY"]

	# Check ground only. The live stroke still owns its path, overlaps and cost.
	if c.brush_active():
		if not TrenchBrush.is_line(mask._brush_kind):
			return c._stamp_ok(c._stamp_at(p))
		var flags := TrenchBrush.check_line(PackedVector2Array([p]), mask._brush_kind,
				c.trench, c.trench.runs, c.trench.half)
		return flags[0] == TrenchBrush.Bad.OK
	if c.line_tool_active():
		var handler = c.trench.line_handler(c._line_job())
		if mask._tool == Tool.TANKTRAP:
			return handler._ground_ok(p, PackedVector3Array(), 0, PackedByteArray())
		return handler.check(PackedVector2Array([p]), c.team)[0] == 0
	return c._can_place(c.trench.cell_of(at))

# Each candidate keeps its automatic heading while the live ghost turns.
func _pit_clear(game: Node, _team: int, at: Vector3) -> bool:
	var arena: Arena = game.arena
	var trench: TrenchNet = game.trench
	if absf(at.x) > arena.half - 6.0 or absf(at.z) > arena.half - 6.0:
		return false
	var yaw := TankPit._yaw_for(game, at, _team)
	var dims := TankPit.dims_for(_team, game)
	var foot := TankPit.footprint(at, yaw, dims)
	var rect := foot.grow(1.0)
	var mid := Vector3(rect.get_center().x, 0, rect.get_center().y)
	var radius := maxf(rect.size.x, rect.size.y) * 0.5
	if not CapturePoints.ground_error(game, mid, radius).is_empty():
		return false
	if not arena.ground_free(foot.grow(0.25) if TankPit.easy_place else rect, 0):
		return false
	var way = arena.get("way")
	if way != null and way.live():
		if TankPit.easy_place:
			var hw := minf(foot.size.x, foot.size.y) * 0.5 + 0.6
			var a := foot.position + Vector2.ONE * hw
			var b := foot.end - Vector2.ONE * hw
			var steps := maxi(1, ceili(a.distance_to(b) / 3.0))
			for i in steps + 1:
				if way.covers(a.lerp(b, float(i) / steps), hw):
					return false
		elif way.covers(Vector2(at.x, at.z), radius):
			return false
	if trench.on_carve(at):
		return false
	for pit: TankPit in game.pits:
		if is_instance_valid(pit) and pit.carve.grow(0.5 if TankPit.easy_place else 2.0).intersects(rect):
			return false
	var live := rect.grow(-0.5)
	for id in arena._near_boxes(mid, radius, arena.boxes.size()):
		var box: Dictionary = arena.boxes[id]
		if box.dead:
			continue
		var size := Vector2(box.size.x, box.size.z)
		if live.intersects(Rect2(Vector2(box.center.x, box.center.z) - size * 0.5, size)):
			return false
	# Use facility clearance for the mask. The live pit check also tests excavation cells.
	return not (SupplyNet.trench_rule_on and game.supply._on_trench(rect))

func outpost_clear(c: CommandLayer, cache, at: Vector3) -> bool:
	var ui = c.op_place()
	var p: Vector3 = ui.snap(at)
	# Explicit links and ruins have their own native eligibility rules.
	if ui.picked() == null and Outpost.ruin_at(c.game, at, c.team) == null:
		if not cache.reachable(p) or OutpostLink.pit_blocked(c.game, p):
			return false
	return ui.why(p) in ["", "NOT ENOUGH SUPPLY"]
