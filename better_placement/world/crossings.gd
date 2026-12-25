extends TrenchNet

const ROAD_SPANS := &"bp_road_spans"
const TRENCH_KIND := &"bp_trench_kind"


func plan_stroke(line: PackedVector2Array, kind: int, front: Vector2, team := 0,
		meta := {}) -> int:
	var id := super.plan_stroke(line, kind, front, team, meta)
	if id == 0 or not meta.has("hand") or meta.has("op_at") or not TrenchBrush.is_line(kind):
		return id

	var stroke: Stroke = strokes[id]
	var ground := OutpostLink.Ground.new(game)
	var road_spans := OutpostLink.roads_under(ground, stroke.line)
	if not road_spans.is_empty():
		stroke.set_meta(ROAD_SPANS, PackedVector2Array(road_spans))
	return id


func _dig_section(s: Stroke, k: int) -> Rect2:
	var first_dig := s.dug[k] == 0
	var rect := super._dig_section(s, k)
	if not first_dig or not s.has_meta(ROAD_SPANS):
		return rect

	var span := s.spans[k]
	var road_spans: PackedVector2Array = s.get_meta(ROAD_SPANS)
	var link := OutpostLink.new()
	link.line = s.line
	link.arc = s.arc
	link.set_meta(TRENCH_KIND, s.kind)
	for road_span in road_spans:
		var a := maxf(road_span.x, span.x)
		var b := minf(road_span.y, span.y)
		if b - a < 0.2:
			continue
		RoadPlanks.lay(game, link, a, b, absf(a - road_span.x) < 0.01, absf(b - road_span.y) < 0.01)
	return rect
