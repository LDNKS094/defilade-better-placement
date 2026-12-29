# Include split crossing helpers
var routes_api

func split_setup(api) -> bool:
	routes_api = api
	api.register_battle_action("routes_fixture", _route_fixture)
	api.register_battle_action("crossing_snapshot", _battle_snapshot)
	api.register_battle_action("crossing_dig", _battle_dig)
	api.register_battle_action("crossing_outpost", _battle_outpost)
	api.register_battle_action("crossing_blast", _battle_blast)
	return api.where() == "battle"

func _publish_crossing(key: String, data: Dictionary) -> void:
	var path := "user://crossing-" + key
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	file.store_var(data)
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		push_error("Could not publish " + path)

func _read_crossing(key: String) -> Dictionary:
	var path := "user://crossing-" + key
	for frame in 480:
		if FileAccess.file_exists(path):
			return FileAccess.open(path, FileAccess.READ).get_var()
		await wait_frames(1)
	return {}

func _crossing_state(world: Node, id: int) -> Dictionary:
	var s: TrenchNet.Stroke = world.trench.strokes.get(id)
	if s == null:
		return {}
	var zones := []
	var planks: RoadPlanks = RoadPlanks.of(world, false)
	if planks != null:
		for zone in planks.zones:
			if road_plank_near_line(zone.a, s.line) and road_plank_near_line(zone.b, s.line):
				zones.append([zone.a, zone.b, zone.hw, zone.broken])
	return {"line": s.line, "spans": s.get_meta("bp_road_spans", PackedVector2Array()),
		"dug": s.dug.duplicate(), "zones": zones, "outpost": s.has_meta("bp_crossing_outpost")}

func _battle_snapshot(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var state := _crossing_state(world, request.id)
	var f := world.net_game.obj(request.fob) as Fob if request.fob > 0 else null
	if f != null:
		state["haul"] = world.supply.haul_path(f)
	_publish_crossing(request.key, state)

func _paired_crossing(key: String, id: int, f: Fob = null) -> Dictionary:
	var fob: int = g.net_game.id_of(f) if f != null else 0
	if not routes_api.in_battle("crossing_snapshot", {"key": key, "id": id, "fob": fob}):
		return {}
	var battle := await _read_crossing(key)
	var window := _crossing_state(g, id)
	if f != null:
		window["haul"] = g.supply.haul_path(f)
	if window.is_empty() or battle != window:
		print("PROBE split crossings mismatch ", key, " battle=", battle, " window=", window)
		return {}
	print("PROBE split crossings ", key, " id=", id, " dug=", window.dug.count(1),
		" spans=", window.spans, " boards=", window.zones.size(),
		" broken=", window.zones.filter(func(row): return row[3]).size(), " parity=true")
	return window

func _battle_dig(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	world.trench.dig_stroke_now(request.id)

func _dig_crossing(id: int) -> bool:
	if routes_api.where() == "both":
		g.trench.dig_stroke_now(id)
	elif not routes_api.in_battle("crossing_dig", {"id": id}):
		return false
	for frame in 360:
		var s: TrenchNet.Stroke = g.trench.strokes.get(id)
		if s != null and s.dug_count() == s.spans.size():
			return true
		await wait_frames(1)
	return false

func _draw_crossing(line: PackedVector2Array) -> int:
	var c: CommandLayer = g.command
	c.build_mode = true
	c.tool = CommandLayer.Tool.TRENCH
	c._brush_style = CommandLayer.BRUSH_STRAIGHT
	c._brush_kind = CROSSING_KIND
	crossing_fit(c, line)
	if not c._brush_ok or c._brush_lines.size() != 1:
		print("PROBE split crossings window fit failed pieces=", c._brush_lines.size())
		return 0
	var known: Array = g.trench.strokes.keys()
	c._commit()
	if routes_api.where() == "both":
		var added: Array = g.trench.strokes.keys().filter(func(id): return id not in known)
		return added[0] if added.size() == 1 else 0
	if g.trench.strokes.keys() != known:
		return 0
	for frame in 420:
		var added: Array = g.trench.strokes.keys().filter(func(id): return id not in known)
		if not added.is_empty():
			return added[0] if added.size() == 1 else 0
		await wait_frames(1)
	return 0

func _apply_crossing_route(f: Fob, points: PackedVector2Array) -> bool:
	var bp = g.command._bf_placement
	return await _apply_crossing_edit(f, bp._route_network.preview(f, points))

func _apply_crossing_edit(f: Fob, edit: Dictionary) -> bool:
	var bp = g.command._bf_placement
	if edit.is_empty() or not bp._route_network.apply(f, edit):
		return false
	var seq: int = bp._split_routes._waiting_seq
	return seq > 0 and await _wait_reply(bp._split_routes) and g.supply.get_meta("bp_route_last_applied", 0) == seq

func _battle_blast(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var at: Vector3 = request.at
	if request.get("crush", false):
		world.crush_terrain(at, 3.0, 5.0)
	else:
		world.on_explosion(at, world.command.team, Vector3.UP, 1.0, ExplosionFX.Kind.HEAVY_ARTILLERY, 8.0)

func _damage_crossing(f: Fob, id: int, before: Dictionary) -> String:
	var network = g.supply._bf_route_network
	var zone: Array = before.zones[before.zones.size() >> 1]
	var at: Vector2 = (zone[0] + zone[1]) * 0.5
	var remote := road_plank_remote_points(network, f, before.line, at)
	if remote.is_empty():
		return "Could not find an edit away from the crossing"
	if not Outpost.live.is_empty():
		return "Ordinary damage needs the no-Outpost control"
	var impact := Vector3(at.x, 0.0, at.y)
	if not routes_api.in_battle("crossing_blast", {"at": impact, "crush": true}):
		return "Could not trigger native CRUSH"
	await wait_frames(60)
	var crushed := await _paired_crossing("crush-control", id, f)
	if crushed.is_empty() or crushed.zones != before.zones:
		return "Original CRUSH exclusion changed"
	if not routes_api.in_battle("crossing_blast", {"at": impact}):
		return "Could not trigger original explosion"
	await wait_frames(90)
	var broken := await _paired_crossing("broken", id, f)
	if broken.is_empty() or not broken.zones.any(func(row): return row[3]):
		return "Original explosion without an Outpost did not break ordinary planks on both peers"
	if not await _apply_crossing_route(f, remote):
		return "Could not submit edit away from broken boards"
	var edited := await _paired_crossing("broken-remote-edit", id, f)
	if edited.is_empty() or edited.haul == broken.haul or edited.zones != broken.zones:
		return "Remote route edit changed or repaired damaged boards"
	return ""

func _route_case(f: Fob, dig_first: bool) -> String:
	var network = g.supply._bf_route_network
	var site := road_plank_fixture(network, g.supply, f, g.trench)
	if site.is_empty():
		return "No exclusive road detour for the trench fixture"
	var key := "dug-first" if dig_first else "staked-first"
	var id := await _draw_crossing(site.line)
	if id <= 0:
		return key + " did not replay a single untouched trench stake"
	var staked := await _paired_crossing(key + "-stake", id, f)
	if staked.is_empty() or not staked.spans.is_empty() or not staked.zones.is_empty():
		return key + " started on a road or placed boards early"
	if dig_first and not await _dig_crossing(id):
		return "Could not excavate before changing route"
	if not await _apply_crossing_route(f, site.points):
		return key + " route edit failed"
	var routed := await _paired_crossing(key + "-route", id, f)
	if routed.is_empty() or routed.spans.is_empty() or routed.zones.is_empty() == dig_first:
		return key + " wrong board timing after changing route"
	if not dig_first and not await _dig_crossing(id):
		return "Delayed excavation did not complete"
	var after := await _paired_crossing(key + "-dug", id, f)
	if after.is_empty() or after.zones.is_empty() or not road_plank_unique(road_plank_zones(after.line)):
		return key + " had missing or duplicate crossing boards"
	if dig_first:
		var damage_error := await _damage_crossing(f, id, after)
		if not damage_error.is_empty():
			return damage_error
	else:
		var shared_error := await _shared_coverage(f, id, after)
		if not shared_error.is_empty():
			return shared_error
	if not await _apply_crossing_route(f, PackedVector2Array()):
		return key + " route withdrawal failed"
	var cleared := await _paired_crossing(key + "-withdrawn", id, f)
	if (cleared.is_empty() or not cleared.zones.is_empty() or not cleared.spans.is_empty()
			or cleared.dug != after.dug or cleared.line != after.line):
		return key + " withdrawal did not remove only the boards"
	return ""

func _shared_coverage(f: Fob, id: int, before: Dictionary) -> String:
	var net: SupplyNet = g.supply
	var network = net._bf_route_network
	var other := await _build_route_fob(f.global_position + Vector3(-45, 0, 30))
	var upstream: Fob = net.links[f.get_instance_id()].get("to")
	if other == null or not await _apply_crossing_edit(other, network.preview_upstream(other, upstream)):
		return "Could not prepare a second route for shared road coverage"
	var route: Dictionary = network.current(f)
	var line: PackedVector2Array = before.line
	var mid := line[0].lerp(line[-1], 0.5)
	var join := {}
	for i in route.editable_count:
		var road: TownPlan.Road = route.roads[i]
		if road_plank_hit([road], line, mid).is_finite():
			break
		var point := road.b
		var preview: Dictionary = network.preview_join(other, PackedVector2Array([point]), 0, f, point, i)
		if not preview.is_empty() and road_plank_hit(preview.roads, line, mid).is_finite():
			join = preview
			break
	if join.is_empty() or not await _apply_crossing_edit(other, join):
		return "Could not arrange actual shared road through the crossing"
	if not road_plank_hit(network.current(other).roads, line, mid).is_finite():
		return "Joined road did not contribute crossing coverage"
	var shared := await _paired_crossing("common-coverage", id, f)
	if shared.is_empty() or shared.zones != before.zones:
		return "Second route duplicated or altered existing boards"
	var detach: Dictionary = network.preview_upstream(other, null)
	if (detach.is_empty() or road_plank_hit(detach.roads, line, mid).is_finite()
			or not await _apply_crossing_edit(other, detach)):
		return "Could not withdraw only the second route from the shared crossing"
	var remaining := await _paired_crossing("common-coverage-after-leave", id, f)
	if remaining.is_empty() or remaining.zones != shared.zones:
		return "Leaving a shared route removed boards still covered by the original"
	return ""

func _battle_outpost(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var f := world.net_game.obj(request.id) as Fob
	var at: Vector3 = world.command.op_place().snap(f.global_position + Vector3(0, 0, 40))
	var post: Fob = world.supply.build_outpost(at, f.team, Vector2.DOWN, f)
	if post == null or post.outpost == null or post.outpost.link == null:
		_publish_crossing("native-post", {"id": 0})
		return
	_publish_crossing("native-post", {"id": world.net_game.id_of(post), "stroke": post.outpost.link.sid})

func _outpost_case(f: Fob) -> String:
	if not routes_api.in_battle("crossing_outpost", {"id": g.net_game.id_of(f)}):
		return "Could not request original OUTPOST and connection"
	var report := await _read_crossing("native-post")
	if report.get("id", 0) <= 0:
		return "No legal native OUTPOST fixture"
	var post: Fob
	for frame in 360:
		post = g.net_game.obj(report.id) as Fob
		if post != null and post.outpost != null and post.outpost.link != null:
			break
		await wait_frames(1)
	if post == null or post.outpost == null or post.outpost.link == null or post.outpost.link.sid != report.stroke:
		return "Native Outpost connector did not replay"
	var staked := await _paired_crossing("outpost-staked", report.stroke, f)
	if staked.is_empty() or not staked.outpost or staked.spans.is_empty() or not staked.zones.is_empty():
		return "Invalid native Outpost stake state"
	if not await _dig_crossing(report.stroke):
		return "Could not excavate the original Outpost connector"
	var dug := await _paired_crossing("outpost-dug", report.stroke, f)
	if dug.is_empty() or dug.zones.is_empty() or not road_plank_unique(road_plank_zones(dug.line)):
		return "Native Outpost dug connector lacked boards or duplicated them"
	var zone: Array = dug.zones[dug.zones.size() >> 1]
	var at: Vector2 = (zone[0] + zone[1]) * 0.5
	if not routes_api.in_battle("crossing_blast", {"at": Vector3(at.x, 0.0, at.y)}):
		return "Could not trigger original Outpost explosion"
	await wait_frames(90)
	var damaged := await _paired_crossing("outpost-blast", report.stroke, f)
	if (damaged.is_empty() or damaged.zones.size() != dug.zones.size()
			or not damaged.zones.any(func(row): return row[3])
			or not road_plank_unique(road_plank_zones(damaged.line))):
		return "Native Outpost explosion failed or duplicated boards"
	return ""

func probe() -> String:
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	var gtr: TrenchNet = g.trench
	var line := crossing_fixture(g.arena.way, gtr)
	if line.is_empty():
		return "Missing legal road crossing"
	var mid := line[0].lerp(line[-1], 0.5)
	var at := Vector3(mid.x, 0.0, mid.y)
	var c: CommandLayer = g.command
	c.build_mode = true
	c.tool = CommandLayer.Tool.TRENCH
	c._brush_kind = FrontWorks.Kind.PIT
	var pit := crossing_range(c, at, false, "PIT on road")
	if not pit.is_empty():
		return pit
	c._brush_kind = CROSSING_KIND
	var fire := crossing_range(c, at, true, "FIRE on road")
	if not fire.is_empty():
		return fire
	var id := await _draw_crossing(line)
	if id <= 0:
		return "Native window FIRE commit did not replay one full stroke"
	var staked := await _paired_crossing("stock-road-staked", id)
	if (staked.is_empty() or staked.spans.is_empty() or not staked.zones.is_empty()
			or staked.line[0].distance_to(line[0]) > 2.0 or staked.line[-1].distance_to(line[-1]) > 2.0):
		return "Battle FIRE re-fit did not preserve both banks or laid planks before digging"
	if not await _dig_crossing(id):
		return "Could not dig ordinary stroke across stock road"
	var full := await _paired_crossing("stock-road-dug", id)
	if full.is_empty() or full.zones.is_empty() or not road_plank_unique(road_plank_zones(full.line)):
		return "Dug ordinary road crossing had no boards or duplicated them"
	var f := await _build_route_fob(Vector3(-300, 0, 0))
	if f == null:
		return "No FOB for route cases"
	var first := await _route_case(f, true)
	if not first.is_empty():
		return first
	var post := await _outpost_case(f)
	if not post.is_empty():
		return post
	return await _route_case(f, false)
