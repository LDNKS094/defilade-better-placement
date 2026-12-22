extends FobBunker

const FOB_SETUP := """
func setup(world: Node, supply: Node, side: int, location: Vector3) -> void:
	_bf_begin_setup()
	super.setup(world, supply, side, location)

func _build_site() -> void:
	if dug != null:
		dug = _bf_bunker.new(self)
	elif hesco != null:
		hesco = _bf_hesco.new(self, og)
		_bf_offsets = FobDoors.offs(self)
	super._build_site()

var _bf_slice: Callable
var _bf_bunker: GDScript
var _bf_hesco: GDScript
var _bf_offsets: Array[Vector3] = []

var _bf_overlap: Callable

func _bf_spacing(footprint: Rect2, gap: float) -> bool:
	return _bf_overlap.call(self, footprint, traffic_rect().grow(gap))

# OutpostLink returns [mouth, outward normal, search start, cost].
func _bf_heads(heads: Array) -> Array:
	var centre := Vector2(global_position.x, global_position.z)
	var angle := -global_rotation.y
	for head: Array in heads:
		head[0] = centre + (head[0] - centre).rotated(angle)
		head[1] = head[1].rotated(angle)
		head[2] = centre + (head[2] - centre).rotated(angle)
	return heads

var _bf_choices := {}
var _bf_extra := []

func _bf_local_gate(offset: Vector3) -> Vector3:
	for local in _bf_offsets:
		if offset.distance_squared_to(local) < 0.000001:
			return local
	return Vector3.INF

func _bf_gate(offset: Vector3) -> Vector3:
	for local in _bf_offsets:
		if offset.distance_squared_to(global_basis * local) < 0.000001:
			return offset
	var key := _bf_local_gate(offset)
	return global_basis * key if key.is_finite() else offset

func set_door(offset: Vector3) -> void:
	var key := _bf_local_gate(offset)
	if _bf_choices.has(key):
		var entry: Dictionary = _bf_choices[key]
		if not entry.is_empty():
			super.set_door(entry.offset)
	else:
		super.set_door(_bf_gate(offset))
	_bf_clear_gates()

func _bf_clear_gates() -> void:
	_bf_choices.clear()
	_bf_extra.clear()

func delivery_point() -> Vector3:
	var point := super.delivery_point()
	if hesco == null or _door != Vector3.INF:
		return point
	return to_global(point - global_position)
"""

var _pieces: Array

func _init(base: Node3D) -> void:
	super(base)
	_pieces = parts(centre)
	var origin := Vector2(centre.x, centre.z)
	var angle := -base.global_rotation.y
	for piece: Array in _pieces:
		var line: PackedVector2Array = piece[0]
		for i in line.size():
			line[i] = origin + (line[i] - origin).rotated(angle)
		piece[2] = piece[2].rotated(angle)

func _stroke_of(k: int) -> int:
	var line: PackedVector2Array = _pieces[k][0]
	var strokes: Dictionary = game.trench.strokes
	for id: int in strokes:
		var path: PackedVector2Array = strokes[id].line
		if path.size() >= 2 and path[0].distance_squared_to(line[0]) < 0.0001 and path[1].distance_squared_to(line[1]) < 0.0001:
			return id
	return 0

func _plan(k: int, tr) -> int:
	if _dug[k] == 1:
		return 0
	_dug[k] = 1
	if tr == null or tr.runs == null or _stroke_of(k) != 0:
		return 0
	var piece: Array = _pieces[k]
	var line: PackedVector2Array = piece[0]
	if k >= 4:
		line = _trim_exit(tr, line)
		if line.size() < 2:
			return 0
	return tr.plan_stroke(line, piece[1], piece[2], team, {"fob_trench": true})

func _turned(point: Vector3) -> Vector3:
	return fob.to_global(point - centre)

func _local(point: Vector3) -> Vector2:
	var offset := fob.to_local(point)
	return Vector2(offset.x, offset.z)

func _on_piece(point: Vector3, k: int) -> bool:
	return super._on_piece(centre + fob.to_local(point), k)

func bars(point: Vector2, slack: float) -> bool:
	var offset := _local(Vector3(point.x, 0, point.y))
	return super.bars(Vector2(centre.x, centre.z) + offset, slack)

func open_over(point: Vector3) -> bool:
	return super.open_over(centre + fob.to_local(point))

func roof_hit(a: Vector3, b: Vector3) -> bool:
	if not built or fallen or not Bunker.shelter_on:
		return false
	var box := AABB(Vector3(-HALF - 0.1, ROOF_UNDER, -HALF - 0.1),
		Vector3(2 * HALF + 0.2, TOP - ROOF_UNDER + 0.3, 2 * HALF + 0.2))
	var hit = box.intersects_segment(fob.to_local(a), fob.to_local(b))
	if hit == null or super.open_over(centre + hit):
		return false
	roof_hit_point = fob.to_global(hit)
	return true

func nav_blocks() -> Array:
	var blocks := super.nav_blocks()
	for block: Dictionary in blocks:
		block.at = _turned(block.at)
		block.basis = fob.global_basis * block.basis
	return blocks

func lanes() -> Array:
	var paths := super.lanes()
	for path: Dictionary in paths:
		path.a = _turned(path.a)
		path.b = _turned(path.b)
	return paths

func floor_spots() -> PackedVector3Array:
	var spots := super.floor_spots()
	for i in spots.size():
		spots[i] = _turned(spots[i])
	return spots

func _make_slots() -> void:
	super._make_slots()
	for slot in _slots:
		slot.position = _turned(slot.position)
		slot.normal = fob.global_basis * slot.normal
		slot.brace_at = _turned(slot.brace_at)
		slot.mount_at = _turned(slot.mount_at)
		slot.mass_lip = _turned(slot.mass_lip)
		slot.mass_crown = _turned(slot.mass_crown)

func _men_down(late: bool) -> int:
	var moved := 0
	for unit in game.near(centre, HALF * 1.5):
		if not is_instance_valid(unit) or unit.dead:
			continue
		if late and (unit.stowed() or unit.below or unit.traversing_trench() or unit.traversing_ladder()
				or unit.vault_committed() or unit.ragdoll_driving() or unit.blast_helpless()
				or unit.being_dragged or unit.carrier != null):
			continue
		var p := fob.to_local(unit.global_position)
		var distance := maxf(absf(p.x), absf(p.z))
		var in_earth := late and distance < RING_IN - 0.15 and p.y > -DEPTH - 1
		if distance > HALF + 0.3 or (p.y < -0.5 and not in_earth):
			continue
		var limit := RING_C - 0.6
		if absf(p.x) >= absf(p.z):
			p.x = RING_C if p.x > 0 else -RING_C
			p.z = clampf(p.z, -limit, limit)
		else:
			p.z = signf(p.z) * RING_C
			p.x = clampf(p.x, -limit, limit)
		p.y = -DEPTH + 0.05
		unit.global_position = fob.to_global(p)
		if late:
			unit.velocity = Vector3.ZERO
			unit.reset_physics_interpolation()
		moved += 1
	return moved

func _register() -> void:
	var size := Vector3(HALF - DOOR_HW, ROOF_UNDER, WALL)
	for k in 4:
		var basis := fob.global_basis * Basis(_side_t(k), Vector3.UP, _side_n(k))
		for sign_x: float in [-1.0, 1.0]:
			var at := centre + basis * Vector3(sign_x * (DOOR_HW + HALF) * 0.5, 0, HALF - WALL * 0.5)
			for box: AABB in fob.get("_bf_slice").call(at, basis, size, 0.3):
				var id: int = game.arena.add_box(box.get_center(), box.size, null, {"phantom": true, "walk": false})
				if id >= 0:
					game.arena.boxes[id]["bunker"] = true
					_boxes.append(id)
