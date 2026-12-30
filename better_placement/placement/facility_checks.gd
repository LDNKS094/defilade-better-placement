extends RefCounted

# BuildMask throttles key checks. Keep its native sampling budget.
const MASK := """
var _bf_near_buildings: Array = []

func _bf_facility() -> int:
	if not is_instance_valid(command._bf_placement) or _tool == CommandLayer.Tool.DOCKS:
		return -1
	return command._bf_placement._tools.facility_kind(_tool)

func _key_now() -> int:
	var key := super._key_now()
	if not ("_bf_sampling" in command) and _bf_facility() >= 0 and command._bf_has_anchor():
		return hash([key, command._bf_placement._axis(Vector3.ZERO)])
	return key

# Restrict both native building loops to the union of the current sample regions.
func _restart_walk() -> void:
	super._restart_walk()
	_bf_near_buildings.clear()
	var kind := _bf_facility()
	if kind < 0:
		return
	var reach: float = (Facility.PAD[kind] * 0.5 + 1.0) * sqrt(2.0)
	if kind == Facility.Kind.FACTORY:
		reach = maxf(reach, Facility.exit_lane(Vector3.ZERO).end.length())
	var regions: Array[Rect2] = []
	for cells: Rect2i in _cells:
		regions.append(Rect2(_origin + Vector2(cells.position)*CELL_M, Vector2(cells.size)*CELL_M).grow(reach))
	for building in game.arena.buildings:
		for region in regions:
			if region.intersects(building.rect):
				_bf_near_buildings.append(building)
				break

func idle_step(paused := false) -> bool:
	if not _walking or _bf_facility() < 0:
		return super.idle_step(paused)
	# A scheduled sample owns its tool. Never advance a stale foreground scan.
	if not ("_bf_sampling" in command and command._bf_sampling == self):
		if not command.build_mode or command.tool != _tool or command.team != _team:
			return false
	game.set_meta("bp_mask_buildings", _bf_near_buildings)
	var checks = command._bf_placement._checks
	var scoped: bool = checks.begin_sample(game, _tool) if "_bf_sampling" in command else checks.begin(command)
	var result := super.idle_step(paused)
	if scoped:
		game.remove_meta("bp_facility_turn")
	game.remove_meta("bp_mask_buildings")
	return result
"""

# Keep Facility's subdivision and clearance rules in lane-local coordinates.
class RiverSamples extends WaterNet:
	var source: WaterNet
	var transform_xz: Transform2D

	func edge_at(point: Vector2) -> float:
		return source.edge_at(transform_xz * point)

var samples := RiverSamples.new()
var turn: Transform2D
var geometry: GDScript
var terrace: GDScript

func _init(collision: GDScript, hills: GDScript) -> void:
	terrace = hills
	geometry = collision

# Only expose a pending turn during local queries and the synchronous commit.
# A nested ground_error inside commit shares the outer scope.
func begin(command: CommandLayer) -> bool:
	if not command._bf_local_input():
		return false
	if command.tool == CommandLayer.Tool.DOCKS or command._bf_placement._tools.facility_kind(command.tool) < 0:
		return false
	var axis: Vector3 = command._bf_placement._axis(Vector3.ZERO) if command._bf_has_anchor() else Vector3.BACK
	return begin_sample(command.game, command.tool, axis)

# Mask samples use their own tool and default facing, independent of live input.
func begin_sample(game: Node, tool: int, axis := Vector3.BACK) -> bool:
	if game.has_meta("bp_facility_turn"):
		return false
	if axis == Vector3.BACK and not _needs_local_axes(game.supply, tool):
		return false
	turn = geometry.rotation_xz(axis)
	game.set_meta("bp_facility_turn", self)
	return true

# Native tests already handle cardinal square pads and existing factory lanes.
func _needs_local_axes(net: SupplyNet, tool: int) -> bool:
	for base in net.fobs:
		if is_instance_valid(base) and base.has_meta("bp_tool") and _oblique(base):
			return true
	if tool == CommandLayer.Tool.FACTORY:
		for facility in net.facilities:
			if is_instance_valid(facility) and facility.has_meta("bp_tool") and _oblique(facility):
				return true
	return false

func _oblique(building: Node3D) -> bool:
	var axis := building.global_basis.z
	return not is_zero_approx(axis.x) and not is_zero_approx(axis.z)

func corner(at: Vector3, point: Vector3) -> Vector3:
	var p: Vector2 = geometry.around(at, turn) * Vector2(point.x, point.z)
	return Vector3(p.x, point.y, p.y)

func river(at: Vector3, water: WaterNet, lane: Rect2, keep: float) -> String:
	samples.source = water
	samples.transform_xz = geometry.around(at, turn)
	var why := Facility.ground_water_error(samples, lane, keep)
	samples.source = null
	return why

func overlaps(at: Vector3, lane: Rect2, obstacle: Rect2) -> bool:
	return geometry.intersects(geometry.around(at, turn), lane, obstacle)

# Transform the query into the existing building's local axes.
func against(at: Vector3, pad: Rect2, building: Node3D, obstacle: Rect2) -> bool:
	var frame: Transform2D = geometry.around(at, turn)
	if building.has_meta("bp_tool"):
		frame = geometry.around(building.global_position, geometry.rotation_xz(building.global_basis.z)).inverse() * frame
	return geometry.intersects(frame, pad, obstacle)

func blocks_lane(at: Vector3, pad: Rect2, other: Facility) -> bool:
	if not Facility.lane_on or not is_instance_valid(other) or other.kind != Facility.Kind.FACTORY:
		return false
	var centre := other.footprint_rect().get_center()
	return against(at, pad, other, Facility.exit_lane(Vector3(centre.x, 0, centre.y)))

func contains(at: Vector3, pad: Rect2, point: Vector3) -> bool:
	var frame: Transform2D = geometry.around(at, turn)
	return pad.has_point(frame.inverse() * Vector2(point.x, point.z))

func door_in_base(at: Vector3, door: Vector3, base: Fob, margin: float) -> bool:
	var p := corner(at, door)
	if base.has_meta("bp_tool"):
		p = base.global_position + base.to_local(p)
	return base.in_zone(p, margin)

func trench(game: Node, pad: Rect2) -> bool:
	if is_zero_approx(turn.x.x) or is_zero_approx(turn.x.y):
		return game.supply._on_trench(pad)
	var tr: TrenchNet = game.trench
	if not is_instance_valid(tr):
		return false
	var mid := pad.get_center()
	var frame := turn
	frame.origin = mid - turn * mid
	if not tr.cells.is_empty():
		var bounds := frame * pad
		var first := tr.cell_of(Vector3(bounds.position.x, 0, bounds.position.y))
		var last := tr.cell_of(Vector3(bounds.end.x, 0, bounds.end.y))
		for x in range(first.x, last.x + 1):
			for y in range(first.y, last.y + 1):
				var cell := Vector2i(x,y)
				if tr.cells.has(cell):
					var pos := Vector2.ONE * tr.origin + Vector2(cell) * TrenchNet.CELL
					if geometry.intersects(frame, pad, Rect2(pos, Vector2.ONE * TrenchNet.CELL)):
						return true
	var runs = tr.runs
	if not SupplyNet.run_rule_on or not is_instance_valid(runs):
		return false
	var step := SupplyNet.RUN_STEP
	if runs.tile_d(Vector3(mid.x,0,mid.y), pad.size.length()*0.5 + step) == INF:
		return false
	var z := pad.position.y
	while z <= pad.end.y + 0.01:
		var x := pad.position.x
		while x <= pad.end.x + 0.01:
			var p := frame * Vector2(x,z)
			if runs.sdf(p.x,p.y) < step*0.75:
				return true
			x += step
		z += step
	return false

func rock(at: Vector3, ground: Rect2, parts: Array, probe = null) -> String:
	return terrace.check(at, ground, parts, geometry.around(at, turn), geometry, probe)
