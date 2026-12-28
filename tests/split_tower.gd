const Tool = CommandLayer.Tool
const TOWER_FOUR_WAY := false
const REPORT := "user://split-tower-"
var tower_api

func split_setup(api) -> bool:
	tower_api = api
	api.register_battle_action("tower_finish", _battle_finish)
	return api.where() == "battle"

func _tower_state(world: Node, tower: Tower) -> Dictionary:
	var boxes := []
	for id: int in tower._boxes:
		var box: Dictionary = world.arena.boxes[id]
		boxes.append([box.center - tower.global_position, box.size, box.get("tower", false)])
	return {"axis": tower.global_basis.z, "boxes": boxes, "built": tower.built,
		"tag": tower.has_meta("_bf_work_site"), "pending_tag": tower.has_meta("bp_split_tower_yaw")}

func _battle_finish(payload: Dictionary) -> void:
	var world: Node = tower_api.get_game()
	var tower := world.net_game.obj(int(payload.id)) as Tower
	var result := {"error": "Battle tower missing or native finish unavailable"}
	if tower != null and NetWorks.outer(world):
		var before := _tower_state(world, tower)
		tower.finish_now()
		result = {"error": "", "before": before, "after": _tower_state(world, tower)}
	var target := REPORT + str(payload["case"])
	var file := FileAccess.open(target + ".tmp", FileAccess.WRITE)
	file.store_var(result)
	file.flush()
	file.close()
	if DirAccess.rename_absolute(target + ".tmp", target) != OK:
		push_error("Cannot publish tower report")

func _vertices(tower: Tower) -> PackedVector3Array:
	var result := PackedVector3Array()
	for node in get_tree().root.find_children("*", "Node", true, false):
		if not node is WorkFootprint:
			continue
		var mesh = node.get("mesh")
		if not mesh is Mesh:
			continue
		for surface in mesh.get_surface_count():
			var arrays: Array = mesh.surface_get_arrays(surface)
			if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
				continue
			for vertex: Vector3 in arrays[Mesh.ARRAY_VERTEX]:
				result.append(tower.to_local(node.to_global(vertex)))
	return result

func _same_vertices(a: PackedVector3Array, b: PackedVector3Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if a[i].distance_to(b[i]) > 0.002:
			return false
	return true

func _site(c: CommandLayer, base: Vector3) -> Vector3:
	for radius in range(24, 142, 7):
		for step in range(24):
			var offset := Vector2.RIGHT.rotated(step * TAU / 24.0) * radius
			c.set("_test_ground", base + Vector3(offset.x, 0, offset.y))
			var at := c._area_at()
			if at.is_finite() and c._area_error(at).is_empty():
				return at
	return Vector3.INF

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	var c: CommandLayer = g.command
	var bp = c.get("_bf_placement")
	var base := Vector3.INF
	for fob in g.supply.fobs:
		if fob.team == c.team:
			base = fob.global_position
	if not base.is_finite() or c.get("_bf_free_rotation") == TOWER_FOUR_WAY:
		return "Missing stock base or requested tower mode"
	var first_vertices := PackedVector3Array()
	var first_boxes := []
	var case_number := 0
	for axis: Vector3 in [Vector3.RIGHT if TOWER_FOUR_WAY else Vector3(1, 0, 1).normalized(),
			Vector3.ZERO, Vector3.BACK]:
		case_number += 1
		c.build_mode = true
		c.tool = Tool.TOWER
		var at := _site(c, base)
		if not at.is_finite():
			return "No legal tower site for case %d" % case_number
		c.set("_test_ground", at)
		var count: int = g.towers.size()
		if axis == Vector3.ZERO:
			c._pit_face = Vector3.ZERO
			c._net_commit()
		else:
			if not bp._sync():
				return "Window tower rotation inactive"
			bp._anchor = at
			c.set("_test_ground", at + axis * 12.0)
			bp._update_direction(true)
			if not bp._direction.is_equal_approx(axis) or not c._area_at().is_equal_approx(at):
				return "Unexpected tower drag direction or anchor"
			bp._commit()
		if g.towers.size() != count:
			return "Tower created locally before replay"
		for frame in 360:
			await wait_frames(1)
			if g.towers.size() > count:
				break
		if g.towers.size() != count + 1:
			return "Tower did not replay once"
		var tower: Tower = g.towers.back()
		var id: int = g.net_game.id_of(tower)
		var marked := axis != Vector3.ZERO
		var expected := Vector3.BACK if not marked else axis
		if (not tower.global_basis.z.is_equal_approx(expected)
				or tower.get_meta("test_tower_event", []) != ([6, true, true] if marked else [5, false, true])):
			return "Tower creation angle or event differs for case %d: %s" % [case_number, tower.get_meta("test_tower_event", [])]
		await wait_frames(20)
		var vertices := _vertices(tower)
		if vertices.is_empty():
			return "Missing tower work footprint"
		if case_number == 1:
			first_vertices = vertices
		elif not _same_vertices(first_vertices, vertices):
			return "Tower footprint vertices fail world-to-local parity: %s/%s" % [first_vertices.size(), vertices.size()]
		var before := _tower_state(g, tower)
		if not tower_api.in_battle("tower_finish", {"id": id, "case": case_number}):
			return "Could not request native tower completion"
		var target := REPORT + str(case_number)
		var reply := {}
		for frame in 420:
			await wait_frames(1)
			if tower.built and FileAccess.file_exists(target):
				var file := FileAccess.open(target, FileAccess.READ)
				reply = file.get_var()
				break
		if reply.is_empty() or reply.error != "":
			return "Missing native tower completion: " + str(reply)
		var after := _tower_state(g, tower)
		if before != reply.before or after != reply.after or after.boxes.is_empty() or after.pending_tag:
			return "Tower state differs across processes: %s / %s" % [after, reply.after]
		if case_number == 1:
			first_boxes = after.boxes
		else:
			if after.boxes.size() != first_boxes.size():
				return "Stock occupancy box count changed"
			for i in first_boxes.size():
				if not (first_boxes[i][0] as Vector3).is_equal_approx(after.boxes[i][0]) or first_boxes[i].slice(1) != after.boxes[i].slice(1):
					return "Stock occupancy box geometry changed"
		print("PROBE tower id=", id, " yaw=", rad_to_deg(tower.rotation.y), " vertices=", vertices.size(),
			" native_boxes=", after.boxes.size(), " event=", tower.get_meta("test_tower_event"))
	return ""
