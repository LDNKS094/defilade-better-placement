func probe():
	var file := "user://bp-test.bin"
	if FileAccess.file_exists(file):
		var saved = FileAccess.open(file, FileAccess.READ).get_var()
		var problem = await SaveGame.load_game(g, saved.id)
		if problem != "":
			return problem
		await wait_frames(700)
		if not is_instance_valid(g.command.get("_bf_placement")):
			return "Placement command missing after load"
		if g.supply.facilities.size() != saved.count:
			return "Facility count changed after load"
		for building in g.supply.facilities:
			if building.kind != Facility.Kind.FACTORY or not building.global_position.is_equal_approx(saved.at):
				continue
			if not is_equal_approx(building.rotation.y, saved.yaw):
				return "Factory facing changed"
			if not building.vehicle_exit_point().is_equal_approx(saved.gate):
				return "Factory exit changed"
			var hook = building.get("_bf_register")
			if building.get_parent() != g.supply or not hook is Callable or not hook.is_valid():
				return "Factory departure hook missing"
			print("PROBE restored factory ", saved.at)
			return ""
		return "Factory missing after load"

	var c = g.command
	var bp = c.get("_bf_placement")
	var s = g.supply
	c.build_mode = true
	c.tool = CommandLayer.Tool.FACTORY
	c.build_mask.tick(0.05)
	var centre = c.build_mask._discs[0]
	var place = Vector3.INF
	for i in 625:
		var v = Vector3(centre.x + 3 * (i % 25 - 12), 0, centre.y + 3 * (i / 25 - 12))
		if c._area_error(v) == "":
			place = v
			break
	c.build_mode = false
	if not place.is_finite(): return "no location"
	bp._tool = c.tool
	get_tree().node_added.connect(bp._on_added.bind(s, Vector3.RIGHT))
	var fac = s.build_facility(place, c.team, Facility.Kind.FACTORY)
	get_tree().node_added.disconnect(bp._on_added)
	if not fac or not is_equal_approx(fac.rotation.y, PI / 2):
		return "Rotated factory setup failed"
	await wait_frames(12)
	var id = SaveStore.new_slot_id()
	var result = await SaveGame.save_now(g, id, "Better Placement")
	if not result.ok:
		return "Save failed"
	var out = FileAccess.open(file, FileAccess.WRITE)
	out.store_var({"id": id, "count": s.facilities.size(), "at": fac.global_position,
		"yaw": fac.rotation.y, "gate": fac.vehicle_exit_point()})
	out.close()
	print("PROBE saved factory ", fac.global_position)
	return ""
