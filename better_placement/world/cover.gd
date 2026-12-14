extends CoverSystem

var _bf_boxes: Array[Dictionary]
var _bf_wall: Dictionary

func generate(boxes: Array[Dictionary], bounds: float, extra: Array = [],
		extra_points: Array = [], sliced := false) -> void:
	_bf_boxes = boxes
	super.generate(boxes, bounds, extra, extra_points, sliced)

# The first strip owns the slots, but the rebuild must see neighbours along the entire wall.
func _scope_to(hit: Array[Dictionary]) -> void:
	var expanded := hit
	for i in hit.size():
		var b := hit[i]
		if b.has("_bf_part") and b.slots and not b.dead:
			if is_same(expanded, hit):
				expanded = hit.duplicate()
			var wall: Dictionary = b._bf_part
			var span: Vector2 = wall._bf_bounds.size
			expanded[i] = b.duplicate()
			expanded[i].center = wall.at
			expanded[i].size = Vector3(span.x, wall.size.y, span.y)
	super._scope_to(expanded)

func _generate_for_box(b: Dictionary) -> void:
	if not b.has("_bf_part"):
		super._generate_for_box(b)
		return
	_bf_wall = b._bf_part
	var wall := b.duplicate()
	wall.center = _bf_wall.at
	wall.size = _bf_wall.size
	super._generate_for_box(wall)
	_bf_wall = {}

func _try_add(pos: Vector3, normal: Vector3, kind: int, lean: Vector3, hw: float,
		top := INF, edge := Vector3.INF, thick := INF, standoff := STANDOFF) -> void:
	if not _bf_wall.is_empty():
		var turn: Basis = _bf_wall.basis
		var at: Vector3 = _bf_wall.at
		pos = at + turn * (pos - at)
		normal = turn * normal
		lean = turn * lean
		if edge.is_finite():
			edge = at + turn * (edge - at)
	super._try_add(pos, normal, kind, lean, hw, top, edge, thick, standoff)

func _blocked(p: Vector3) -> bool:
	if _bf_wall.is_empty():
		return super._blocked(p)
	if not _scoped and _solid_bins_ok:
		var cell := Vector2i(floori(p.x / SOLID_BIN), floori(p.z / SOLID_BIN))
		for i in _solid_bins.get(cell, PackedInt32Array()):
			if _bf_hits(_solids[i], p):
				return true
	else:
		for s in (_scope if _scoped else _solids):
			if _bf_hits(s, p):
				return true
	return false

func _bf_hits(s: Dictionary, p: Vector3) -> bool:
	var r := SOLDIER_RADIUS
	if p.x <= s.min.x - r or p.x >= s.max.x + r or p.z <= s.min.y - r or p.z >= s.max.y + r:
		return false
	var id: int = s.id
	if id < 0 or id >= _bf_boxes.size() or not _bf_boxes[id].has("_bf_part"):
		return true
	var wall: Dictionary = _bf_boxes[id]._bf_part
	var q: Vector3 = wall._bf_inverse * (p - wall.at)
	return absf(q.x) < wall.size.x * 0.5 + r and absf(q.z) < wall.size.z * 0.5 + r
