extends TrenchNet

var _bf_trench := true

func nav_blocks() -> Array:
	var blocks := super.nav_blocks()
	game.map._bf_append_blocks(blocks)
	return blocks

func walkable_rects() -> Array:
	var rects := super.walkable_rects()
	var strips := {}
	var occupied := []
	for pit: TankPit in game.pits:
		if not is_instance_valid(pit) or not pit.blocking or not pit.is_inside_tree() or not pit.has_method("_bf_opening"):
			continue
		for cut: Rect2 in pit.get("_bf_cuts"):
			strips[cut] = true
		occupied.append(pit.carve)
	if strips.is_empty():
		return rects
	var result := rects.filter(func(r): return not strips.has(r))
	result.append_array(occupied)
	return result
