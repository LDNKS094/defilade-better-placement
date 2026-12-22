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
var first_count: int
var values := PackedByteArray()
var image: Image
var texture: ImageTexture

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
var dig := Rect2()

func _init(mask: BuildMask, placement) -> void:
	game = mask.game
	checks = placement._checks
	first_count = 16 if game.map.has_method("_bf_solid") else 4
	for i in 64:
		directions.append(Vector2.from_angle(i * TAU / 64))
	image = Image.create_empty(mask._n, mask._n, false, Image.FORMAT_R8)
	texture = ImageTexture.create_from_image(image)
	# Preserve the native depth, contour, glow and fade. Never edit the shared shader.
	var material := mask._mat as ShaderMaterial
	var code := material.shader.code
	var shader := Shader.new()
	code = code.replace("void fragment() {", """uniform sampler2D bp_coverage : filter_linear, repeat_disable;
uniform bool bp_factory = false;
void fragment() {""")
	shader.code = code.replace("ALBEDO = tint;", """ALBEDO = tint;
	if (bp_factory) {
		float fraction = texture(bp_coverage, uv).r;
		ALBEDO *= mix(0.30, 1.0, fraction);
	}""")
	material.shader = shader
	material.set_shader_parameter("bp_coverage", texture)

func upload() -> void:
	image.set_data(image.get_width(), image.get_height(), false, Image.FORMAT_R8, values)
	texture.update(image)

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

func rock(_at: Vector3, ground: Rect2) -> String:
	cliff = ground
	return ""

func trench(world: Node, pad: Rect2) -> bool:
	var tr: TrenchNet = world.trench
	var mid := pad.get_center()
	if not tr.cells.is_empty() or (SupplyNet.run_rule_on and tr.runs != null and
			tr.runs.tile_d(Vector3(mid.x, 0, mid.y), pad.size.length()*0.5 + SupplyNet.RUN_STEP) < INF):
		dig = pad
	return false

func _blocked(at: Vector3, front: Vector2) -> bool:
	var side := front.orthogonal()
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
	return cliff.has_area() and not checks.rock(at, cliff).is_empty()

# Project opposite exits together. A bit marks an obstructed heading.
func _exit_mask(boxes: Array[Rect2], count: int, shift := 0) -> int:
	var mask := 0
	var pairs := count >> 1
	var stride := 64 / count
	var mid := lane.get_center().y
	for box in boxes:
		var c := box.get_center()
		var h := box.size * 0.5
		for i in pairs:
			var d := directions[i*stride+shift]
			var side := d.orthogonal()
			var along := d.dot(c)
			if absf(absf(along) - mid) >= half_lane.y + h.dot(d.abs()): continue
			if absf(side.dot(c)) >= half_lane.x + h.dot(side.abs()): continue
			var span := h + d.abs()*half_lane.y + side.abs()*half_lane.x
			var offset := d*mid
			var delta := (c-offset).abs()
			if delta.x < span.x and delta.y < span.y and absf(along-mid) < half_lane.y + h.dot(d.abs()):
				mask |= 1 << i
			delta = (c+offset).abs()
			if delta.x < span.x and delta.y < span.y and absf(along+mid) < half_lane.y + h.dot(d.abs()):
				mask |= 1 << (i+pairs)
	return mask

func _fraction(at: Vector3) -> float:
	var body := not (pads.is_empty() and deliveries.is_empty() and turned.is_empty() and
		corners.is_empty() and wet.is_empty() and not cliff.has_area() and not dig.has_area())
	if not body and exits.is_empty():
		return 1.0
	# Refine only fully blocked samples. Each pass tests just the new directions.
	var total := first_count
	while total <= 64:
		var count := total if total == first_count else total / 2
		var shift := 0 if total == first_count else 64 / total
		var mask := _exit_mask(exits, count, shift)
		var free := 0
		for i in count:
			if mask & (1 << i):
				continue
			if not body or not _blocked(at, directions[i * (64 / count) + shift]):
				free += 1
		if free > 0 or first_count == 4:
			return float(free) / total
		total *= 2
	return 0.0

func query(at: Vector3, mask: BuildMask) -> bool:
	pads.clear()
	exits.clear()
	deliveries.clear()
	turned.clear()
	corners.clear()
	wet.clear()
	cliff = Rect2()
	dig = Rect2()
	var why := Facility.placement_error(game, at, mask._team, Facility.Kind.FACTORY)
	var value := _fraction(at) if why.is_empty() else 0.0
	var cell := Vector2i((Vector2(at.x, at.z) - mask._origin) / BuildMask.CELL_M)
	values[cell.x + cell.y * mask._n] = roundi(value * 255.0)
	return value > 0.0

# Reuse exact samples outside changed facility footprints. Other inputs
# (base coverage, roads, terrain) can affect the whole region.
var _states := {}
var _pending: Array

func cache_key(side: int) -> int:
	var net = game.supply
	# A work order can be a mine or a repair. Only trench geometry affects a shed.
	var tr: TrenchNet = game.trench
	var context := [side, tr.cells.keys(), tr.carves]
	for stroke in tr.strokes.values():
		context.append_array([stroke.id, stroke.dug])
	for building in game.arena.buildings:
		if building.fallen:
			context.append(building.rect)
	for f in net.fobs:
		if is_instance_valid(f):
			context.append_array([f.get_instance_id(), f.team, f.built, f.hp > 0, f.global_transform])
	if game.arena.plan != null:
		context.append(game.arena.plan.roads.hash())
	var facilities := {}
	for f: Facility in net.facilities:
		if not is_instance_valid(f):
			continue
		var rect := f.footprint_rect()
		var area := rect.grow(sqrt(reach2))
		if f.kind == Facility.Kind.FACTORY:
			# Existing exit against a new pad, or new exit against an existing pad.
			var p := Vector2(f.global_position.x, f.global_position.z)
			area = area.merge(Rect2(p, Vector2.ZERO).grow(sqrt(reach2) + pad_half * sqrt(2.0)))
		facilities[f.get_instance_id()] = [area, f.kind, f.global_transform]
	_pending = [hash(context), facilities]
	return hash(_pending)

func changes(side: int) -> Array[Rect2]:
	var old: Array = _states.get(side, [])
	_states[side] = _pending
	var regions: Array[Rect2] = []
	if old.is_empty() or old[0] != _pending[0]:
		return regions
	for pair in [[old[1], _pending[1]], [_pending[1], old[1]]]:
		for id in pair[0]:
			if pair[0][id] != pair[1].get(id):
				regions.append(pair[0][id][0])
	return regions
