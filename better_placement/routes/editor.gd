extends RefCounted

const TARGET_RADIUS := 18.0
const POINT_RADIUS := 10.0
const SHARED_POINT_RADIUS := 13.0
const JOIN_SNAP_RADIUS := 14.0
const ROAD_OVERLAP_EPSILON := 0.01
const ROAD_RADIUS := 8.0
const DRAG_THRESHOLD := 4.0

var command: CommandLayer
var overlay: Control
var menu
var _network
var _fob: Fob
var _route_state := []
var _point_state := {}
var _current := {}
var _candidate := {}
var _captured := 0
var _drag_index := -1
var _insert := false
var _dragging := false
var _press := Vector2.ZERO
var _offset := Vector2.ZERO
var _last_cursor := Vector2.INF
var _last_view := []
var _choosing_upstream := false
var _targets: Array[Dictionary] = []
var _hovered := {}
var _hover_target := {}
var _hover_route_state := []

func _init(layer: CommandLayer, network, view: Control) -> void:
	command = layer
	_network = network
	overlay = view
	command.set(&"_bf_route_overlay", overlay)

func update() -> void:
	_sync_selection()
	var has_fob := is_instance_valid(_fob)
	if menu != null:
		menu.sync(command, _fob, self)
	if not has_fob:
		overlay.hide()
		return
	var cursor := command.pointer()
	if _choosing_upstream:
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
		if menu != null:
			menu.begin_drag(_fob)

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
	_hover_target = {}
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
		_update_upstream(event.position, true)
		if _apply(_candidate):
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
		var shared_indices: PackedInt32Array = _current.get("shared_indices", PackedInt32Array())
		if shared_indices.has(point):
			_apply(_network.preview_delete(_fob, point))
		else:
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
	_last_cursor = Vector2.INF
	_last_view = []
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
			_update_candidate(event.position, true)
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
		_point_state = {}
		_current = {}
		return
	var state := _read_route_state(selected)
	var point_state: Dictionary = _network.point_state(selected)
	# A point can become shared while its native roads stay in place.
	if (not is_instance_valid(_fob) or selected != _fob or not _same_route(state, _route_state)
			or point_state != _point_state):
		cancel()
		_fob = selected
		_route_state = state
		_point_state = point_state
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
		state.append_array([id, f.built, f.hp > 0, f.team, roads.size(),
			null if roads.is_empty() else roads, supply.river != null and supply._wet_cut(link)])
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

func _upstream_at(cursor: Vector2, options: Array[Dictionary]) -> Dictionary:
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
	for target in options:
		var to: Fob = target.to
		if to != null and to == picked:
			return target
		var center: Vector3 = overlay.call(&"_target_center", target)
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

func _update_upstream(cursor: Vector2, recheck: bool = false) -> void:
	var options: Array[Dictionary] = _network.upstream_options(_fob)
	_targets = []
	for option in options:
		if not option.has("refusal"):
			_targets.append(option)
	var target := _upstream_at(cursor, options)
	if target.is_empty() or target.has("refusal"):
		_hovered = target
		_hover_target = {}
		_hover_route_state = []
		_candidate = {}
		return
	var route := _read_route_state(target.to)
	if not recheck and target == _hover_target and _same_route(route, _hover_route_state):
		return
	_hover_target = target
	_hover_route_state = route
	_candidate = _network.preview_upstream(_fob, target.to)
	_hovered = target
	if _candidate.is_empty():
		_hovered = target.duplicate()
		_hovered["refusal"] = "INVALID ROUTE"

func _ground() -> Vector2:
	var ground: Vector3 = command._ground_under_mouse()
	return Vector2(ground.x, ground.z) if ground.is_finite() else Vector2.INF

func _road_world(p: Vector2) -> Vector3:
	return overlay.call(&"road_world", command.game, p)

func _point_at(camera: Camera3D, cursor: Vector2) -> int:
	var points: PackedVector2Array = _current.points
	var index := -1
	var best := INF
	var shared_indices: PackedInt32Array = _current.get("shared_indices", PackedInt32Array())
	for i in points.size():
		var at := _road_world(points[i])
		if camera.is_position_behind(at):
			continue
		var distance := camera.unproject_position(at).distance_squared_to(cursor)
		var shared := shared_indices.has(i)
		var radius := SHARED_POINT_RADIUS if shared else POINT_RADIUS
		if distance <= radius * radius and (distance < best or (shared and distance == best
				and not shared_indices.has(index))):
			index = i
			best = distance
	return index

func _road_at(camera: Camera3D, cursor: Vector2, editable_count: int) -> float:
	var roads: Array = _current.roads
	var view := camera.get_camera_transform()
	var depth := Plane(-view.basis.z, view.origin)
	var station := -1.0
	var best := ROAD_RADIUS * ROAD_RADIUS
	for i in editable_count:
		var hit := _road_hit(camera, depth, cursor, roads[i])
		if hit.y < best:
			station = float(i) + hit.x
			best = hit.y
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
	return points.size() - 1 if is_instance_valid(_current.get("join_owner")) else points.size()

func _segment_fraction(point: Vector2, a: Vector2, b: Vector2) -> float:
	var span := b - a
	var length_squared := span.length_squared()
	if is_zero_approx(length_squared):
		return 0.0
	return clampf((point - a).dot(span) / length_squared, 0.0, 1.0)

func _join_snap_targets(camera: Camera3D, cursor: Vector2) -> Array[Dictionary]:
	var net: SupplyNet = command.game.supply
	var nearby: Array[Dictionary] = []
	var radius_squared := JOIN_SNAP_RADIUS * JOIN_SNAP_RADIUS
	var view := camera.get_camera_transform()
	var depth := Plane(-view.basis.z, view.origin)
	for owner: Fob in net.fobs:
		if not is_instance_valid(owner) or owner == _fob or owner.team != _fob.team:
			continue
		var link: Dictionary = net.links.get(owner.get_instance_id(), {})
		var roads: Array = link.get("roads", [])
		if roads.is_empty():
			continue
		var point_state: Dictionary = _network.point_state(owner)
		if point_state.is_empty():
			continue
		# The branch shows its join point too. Only the owner can accept a new join there.
		var join_at := Vector2.INF
		if is_instance_valid(point_state.get("join_owner")):
			join_at = link.get("spur", Vector2.INF)
		var points: PackedVector2Array = point_state.get("points", PackedVector2Array())
		for at in points:
			if join_at.is_finite() and at.is_equal_approx(join_at):
				continue
			var world := _road_world(at)
			if depth.distance_to(world) < camera.near:
				continue
			var distance := camera.unproject_position(world).distance_squared_to(cursor)
			if distance <= radius_squared:
				nearby.append({"owner": owner, "at": at, "distance": distance, "point": true,
					"order": nearby.size()})
		var editable_count := clampi(int(point_state.get("editable_count", roads.size())), 0, roads.size())
		for i in editable_count:
			var road = roads[i]
			var a: Vector2 = road.a
			var b: Vector2 = road.b
			var hit := _road_hit(camera, depth, cursor, road)
			if hit.y > radius_squared:
				continue
			var at := a.lerp(b, hit.x)
			if (join_at.is_finite() and at.is_equal_approx(join_at)) or _overlaps_current(a, b, at):
				continue
			nearby.append({"owner": owner, "at": at, "distance": hit.y, "point": false,
				"order": nearby.size()})
	nearby.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.point != b.point:
			return a.point
		if a.distance == b.distance:
			return a.order < b.order
		return a.distance < b.distance)
	return nearby

# The overlay supplies road samples only. Its decorative connectors never enter hit testing.
func _road_hit(camera: Camera3D, depth: Plane, cursor: Vector2, road) -> Vector2:
	var samples: PackedVector3Array = overlay.call(&"road_points", command.game,
		road.a, road.b, int(road.link), {})
	var count := samples.size() - 1
	var hit := Vector2(0.0, INF)
	for i in count:
		var start := samples[i]
		var finish := samples[i + 1]
		var da := depth.distance_to(start)
		var db := depth.distance_to(finish)
		if da < camera.near and db < camera.near:
			continue
		var first := 0.0
		var last := 1.0
		if da < camera.near:
			first = (camera.near - da) / (db - da)
			start = start.lerp(finish, first)
			da = camera.near
		elif db < camera.near:
			last = (camera.near - da) / (db - da)
			finish = start.lerp(finish, last)
			db = camera.near
		var screen_a := camera.unproject_position(start)
		var screen_b := camera.unproject_position(finish)
		var fraction := _segment_fraction(cursor, screen_a, screen_b)
		var distance := screen_a.lerp(screen_b, fraction).distance_squared_to(cursor)
		if distance >= hit.y:
			continue
		# Perspective projection changes the interpolation weight along this segment.
		if camera.projection != Camera3D.PROJECTION_ORTHOGONAL:
			fraction = fraction * da / lerpf(db, da, fraction)
		hit = Vector2((i + lerpf(first, last, fraction)) / count, distance)
	return hit

func _preview_join(camera: Camera3D, cursor: Vector2, points: PackedVector2Array) -> Dictionary:
	var eligible := {}
	var attempted := {}
	for projection in _join_snap_targets(camera, cursor):
		var owner: Fob = projection.owner
		if not eligible.has(owner):
			eligible[owner] = _network.can_join(_fob, owner)
		if not eligible[owner]:
			continue
		var at: Vector2 = projection.at
		var tried: Array = attempted.get(owner, [])
		if tried.any(func(point: Vector2) -> bool: return point.is_equal_approx(at)):
			continue
		tried.append(at)
		attempted[owner] = tried
		points[_drag_index] = at
		var candidate: Dictionary = _network.preview_join(_fob, points, _drag_index, owner, at)
		if not candidate.is_empty():
			return candidate
	return {}

func _overlaps_current(a: Vector2, b: Vector2, at: Vector2) -> bool:
	var span := b - a
	if span.is_zero_approx():
		return true
	var direction := span.normalized()
	var roads: Array = _current.roads
	var road_count := roads.size()
	if is_instance_valid(_current.get("join_owner")):
		road_count = mini(int(_current.get("editable_count", 0)), road_count)
	for i in road_count:
		var start: Vector2 = roads[i].a
		var finish: Vector2 = roads[i].b
		if (absf(direction.cross(start - a)) > ROAD_OVERLAP_EPSILON
				or absf(direction.cross(finish - a)) > ROAD_OVERLAP_EPSILON):
			continue
		var start_distance := direction.dot(start - a)
		var finish_distance := direction.dot(finish - a)
		var first := maxf(0.0, minf(start_distance, finish_distance))
		var last := minf(span.length(), maxf(start_distance, finish_distance))
		var station := direction.dot(at - a)
		if last - first > ROAD_OVERLAP_EPSILON and station >= first and station <= last:
			return true
	return false

func _update_candidate(cursor: Vector2, recheck: bool = false) -> void:
	if not _dragging:
		if cursor.distance_squared_to(_press) < DRAG_THRESHOLD * DRAG_THRESHOLD:
			return
		_dragging = true
		if menu != null:
			menu.begin_drag(_fob)
	var viewport := command.get_viewport()
	var camera := viewport.get_camera_3d()
	var view := []
	if is_instance_valid(camera):
		view = [camera, camera.get_camera_transform(), camera.get_camera_projection(),
			viewport.get_visible_rect().size]
	if not recheck and cursor == _last_cursor and view == _last_view:
		var owner = _candidate.get("join_owner")
		var route := _read_route_state(owner) if is_instance_valid(owner) else []
		if _same_route(route, _hover_route_state):
			return
	_last_cursor = cursor
	_last_view = view
	var target := _ground() + _offset
	var shared_indices: PackedInt32Array = _current.get("shared_indices", PackedInt32Array())
	if not _insert and shared_indices.has(_drag_index):
		_candidate = _network.preview_move(_fob, _drag_index, target) if target.is_finite() else {}
		_hover_route_state = []
		return
	var points: PackedVector2Array = _current.points.duplicate()
	if _insert:
		points.insert(_drag_index, target)
	_candidate = _preview_join(camera, cursor, points) if is_instance_valid(camera) else {}
	if _candidate.is_empty() and target.is_finite():
		points[_drag_index] = target
		_candidate = _network.preview(_fob, points)
	var owner = _candidate.get("join_owner")
	_hover_route_state = _read_route_state(owner) if is_instance_valid(owner) else []

func _apply(candidate: Dictionary) -> bool:
	if candidate.is_empty() or not _network.apply(_fob, candidate):
		return false
	_refresh_route()
	return true

func _refresh_route() -> void:
	_route_state = _read_route_state(_fob)
	_point_state = _network.point_state(_fob)
	_current = _network.current(_fob)
