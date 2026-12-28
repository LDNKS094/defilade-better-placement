extends WorkFootprint

var _bf_native_pits := false

func _collect(t: TrenchNet, who: int, cell: Vector2i, seen: Dictionary,
		fills: Array[Callable], edges: Array[Callable]) -> void:
	var meta: Dictionary = t.works[cell].get("meta", {})
	if _bf_draw_pit(meta):
		meta["bare"] = true
		return
	var first := fills.size()
	var border := edges.size()
	super._collect(t, who, cell, seen, fills, edges)
	if fills.size() == first:
		return
	if meta.has("pit"):
		return
	var site := _site_node(meta) as Node3D
	if site == null or not (site.has_method("_bf_begin_setup") or site.has_meta("_bf_work_site") or meta.has("tower")):
		return
	meta["bare"] = true
	var basis := site.global_basis
	var pivot := site.global_position
	var turn := Transform3D(basis, pivot - basis * pivot)
	for i in range(first, fills.size()):
		fills[i] = _bf_turn.bind(fills[i], turn)
	for i in range(border, edges.size()):
		edges[i] = _bf_turn.bind(edges[i], turn)

func _bf_turn(draw: Callable, turn: Transform3D) -> void:
	var first := _v.size()
	draw.call()
	for i in range(first, _v.size()):
		_v[i] = turn * _v[i]

func _draw_kept(t: TrenchNet, who: int) -> void:
	super._draw_kept(t, who)
	_bf_pits(t, who)

func _draw_all(t: TrenchNet, who: int) -> void:
	super._draw_all(t, who)
	_bf_pits(t, who)

func _bf_draw_pit(meta: Dictionary) -> bool:
	if not meta.has("pit"):
		return false
	if not _bf_native_pits:
		return true
	return is_instance_id_valid(meta.pit) and instance_from_id(meta.pit).has_method("_bf_opening")

func _bf_pits(t: TrenchNet, who: int) -> void:
	var seen := {}
	for cell: Vector2i in t.works:
		var work: Dictionary = t.works[cell]
		var meta: Dictionary = work.get("meta", {})
		if not _bf_draw_pit(meta) or meta.has("repair") or seen.has(meta.pit):
			continue
		var team := int(work.get("team", 0))
		if who >= 0 and team != who:
			continue
		seen[meta.pit] = true
		var pit := instance_from_id(meta.pit) as TankPit
		if not is_instance_valid(pit) or pit.built:
			continue
		var sum := 0.0
		for c: Vector2i in pit.site_cells:
			sum += t.work_progress(c) if t.staked(c) else 1.0
		var done := snappedf(clampf(sum / maxi(1, pit.site_cells.size()), 0.0, 1.0), STEP)
		var rim := TankPit.WALL + TankPit.BERM_T
		var width := TankPit.BAY_WIDE + 2.0 * rim
		var rect := Rect2(-width * 0.5, -pit.bay_len * 0.5 - pit.ramp_len,
			width, pit.bay_len + pit.ramp_len + rim)
		var col := accent(team)
		_bf_turn(_rect_fill.bind(rect, done, col), pit.global_transform)
		_bf_turn(_rect_edges.bind(rect, [true, true, true, true], col), pit.global_transform)
