# Shared APPDATA is confined to this fixture. Only the window drives the menu.
const ROLE_REPORT := "user://split-role.json"
var split_api

func split_setup(api) -> bool:
	split_api = api
	api.register_battle_action("check_role", _battle_role)
	api.register_battle_action("dig", _dig)
	return api.where() == "battle"

func _role_error(game, expected: String) -> String:
	if split_api.is_online_mp() or not split_api.is_solo_split_active() or split_api.where() != expected:
		return "Unexpected live role " + split_api.where()
	for node in [game.command, game.supply, game.arena, game.map]:
		var role: String = node.get_meta("test_role", "missing")
		if role != expected.to_upper():
			return "%s entered as %s, expected %s" % [node.name, role, expected]
	if expected == "battle" and (game.command.has_method("_bf_placing") or game.arena.has_signal("_bf_box_changed")):
		return "Preview hooks on battle process"
	if (game.supply.get("_bf_route_search") == null
			or game.supply.has_method("_bf_publish_route_changes")):
		return "Unexpected split route or trench hooks"
	return ""

func _battle_role(_request: Dictionary) -> void:
	var file := FileAccess.open(ROLE_REPORT, FileAccess.WRITE)
	file.store_string(JSON.stringify({"error": _role_error(split_api.get_game(), "battle")}))
	file.close()

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	if not is_instance_valid(g.supply) or g.supply.fobs.size() < 2:
		return "Initial FOB replay missing"
	var problem := _role_error(g, "window")
	if not problem.is_empty():
		return problem
	if not split_api.in_battle("check_role", {}):
		return "Could not request battle role"
	for frame in 600:
		await wait_frames(1)
		if FileAccess.file_exists(ROLE_REPORT):
			var report = JSON.parse_string(FileAccess.get_file_as_string(ROLE_REPORT))
			if report is Dictionary:
				if report.error == "":
					print("PROBE role window and battle confirmed at entry and after replay")
				return report.error if report.error != "" else await _preview_case()
	return "Battle role report missing"

func _dig(request: Dictionary) -> void:
	var tr = split_api.get_game().trench
	var centre: Vector2 = request.centre
	var offset := Vector2(16, 0)
	var id: int = tr.plan_stroke(PackedVector2Array([centre - offset, centre, centre + offset]),
			0, Vector2.DOWN, request.team)
	if tr.strokes.has(id):
		tr.dig_stroke_now(id)

func _preview_case() -> String:
	var c = g.command
	if not c.has_method("_bf_draw_models") or c.has_method("_bf_managed") or not c.get("_bf_window_preview"):
		return "Window command hooks"
	var bp = c._bf_placement
	if bp._route_editor == null or not g.arena.has_signal("_bf_box_changed"):
		return "Window overlay dependencies"
	c._test_ground = g.supply.fobs[0].global_position + Vector3(0, 0, -85)
	c.build_mode = true
	c.tool = CommandLayer.Tool.FOB
	await wait_frames(90)
	c._refresh_ghost()
	var model = bp._preview._model
	var b = c.build_mask
	if not is_instance_valid(model) or not model.is_visible_in_tree() or not b._active or not b._pass.is_visible_in_tree():
		return "FOB model or range not shown"
	var strokes: int = g.trench.strokes.size()
	var centre := Vector2(c._test_ground.x, c._test_ground.z)
	if not split_api.in_battle("dig", {"centre": centre, "team": c.team}):
		return "Could not request trench"
	for frame in 300:
		await wait_frames(1)
		if g.trench.strokes.size() > strokes and not b._dirty and not b._walking:
			break
	if g.trench.strokes.size() <= strokes or not b._pass.is_visible_in_tree():
		return "Trench replay or range missing"
	c.tool = CommandLayer.Tool.OUTPOST
	await wait_frames(60)
	if not b._active or b._tool != c.tool or (is_instance_valid(model) and model.is_visible_in_tree()):
		return "Tool switch did not replace FOB preview"
	c.build_mode = false
	c._test_ground = Vector3.INF
	await wait_frames(30)
	if b._pass.is_visible_in_tree():
		return "Range still visible outside build mode"
	print("PROBE role window model, range and tool change confirmed")
	c._test_ground = g.supply.fobs[0].global_position + Vector3(0, 0, -85)
	c.build_mode = true
	c.tool = CommandLayer.Tool.FOB
	await wait_frames(90)
	c._refresh_ghost()
	model = bp._preview._model
	if (not c.build_mode or not is_instance_valid(model) or not model.is_visible_in_tree()
			or not b._active or not b._pass.is_visible_in_tree()):
		return "Build mode, FOB model or range missing before leaving match"
	print("PROBE leaving match with FOB model and range visible")
	return await _leave_match(c.get_instance_id(), bp)

func _press_quit_to_menu() -> bool:
	var menu: Node = g.pause_menu
	if not menu.is_open:
		return false
	for button in menu.find_children("*", "Button", true, false):
		if button.is_visible_in_tree() and not button.disabled and button.text == "QUIT TO MAIN MENU":
			print("EA_TEST click QUIT TO MAIN MENU")
			button.pressed.emit()
			return true
	return false

func _leave_match(command_id: int, bp: Node) -> String:
	if not await press("MENU"):
		return "Missing battle HUD button: MENU"
	await wait_frames(1)
	if not _press_quit_to_menu():
		return "Missing stock quit action in the pause menu"
	for frame in 600:
		await wait_frames(1)
		if split_api.is_in_match() or is_instance_id_valid(command_id):
			continue
		await wait_frames(30)
		if split_api.is_in_match():
			return "Did not stay in the main menu"
		var command_left := is_instance_valid(bp._command)
		var model_left := is_instance_valid(bp._preview._model)
		if command_left or model_left or bp._command_role != bp.Role.DISABLED:
			return "After returning to menu: command=%s model=%s role=%s" % [
				command_left, model_left, bp.Role.keys()[bp._command_role]]
		print("PROBE returned to menu, command and model released, role disabled")
		return ""
	return "Match did not return to menu"
