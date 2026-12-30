extends TrenchNet

const ROAD_SPANS := &"bp_road_spans"
# An ambiguous match leaves the installed spans intact until the next road sync.
# Track sections dug in the meantime with their own installed spans.
var _bf_board_retries := {}

const TRENCH_KIND := &"bp_trench_kind"
const OUTPOST_STROKE := &"bp_crossing_outpost"


func plan_stroke(line: PackedVector2Array, kind: int, front: Vector2, team := 0,
		meta := {}) -> int:
	var id := super.plan_stroke(line, kind, front, team, meta)
	var outpost := meta.has("op_at")
	if id == 0 or (not outpost and (not meta.has("hand") or not TrenchBrush.is_line(kind))):
		return id
	var s: Stroke = strokes[id]
	if outpost:
		s.set_meta(OUTPOST_STROKE, true)
		s.set_meta(ROAD_SPANS, PackedVector2Array(meta.get("op_planks", [])))
	_bf_refresh_stroke(s)
	return id


func _bf_boards_pending() -> bool:
	return not _bf_board_retries.is_empty()


func _bf_sync_crossings(changes: Array) -> void:
	for id in _bf_board_retries.keys():
		if not strokes.has(id):
			_bf_board_retries.erase(id)
		else:
			_bf_refresh_stroke(strokes[id])
	if changes.is_empty():
		return
	for s: Stroke in strokes.values():
		if not s.has_meta(ROAD_SPANS) or _bf_board_retries.has(s.id):
			continue
		var bounds: Rect2 = call(&"_bf_stroke_bounds", s)
		for changed: Rect2 in changes:
			if bounds.intersects(changed, true):
				_bf_refresh_stroke(s)
				break


func _bf_refresh_stroke(s: Stroke) -> void:
	var old_spans: PackedVector2Array = s.get_meta(ROAD_SPANS, PackedVector2Array())
	var new_spans: PackedVector2Array = call(&"_bf_road_spans", s)
	var sections: Dictionary = _bf_board_retries.get(s.id, {})
	if old_spans == new_spans and sections.is_empty():
		_bf_board_retries.erase(s.id)
		if not s.has_meta(ROAD_SPANS):
			s.set_meta(ROAD_SPANS, new_spans)
		return
	var link: OutpostLink
	if s.has_meta(OUTPOST_STROKE):
		link = _bf_crossing_outpost_link(s)
	if call(&"_bf_reconcile_boards", s, old_spans, new_spans, link, sections):
		s.set_meta(ROAD_SPANS, new_spans)
		_bf_board_retries.erase(s.id)
	else:
		_bf_board_retries[s.id] = sections


func _bf_crossing_outpost_link(s: Stroke) -> OutpostLink:
	for o: Outpost in Outpost.live:
		if not is_instance_valid(o) or o.game != game:
			continue
		var link: OutpostLink = o.link
		if is_instance_valid(link) and link.sid == s.id:
			return link
	return null


func _dig_section(s: Stroke, k: int) -> Rect2:
	var first_dig := s.dug[k] == 0
	var rect := super._dig_section(s, k)
	if not first_dig or not s.has_meta(ROAD_SPANS) or s.has_meta(OUTPOST_STROKE):
		return rect
	var road_spans: PackedVector2Array = s.get_meta(ROAD_SPANS)
	if _bf_board_retries.has(s.id):
		road_spans = call(&"_bf_road_spans", s)
		_bf_board_retries[s.id][k] = road_spans
	if road_spans.is_empty():
		return rect

	var span := s.spans[k]
	var link := OutpostLink.new()
	link.line = s.line
	link.arc = s.arc
	link.set_meta(TRENCH_KIND, s.kind)
	for road_span in road_spans:
		call(&"_bf_lay_crossing", link, span, road_span)
	return rect
