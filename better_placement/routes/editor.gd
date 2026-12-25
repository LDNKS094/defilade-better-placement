extends RefCounted

const TARGET_RADIUS := 14.0
const POINT_RADIUS := 10.0
const ROAD_RADIUS := 8.0
const DRAG_THRESHOLD := 4.0
const ROAD_LIFT := 0.4

var command: CommandLayer
var overlay: Control
var menu
var _network
var _fob: Fob
var _route_state := []
var _current := {}
var _candidate := {}
var _captured := 0
var _drag_index := -1
var _insert := false
var _dragging := false
var _press := Vector2.ZERO
var _offset := Vector2.ZERO
var _last_target := Vector2.INF
var _choosing_upstream := false
var _targets: Array[Dictionary] = []
var _hovered := {}
var _hover_route_state := []

func _init(layer: CommandLayer, network, view: Control) -> void:
	command = layer
	_network = network
	overlay = view

func update() -> void:
	_sync_selection()
	var has_fob := is_instance_valid(_fob)
	if menu != null:
		var manual: bool = has_fob and _network.is_manual(_fob)
		menu.sync(command, _fob, self, manual)
	if not has_fob:
		overlay.hide()
		return
	var cursor := command.pointer()
	if _choosing_upstream:
		_targets = _network.targets(_fob)
		_update_upstream(cursor)
	elif _drag_index >= 0:
		_update_candidate(cursor)
	overlay.call(&"present", _fob, _current, _candidate, _dragging, cursor,
		_choosing_upstream, _targets, _hovered)

func choose_upstream() -> void:
	_sync_selection()
	if is_instance_valid(_fob):
		cancel()
		_choosing_upstream = true

func restore_auto() -> bool:
	_sync_selection()
	cancel()
	if not is_instance_valid(_fob) or not _network.restore_auto(_fob):
		return false
	_refresh_route()
	return true

func cancel() -> bool:
	if _drag_index < 0 and not _choosing_upstream:
		return false
	_drag_index = -1
	_dragging = false
	if menu != null:
		menu.end_drag()
	_choosing_upstream = false
	_targets = []
	_hovered = {}
	_hover_route_state = []
	_candidate = {}
	return true

func focus_lost() -> void:
	cancel()
	_captured = 0

# Start only after GUI dispatch. The early input path owns subsequent button events.
func take_unhandled(event: InputEvent) -> bool:
	if event is InputEventMouseMotion:
		return _drag_index >= 0
	if not event is InputEventMouseButton or not event.pressed:
		return false
	if event.button_index not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		return false
	_sync_selection()
	if _choosing_upstream and event.button_index == MOUSE_BUTTON_LEFT:
		_capture(event.button_index)
		_targets = _network.targets(_fob)
		var target := _upstream_at(event.position)
		if not target.is_empty() and _apply(_network.preview_upstream(_fob, target.to)):
			cancel()
		return true
	if event.alt_pressed or event.ctrl_pressed or event.meta_pressed or event.shift_pressed:
		return false
	if _current.is_empty():
		return false
	var camera := command.get_viewport().get_camera_3d()
	if not is_instance_valid(camera):
		return false
	var point := _point_at(camera, event.position)
	if event.button_index == MOUSE_BUTTON_RIGHT:
		if point < 0:
			return false
		_capture(event.button_index)
		var points: PackedVector2Array = _current.points.duplicate()
		points.remove_at(point)
		_apply(_network.preview(_fob, points))
		return true

	var origin: Vector2
	var insert := point < 0
	if insert:
		var roads: Array = _current.roads
		var editable_count := clampi(int(_current.get("editable_count", 0)), 0, roads.size())
		var station := _road_at(camera, event.position, editable_count)
		if station < 0.0:
			return false
		var segment := mini(floori(station), editable_count - 1)
		var start: Vector2 = roads[segment].a
		origin = start.lerp(roads[segment].b, station - segment)
		point = _insertion_index(station, editable_count)
	else:
		origin = _current.points[point]
	var ground := _ground()
	if not ground.is_finite():
		return false
	_capture(event.button_index)
	_drag_index = point
	_insert = insert
	_press = event.position
	_offset = origin - ground
	_last_target = Vector2.INF
	return true

func take_captured(event: InputEvent) -> bool:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		return cancel()
	if not event is InputEventMouseButton:
		return false
	var button: int = event.button_index
	if button not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		return false
	var bit := 1 << button
	if event.pressed:
		if button == MOUSE_BUTTON_RIGHT and cancel():
			_capture(button)
			return true
		return (_captured & bit) != 0
	if (_captured & bit) == 0:
		return false
	_captured &= ~bit
	if button == MOUSE_BUTTON_LEFT:
		_sync_selection()
		if _drag_index >= 0:
			_update_candidate(event.position)
			_apply(_candidate)
			cancel()
	return true

func _capture(button: int) -> void:
	_captured |= 1 << button

func _sync_selection() -> void:
	var selected := _selected_fob()
	if not is_instance_valid(selected):
		cancel()
		_fob = null
		_route_state = []
		_current = {}
		return
	var state := _read_route_state(selected)
	if not is_instance_valid(_fob) or selected != _fob or not _same_route(state, _route_state):
		cancel()
		_fob = selected
		_route_state = state
		_current = _network.current(_fob)

func _selected_fob() -> Fob:
	if not is_instance_valid(command) or not command.is_inside_tree() or not command.can_process():
		return null
	if not command.call(&"_bf_local_input") or command.build_mode or command.placing_order():
		return null
	var game = command.game
	if not is_instance_valid(game) or not is_instance_valid(game.supply):
		return null
	if game._noinput or game.match_over or game.view_below:
		return null
	if command.spectating or command.out_watching:
		return null
	var f = command.selected_fob
	if (is_instance_valid(f) and f.is_inside_tree() and f.built and f.hp > 0
			and f.team == command.team and command._ally_owns(f)):
		return f
	return null

# The native link chain can change even when a different FOB is rebuilt.
func _read_route_state(f: Fob) -> Array:
	var supply: SupplyNet = command.game.supply
	var state := []
	var seen := {}
	while is_instance_valid(f):
		var id := f.get_instance_id()
		if seen.has(id):
			break
		seen[id] = true
		var link: Dictionary = supply.links.get(id, {})
		var roads: Array = link.get("roads", [])
		state.append_array([id, f.built, f.team, roads.size(), null if roads.is_empty() else roads,
			supply.river != null and supply._wet_cut(link)])
		var upstream = link.get("to")
		if not is_instance_valid(upstream):
			break
		f = upstream as Fob
	return state

func _same_route(state: Array, previous: Array) -> bool:
	if state.size() != previous.size():
		return false
	for i in state.size():
		if not is_same(state[i], previous[i]):
			return false
	return true

func _upstream_at(cursor: Vector2) -> Dictionary:
	var camera := command.get_viewport().get_camera_3d()
	if not is_instance_valid(camera):
		return {}
	var picked: Fob
	if cursor.is_equal_approx(command.pointer()):
		picked = command._fob_under_mouse()
	var nearest := {}
	var best := INF
	var ray_origin := camera.project_ray_origin(cursor)
	var ray_direction := camera.project_ray_normal(cursor)
	for target in _targets:
		var to: Fob = target.to
		if to != null and to == picked:
			return target
		var center: Vector3 = target.at if to == null else to.global_position + Vector3.UP * ROAD_LIFT
		if camera.is_position_behind(center):
			continue
		var distance := camera.unproject_position(center).distance_squared_to(cursor)
		if to == null:
			if distance > TARGET_RADIUS * TARGET_RADIUS:
				continue
		else:
			var hit = Plane(Vector3.UP, center).intersects_ray(ray_origin, ray_direction)
			var radius: float = overlay.call(&"upstream_radius", to)
			if hit == null or center.distance_squared_to(hit) > radius * radius:
				continue
		if distance < best:
			nearest = target
			best = distance
	return nearest

func _update_upstream(cursor: Vector2) -> void:
	var target := _upstream_at(cursor)
	if target.is_empty():
		_hovered = {}
		_hover_route_state = []
		_candidate = {}
		return
	var route := _read_route_state(target.to)
	if target == _hovered and _same_route(route, _hover_route_state):
		return
	_hovered = target
	_hover_route_state = route
	_candidate = _network.preview_upstream(_fob, target.to)

func _ground() -> Vector2:
	var ground: Vector3 = command._ground_under_mouse()
	return Vector2(ground.x, ground.z) if ground.is_finite() else Vector2.INF

func _road_world(p: Vector2) -> Vector3:
	var at := Vector3(p.x, 0.0, p.y)
	at.y = maxf(0.0, command.game.supply.ground_y(at)) + ROAD_LIFT
	return at

func _point_at(camera: Camera3D, cursor: Vector2) -> int:
	var points: PackedVector2Array = _current.points
	var index := -1
	var best := POINT_RADIUS * POINT_RADIUS
	for i in points.size():
		var at := _road_world(points[i])
		if camera.is_position_behind(at):
			continue
		var distance := camera.unproject_position(at).distance_squared_to(cursor)
		if distance < best:
			index = i
			best = distance
	return index

func _road_at(camera: Camera3D, cursor: Vector2, editable_count: int) -> float:
	var roads: Array = _current.roads
	var station := -1.0
	var best := ROAD_RADIUS * ROAD_RADIUS
	for i in editable_count:
		var a := _road_world(roads[i].a)
		var b := _road_world(roads[i].b)
		if camera.is_position_behind(a) or camera.is_position_behind(b):
			continue
		var start := camera.unproject_position(a)
		var end := camera.unproject_position(b)
		var fraction := _segment_fraction(cursor, start, end)
		var distance := start.lerp(end, fraction).distance_squared_to(cursor)
		if distance < best:
			station = float(i) + fraction
			best = distance
	return station

# Compare positions along the routed polyline rather than distances to the FOB.
func _insertion_index(station: float, editable_count: int) -> int:
	var roads: Array = _current.roads
	var points: PackedVector2Array = _current.points
	var previous := 0.0
	for i in points.size():
		var best := INF
		var next := previous
		for j in range(floori(previous), editable_count):
			var a: Vector2 = roads[j].a
			var b: Vector2 = roads[j].b
			var fraction := maxf(_segment_fraction(points[i], a, b), previous - j)
			var distance := a.lerp(b, fraction).distance_squared_to(points[i])
			if distance < best:
				best = distance
				next = float(j) + fraction
			if is_zero_approx(distance):
				break
		if station < next:
			return i
		previous = next
	return points.size()

func _segment_fraction(point: Vector2, a: Vector2, b: Vector2) -> float:
	var span := b - a
	var length_squared := span.length_squared()
	if is_zero_approx(length_squared):
		return 0.0
	return clampf((point - a).dot(span) / length_squared, 0.0, 1.0)

func _update_candidate(cursor: Vector2) -> void:
	if not _dragging:
		if cursor.distance_squared_to(_press) < DRAG_THRESHOLD * DRAG_THRESHOLD:
			return
		_dragging = true
		if menu != null:
			menu.begin_drag(_fob)
	var target := _ground() + _offset
	if not target.is_finite():
		_candidate = {}
		_last_target = Vector2.INF
		return
	if target.is_equal_approx(_last_target):
		return
	_last_target = target
	var points: PackedVector2Array = _current.points.duplicate()
	if _insert:
		points.insert(_drag_index, target)
	else:
		points[_drag_index] = target
	_candidate = _network.preview(_fob, points)

func _apply(candidate: Dictionary) -> bool:
	if candidate.is_empty() or not _network.apply(_fob, candidate):
		return false
	_refresh_route()
	return true

func _refresh_route() -> void:
	_route_state = _read_route_state(_fob)
	_current = _network.current(_fob)
