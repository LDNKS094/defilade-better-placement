# Include split route save helpers
var routes_api
var save_fixture_count := 0

func split_setup(api) -> bool:
	routes_api = api
	api.register_battle_action("routes_fixture", _save_route_fixture)
	api.register_battle_action("crossing_snapshot", _battle_snapshot)
	api.register_battle_action("crossing_dig", _battle_dig)
	api.register_battle_action("crossing_blast", _battle_blast)
	api.register_battle_action("save_route_state", _battle_save_route_state)
	return api.where() == "battle"

func _split_route_config() -> String:
	var data = JSON.parse_string(FileAccess.get_file_as_string("user://defiladese_config.json"))
	return str(data.get("battle_process", "auto")) if data is Dictionary else "missing"

func _save_route_fixture(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var known: Array = world.supply.fobs.duplicate()
	_route_fixture({"at": request.at} if request.has("at") else {})
	for f: Fob in world.supply.fobs:
		if f not in known and f.team == world.command.team and f.built:
			_publish_crossing(request.key, {"id": world.net_game.id_of(f) if world.net_game != null else 0,
				"at": f.global_position, "team": f.team})
			return
	_publish_crossing(request.key, {"error": "Native FOB fixture was refused"})

func _save_route_base(at: Vector3, initial := false) -> Fob:
	save_fixture_count += 1
	var key := "fixture-" + str(save_fixture_count)
	var request := {"key": key}
	if not initial:
		request["at"] = at
	if routes_api.where() == "window":
		if not routes_api.in_battle("routes_fixture", request):
			return null
	else:
		_save_route_fixture(request)
	var receipt := await _read_crossing(key)
	if not receipt.has("at"):
		return null
	for frame in 600:
		for f: Fob in g.supply.fobs:
			if (f.team == receipt.team and f.built and g.supply.is_live(f)
					and f.global_position.is_equal_approx(receipt.at)
					and (routes_api.where() == "both" or g.net_game.id_of(f) == receipt.id)):
				return f
		await wait_frames(1)
	return null

func _apply_save_route(f: Fob, candidate: Dictionary) -> bool:
	if routes_api.where() == "window":
		return await _apply_crossing_edit(f, candidate)
	return not candidate.is_empty() and g.supply._bf_route_network.apply(f, candidate)

func _save_route_network_state(world: Node, fobs: Array) -> Array:
	var network = world.supply._bf_route_network
	var rows := []
	for f: Fob in fobs:
		rows.append([network.split_stamp(f), world.supply.haul_path(f), f.get_meta("bp_route_edit", {})])
	return rows

func _battle_save_route_state(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var fobs := []
	for id: int in request.ids:
		var f := world.net_game.obj(id) as Fob
		if f == null:
			return
		fobs.append(f)
	_publish_crossing("save-route-parity", {"rows": _save_route_network_state(world, fobs)})

func _save_road_trench(f: Fob) -> Dictionary:
	var network = g.supply._bf_route_network
	var site := road_plank_fixture(network, g.supply, f, g.trench)
	if site.is_empty():
		return {}
	var id := await _draw_crossing(site.line)
	if id <= 0 or not await _dig_crossing(id):
		return {}
	if not await _apply_save_route(f, network.preview(f, site.points)):
		return {}
	var before := _crossing_state(g, id)
	if before.zones.is_empty():
		return {}
	var zone: Array = before.zones[before.zones.size() >> 1]
	var at: Vector2 = (zone[0] + zone[1]) * 0.5
	var impact := {"at": Vector3(at.x, 0.0, at.y)}
	if routes_api.where() == "window":
		if not routes_api.in_battle("crossing_blast", impact):
			return {}
	else:
		_battle_blast(impact)
	await wait_frames(90)
	var damaged := _crossing_state(g, id)
	if (damaged.zones.size() != before.zones.size()
			or not damaged.zones.any(func(plate): return plate[3])):
		return {}
	if routes_api.where() == "window" and (await _paired_crossing("saved-damage", id, f)).is_empty():
		return {}
	print("PROBE saved trench id=", id, " sections=", damaged.dug.count(1),
		" boards=", damaged.zones.size(), " broken=", damaged.zones.filter(func(plate): return plate[3]).size())
	return {"id": id, "fob": f.global_position, "at": site.at,
		"state": damaged, "path": g.supply.haul_path(f)}

func _save_split_routes() -> String:
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	if not is_instance_valid(g.supply) or g.supply.fobs.size() < 2 or g.supply._bf_route_network == null:
		return "Fresh save battle did not finish initial replay"
	var save_role: String = routes_api.where()
	var cfg := _split_route_config()
	if (cfg == "two" and save_role != "window") or (cfg == "one" and save_role != "both"):
		return "Save did not use the configured process role"
	var host := await _save_route_base(Vector3(-300, 0, 0), true)
	if host == null:
		return "Could not build the host for shared routes"
	var net: SupplyNet = g.supply
	var bp = g.command._bf_placement
	var network = bp._route_network
	var shared = bp._route_editor.shared
	var upstream: Fob = net.links.get(host.get_instance_id(), {}).get("to")
	# A null upstream is a real map-entry link. Keep the native host link.
	var branch_anchor := host.global_position
	if upstream == null:
		var gate: Vector3 = net.gates[host.team]
		branch_anchor += (gate - branch_anchor).normalized() * 70.0
	var branch := await _save_route_base(branch_anchor)
	if branch == null or not net.is_live(branch):
		return "Could not build the live shared branch"
	if net.links[branch.get_instance_id()].get("to") != upstream:
		if not await _apply_save_route(branch, network.preview_upstream(branch, upstream)):
			return "Could not put the shared branch on the host's original upstream"
	print("PROBE save route fixtures branch=", branch.global_position, " host=", host.global_position,
		" common_upstream=", route_save_position(upstream))

	var join := route_save_join_candidate(network, branch, host)
	if not await _apply_save_route(branch, join):
		return "Could not commit ordinary point and shared junction"
	# Move X farther along the shared tail, keeping the branch's private point.
	var moved := {}
	var installed: Dictionary = network.current(branch)
	var trunk: Dictionary = network.current(host)
	var x: Vector2 = join.points[-1]
	var past_x := false
	for i in trunk.editable_count:
		var road: TownPlan.Road = trunk.roads[i]
		if not past_x:
			past_x = road.b.distance_to(x) <= 0.05
			continue
		if road.a.distance_to(road.b) < 2.0:
			continue
		var y := road.a.lerp(road.b, 0.5)
		var points := PackedVector2Array([join.points[0], y])
		moved = network.preview_join(branch, points, 1, host, y, i, installed.editable_count - 1)
		if not moved.is_empty():
			break
	if moved.is_empty() or not await _apply_save_route(branch, moved):
		return "Could not migrate the saved junction"
	if network.current(branch).points != moved.points or moved.points[0] != join.points[0] or moved.points.has(x):
		return "Migration retained X or changed the private waypoint"
	print("PROBE saved route migration X=", x, " Y=", moved.points[-1])
	join = moved
	var crossing_base := await _save_route_base(Vector3(-420, 0, -220))
	if crossing_base == null:
		return "Could not prepare a separate FOB for the trench detour"
	var trench := await _save_road_trench(crossing_base)
	if trench.is_empty():
		return "Could not prepare the independent trench with damaged planks"
	var routes := []
	for f: Fob in [host, branch]:
		var state := route_save_snapshot(network, shared, net, f)
		state["group"] = f.get_meta("bp_route_edit", {}).duplicate(true)
		routes.append(state)
	var group: int = routes[1].group.get("join", 0)
	if (group <= 0 or not routes[0].group.get("anchors", {}).has(group)
			or routes[1].manual[1].size() != 2 or routes[1].shared[1] != PackedInt32Array([1])
			or routes[1].shared[0] != host.global_position):
		return "No valid shared host group and branch ordinary point"
	if save_role == "window":
		var ids := [g.net_game.id_of(host), g.net_game.id_of(branch)]
		if not routes_api.in_battle("save_route_state", {"ids": ids}):
			return "Could not sample authoritative routes before saving"
		var report := await _read_crossing("save-route-parity")
		if report.get("rows", []) != _save_route_network_state(g, [host, branch]):
			return "Pre-save battle and window route records differ"
		if not await pause_split_save():
			return "The native pause did not settle before saving routes"
	var slot = SaveStore.new_slot_id()
	var saved: Dictionary = await SaveGame.save_now(g, slot, "Route and crossing round trip")
	if not saved.ok:
		return "Native route save failed: " + str(saved)
	_publish_crossing("roundtrip", {"id": slot, "team": branch.team, "routes": routes,
		"witnesses": join.points, "host_points": PackedVector2Array([x]), "trench": trench, "save_role": save_role, "save_config": cfg})
	print("PROBE saved routes role=", save_role, " config=", cfg, " group=", group,
		" objects=", saved.get("objects", 0), " slot=", slot)
	return ""

func _load_split_routes() -> String:
	var saved := await _read_crossing("roundtrip")
	if saved.is_empty() or _split_route_config() != "two" or g.command != null and not g._menu_backdrop:
		return "Restore must start in a fresh menu process with the two-process setting"
	var problem: String = await SaveGame.load_game(g, saved.id)
	if not problem.is_empty():
		return "Native startup load failed: " + problem
	for frame in 1500:
		await wait_frames(1)
		g = routes_api.get_game()
		if (is_instance_valid(g.command) and is_instance_valid(g.supply) and not SaveGame.pending.is_empty()):
			continue
		if is_instance_valid(g.command) and is_instance_valid(g.supply) and not g._menu_backdrop:
			var bp = g.command.get("_bf_placement")
			if bp != null and bp._route_editor != null:
				break
	await wait_frames(45)
	if not is_instance_valid(g.command):
		return "Native load did not rebuild a command"
	var role: String = routes_api.where()
	print("PROBE routes load roles saved=", saved.save_role, "/", saved.save_config,
		" loaded=", role, "/", _split_route_config(), " command=", g.command.get_meta("test_role", ""))
	if role != "both" or g.command.get_meta("test_role", "") != "LOCAL":
		return "Unexpected process role after the native load"

	var trench: Dictionary = saved.trench
	var crossing: Fob
	for f: Fob in g.supply.fobs:
		if f.global_position.is_equal_approx(trench.fob):
			crossing = f
			break
	var restored := _crossing_state(g, trench.id)
	if crossing == null or not route_save_same_path(trench.path, g.supply.haul_path(crossing)):
		return "Independent crossing route changed after load"
	if restored != trench.state:
		print("PROBE restored trench expected=", trench.state, " actual=", restored)
		return "Saved trench geometry, boards, or damage changed after load"
	print("PROBE restored trench id=", trench.id, " boards=", restored.zones.size(),
		" broken=", restored.zones.filter(func(plate): return plate[3]).size())
	var verification := route_save_verify(saved)
	if not verification.is_empty():
		return verification
	if _crossing_state(g, trench.id) != restored:
		return "Editing the restored shared junction rebuilt or repaired independent boards"
	print("PROBE restored trench unchanged by shared-route edit")
	var network = g.supply._bf_route_network
	if not await _apply_save_route(crossing, network.preview(crossing, PackedVector2Array())):
		return "Could not withdraw the restored independent crossing route"
	var withdrawn := _crossing_state(g, trench.id)
	if (withdrawn.is_empty() or withdrawn.line != restored.line or withdrawn.dug != restored.dug
			or not withdrawn.zones.is_empty() or not withdrawn.spans.is_empty()
			or g.trench.runs.sdf(trench.at.x, trench.at.y) >= 0.0):
		return "Restored route withdrawal did not remove only the crossing boards"
	print("PROBE restored routes withdrew road boards=0 and preserved dug trench")
	return ""

func probe() -> String:
	if FileAccess.file_exists("user://crossing-roundtrip"):
		return await _load_split_routes()
	return await _save_split_routes()
