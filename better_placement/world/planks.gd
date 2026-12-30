extends TrenchNet

const _BF_BOARD_MIN_LENGTH := 0.2
const _BF_BOARD_EDGE_EPSILON := 0.01
const _BF_BOARD_MATCH_EPSILON := 0.05
const _BF_BOARD_DAMAGE := &"bp_crossing_board_damage"


func _bf_blast_crossing_boards(at: Vector3, radius: float, power: float, ramming: bool) -> bool:
	var planks: RoadPlanks = RoadPlanks.of(game, false)
	if planks != null and not planks.zones.is_empty():
		RoadPlanks.blast_all(game, at, radius, power, ramming)
	# The original Outpost branch must stay closed.
	return false


func _bf_reconcile_boards(s: Stroke, old: PackedVector2Array, fresh: PackedVector2Array,
		link: OutpostLink, sections: Dictionary) -> bool:
	var outpost := link
	if link == null:
		link = OutpostLink.new()
		link.line = s.line
		link.arc = s.arc
		link.set_meta(&"bp_trench_kind", s.kind)

	var planks: RoadPlanks = RoadPlanks.of(game, false)
	var had_zones := planks != null and not planks.zones.is_empty()
	var half_width := TrenchBrush.width_of(s.kind) * 0.5 + 0.2
	var damage: PackedVector2Array = s.get_meta(_BF_BOARD_DAMAGE, PackedVector2Array()).duplicate()
	var remaining_damage := PackedVector2Array()
	var remove: Array[int] = []
	var pending: Array[Vector2i] = []
	var laid := {}
	for k in s.spans.size():
		if s.dug[k] != 1:
			continue
		var span: Vector2 = s.spans[k]
		var old_pieces := PackedVector2Array()
		var fresh_pieces := PackedVector2Array()
		for interval in fresh:
			fresh_pieces.append(_bf_board_overlap(span, interval))

		for interval in sections.get(k, old):
			var piece := _bf_board_overlap(span, interval)
			if piece.y - piece.x < _BF_BOARD_MIN_LENGTH:
				continue
			old_pieces.append(piece)
			if planks == null or _bf_board_has_piece(fresh_pieces, piece):
				continue
			var index := _bf_board_zone_index(planks, link, piece, half_width)
			if index == -2 or remove.has(index):
				return false
			if index < 0:
				continue
			var zone = planks.zones[index]
			if zone.broken:
				damage.append(piece)
			remove.append(index)

		for pi in fresh_pieces.size():
			var piece := fresh_pieces[pi]
			if piece.y - piece.x < _BF_BOARD_MIN_LENGTH:
				continue
			var key := Vector2i(pi, k)
			laid[key] = true
			var damaged := false
			for broken in damage:
				if maxf(piece.x, broken.x) < minf(piece.y, broken.y):
					damaged = true
					if not remaining_damage.has(broken):
						remaining_damage.append(broken)
			if not damaged and not _bf_board_has_piece(old_pieces, piece):
				pending.append(key)

	remove.sort()
	remove.reverse()
	for index in remove:
		_bf_remove_board_zone(planks, index)
	if had_zones and planks.zones.is_empty():
		planks.clear()
	for key in pending:
		_bf_lay_crossing(link, s.spans[key.y], fresh[key.x])

	# Remember displaced damage until the crossing no longer overlaps it.
	if not remaining_damage.is_empty():
		s.set_meta(_BF_BOARD_DAMAGE, remaining_damage)
	elif s.has_meta(_BF_BOARD_DAMAGE):
		s.remove_meta(_BF_BOARD_DAMAGE)
	if outpost != null:
		outpost.planks.assign(Array(fresh))
		outpost._laid = laid
	return true


func _bf_lay_crossing(link: OutpostLink, span: Vector2, interval: Vector2) -> void:
	var piece := _bf_board_overlap(span, interval)
	if piece.y - piece.x < _BF_BOARD_MIN_LENGTH:
		return
	RoadPlanks.lay(game, link, piece.x, piece.y,
			absf(piece.x - interval.x) < _BF_BOARD_EDGE_EPSILON,
			absf(piece.y - interval.y) < _BF_BOARD_EDGE_EPSILON)


func _bf_board_overlap(span: Vector2, interval: Vector2) -> Vector2:
	return Vector2(maxf(span.x, interval.x), minf(span.y, interval.y))


func _bf_board_has_piece(pieces: PackedVector2Array, piece: Vector2) -> bool:
	for other in pieces:
		if other.is_equal_approx(piece):
			return true
	return false


func _bf_board_zone_index(planks: RoadPlanks, link: OutpostLink, piece: Vector2,
		half_width: float) -> int:
	var a: Vector2 = link.point(piece.x)
	var b: Vector2 = link.point(piece.y)
	var index := -1
	for i in planks.zones.size():
		var zone = planks.zones[i]
		if (absf(zone.hw - half_width) <= _BF_BOARD_MATCH_EPSILON
				and a.distance_to(zone.a) <= _BF_BOARD_MATCH_EPSILON
				and b.distance_to(zone.b) <= _BF_BOARD_MATCH_EPSILON):
			if index >= 0:
				return -2  # Ambiguous ownership. Retry after the overlap clears.
			index = i
	return index


func _bf_remove_board_zone(planks: RoadPlanks, index: int) -> void:
	var zone = planks.zones[index]
	planks.zones.remove_at(index)
	if is_instance_valid(zone.body):
		zone.body.queue_free()
	for node in zone.mms:
		if is_instance_valid(node):
			node.queue_free()
