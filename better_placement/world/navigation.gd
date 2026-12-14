extends TacticalMap

var _bf_slice: Callable
var _bf_roots: Array[Dictionary] = []
var _bf_remaining: Array

# Keep Arena strips for sight and rectangular queries. One root owns physics, cover and navigation.
func _bf_solid(arena: Arena, at: Vector3, turn: Basis, size: Vector3, step: float,
		opts: Dictionary, mat: Material = null, add: Callable = Callable()) -> Array[int]:
	var ids: Array[int] = []
	var rects: Array[Rect2] = []
	var flags := opts.duplicate()
	flags.walk = false
	var block := {"at": at, "basis": turn, "size": size,
		"_bf_inverse": turn.inverse(), "_bf_bounds": _oriented_bounds(at, turn, size)}
	for part: AABB in _bf_slice.call(at, turn, size, step):
		var mid := part.get_center()
		var id: int = add.call(arena, mid, part.size, flags) if add.is_valid() else arena.add_box(mid, part.size, mat, flags)
		if id < 0:
			push_error("[better_placement] Arena rejected %s at %s" % [part.size, mid])
			continue
		var b: Dictionary = arena.boxes[id]
		b["_bf_part"] = block
		var span := Vector2(b.size.x, b.size.z)
		rects.append(Rect2(Vector2(b.center.x, b.center.z) - span * 0.5, span))
		if ids.is_empty():
			b["_bf_rects"] = rects
			_bf_roots.append(b)
			var body := b.body as StaticBody3D
			if body != null:
				body.transform = Transform3D(turn, at + Vector3.UP * size.y * 0.5)
				var shape := body.get_child(0) as CollisionShape3D
				(shape.shape as BoxShape3D).size = size
			flags.body = false
			flags.slots = false
		ids.append(id)
	return ids

# A navigation query may precede the removal notification. Only open_rects consumes dead roots.
func _bf_append_blocks(blocks: Array) -> void:
	for b in _bf_roots:
		if not b.dead:
			blocks.append(b._bf_part)

# Native open_rects rounds its scan inward. A cell exactly one radius away
# can be included by _block_oriented but missed by the inverse grid conversion.
func open_rects(rects: Array, boxes: Array[Dictionary]) -> void:
	if rects.is_empty() or _bf_roots.is_empty():
		super.open_rects(rects, boxes)
		return
	var region: Rect2 = rects[0]
	for rect: Rect2 in rects:
		region = region.merge(rect)
	region = region.grow(SOLDIER_RADIUS + CELL)
	var removed := {}
	for b in _bf_roots:
		if b.dead:
			for rect in b._bf_rects:
				removed[rect] = true
			b.erase("_bf_rects")
		elif region.intersects(b._bf_part._bf_bounds):
			_bf_remaining.append(b._bf_part)
	if not removed.is_empty():
		_bf_roots = _bf_roots.filter(func(b): return not b.dead)
		rects = rects.duplicate()
		for i in rects.size():
			if removed.has(rects[i]):
				rects[i] = rects[i].grow(0.0001)
	super.open_rects(rects, boxes)
	_bf_remaining.clear()

func _breach_boxes(boxes: Array[Dictionary], lo: Vector3, hi: Vector3,
		padding: float, sight: bool) -> Array[Dictionary]:
	var near := super._breach_boxes(boxes, lo, hi, padding, sight)
	if not sight:
		var area := Rect2(lo.x, lo.z, hi.x - lo.x, hi.z - lo.z).grow(padding)
		for b in _bf_remaining:
			if area.intersects(b._bf_bounds):
				near.append({"walk": false, "_bf_block": b})
	return near

func _still_solid(p: Vector3, boxes: Array[Dictionary], r: float) -> bool:
	if super._still_solid(p, boxes, r):
		return true
	for b in boxes:
		if b.has("_bf_block"):
			var wall: Dictionary = b._bf_block
			var q: Vector3 = wall._bf_inverse * (p - wall.at)
			var dx := maxf(absf(q.x) - wall.size.x * 0.5, 0.0)
			var dz := maxf(absf(q.z) - wall.size.z * 0.5, 0.0)
			if dx * dx + dz * dz < r * r:
				return true
	return false
