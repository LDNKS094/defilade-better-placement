extends TrenchNet

class CrossingWindow:
	var _bounds: Rect2
	var _ground: OutpostLink.Ground

	func _init(bounds: Rect2) -> void:
		_bounds = bounds

	func shut(world: Node, at: Vector2, radius: float) -> bool:
		var probe := Rect2(at, Vector2.ZERO).grow(radius + 0.001)
		if _ground == null or not _bounds.encloses(probe):
			# Snapping and fitting may test beyond the raw stroke.
			_bounds = _bounds.merge(probe).grow(8.0)
			_ground = OutpostLink.Ground.new(world, _bounds)
		return _ground.shut(at, radius)

var _bf_crossing_context: CrossingWindow

func _bf_crossing_window(bounds: Rect2) -> CrossingWindow:
	return CrossingWindow.new(bounds)

func _on_way(w: Vector3, r := CELL * 0.5) -> bool:
	var on_road := super._on_way(w, r)
	if not on_road or _bf_crossing_context == null:
		return on_road
	# blocked_at passes road clearance minus the graded road shoulder.
	return _bf_crossing_context.shut(game, Vector2(w.x, w.z), r + WAY_SHOULDER)
