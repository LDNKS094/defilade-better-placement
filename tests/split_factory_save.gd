func _capture_saved_factory_mode(observed: Array) -> void:
	if not observed.is_empty() or SaveGame.pending.is_empty():
		return
	var world: Dictionary = SaveGame.pending.world
	var game_record: Dictionary = world.objs[world.game]
	observed.append(game_record.get("m", {}).get("bp_free_rotation"))

func _roundtrip_split_factory(factory: Facility, axis: Vector3, battle_mode: Dictionary) -> String:
	if not battle_mode.has_saved_mode or battle_mode.saved_mode != true or g.has_meta("bp_free_rotation"):
		return "Expected only the battle process to mark the split match mode"
	var at := factory.global_position
	var gate := factory.vehicle_exit_point()
	var before := _battle_built_state(factory, axis)
	var old_command_id: int = g.command.get_instance_id()
	var settings = g.command._bf_placement._api

	if not await pause_split_save():
		return "The native SoloSplit pause did not settle"
	var slot = SaveStore.new_slot_id()
	var saved: Dictionary = await SaveGame.save_now(g, slot, "SoloSplit rotation regression")
	if not saved.ok:
		return "Native split save failed: " + str(saved)
	print("PROBE split factory save id=", slot, " battle_mode=", battle_mode.saved_mode,
		" window_metadata=false objects=", saved.get("objects", 0))

	settings.set_setting("free_rotation", false)
	if settings.get_setting("free_rotation", true) != false or g.command._bf_free_rotation != true:
		return "Could not set the opposite isolated default before loading"

	# The runner samples the raw record before BP can default a missing mode.
	var observed := []
	Engine.set_meta("test_split_factory_pending", _capture_saved_factory_mode.bind(observed))
	var problem: String = await SaveGame.load_game(g, slot)
	if not problem.is_empty():
		Engine.remove_meta("test_split_factory_pending")
		return "Native split save could not be loaded: " + problem

	for frame in 1500:
		await wait_frames(1)
		g = factory_api.get_game()
		if not is_instance_valid(g) or not is_instance_valid(g.command):
			continue
		if g.command.get_instance_id() == old_command_id or not SaveGame.pending.is_empty():
			continue
		if is_instance_valid(g.supply) and not g.supply.facilities.is_empty():
			break
	await wait_frames(60)
	Engine.remove_meta("test_split_factory_pending")

	if observed != [true]:
		return "Wrong original mode in the pending save: " + str(observed)
	if (not is_instance_valid(g) or not is_instance_valid(g.command)
			or g.command.get_instance_id() == old_command_id or factory_api.where() != "both"
			or g.command.get_meta("test_role", "") != "LOCAL"):
		return "Native load did not build a fresh LOCAL command"
	if (g.command.get("_bf_free_rotation") != true or not g.has_meta("bp_free_rotation")
			or g.get_meta("bp_free_rotation") != true or settings.get_setting("free_rotation", true) != false
			or not g.map.has_method("_bf_solid") or not g.cover.has_method("_bf_hits")
			or not g.command.has_method("_bf_oblique_pit") or not g.command.call("_bf_oblique_pit", PI / 4.0)):
		return "Loaded command, map, cover or pit mode did not follow the save"
	for restored: Facility in g.supply.facilities:
		if restored.kind != Facility.Kind.FACTORY or not restored.global_position.is_equal_approx(at):
			continue
		var after := _battle_built_state(restored, axis)
		if (not restored.has_method("_bf_on_lane") or not restored.vehicle_exit_point().is_equal_approx(gate)
				or not is_equal_approx(after.yaw, before.yaw) or after != before):
			return "Restored factory changed geometry or marks: " + str(after)
		print("PROBE split factory restored pending=", observed[0], " role=LOCAL command=",
			g.command._bf_free_rotation, " map=true cover=true oblique_pit=true default=",
			settings.get_setting("free_rotation", true), " yaw=", rad_to_deg(restored.rotation.y),
			" exit=", restored.vehicle_exit_point(), " boxes=", after.boxes, " roots=", after.roots)
		return ""
	return "The saved 45-degree factory was not rebuilt"

func pause_split_save() -> bool:
	# SoloSplit accepts a save once its native pause handshake has settled.
	if not is_instance_valid(g.pause_menu):
		g._open_pause_menu()
	if not g.pause_menu.is_open:
		g.pause_menu.open()
	for frame in 1500:
		if is_instance_valid(SoloSplit.i) and SoloSplit.i._froze:
			break
		await wait_frames(1)
	return is_instance_valid(SoloSplit.i) and SoloSplit.i._froze
