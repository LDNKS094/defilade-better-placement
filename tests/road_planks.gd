const ROAD_PLANK_KIND := FrontWorks.Kind.FIRE


func road_plank_fob(bp, net: SupplyNet) -> Fob:
	var saved_tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(net, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = net.build_fob(Vector3(-300, 0, 0), g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = saved_tool
	if f != null:
		f._raise()
	return f


func road_plank_fixture(network, net: SupplyNet, f: Fob, tr: TrenchNet) -> Dictionary:
	var path: PackedVector3Array = net.haul_path(f)
	if path.size() < 2:
		return {}
	var entry := Vector2(path[0].x, path[0].z)
	var door := Vector2(path[-1].x, path[-1].z)
	var side := (entry - door).normalized().orthogonal()
	var ground := OutpostLink.Ground.new(g)
	var bounds := Rect2(Vector2.ONE * -tr.half, Vector2.ONE * tr.half * 2.0)
	var clearance := TrenchBrush.width_of(ROAD_PLANK_KIND) * 0.5 + 0.4
	for offset: float in [32.0, -32.0, 48.0, -48.0, 16.0, -16.0, 64.0, -64.0]:
		var points := PackedVector2Array([
			door.lerp(entry, 0.25) + side * offset,
			door.lerp(entry, 0.55) + side * offset,
		])
		var candidate: Dictionary = network.preview(f, points)
		if candidate.is_empty() or candidate.path == path:
			continue
		for road: TownPlan.Road in candidate.roads.slice(0, candidate.editable_count):
			if road.a.distance_to(road.b) < 12.0:
				continue
			var across: Vector2 = (road.b - road.a).normalized().orthogonal() * 12.0
			for weight: float in [0.5, 0.25, 0.75]:
				var at: Vector2 = road.a.lerp(road.b, weight)
				if not net.off_supply_road(Vector3(at.x, 0.0, at.y), 0.0):
					continue
				var line := PackedVector2Array([at - across, at + across])
				if not OutpostLink.roads_under(ground, line).is_empty():
					continue
				var clear := true
				for i in range(25):
					var point := line[0].lerp(line[1], float(i) / 24.0)
					if (not bounds.has_point(point) or ground.shut(point, clearance)
							or tr.runs.sdf(point.x, point.y) <= clearance):
						clear = false
						break
				if clear:
					return {"points": points, "line": line, "at": at}
	return {}


func road_plank_hit(roads: Array, line: PackedVector2Array, near: Vector2) -> Vector2:
	var closest := Vector2.INF
	var distance := INF
	for road: TownPlan.Road in roads:
		for i in range(1, line.size()):
			var hit = Geometry2D.segment_intersects_segment(road.a, road.b, line[i - 1], line[i])
			if hit != null and near.distance_squared_to(hit) < distance:
				closest = hit
				distance = near.distance_squared_to(hit)
	return closest


func road_plank_near_line(at: Vector2, line: PackedVector2Array) -> bool:
	for i in range(1, line.size()):
		if at.distance_to(Geometry2D.get_closest_point_to_segment(at, line[i - 1], line[i])) <= 0.05:
			return true
	return false


func road_plank_zones(line: PackedVector2Array) -> Array:
	var result := []
	var planks = RoadPlanks.of(g)
	if planks != null:
		for zone in planks.zones:
			if road_plank_near_line(zone.a, line) and road_plank_near_line(zone.b, line):
				result.append(zone)
	return result


func road_plank_over(at: Vector2) -> bool:
	var planks = RoadPlanks.of(g)
	return planks != null and planks.over(at)


func road_plank_unique(zones: Array) -> bool:
	for i in zones.size():
		var a = zones[i]
		for j in i:
			var b = zones[j]
			if ((a.a.distance_to(b.a) <= 0.05 and a.b.distance_to(b.b) <= 0.05)
					or (a.a.distance_to(b.b) <= 0.05 and a.b.distance_to(b.a) <= 0.05)):
				return false
	return true


func road_plank_apply(network, net: SupplyNet, f: Fob, points: PackedVector2Array) -> bool:
	var candidate: Dictionary = network.preview(f, points)
	return not candidate.is_empty() and network.apply(f, candidate) and net.haul_path(f) == candidate.path


func road_plank_crossing_shape(roads: Array, line: PackedVector2Array, at: Vector2) -> Array:
	var shape := []
	for road: TownPlan.Road in roads:
		if road_plank_hit([road], line, at).is_finite():
			shape.append([road.a, road.b, road.width, road.kind, road.link])
	return shape


func road_plank_remote_points(network, f: Fob, line: PackedVector2Array, at: Vector2) -> PackedVector2Array:
	var route: Dictionary = network.current(f)
	var shape := road_plank_crossing_shape(route.roads, line, at)
	if shape.is_empty():
		return PackedVector2Array()
	var ends: PackedInt32Array = network.waypoint_ends(route.roads, route.points, route.editable_count)
	if ends.size() != route.points.size():
		return PackedVector2Array()
	var remote_points := PackedVector2Array()
	var slot := 0
	for i in route.editable_count:
		var road: TownPlan.Road = route.roads[i]
		var mid: Vector2 = (road.a + road.b) * 0.5
		if mid.distance_to(at) > 24.0 and road.a.distance_to(road.b) >= 4.0:
			var side: Vector2 = (road.b - road.a).normalized().orthogonal()
			for offset: float in [4.0, -4.0, 8.0, -8.0]:
				var points: PackedVector2Array = route.points.duplicate()
				points.insert(slot, mid + side * offset)
				var candidate: Dictionary = network.preview(f, points)
				if (not candidate.is_empty() and candidate.path != route.path
						and road_plank_crossing_shape(candidate.roads, line, at) == shape):
					remote_points = points
					break
		if not remote_points.is_empty():
			break
		if slot < ends.size() and i == ends[slot]:
			slot += 1
	return remote_points


func road_plank_battle_damage(network, net: SupplyNet, f: Fob, line: PackedVector2Array, zone) -> String:
	var at: Vector2 = (zone.a + zone.b) * 0.5
	var margin: float = 0.05 - zone.hw
	var route: Dictionary = network.current(f)
	var shape := road_plank_crossing_shape(route.roads, line, at)
	var remote_points := road_plank_remote_points(network, f, line, at)
	if remote_points.is_empty():
		return "Battle damage: no remote edit preserved the crossing roads"

	var planks = RoadPlanks.of(g)
	if zone.broken or not planks.over(at, margin):
		return "Battle damage: need an intact plank at the blast point"
	g.on_explosion(Vector3(at.x, 0.0, at.y), f.team, Vector3.UP, 1.0, ExplosionFX.Kind.HEAVY_ARTILLERY, 8.0)
	if not zone.broken or planks.over(at, margin):
		return "Battle damage: blast did not break the crossing plank"
	if not road_plank_apply(network, net, f, remote_points):
		return "Battle damage: could not commit the remote route edit"
	await wait_frames(2)
	var edited: Dictionary = network.current(f)
	if edited.path == route.path or road_plank_crossing_shape(edited.roads, line, at) != shape:
		return "Battle damage: the edit did not change only the route away from the crossing"
	if RoadPlanks.of(g).over(at, margin):
		return "Battle damage: editing a different road repaired the broken crossing plank"
	return ""


func road_plank_case(network, net: SupplyNet, f: Fob, tr: TrenchNet, dig_first: bool) -> String:
	var label := "dig then route" if dig_first else "stake then route then dig"
	var site := road_plank_fixture(network, net, f, tr)
	if site.is_empty():
		return "%s: no exclusive detour site" % label
	var points: PackedVector2Array = site.points
	var line: PackedVector2Array = site.line
	var front := (line[1] - line[0]).normalized().orthogonal()
	var id := tr.plan_stroke(line, ROAD_PLANK_KIND, front, f.team, {"hand": 1})
	if id == 0:
		return "%s: could not stake FIRE trench" % label
	var stroke: TrenchNet.Stroke = tr.strokes[id]
	if (stroke.dug_count() != 0 or not road_plank_zones(stroke.line).is_empty()
			or road_plank_over(site.at)):
		return "%s: staking on clear ground produced planks or a cut" % label
	if dig_first:
		tr.dig_stroke_now(id)
		if (stroke.dug_count() == 0 or not road_plank_zones(stroke.line).is_empty()
				or road_plank_over(site.at)):
			return "%s: digging before a road produced planks or failed to cut" % label

	if not road_plank_apply(network, net, f, points):
		return "%s: could not commit a fresh route" % label
	await wait_frames(2)
	var link: Dictionary = net.links[f.get_instance_id()]
	var hit := road_plank_hit(link.roads, stroke.line, site.at)
	if not hit.is_finite():
		return "%s: committed route missed the trench" % label
	if not dig_first:
		if (stroke.dug_count() != 0 or not road_plank_zones(stroke.line).is_empty()
				or road_plank_over(hit)):
			return "%s: routing across a stake laid planks before digging" % label
		tr.dig_stroke_now(id)
		await wait_frames(2)
	var zones := road_plank_zones(stroke.line)
	if (stroke.dug_count() == 0 or tr.runs.sdf(hit.x, hit.y) > 0.0 or zones.is_empty()
			or not road_plank_over(hit) or not road_plank_unique(zones)):
		return "%s: crossing lacked a dug trench and unique plank coverage" % label

	var zone_count := zones.size()
	var boards := RoadPlanks.of(g, false)
	if dig_first:
		boards.zones.append(zones[-1])
	var cleared := PackedVector2Array()
	if not road_plank_apply(network, net, f, cleared):
		return "%s: could not withdraw the route" % label
	if dig_first:
		if road_plank_zones(stroke.line).size() != zone_count + 1 or boards.zones[-1] != zones[-1]:
			return "%s: ambiguous withdrawal mutated boards" % label
		boards.zones.pop_back()
		if not tr.call(&"_bf_boards_pending"):
			return "%s: ambiguous crossing was not scheduled for retry" % label
		net.call(&"_bf_sync_road_changes", null)
	await wait_frames(2)
	link = net.links[f.get_instance_id()]
	if (road_plank_hit(link.roads, stroke.line, hit).is_finite()
			or not road_plank_zones(stroke.line).is_empty() or road_plank_over(hit)
			or tr.strokes.get(id) != stroke or tr.runs.sdf(hit.x, hit.y) > 0.0):
		return "%s: withdrawal retained the crossing or planks, or removed the trench" % label

	if dig_first:
		if not road_plank_apply(network, net, f, points):
			return "%s: could not reapply the route" % label
		await wait_frames(2)
		link = net.links[f.get_instance_id()]
		var rejoined := road_plank_hit(link.roads, stroke.line, hit)
		zones = road_plank_zones(stroke.line)
		if (not rejoined.is_finite() or not road_plank_over(rejoined)
				or zones.size() != zone_count or not road_plank_unique(zones)):
			return "%s: reapplying lost coverage or duplicated planks" % label
		var damage_error := await road_plank_battle_damage(network, net, f, stroke.line, zones[-1])
		if not damage_error.is_empty():
			return damage_error
		if not road_plank_apply(network, net, f, cleared):
			return "%s: could not withdraw the reapplied route" % label
		await wait_frames(2)
		if not road_plank_zones(stroke.line).is_empty() or road_plank_over(rejoined):
			return "%s: second withdrawal left planks" % label

	print("PROBE road-planks ", label, " zones=", zone_count)
	return ""


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null or bp._route_network == null:
		return "Missing active Better Placement route network"
	var net: SupplyNet = g.supply
	var tr: TrenchNet = g.command.trench
	if net == null or tr == null or tr.runs == null:
		return "Missing supply or trench systems"
	var f := road_plank_fob(bp, net)
	if f == null or not f.built or f.house != null or net.haul_path(f).size() < 2:
		return "Need the completed field FOB at (-300, 0, 0) with a native route"
	var error := await road_plank_case(bp._route_network, net, f, tr, true)
	if not error.is_empty():
		return error
	return await road_plank_case(bp._route_network, net, f, tr, false)
