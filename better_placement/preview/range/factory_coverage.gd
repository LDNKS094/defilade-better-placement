extends RefCounted

# One mask per match. The placement patch calls this collector only during
# factory mask sampling. Live placement always uses FacilityChecks.
var checks
var game: Node
var directions := PackedVector2Array()
var lane := Facility.exit_lane(Vector3.ZERO)
var reach2 := lane.end.length_squared()
var half_lane := lane.size * 0.5
var pad_half: float = Facility.PAD[Facility.Kind.FACTORY] * 0.5

var pads: Array[Rect2] = []
var exits: Array[Rect2] = []
var deliveries: Array[Vector2] = []
var clearance := 0.0
var turned := []
var corners: Array[Vector3] = []
var wet: Array[Rect2] = []
var water: WaterNet
var keep := 0.0
var cliff := Rect2()
var cliff_parts: Array = []
var dig := Rect2()

func _init(mask: BuildMask, placement) -> void:
	game = mask.game
	checks = placement._checks
	# Try the coarse set first. Each finer pass adds only new headings.
	var free_rotation: bool = mask.command._bf_free_rotation
	for i in range(0, 64, 4 if free_rotation else 16):
		directions.append(Vector2.from_angle(i * TAU / 64))
	if free_rotation:
		for i in range(2, 64, 4):
			directions.append(Vector2.from_angle(i * TAU / 64))
		for i in range(1, 64, 2):
			directions.append(Vector2.from_angle(i * TAU / 64))

func overlaps(at: Vector3, shape: Rect2, obstacle: Rect2) -> bool:
	var p := Vector2(at.x, at.z)
	var dist2 := p.distance_squared_to(p.clamp(obstacle.position, obstacle.end))
	if shape.size == lane.size:
		if dist2 < reach2:
			exits.append(Rect2(obstacle.position - p, obstacle.size))
	elif dist2 < pad_half * pad_half:
		return true
	elif dist2 < 2.0 * pad_half * pad_half:
		pads.append(Rect2(obstacle.position - p, obstacle.size))
	return false

func against(at: Vector3, shape: Rect2, other: Node3D, obstacle: Rect2) -> bool:
	if other.has_meta("bp_tool") and checks._oblique(other):
		turned.append([shape, other, obstacle])
		return false
	return overlaps(at, shape, obstacle)

func blocks_lane(at: Vector3, pad: Rect2, other: Facility) -> bool:
	if not Facility.lane_on or not is_instance_valid(other) or other.kind != Facility.Kind.FACTORY:
		return false
	var rect := Facility.exit_lane(other.global_position)
	if other.has_meta("bp_tool") and not checks._oblique(other):
		var turn: Transform2D = checks.geometry.rotation_xz(other.global_basis.z)
		rect = checks.geometry.around(other.global_position, turn) * rect
	return against(at, pad, other, rect)

func contains(at: Vector3, clear: Rect2, dp: Vector3) -> bool:
	var delta := Vector2(dp.x - at.x, dp.z - at.z)
	clearance = clear.size.x * 0.5
	if delta.length_squared() < clearance * clearance:
		return true
	if delta.length_squared() < 2.0 * clearance * clearance:
		deliveries.append(delta)
	return false

func corner(at: Vector3, point: Vector3) -> Vector3:
	if maxf(absf(at.x), absf(at.z)) + sqrt(reach2) >= game.arena.half:
		corners.append(point)
	return at

func river(_at: Vector3, source: WaterNet, rect: Rect2, margin: float) -> String:
	water = source
	keep = margin
	wet.append(rect)
	return ""

func rock(_at: Vector3, ground: Rect2, parts: Array) -> String:
	cliff = ground
	cliff_parts = parts
	return ""

func trench(world: Node, pad: Rect2) -> bool:
	var tr: TrenchNet = world.trench
	var mid := pad.get_center()
	if not tr.cells.is_empty() or (SupplyNet.run_rule_on and tr.runs != null and
			tr.runs.tile_d(Vector3(mid.x, 0, mid.y), pad.size.length()*0.5 + SupplyNet.RUN_STEP) < INF):
		dig = pad
	return false

func _blocked(at: Vector3, front: Vector2, probe) -> bool:
	var side := front.orthogonal()
	for rect in exits:
		var h := rect.size * 0.5
		var delta := rect.get_center() - front * lane.get_center().y
		if absf(delta.dot(front)) >= half_lane.y + h.dot(front.abs()):
			continue
		if absf(delta.dot(side)) >= half_lane.x + h.dot(side.abs()):
			continue
		var span := h + front.abs() * half_lane.y + side.abs() * half_lane.x
		if absf(delta.x) < span.x and absf(delta.y) < span.y:
			return true
	for rect in pads:
		var c := rect.get_center()
		var h := rect.size * 0.5
		var span := h + Vector2.ONE * pad_half * (absf(front.x) + absf(front.y))
		if absf(c.x) < span.x and absf(c.y) < span.y and absf(c.dot(front)) < pad_half + h.dot(front.abs()) and absf(c.dot(side)) < pad_half + h.dot(side.abs()):
			return true
	for delta in deliveries:
		if maxf(absf(delta.dot(side)), absf(delta.dot(front))) < clearance:
			return true
	checks.turn = Transform2D(side, front, Vector2.ZERO)
	for item in turned:
		if checks.against(at, item[0], item[1], item[2]):
			return true
	for point in corners:
		if not game.map.covers(checks.corner(at, point)):
			return true
	if dig.has_area() and checks.trench(game, dig):
		return true
	for rect in wet:
		if not checks.river(at, water, rect, keep).is_empty():
			return true
	return cliff.has_area() and not checks.rock(at, cliff, cliff_parts, probe).is_empty()

func _fits(at: Vector3, reorder: bool) -> bool:
	if exits.is_empty() and pads.is_empty() and deliveries.is_empty() and turned.is_empty() and \
			corners.is_empty() and wet.is_empty() and not cliff.has_area() and not dig.has_area():
		return true
	var probe = checks.terrace.BankProbe.new() if reorder and cliff.has_area() else null
	for front in directions:
		if not _blocked(at, front, probe):
			return true
	return false

func query(at: Vector3, mask: BuildMask, reorder := false) -> bool:
	pads.clear()
	exits.clear()
	deliveries.clear()
	turned.clear()
	corners.clear()
	wet.clear()
	cliff = Rect2()
	cliff_parts = []
	dig = Rect2()
	var why := Facility.placement_error(game, at, mask._team, Facility.Kind.FACTORY)
	return why.is_empty() and _fits(at, reorder)
