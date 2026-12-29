const CROSSING_KIND := FrontWorks.Kind.FIRE
const CROSSING_HALF_LENGTH := 15.0

func crossing_fixture(way, tr) -> PackedVector2Array:
	var ground := OutpostLink.Ground.new(g, Rect2(Vector2.ONE * -tr.half, Vector2.ONE * (2.0 * tr.half)))
	var limit := floori((tr.half - 30.0) / 8.0)
	var clearance := TrenchBrush.width_of(CROSSING_KIND) * 0.5 + 0.4
	for y in range(-limit, limit + 1):
		for x in range(-limit, limit + 1):
			var p := Vector2(x, y) * 8.0
			if not way.covers(p, 0.15 - TrenchNet.WAY_SHOULDER):
				continue
			for angle in 12:
				var along := Vector2.from_angle(PI * float(angle) / 12.0)
				if not way.covers(p - along * 9.0, 0.0) or not way.covers(p + along * 9.0, 0.0):
					continue
				var across := along.orthogonal()
				var a := p - across * CROSSING_HALF_LENGTH
				var b := p + across * CROSSING_HALF_LENGTH
				var line := PackedVector2Array([a, b])
				var intervals := OutpostLink.roads_under(ground, line)
				if intervals.size() != 1 or intervals[0].x < 4.0 or intervals[0].y > 26.0:
					continue
				var clear := true
				for i in 61:
					var q := a.lerp(b, float(i) / 60.0)
					if ground.shut(q, clearance) or tr.runs.sdf(q.x, q.y) <= clearance:
						clear = false
						break
				if clear:
					return line
	return PackedVector2Array()

func crossing_fit(c, line: PackedVector2Array):
	if not TrenchFit.old:
		c._fit().begin()
	c._brush_raw = line
	c._remake_brush()

func crossing_spans(s, intervals: Array[Vector2], k: int) -> Array[Vector2]:
	var pieces: Array[Vector2] = []
	for interval in intervals:
		var section := Vector2(maxf(interval.x, s.spans[k].x), minf(interval.y, s.spans[k].y))
		if section.y - section.x >= 0.2:
			pieces.append(section)
	return pieces

func crossing_point(s, d: float) -> Vector2:
	return TrenchBrush.point_at(s.line, s.arc, d, 0.0)

func crossing_zone_count() -> int:
	var planks = RoadPlanks.of(g)
	return 0 if planks == null else planks.zones.size()

func crossing_range(c, at: Vector3, expected: bool, label: String) -> String:
	var live = c.build_mask
	var bp = c.get("_bf_placement")
	if bp == null or live == null or not live.has_method("_sample_step") or not c.brush_active():
		return "Range sampling unavailable for " + label
	# A fresh cell centers both paths on the same road point before dragging.
	var mask = live.get_script().new()
	mask.command = c
	mask.game = g
	mask._tool = c.tool
	mask._team = c.team
	mask._brush_kind = c._brush_kind
	mask._n = 1
	mask._origin = Vector2(at.x, at.z) - Vector2.ONE * (BuildMask.CELL_M * 0.5)
	mask._cand = PackedByteArray([1])
	mask._asked = PackedByteArray([0])
	mask._px = PackedByteArray([0])
	mask._ranges = bp._range_cache.new()
	mask._ranges.capture(c, c.tool)
	mask._key = mask._ranges.key(c.tool)
	mask._sampling = bp._sampling.new()
	mask._sampling.prepare(mask, Rect2i(Vector2i.ZERO, Vector2i.ONE))
	var asked: int = mask._asked[0]
	var pixel: int = mask._px[0]
	var point: bool = mask._sampling.query(mask, at)
	mask.free()
	if asked != (2 if expected else 1) or pixel != (255 if expected else 0) or point != expected:
		return "%s range expected %s, got batch=%d/%d query=%s" % [label, expected, asked, pixel, point]
	return ""

func probe():
	var c = g.command
	var tr = c.trench
	var way = g.arena.way
	if way == null or not way.live() or tr == null or tr.runs == null:
		return "Missing Soviet City way or trench system"
	var line := crossing_fixture(way, tr)
	if line.is_empty():
		return "No clear line perpendicular to a live Soviet City way"
	var road := line[0].lerp(line[1], 0.5)
	var at := Vector3(road.x, 0.0, road.y)
	var baseline := crossing_zone_count()
	c.build_mode = true
	c.tool = CommandLayer.Tool.TRENCH
	c._brush_style = CommandLayer.BRUSH_STRAIGHT
	var fire_radius := TrenchBrush.width_of(CROSSING_KIND) * 0.5 + 0.15
	if not tr._on_way(at, fire_radius - TrenchNet.WAY_SHOULDER):
		return "Range witness missed the native FIRE road blocker"
	c._brush_kind = FrontWorks.Kind.PIT
	if not c._stamp_ok(c._stamp_at(line[0])) and not c._stamp_ok(c._stamp_at(line[1])):
		return "Native PIT stamp control lacks a clear bank"
	if c._stamp_ok(c._stamp_at(road)):
		return "Native PIT stamp accepted the road"
	var range_error := crossing_range(c, at, false, "PIT on road")
	if not range_error.is_empty():
		return range_error
	c._brush_kind = CROSSING_KIND
	range_error = crossing_range(c, at, true, "FIRE on clear road")
	if not range_error.is_empty():
		return range_error

	var box = g.arena.add_box(at, Vector3(8, 2, 8), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
	var box_seen: bool = tr._box_near(at, 0.0)
	range_error = crossing_range(c, at, false, "FIRE on boxed road")
	crossing_fit(c, line)
	var box_crossed := false
	for piece: PackedVector2Array in c._brush_lines:
		for i in piece.size() - 1:
			if Geometry2D.get_closest_point_to_segment(road, piece[i], piece[i + 1]).distance_to(road) < 3.8:
				box_crossed = true
	g.arena.remove_box(box)
	if not range_error.is_empty():
		return range_error
	if not box_seen or box_crossed:
		return "Crossing brush failed the solid box control"

	crossing_fit(c, line)
	if not c._brush_ok or c._brush_lines.size() != 1:
		return "Road divided or blocked the FIRE preview at %s" % road
	var old_ids: Array = tr.strokes.keys()
	c._commit_brush()
	var new_ids: Array = tr.strokes.keys().filter(func(id): return not old_ids.has(id))
	if new_ids.size() != 1:
		return "FIRE brush commit produced %d strokes" % new_ids.size()
	var s: TrenchNet.Stroke = tr.strokes[new_ids[0]]
	if s.kind != CROSSING_KIND or s.line[0].distance_to(line[0]) > 2.0 or s.line[-1].distance_to(line[1]) > 2.0:
		return "Committed stroke did not reach both banks"
	var ground := OutpostLink.Ground.new(g, Rect2(line[0], Vector2.ZERO).expand(line[1]).grow(3.0))
	var intervals := OutpostLink.roads_under(ground, s.line)
	if intervals.size() != 1 or intervals[0].x <= 2.0 or intervals[0].y >= s.arc[-1] - 2.0:
		return "Committed stroke lacks one interior Outpost road interval"
	if crossing_zone_count() != baseline:
		return "Staking the crossing laid planks before digging"

	var canceled := -1
	var crossing_count := 0
	for k in s.spans.size():
		var key := TrenchNet.section_key(s.id, k)
		if not tr.staked(key) or int(tr.works[key].meta.get("hand", 0)) <= 0:
			return "Committed FIRE section lacks player hand metadata"
		if not crossing_spans(s, intervals, k).is_empty():
			canceled = k
			crossing_count += 1
	if crossing_count < 2:
		return "Road interval does not exercise multiple FIRE sections"

	var width := TrenchBrush.width_of(s.kind) * 0.5 + 0.2
	var blast := Vector2.INF
	var expected_count := baseline
	for k in s.spans.size():
		if k == canceled:
			continue
		var pieces := crossing_spans(s, intervals, k)
		var before := expected_count
		expected_count += pieces.size()
		tr.finish_works([TrenchNet.section_key(s.id, k)])
		if s.dug[k] != 1 or crossing_zone_count() != expected_count:
			return "Unexpected plank count after digging FIRE section %d" % k
		for overlap in pieces:
			var a := crossing_point(s, overlap.x)
			var b := crossing_point(s, overlap.y)
			var mid := crossing_point(s, (overlap.x + overlap.y) * 0.5)
			var planks = RoadPlanks.of(g)
			var zone = planks.zones[before]
			if zone.a.distance_to(a) > 0.05 or zone.b.distance_to(b) > 0.05:
				return "FIRE plank endpoints differ from Outpost span in section %d" % k
			if not is_equal_approx(float(zone.hw), width) or not planks.over(mid):
				return "FIRE plank width or over() differs in section %d" % k
			blast = mid
			before += 1

	var canceled_key := TrenchNet.section_key(s.id, canceled)
	var missed := crossing_spans(s, intervals, canceled)[0]
	var missed_mid := crossing_point(s, (missed.x + missed.y) * 0.5)
	var planks = RoadPlanks.of(g)
	if c.cancel_stake(canceled_key) < 0 or tr.staked(canceled_key):
		return "Could not cancel the remaining unexcavated FIRE section"
	tr.finish_works([canceled_key])
	if s.dug[canceled] != 0 or crossing_zone_count() != expected_count or planks.over(missed_mid, 0.05 - width):
		return "Canceling the unexcavated section left a cut or planks"
	if not planks.over(blast):
		return "Canceling the unexcavated section removed completed planks"

	var plain_id: int = tr.plan_stroke(s.line, s.kind, s.front, s.team)
	if plain_id == 0:
		return "Native non-hand control could not be staked"
	tr.finish_works([TrenchNet.section_key(plain_id, canceled)])
	var plain: TrenchNet.Stroke = tr.strokes[plain_id]
	if plain.dug[canceled] != 1 or crossing_zone_count() != expected_count or planks.over(missed_mid, 0.05 - width):
		return "Non-hand stroke changed native digging or plank behavior"
	tr.unplan_stroke(plain_id)

	g.on_explosion(Vector3(blast.x, 0.0, blast.y), c.team, Vector3.UP, 1.0, ExplosionFX.Kind.HEAVY_ARTILLERY, 8.0)
	if not planks.zones[-1].broken or planks.over(blast, 0.05 - width):
		return "Native blast left FIRE plank coverage intact"
	print("PROBE crossings way=", road, " spans=", intervals, " planks=", expected_count - baseline)
	return ""
