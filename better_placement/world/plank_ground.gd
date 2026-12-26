extends TrenchNet

const PLANK_STROKE_BOUNDS := &"_bp_plank_stroke_bounds"


class ActivePlankGround extends OutpostLink.Ground:
	# OutpostLink.roads_under samples with this pad.
	const ROAD_SPAN_PAD := 0.15

	var _active_roads: Array[TownPlan.Road] = []

	func _init(world: Node, bounds: Rect2, roads: Array) -> void:
		super(world, bounds.grow(ROAD_SPAN_PAD))
		var sample_bounds := bounds.grow(ROAD_SPAN_PAD)
		for segment: TownPlan.Road in roads:
			var road_bounds := Rect2(segment.a, segment.b - segment.a).abs()
			if road_bounds.grow(segment.width * 0.5).intersects(sample_bounds, true):
				_active_roads.append(segment)

	func road(p: Vector2, pad: float) -> bool:
		for segment in _active_roads:
			var reach := segment.width * 0.5 + pad
			if reach < 0.0:
				continue
			var nearest := Geometry2D.get_closest_point_to_segment(p, segment.a, segment.b)
			if p.distance_squared_to(nearest) <= reach * reach:
				return true
		return false


func _bf_stroke_bounds(s: Stroke) -> Rect2:
	if s.has_meta(PLANK_STROKE_BOUNDS):
		return s.get_meta(PLANK_STROKE_BOUNDS)
	var line: PackedVector2Array = s.line
	if line.is_empty():
		return Rect2()
	var bounds := Rect2(line[0], Vector2.ZERO)
	for i in range(1, line.size()):
		bounds = bounds.expand(line[i])
	s.set_meta(PLANK_STROKE_BOUNDS, bounds)
	return bounds


func _bf_road_spans(s: Stroke) -> PackedVector2Array:
	if s.line.size() < 2 or not is_instance_valid(game.supply):
		return PackedVector2Array()
	var roads: Array = game.supply.call("_bf_active_roads")
	var ground := ActivePlankGround.new(game, _bf_stroke_bounds(s), roads)
	return PackedVector2Array(OutpostLink.roads_under(ground, s.line))
