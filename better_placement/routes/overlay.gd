extends Control

const CURRENT_INK := Color(0.42, 0.92, 0.52, 0.90)
const PREVIEW_INK := Color(0.98, 0.81, 0.36, 0.98)
const SHARED_INK := Color(0.42, 0.85, 0.96, 0.92)
const OLD_SHARED_INK := Color(0.42, 0.85, 0.96, 0.42)
const WARNING_INK := Color(1.0, 0.58, 0.43)
const ENTRANCE_RADIUS := 18.0
const OLD_INK := Color(0.42, 0.92, 0.52, 0.48)
const FAINT_INK := Color(0.42, 0.78, 0.50, 0.28)
const TARGET_INK := Color(0.42, 0.92, 0.52, 0.45)
const TARGET_HIGHLIGHT_INK := Color(0.42, 1.0, 0.48, 1.0)
const TARGET_HIGHLIGHT_WIDTH := 3.0
const CHAIN_LINE := preload("res://scripts/ui/chain_line.gd")
const ROAD_LIFT := CHAIN_LINE.LIFT

var readout
var _fob: Fob
var _current: Dictionary
var _candidate: Dictionary
var _dragging := false
var _cursor := Vector2.ZERO
var _choosing := false
var _targets: Array[Dictionary] = []
var _hovered := {}

func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	hide()

func present(f: Fob, current: Dictionary, candidate: Dictionary, dragging: bool, cursor: Vector2,
		choosing: bool = false, targets: Array[Dictionary] = [], hovered: Dictionary = {}) -> void:
	_fob = f
	_current = current
	_candidate = candidate
	_dragging = dragging
	_cursor = cursor
	_choosing = choosing
	_targets = targets
	_hovered = hovered
	show()
	queue_redraw()

func replaces_supply_line(selected: Fob, f: Fob) -> bool:
	if (not is_visible_in_tree() or is_queued_for_deletion() or not is_instance_valid(_fob)
			or selected != _fob or get_viewport().get_camera_3d() == null):
		return false
	var net := _fob.net as SupplyNet
	if not is_instance_valid(net):
		return false
	var team: int = net._ours()
	return (_own_fob(_fob, team) and _own_fob(f, team)
		and not _own_link(net, f, team).get("roads", []).is_empty())

func _draw() -> void:
	if not is_instance_valid(_fob):
		return
	var net := _fob.net as SupplyNet
	var cam := get_viewport().get_camera_3d()
	if not is_instance_valid(net) or cam == null:
		return
	var team: int = net._ours()
	if not _own_fob(_fob, team):
		return
	# Use viewport pixels for roads, handles and the cursor used by the editor.
	draw_set_transform_matrix(get_global_transform_with_canvas().affine_inverse())
	var view := cam.get_camera_transform()
	var forward := -view.basis.z
	var near_plane := Plane(forward, view.origin + forward * cam.near)
	var current := {}
	var current_tail := {}
	var preview := {}
	var preview_tail := {}
	var selected := _own_link(net, _fob, team)
	var previewing := _dragging or not _hovered.is_empty()
	if not selected.is_empty():
		_add_route(current, current_tail, _current)
	if previewing:
		_add_route(preview, preview_tail, _candidate)

	# Read each FOB's direct link once. Native spur tails copy full roads and
	# may start with a shortened copy ending at the original road endpoint.
	var faint := {}
	var faint_ends := {}
	for f in net.fobs:
		if _own_fob(f, team):
			var link := selected if f == _fob else _own_link(net, f, team)
			var roads: Array = link.get("roads", [])
			for road in roads:
				_add_road(faint, road.a, road.b, int(road.link))
			if f != _fob or _current.is_empty():
				_add_connectors(net, faint_ends, f, roads, link.get("to"))

	var ground := {}
	var current_ends := {}
	var preview_ends := {}
	if not selected.is_empty():
		_add_connectors(net, current_ends, _fob, _current.get("roads", []), selected.get("to"))
	if previewing:
		var upstream = selected.get("to")
		var owner = _candidate.get("join_owner")
		if not _hovered.is_empty():
			upstream = _hovered.get("to")
		elif is_instance_valid(owner):
			upstream = _own_link(net, owner, team).get("to")
		_add_connectors(net, preview_ends, _fob, _candidate.get("roads", []), upstream)

	var ink := OLD_INK if previewing else CURRENT_INK
	var tail_ink := OLD_SHARED_INK if previewing else SHARED_INK
	var drawn_ends := {}
	_draw_connectors(cam, near_plane, preview_ends, drawn_ends, PREVIEW_INK, 2.5)
	_draw_connectors(cam, near_plane, current_ends, drawn_ends, ink, 2.5)
	_draw_connectors(cam, near_plane, faint_ends, drawn_ends, FAINT_INK, 1.5)
	_draw_roads(net, cam, near_plane, ground, faint, FAINT_INK, 1.5, false, current, preview)
	_draw_roads(net, cam, near_plane, ground, current_tail, tail_ink, 2.0, false, preview, preview_tail)
	_draw_roads(net, cam, near_plane, ground, current, ink, 2.5, not previewing, preview, preview_tail)
	_draw_roads(net, cam, near_plane, ground, preview_tail, SHARED_INK, 2.5, true, preview)
	_draw_roads(net, cam, near_plane, ground, preview, PREVIEW_INK, 2.5, true)
	var preview_points: PackedVector2Array = _candidate.get("points", PackedVector2Array())
	_draw_route_points(net, cam, near_plane, ground, _current, ink, tail_ink, preview_points)
	_draw_route_points(net, cam, near_plane, ground, _candidate, PREVIEW_INK, SHARED_INK)
	if _choosing:
		_draw_upstream(cam, near_plane)
	if previewing and is_instance_valid(readout):
		readout.draw(self, net, _fob, _candidate, _cursor)
	var disconnect_count := int(_candidate.get("disconnect_count", 0))
	if _dragging and disconnect_count > 0:
		_draw_disconnect_warning(disconnect_count)

func _draw_disconnect_warning(count: int) -> void:
	var message := "%d downstream routes may disconnect" % count
	if count == 1:
		message = "1 downstream route may disconnect"
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var label_size := font.get_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var padding := Vector2(8.0, 4.0)
	var box_size := label_size + padding * 2.0
	var bounds := get_viewport_rect()
	var at := _cursor - Vector2(box_size.x * 0.5, box_size.y + 18.0)
	at = at.clamp(bounds.position, (bounds.end - box_size).max(bounds.position))
	draw_rect(Rect2(at, box_size), Color(0.13, 0.065, 0.04, 0.96))
	draw_string(font, at + padding + Vector2.DOWN * font.get_ascent(font_size), message,
		HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, WARNING_INK)

func _draw_upstream(cam: Camera3D, near_plane: Plane) -> void:
	var active := not _candidate.is_empty()
	var from := _fob.global_position + Vector3.UP * ROAD_LIFT
	if near_plane.distance_to(from) >= 0.0:
		var start := cam.unproject_position(from)
		var finish := _cursor
		if not _hovered.is_empty():
			var center := _target_center(_hovered)
			if near_plane.distance_to(center) >= 0.0:
				finish = cam.unproject_position(center)
		var span := finish - start
		var bend := minf(span.length() * 0.22, 85.0)
		var arc := PackedVector2Array()
		for i in range(25):
			var t := float(i) / 24.0
			arc.append(start.lerp(finish, t) + Vector2.UP * (4.0 * t * (1.0 - t) * bend))
		if not start.is_equal_approx(finish):
			draw_polyline(arc, TARGET_HIGHLIGHT_INK, TARGET_HIGHLIGHT_WIDTH, true)

	for target in _targets:
		var center := _target_center(target)
		var highlight := active and target == _hovered
		var ink := TARGET_HIGHLIGHT_INK if highlight else TARGET_INK
		var width := TARGET_HIGHLIGHT_WIDTH if highlight else 1.25
		var to: Fob = target.to
		if to == null:
			if near_plane.distance_to(center) >= 0.0:
				_draw_entrance(cam.unproject_position(center), highlight)
			continue
		var radius := upstream_radius(to)
		var previous := center + Vector3.RIGHT * radius
		for i in range(1, 49):
			var angle := TAU * float(i) / 48.0
			var point := center + Vector3(cos(angle), 0.0, sin(angle)) * radius
			_draw_segment(cam, near_plane, previous, point, ink, width, highlight)
			previous = point

func _draw_entrance(at: Vector2, highlight: bool) -> void:
	var outline := _diamond(at, ENTRANCE_RADIUS)
	var ink := TARGET_HIGHLIGHT_INK if highlight else CURRENT_INK
	draw_colored_polygon(outline.slice(0, 4), Color(0.05, 0.17, 0.12, 0.96))
	draw_polyline(outline, ink, TARGET_HIGHLIGHT_WIDTH if highlight else 2.0, true)
	draw_line(at + Vector2(-5, 0), at + Vector2(4, 0), ink, 2.0, true)
	draw_polyline(PackedVector2Array([at + Vector2(0, -4), at + Vector2(4, 0),
		at + Vector2(0, 4)]), ink, 2.0, true)

func upstream_radius(to: Fob) -> float:
	return to.pad() * 0.64

func _target_center(target: Dictionary) -> Vector3:
	var to: Fob = target.to
	return target.at if to == null else to.global_position + Vector3.UP * ROAD_LIFT

func _own_fob(f: Fob, team: int) -> bool:
	return is_instance_valid(f) and f.is_inside_tree() and f.team == team and f.built and f.hp > 0

func _own_link(net: SupplyNet, f: Fob, team: int) -> Dictionary:
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	var target = link.get("to")
	if typeof(target) != TYPE_NIL and (not is_instance_valid(target) or target.team != team):
		return {}
	return link

func _add_route(branch: Dictionary, tail: Dictionary, route: Dictionary) -> void:
	var roads: Array = route.get("roads", [])
	var editable_count := clampi(int(route.get("editable_count", 0)), 0, roads.size())
	var road_count := roads.size() if is_instance_valid(route.get("join_owner")) else editable_count
	for i in road_count:
		var road = roads[i]
		_add_road(branch if i < editable_count else tail, road.a, road.b, int(road.link))

func _add_connectors(net: SupplyNet, ends: Dictionary, f: Fob, roads: Array, to) -> void:
	if roads.is_empty():
		return
	_add_fob_connector(ends, f, road_world(net.game, roads.front().a))
	var finish := road_world(net.game, roads.back().b)
	if is_instance_valid(to):
		_add_fob_connector(ends, to, finish)
	elif typeof(to) == TYPE_NIL and f.team >= 0 and f.team < net.gates.size():
		_add_connector(ends, finish, net.gates[f.team] + Vector3.UP * ROAD_LIFT)

func _add_fob_connector(ends: Dictionary, f: Fob, road_end: Vector3) -> void:
	var chain_end := FobHouse.chain_end(f) + Vector3.UP * ROAD_LIFT
	if f.house != null:
		_add_connector(ends, road_end, chain_end)
		return
	var delivery := f.delivery_point() + Vector3.UP * ROAD_LIFT
	_add_connector(ends, road_end, delivery)
	_add_connector(ends, delivery, chain_end)

func _add_connector(ends: Dictionary, a: Vector3, b: Vector3) -> void:
	if a.is_finite() and b.is_finite() and not a.is_equal_approx(b):
		var destinations: Dictionary = ends.get(a, {})
		destinations[b] = true
		ends[a] = destinations

func _draw_connectors(cam: Camera3D, near_plane: Plane, ends: Dictionary, drawn: Dictionary,
		ink: Color, width: float) -> void:
	for a: Vector3 in ends:
		for b: Vector3 in ends[a]:
			if b in drawn.get(a, {}) or a in drawn.get(b, {}):
				continue
			_add_connector(drawn, a, b)
			_draw_segment(cam, near_plane, a, b, ink, width, false)

func _add_road(ends: Dictionary, a: Vector2, b: Vector2, link: int) -> void:
	if a == b:
		return
	var starts: Dictionary = ends.get(b, {})
	var shorter := a
	for other: Vector2 in starts:
		if _same_ray(a - b, other - b):
			if a.distance_squared_to(b) <= other.distance_squared_to(b):
				return
			shorter = other
			break
	if shorter != a:
		starts.erase(shorter)
	starts[a] = link
	ends[b] = starts

func _same_ray(a: Vector2, b: Vector2) -> bool:
	return a.dot(b) > 0.0 and absf(a.cross(b)) <= 0.001 * maxf(a.length(), b.length())

func _covered_start(a: Vector2, b: Vector2, ends: Dictionary) -> Vector2:
	if b in ends.get(a, {}):
		return a
	var ray := a - b
	var covered := 0.0
	for other in ends.get(b, {}):
		var span: Vector2 = other - b
		if _same_ray(ray, span):
			covered = maxf(covered, ray.dot(span) / ray.length_squared())
	return b.lerp(a, minf(covered, 1.0))

func _draw_roads(net: SupplyNet, cam: Camera3D, near_plane: Plane, ground: Dictionary,
		ends: Dictionary, ink: Color, width: float, glow: bool,
		current: Dictionary = {}, preview: Dictionary = {}) -> void:
	for b: Vector2 in ends:
		for a: Vector2 in ends[b]:
			if b in ends.get(a, {}) and (a.x > b.x or (a.x == b.x and a.y > b.y)):
				continue
			var finish := _covered_start(a, b, current)
			var preview_start := _covered_start(a, b, preview)
			if preview_start.distance_squared_to(b) > finish.distance_squared_to(b):
				finish = preview_start
			if not a.is_equal_approx(finish):
				var points := road_points(net.game, a, finish, ends[b][a], ground)
				for i in range(1, points.size()):
					_draw_segment(cam, near_plane, points[i - 1], points[i], ink, width, glow)

func road_world(game: Node, at: Vector2) -> Vector3:
	return CHAIN_LINE._at(game, at)

func road_points(game: Node, a: Vector2, b: Vector2, link: int,
		ground: Dictionary) -> PackedVector3Array:
	var cut := link == RiverRoads.DECK_LINK
	if not cut and Terraces.on and Terraces.cur != null:
		cut = not (Terraces.cur.clear_at(a) and Terraces.cur.clear_at(b)
			and Terraces.cur.clear_at((a + b) * 0.5))
	var count := maxi(1, ceili(a.distance_to(b) / CHAIN_LINE.STEP)) if cut else 1
	var points := PackedVector3Array()
	for i in range(count + 1):
		var at := a if i == 0 else (b if i == count else a.lerp(b, float(i) / count))
		points.append(_on_ground(game, ground, at))
	return points

func _on_ground(game: Node, ground: Dictionary, at: Vector2) -> Vector3:
	if not ground.has(at):
		ground[at] = road_world(game, at)
	return ground[at]

func _draw_segment(cam: Camera3D, near_plane: Plane, a: Vector3, b: Vector3,
		ink: Color, width: float, glow: bool) -> void:
	var da := near_plane.distance_to(a)
	var db := near_plane.distance_to(b)
	if da < 0.0 and db < 0.0:
		return
	if da < 0.0:
		a = a.lerp(b, da / (da - db))
	elif db < 0.0:
		b = b.lerp(a, db / (db - da))
	var start := cam.unproject_position(a)
	var finish := cam.unproject_position(b)
	if start.is_equal_approx(finish):
		return
	if glow:
		var normal := (finish - start).normalized().orthogonal()
		_draw_glow_edge(start, finish, normal, width * 0.4, ink)
		_draw_glow_edge(start, finish, -normal, width * 0.4, ink)
	draw_line(start, finish, ink, width, true)

func _draw_glow_edge(a: Vector2, b: Vector2, normal: Vector2, inner: float, ink: Color) -> void:
	var bright := Color(ink, ink.a * 0.24)
	var clear := Color(ink, 0.0)
	var edge := normal * inner
	var fringe := normal * (inner + 3.0)
	draw_polygon(PackedVector2Array([a + edge, b + edge, b + fringe, a + fringe]),
		PackedColorArray([bright, bright, clear, clear]))

func _diamond(center: Vector2, radius: float) -> PackedVector2Array:
	return PackedVector2Array([center + Vector2.UP * radius, center + Vector2.RIGHT * radius,
		center + Vector2.DOWN * radius, center + Vector2.LEFT * radius, center + Vector2.UP * radius])

func _draw_route_points(net: SupplyNet, cam: Camera3D, near_plane: Plane, ground: Dictionary,
		route: Dictionary, ink: Color, tail_ink: Color, exclude: PackedVector2Array = PackedVector2Array()) -> void:
	var points: PackedVector2Array = route.get("points", PackedVector2Array())
	var join_index := points.size() - 1 if is_instance_valid(route.get("join_owner")) else -1
	for i in points.size():
		var point := points[i]
		if not exclude.has(point):
			var joined := i == join_index
			_draw_point(cam, near_plane, _on_ground(net.game, ground, point), tail_ink if joined else ink, joined)

func _draw_point(cam: Camera3D, near_plane: Plane, world: Vector3, ink: Color, joined: bool) -> void:
	if near_plane.distance_to(world) < 0.0:
		return
	var screen := cam.unproject_position(world)
	if joined:
		draw_circle(screen, 8.0, Color(0.07, 0.13, 0.10, ink.a * 0.92), true, -1.0, true)
		draw_arc(screen, 8.0, 0.0, TAU, 24, ink, 2.0, true)
		draw_circle(screen, 2.4, ink, true, -1.0, true)
		return
	var outline := _diamond(screen, 5.5)
	for i in range(4):
		var a := outline[i]
		var b := outline[i + 1]
		_draw_glow_edge(a, b, ((a + b) * 0.5 - screen).normalized(), 0.0, ink)
	draw_colored_polygon(outline.slice(0, 4), Color(0.07, 0.13, 0.10, ink.a * 0.92))
	draw_polyline(outline, ink.lightened(0.16), 1.15, true)
	draw_circle(screen, 1.7, Color(ink.lightened(0.72), ink.a), true, -1.0, true)
