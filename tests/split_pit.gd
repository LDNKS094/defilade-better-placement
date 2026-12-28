const Tool = CommandLayer.Tool
const PIT_REPORT := "user://split-pit-"
var pit_api

func split_setup(api) -> bool:
	pit_api = api
	api.register_battle_action("pit_finish", _pit_finish)
	return api.where() == "battle"

func _pit_state(world: Node, pit: TankPit) -> Dictionary:
	var walls := []
	for id: int in pit._boxes:
		var box: Dictionary = world.arena.boxes[id]
		walls.append([box.center, box.size, box.get("_bf_part", {}).get("basis", Basis.IDENTITY)])
	var cuts: Array = Array(pit._bf_cuts) if "_bf_cuts" in pit else []
	var nav := []
	for box in world.trench.nav_blocks():
		if box is Dictionary and box.get("at", Vector3.INF).distance_to(pit.global_position) < 20:
			nav.append([box.get("at"), box.get("size"), box.get("basis")])
	return {"axis": pit.global_basis.z, "carve": pit.carve, "cells": Array(pit.site_cells),
		"cuts": cuts, "registered": cuts.all(func(cut): return world.trench.carves.has(cut)),
		"walls": walls, "nav": nav, "built": pit.built}

func _pit_finish(payload: Dictionary) -> void:
	var world: Node = pit_api.get_game()
	var pit := world.net_game.obj(int(payload.id)) as TankPit
	var result := {"error": "Missing battle pit or work context"}
	if pit != null and NetWorks.outer(world):
		var before := _pit_state(world, pit)
		var tr: TrenchNet = world.trench
		var keys: Array = []
		for cell in pit.site_cells:
			if tr.works.has(cell):
				tr.works[cell].done = true
				keys.append(cell)
		if not keys.is_empty():
			NetWorks.root(world, tr.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])
			var centre := Vector2(pit.global_position.x, pit.global_position.z)
			var line := PackedVector2Array([centre + Vector2(16, -8), centre + Vector2(16, 8)])
			var stroke: int = tr.plan_stroke(line, 0, Vector2.RIGHT, pit.team)
			if tr.strokes.has(stroke):
				tr.dig_stroke_now(stroke)
				result = {"error": "", "before": before, "after": _pit_state(world, pit), "stroke": stroke}
	var file := FileAccess.open(PIT_REPORT + "tmp", FileAccess.WRITE)
	file.store_var(result)
	file.flush()
	file.close()
	if DirAccess.rename_absolute(PIT_REPORT + "tmp", PIT_REPORT + "done") != OK:
		push_error("Cannot publish pit result")

func _pit_vertices() -> PackedVector3Array:
	var result := PackedVector3Array()
	for node in get_tree().root.find_children("*", "Node", true, false):
		if not node is WorkFootprint:
			continue
		var mesh = node.get("mesh")
		if mesh is Mesh:
			for surface in mesh.get_surface_count():
				var arrays: Array = mesh.surface_get_arrays(surface)
				if not arrays.is_empty() and arrays[Mesh.ARRAY_VERTEX] != null:
					result.append_array(arrays[Mesh.ARRAY_VERTEX])
	return result

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	var c: CommandLayer = g.command
	var base := Vector3.INF
	for fob in g.supply.fobs:
		if fob.team == c.team:
			base = fob.global_position
	if not base.is_finite():
		return "Missing allied base"
	var bp = c.get("_bf_placement")
	c.build_mode = true
	c.tool = Tool.TANKPIT
	var at := Vector3.INF
	for radius in range(28, 128, 8):
		for step in range(24):
			var delta := Vector2.RIGHT.rotated(step * TAU / 24.0) * radius
			c.set("_test_ground", base + Vector3(delta.x, 0, delta.y))
			var point := c._area_at()
			if point.is_finite() and bp._pit.check_site(c, point, PI / 4, bp._collision.solid_boxes) == "":
				at = point
				break
		if at.is_finite():
			break
	if not at.is_finite() or not bp._sync():
		return "No legal oblique pit site"
	bp._anchor = at
	c.set("_pit_press", at)
	c.set("_test_ground", at + Vector3(10, 0, 10))
	bp._update_direction(true)
	var axis := Vector3(1, 0, 1).normalized()
	if not bp._direction.is_equal_approx(axis):
		return "Ctrl drag did not produce the oblique direction"
	c.set("_pit_face", axis)
	c._pit_motion()
	if not c.get("_pit_face").is_equal_approx(axis) or not is_equal_approx(c._pit_yaw(), PI / 4):
		return "Native pit motion changed the BP drag yaw"
	c.set("_test_ground", at)
	if c._area_error(at, PI / 4) != "" or c._area_error(Vector3(99999, 0, 0), PI / 4) != "OFF MAP":
		return "Oblique preflight did not allow and reject"
	var count: int = g.pits.size()
	bp._commit()
	if g.pits.size() != count:
		return "Oblique pit created locally before replay"
	for frame in 360:
		await wait_frames(1)
		if g.pits.size() > count:
			break
	if g.pits.size() != count + 1:
		return "Oblique pit did not replay"
	var pit: TankPit = g.pits.back()
	if not pit.has_method("_bf_opening") or not pit.global_basis.z.is_equal_approx(Vector3(1, 0, 1).normalized()):
		return "Window pit did not adopt the stock radian yaw"
	await wait_frames(20)
	var vertices := _pit_vertices()
	print("PROBE pit opening vertices=", vertices.size(), " yaw=", rad_to_deg(pit.rotation.y))
	if vertices.size() != 54:
		return "Oblique construction indicator absent or duplicated"
	var before := _pit_state(g, pit)
	var id: int = g.net_game.id_of(pit)
	if not pit_api.in_battle("pit_finish", {"id": id}):
		return "Could not request native DONE"
	for frame in 420:
		await wait_frames(1)
		if not FileAccess.file_exists(PIT_REPORT + "done"):
			continue
		var file := FileAccess.open(PIT_REPORT + "done", FileAccess.READ)
		var report: Dictionary = file.get_var()
		if report.error != "":
			return str(report.error)
		if not pit.built or not g.trench.strokes.has(int(report.stroke)):
			continue
		var after := _pit_state(g, pit)
		if before != report.before or after != report.after:
			return "PIT creation or completion diverged"
		if after.cuts.is_empty() or not after.registered or after.walls.is_empty() or after.nav.is_empty():
			return "Missing wall boxes, cuts or nav blocks"
		print("PROBE pit id=", id, " cuts=", after.cuts.size(), " walls=", after.walls.size(), " nav=", after.nav.size(), " dug=", report.stroke)
		return await _native_pit(c, base)
	return "Missing completed PIT replay"

func _native_pit(c: CommandLayer, base: Vector3) -> String:
	c.build_mode = true
	c.tool = Tool.TANKPIT
	c.set("_pit_press", Vector3.INF)
	c.set("_pit_face", Vector3.RIGHT)
	var site := Vector3.INF
	for radius in range(36, 160, 8):
		for step in range(24):
			var delta := Vector2.RIGHT.rotated(step * TAU / 24.0) * radius
			c.set("_test_ground", base + Vector3(delta.x, 0, delta.y))
			var at := c._area_at()
			if at.is_finite() and c._area_error(at, PI / 2).is_empty():
				site = c.get("_test_ground")
				break
		if site.is_finite():
			break
	if not site.is_finite():
		return "No stock four-way pit site"
	c.set("_test_ground", site)
	var count: int = g.pits.size()
	c._net_commit()
	if g.pits.size() != count:
		return "Stock pit created locally before replay"
	for frame in 360:
		await wait_frames(1)
		if g.pits.size() > count:
			break
	if g.pits.size() != count + 1:
		return "Stock pit did not replay once"
	var pit: TankPit = g.pits.back()
	if pit.has_method("_bf_opening") or not pit.global_basis.z.is_equal_approx(Vector3.RIGHT):
		return "Stock cardinal geometry changed"
	await wait_frames(20)
	var vertices := _pit_vertices()
	if vertices.size() != 228:
		return "Stock cardinal construction indicator should have 228 vertices: " + str(vertices.size())
	print("PROBE stock cardinal pit id=", g.net_game.id_of(pit), " vertices=", vertices.size())
	return ""
