# Shared APPDATA is confined to this fixture. Only the window drives the menu.
const ROLE_REPORT := "user://split-role.json"
var split_api

func split_setup(api) -> bool:
	split_api = api
	api.register_battle_action("check_role", _battle_role)
	return api.where() == "battle"

func _role_error(game, expected: String) -> String:
	if split_api.is_online_mp() or not split_api.is_solo_split_active() or split_api.where() != expected:
		return "Unexpected live role " + split_api.where()
	for node in [game.command, game.supply, game.arena, game.map]:
		var role: String = node.get_meta("test_role", "missing")
		if role != expected.to_upper():
			return "%s entered as %s, expected %s" % [node.name, role, expected]
	if game.supply.get("_bf_route_search") != null:
		return "Route editing enabled in split mode"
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
				return report.error
	return "Battle role report missing"
