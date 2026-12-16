extends CommandLayer

# Same surface rules as TrenchNet.can_place_surface, with indexed obstacles.
# Wall placement ignores other walls. Mines can use the native box query.
func _bf_grid_clear(cell: Vector2i) -> bool:
	var wall := tool == Tool.CWALL
	var t := trench
	if wall and (game.walls == null or game.walls.has(cell)):
		return false
	if not t.in_bounds(cell) or t.cells.has(cell) or t.works.has(cell) or t.wire.has(cell) or t.mines.has(cell) or t.traps.has(cell):
		return false
	var w := t.centre_of(cell)
	var r := TrenchNet.CELL * 0.5
	if absf(w.x) > t.half - TrenchNet.CELL or absf(w.z) > t.half - TrenchNet.CELL:
		return false
	if Terraces.on and Terraces.rock_near(w, TrenchNet.CELL * 0.75):
		return false
	if t._carve_near(w, r) or not t._runs_clear(cell, TrenchNet.RUNS_SURFACE_CLEAR):
		return false
	if ((wall or not t.mines_on_road) and t._on_way(w)) or t._on_point(w, r):
		return false
	if not wall:
		return not t._box_near(w, r)
	var arena: Arena = game.arena
	var skip_dead := t.dead_box_fix()
	for id in arena._near_boxes(w, r, arena.boxes.size()):
		var box: Dictionary = arena.boxes[id]
		if box.get("wall", false) or (skip_dead and box.get("dead", false)):
			continue
		var pos: Vector3 = box.center
		var size: Vector3 = box.size
		if absf(w.x - pos.x) < size.x * 0.5 + r and absf(w.z - pos.z) < size.z * 0.5 + r:
			return false
	return true
