extends Control

const CURRENT_INK := Color(0.42, 0.92, 0.52, 0.90)
const PREVIEW_INK := Color(0.98, 0.81, 0.36, 0.98)
const OLD_INK := Color(0.42, 0.92, 0.52, 0.48)
const FAINT_INK := Color(0.42, 0.78, 0.50, 0.28)
const TARGET_INK := Color(0.42, 0.92, 0.52, 0.45)
const TARGET_HIGHLIGHT_INK := Color(0.42, 1.0, 0.48, 1.0)
const TARGET_HIGHLIGHT_WIDTH := 3.0
const ROAD_LIFT := 0.4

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
	var preview := {}
	var selected := _own_link(net, _fob, team)
	var previewing := _dragging or not _hovered.is_empty()
	if not selected.is_empty():
		_add_editable(current, _current)
	if previewing:
		_add_editable(preview, _candidate)

	# Read each FOB's direct link once. Native spur tails copy full roads and
	# may start with a shortened copy ending at the original road endpoint.
	var faint := {}
	for f in net.fobs:
		if _own_fob(f, team):
			var link := selected if f == _fob else _own_link(net, f, team)
			for road in link.get("roads", []):
				_add_road(faint, road.a, road.b)

	var ground := {}
	_draw_roads(net, cam, near_plane, ground, faint, FAINT_INK, 1.5, false, current, preview)
	var ink := OLD_INK if previewing else CURRENT_INK
	_draw_roads(net, cam, near_plane, ground, current, ink, 2.5, not previewing, preview)
	_draw_roads(net, cam, near_plane, ground, preview, PREVIEW_INK, 2.5, true)
	var preview_points: PackedVector2Array = _candidate.get("points", PackedVector2Array())
	var current_points: PackedVector2Array = _current.get("points", PackedVector2Array())
	for point in current_points:
		if not preview_points.has(point):
			_draw_point(cam, near_plane, _on_ground(net, ground, point), ink)
	for point in preview_points:
		_draw_point(cam, near_plane, _on_ground(net, ground, point), PREVIEW_INK)
	if _choosing:
		_draw_upstream(cam, near_plane)
	if previewing and is_instance_valid(readout):
		readout.draw(self, net, _fob, _candidate, _cursor)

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
	var outline := _diamond(at, 12.0)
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

func _add_editable(ends: Dictionary, route: Dictionary) -> void:
	var roads: Array = route.get("roads", [])
	for i in range(int(route.get("editable_count", 0))):
		var road = roads[i]
		_add_road(ends, road.a, road.b)

func _add_road(ends: Dictionary, a: Vector2, b: Vector2) -> void:
	if a == b:
		return
	var starts: Array = ends.get(b, [])
	for i in starts.size():
		var other: Vector2 = starts[i]
		if _same_ray(a - b, other - b):
			if a.distance_squared_to(b) > other.distance_squared_to(b):
				starts[i] = a
			return
	starts.append(a)
	ends[b] = starts

func _same_ray(a: Vector2, b: Vector2) -> bool:
	return a.dot(b) > 0.0 and absf(a.cross(b)) <= 0.001 * maxf(a.length(), b.length())

func _covered_start(a: Vector2, b: Vector2, ends: Dictionary) -> Vector2:
	if b in ends.get(a, []):
		return a
	var ray := a - b
	var covered := 0.0
	for other in ends.get(b, []):
		var span: Vector2 = other - b
		if _same_ray(ray, span):
			covered = maxf(covered, ray.dot(span) / ray.length_squared())
	return b.lerp(a, minf(covered, 1.0))

func _draw_roads(net: SupplyNet, cam: Camera3D, near_plane: Plane, ground: Dictionary,
		ends: Dictionary, ink: Color, width: float, glow: bool,
		current: Dictionary = {}, preview: Dictionary = {}) -> void:
	for b: Vector2 in ends:
		for a: Vector2 in ends[b]:
			if b in ends.get(a, []) and (a.x > b.x or (a.x == b.x and a.y > b.y)):
				continue
			var finish := _covered_start(a, b, current)
			var preview_start := _covered_start(a, b, preview)
			if preview_start.distance_squared_to(b) > finish.distance_squared_to(b):
				finish = preview_start
			if not a.is_equal_approx(finish):
				_draw_segment(cam, near_plane, _on_ground(net, ground, a),
					_on_ground(net, ground, finish), ink, width, glow)

func _on_ground(net: SupplyNet, ground: Dictionary, at: Vector2) -> Vector3:
	if not ground.has(at):
		var world := Vector3(at.x, 0.0, at.y)
		world.y = maxf(0.0, net.ground_y(world)) + ROAD_LIFT
		ground[at] = world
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

func _draw_point(cam: Camera3D, near_plane: Plane, world: Vector3, ink: Color) -> void:
	if near_plane.distance_to(world) < 0.0:
		return
	var screen := cam.unproject_position(world)
	var outline := _diamond(screen, 5.5)
	for i in range(4):
		var a := outline[i]
		var b := outline[i + 1]
		_draw_glow_edge(a, b, ((a + b) * 0.5 - screen).normalized(), 0.0, ink)
	draw_colored_polygon(outline.slice(0, 4), Color(0.07, 0.13, 0.10, ink.a * 0.92))
	draw_polyline(outline, ink.lightened(0.16), 1.15, true)
	draw_circle(screen, 1.7, Color(ink.lightened(0.72), ink.a), true, -1.0, true)
