func _bf_crossing_brush(kind: int) -> bool:
	return (brush_active() and not _erasing and TrenchBrush.is_line(kind)
		and is_instance_valid(trench) and trench.has_method("_bf_crossing_window"))

func _remake_brush(preview := true) -> void:
	if _brush_raw.size() < 2 or not _bf_crossing_brush(_brush_kind):
		super._remake_brush(preview)
		return
	var bounds := Rect2(_brush_raw[0], Vector2.ZERO)
	for p in _brush_raw:
		bounds = bounds.expand(p)
	if not preview and not TrenchFit.old:
		# Outpost ground can change without changing the fitter's native counts.
		_fit().begin()
	var previous = trench._bf_crossing_context
	trench._bf_crossing_context = trench._bf_crossing_window(bounds)
	super._remake_brush(preview)
	trench._bf_crossing_context = previous

func _ghost_brush(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if _dragging or TrenchFit.old or not _bf_crossing_brush(_brush_kind):
		super._ghost_brush(v, n, cl)
		return
	var at := _ground_under_mouse()
	if not at.is_finite():
		super._ghost_brush(v, n, cl)
		return
	var previous = trench._bf_crossing_context
	trench._bf_crossing_context = trench._bf_crossing_window(Rect2(Vector2(at.x, at.z), Vector2.ZERO))
	super._ghost_brush(v, n, cl)
	trench._bf_crossing_context = previous
