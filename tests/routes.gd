func routes_road_shape(roads: Array) -> Array:
	var shape := []
	for road in roads:
		shape.append([road.a, road.b, road.width])
	return shape

func routes_snapshot(f: Fob) -> Array:
	var link: Dictionary = g.supply.links[f.get_instance_id()]
	return [link.to, routes_road_shape(link.roads), g.supply.haul_path(f),
		f.delivery_point(), routes_road_shape(g.arena.plan.roads)]

func routes_xz(at: Vector3) -> Vector2:
	return Vector2(at.x, at.z)

func routes_point_order(path: PackedVector3Array, point: Vector2) -> float:
	for i in range(1, path.size()):
		var a := routes_xz(path[i - 1])
		var b := routes_xz(path[i])
		var nearest := Geometry2D.get_closest_point_to_segment(point, a, b)
		if nearest.distance_to(point) < 1.0:
			return float(i) + nearest.distance_to(a) / maxf(a.distance_to(b), 0.001)
	return INF

func routes_rotated_gate(f: Fob, point: Vector2) -> bool:
	for offset in FobDoors.offs(f):
		if point.distance_to(routes_xz(f.global_position + f.global_basis * offset)) < 1.0:
			return true
	return false

func routes_new_road(roads: Array, way = null) -> Vector3:
	for road in roads:
		for weight in [0.25, 0.5, 0.75]:
			var at: Vector2 = road.a.lerp(road.b, weight)
			var world := Vector3(at.x, 0.0, at.y)
			if g.supply.off_supply_road(world, 0.0) and (way == null or not way.covers(at, 2.0)):
				return world
	return Vector3.INF

func routes_fixture(bp) -> Fob:
	var supply: SupplyNet = g.supply
	var tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(supply, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = supply.build_fob(Vector3(-300, 0, 0), g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = tool
	if f != null:
		f._raise()
	return f

func routes_pointer(at: Vector2, button: MouseButton = MOUSE_BUTTON_NONE,
		pressed: bool = false, mask: int = 0) -> void:
	var viewport: Viewport = g.command.get_viewport()
	# Native ground picking uses this viewport-space pointer, including between events.
	g.command.stage_pointer = at
	var event: InputEventMouse
	if button == MOUSE_BUTTON_NONE:
		event = InputEventMouseMotion.new()
	else:
		var click := InputEventMouseButton.new()
		click.button_index = button
		click.pressed = pressed
		event = click
	event.position = at
	event.global_position = at
	event.button_mask = mask as MouseButtonMask
	viewport.push_input(event, true)

func routes_hover_info(control: Control) -> String:
	if not is_instance_valid(control):
		return "none"
	return "%s size=%s mouse_filter=%d" % [control.get_path(), control.size, control.mouse_filter]

func routes_wait_for_loading(viewport: Viewport) -> String:
	var center := viewport.get_visible_rect().get_center()
	var loading_visible := false
	var hover: Control
	for attempt in 51:
		var loading: CanvasLayer = g.get_node_or_null("Loading") as CanvasLayer
		var outgoing: CanvasLayer = g.get_node_or_null("LoadingGoing") as CanvasLayer
		loading_visible = (loading != null and loading.visible) or (outgoing != null and outgoing.visible)
		routes_pointer(center)
		hover = viewport.gui_get_hovered_control()
		if not loading_visible and hover == null and not g._noinput:
			return ""
		if attempt < 50:
			await wait_frames(6)
	return "Route input blocked after 300 frames: Loading visible=%s noinput=%s hover={%s}" % [
		loading_visible, g._noinput, routes_hover_info(hover)]

func routes_check_playfield(viewport: Viewport, start: Vector2, finish: Vector2) -> String:
	routes_pointer(finish)
	var finish_hover := viewport.gui_get_hovered_control()
	routes_pointer(start)
	var start_hover := viewport.gui_get_hovered_control()
	if start_hover == null and finish_hover == null and not g._noinput:
		return ""
	return "Route input blocked: start {%s} finish {%s} noinput=%s" % [
		routes_hover_info(start_hover), routes_hover_info(finish_hover), g._noinput]

func routes_drag(editor, start: Vector2, finish: Vector2) -> bool:
	routes_pointer(start)
	routes_pointer(start, MOUSE_BUTTON_LEFT, true, MOUSE_BUTTON_MASK_LEFT)
	if editor._drag_index < 0:
		return false
	routes_pointer(finish, MOUSE_BUTTON_NONE, false, MOUSE_BUTTON_MASK_LEFT)
	return true

func routes_stationary_obstacle(editor, f: Fob, sites: Array[Vector2], fresh: Callable) -> String:
	var net: SupplyNet = f.net
	var before: Dictionary = editor._candidate
	var baseline := routes_snapshot(f)
	var cursor: Vector2 = g.command.pointer()
	var camera: Camera3D = g.command.get_viewport().get_camera_3d()
	var view := camera.get_camera_transform()
	var pad := Facility.new()
	net.add_child(pad)
	pad.game = g
	pad.net = net
	pad.kind = Facility.Kind.MEDIC_TENT
	pad.team = f.team
	pad.hp = 100
	if not net.facilities.has(pad):
		net.facilities.append(pad)
	var problem := "No obstacle site changed the fresh candidate"
	for at in sites:
		var shift: Vector2 = at - pad.footprint_rect().get_center()
		pad.global_position += Vector3(shift.x, 0.0, shift.y)
		var expected: Dictionary = fresh.call()
		if expected.get("path") == before.path:
			continue
		await wait_frames(3)
		if editor._candidate.get("path") != expected.get("path"):
			problem = "Stationary pointer kept a stale obstacle preview"
		else:
			problem = ""
		break
	net.facilities.erase(pad)
	pad.queue_free()
	await wait_frames(3)
	if (not g.command.pointer().is_equal_approx(cursor) or not camera.get_camera_transform().is_equal_approx(view)
			or routes_snapshot(f) != baseline):
		return "Cursor, camera, or live route changed during the stationary preview"
	if problem.is_empty() and editor._candidate.get("path") != before.path:
		return "Removing the obstacle did not restore the stationary preview"
	return problem


func routes_stationary_move(editor, f: Fob, side: Vector2) -> String:
	var viewport: Viewport = g.command.get_viewport()
	var camera := viewport.get_camera_3d()
	var point: Vector2 = editor._current.points[0]
	var start := camera.unproject_position(editor._road_world(point))
	g.command.stage_pointer = start
	var ground_start: Vector2 = editor._ground()
	if not ground_start.is_finite():
		return "Could not pick the existing waypoint"
	for distance: float in [8.0, -8.0, 14.0, -14.0]:
		var finish := camera.unproject_position(editor._road_world(point + side * distance))
		if start.distance_to(finish) < 5.0 or not viewport.get_visible_rect().grow(-24.0).has_point(finish):
			continue
		g.command.stage_pointer = finish
		var moved: Vector2 = editor._ground() + (point - ground_start)
		if editor.shared.preview_move(f, editor._current, 0, moved).is_empty():
			continue
		if not routes_check_playfield(viewport, start, finish).is_empty():
			continue
		var started := routes_drag(editor, start, finish)
		await wait_frames(2)
		var problem := "Could not drag the existing waypoint"
		if started and not editor._insert and not editor._candidate.is_empty() and editor._candidate.get("join_owner") == null:
			var sites: Array[Vector2] = [moved]
			problem = await routes_stationary_obstacle(editor, f, sites, func():
				return editor.shared.preview_move(f, editor._current, 0, moved))
		editor.cancel()
		routes_pointer(finish, MOUSE_BUTTON_LEFT)
		return problem
	return "No valid drag target for the existing waypoint"


func routes_stationary_upstream(editor, f: Fob, network) -> String:
	var camera: Camera3D = g.command.get_viewport().get_camera_3d()
	var entry: Vector3 = f.net.gates[f.team]
	editor.choose_upstream()
	g.look_at_ground(entry)
	g._apply_camera()
	camera.force_update_transform()
	routes_pointer(camera.unproject_position(entry))
	await wait_frames(2)
	var problem := "Could not hover the supply entry for the stationary preview"
	if editor._hovered.has("to") and editor._hovered.to == null and not editor._candidate.is_empty():
		var sites: Array[Vector2] = []
		for road: TownPlan.Road in editor._candidate.roads:
			if road.a.distance_to(road.b) >= 8.0:
				sites.append(road.a.lerp(road.b, 0.5))
		problem = await routes_stationary_obstacle(editor, f, sites, func(): return network.preview_upstream(f, null))
	editor.cancel()
	return problem


func routes_input(f: Fob, editor, network) -> String:
	await wait_frames(2)
	var viewport: Viewport = g.command.get_viewport()
	var loading_problem: String = await routes_wait_for_loading(viewport)
	if not loading_problem.is_empty():
		return loading_problem
	if g._intro_t >= 0:
		g._end_intro()
	var menu = g.command.get("_fob_menu")
	menu.open_on(g, f)
	await wait_frames(3)
	var choose: Button = editor.menu._choose
	if not is_instance_valid(choose) or not choose.is_visible_in_tree() or choose.get_index() >= menu._buy.get_index():
		return "Missing source control above the purchase buttons"
	var alpha: float = menu.modulate.a
	var baseline := routes_snapshot(f)
	var current: Dictionary = editor._current
	var roads: Array = current.get("roads", [])
	var editable_count := clampi(int(current.get("editable_count", 0)), 0, roads.size())
	if editable_count == 0:
		return "No editable road segments for route input: current.size=%d roads=%d" % [current.size(), roads.size()]
	var camera: Camera3D = viewport.get_camera_3d()
	if camera == null:
		return "Missing route input camera"
	var playfield := viewport.get_visible_rect().grow(-40.0)
	var start := Vector2.INF
	var finish := Vector2.INF
	var anchor := Vector2.INF
	var target := Vector2.INF
	var usable := false
	var blocked := ""
	var camera_offsets: Array[Vector3] = [
		Vector3.ZERO, Vector3(30, 0, 0), Vector3(-30, 0, 0),
		Vector3(0, 0, 30), Vector3(0, 0, -30),
	]
	for road in roads.slice(0, editable_count):
		var a: Vector2 = road.a
		var b: Vector2 = road.b
		if a.distance_to(b) < 2.0:
			continue
		anchor = a.lerp(b, 0.5)
		var anchor_world: Vector3 = editor._road_world(anchor)
		var normal: Vector2 = (b - a).normalized().orthogonal()
		for camera_offset in camera_offsets:
			g.look_at_ground(anchor_world + camera_offset)
			g._apply_camera()
			camera.force_update_transform()
			await wait_frames(2)
			start = camera.unproject_position(anchor_world)
			if camera.is_position_behind(anchor_world) or not playfield.has_point(start):
				continue
			var hit: Vector2 = editor._road_at(camera, start, editable_count)
			if hit.x < 0.0:
				continue
			var index := int(hit.x)
			var from: Vector2 = roads[index].a
			var origin := from.lerp(roads[index].b, hit.y)
			g.command.stage_pointer = start
			var ground_start: Vector2 = editor._ground()
			if not ground_start.is_finite():
				continue
			for offset: float in [5.0, -5.0, 8.0, -8.0]:
				target = anchor + normal * offset
				var target_world: Vector3 = editor._road_world(target)
				finish = camera.unproject_position(target_world)
				if (camera.is_position_behind(target_world) or not playfield.has_point(finish)
						or start.distance_to(finish) < 5.0):
					continue
				g.command.stage_pointer = finish
				var ground_finish: Vector2 = editor._ground()
				if not ground_finish.is_finite():
					continue
				var point := ground_finish + (origin - ground_start)
				var preview: Dictionary = network.preview(f, PackedVector2Array([point]))
				if preview.is_empty() or preview.path == baseline[2]:
					continue
				blocked = routes_check_playfield(viewport, start, finish)
				if not blocked.is_empty():
					continue
				var point_world: Vector3 = editor._road_world(point)
				var delete_at := camera.unproject_position(point_world)
				if camera.is_position_behind(point_world) or not playfield.has_point(delete_at):
					continue
				blocked = routes_check_playfield(viewport, start, delete_at)
				if blocked.is_empty():
					usable = true
					break
			if usable:
				break
		if usable:
			break
	var coordinates := "anchor=%s target=%s start=%s finish=%s viewport=%s" % [
		anchor, target, start, finish, viewport.get_visible_rect()]
	if not usable:
		return "No unobstructed route segment with a valid short drag: %s %s" % [blocked, coordinates]

	var camera_before: Vector3 = camera.get_camera_transform().origin
	await wait_frames(2)
	var camera_after: Vector3 = camera.get_camera_transform().origin
	var projected: Vector2 = camera.unproject_position(editor._road_world(anchor))
	if g._intro_t >= 0 or camera_before.distance_to(camera_after) > 0.05 or start.distance_to(projected) > 1.0:
		return "Route input camera moved after aiming: camera=%s -> %s screen=%s -> %s intro_t=%s" % [
			camera_before, camera_after, start, projected, g._intro_t]

	blocked = routes_check_playfield(viewport, start, finish)
	if not blocked.is_empty():
		return blocked + " " + coordinates

	var overlay: Control = editor.overlay
	var drew_candidate := [false]
	var on_draw: Callable = func():
		drew_candidate[0] = bool(overlay.get("_dragging")) and not overlay.get("_candidate").is_empty()
	overlay.draw.connect(on_draw, Object.CONNECT_ONE_SHOT)
	var press_hover := routes_hover_info(viewport.gui_get_hovered_control())
	var started := routes_drag(editor, start, finish)
	await wait_frames(2)
	await RenderingServer.frame_post_draw
	if overlay.draw.is_connected(on_draw):
		overlay.draw.disconnect(on_draw)
	if not menu.is_open() or menu.modulate.a != 0.0 or g.command.selected_fob != f:
		return "Dragging must hide the FOB menu without closing it or losing selection"
	if not started or not drew_candidate[0]:
		return ("Injected left drag did not draw a route candidate: started=%s current.size=%d " +
			"gui_get_hovered_control=%s press_hover=%s _drag_index=%d candidate_empty=%s %s") % [
			started, editor._current.size(), routes_hover_info(viewport.gui_get_hovered_control()), press_hover,
			editor._drag_index, editor._candidate.is_empty(), coordinates]
	if routes_snapshot(f) != baseline:
		return "Drawing the drag candidate changed the native route"

	routes_pointer(finish, MOUSE_BUTTON_RIGHT, true, MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT)
	routes_pointer(finish, MOUSE_BUTTON_RIGHT, false, MOUSE_BUTTON_MASK_LEFT)
	routes_pointer(finish, MOUSE_BUTTON_LEFT)
	await wait_frames(2)
	if not menu.is_open() or menu.modulate.a != alpha:
		return "Cancelling a route drag did not restore the FOB menu"
	if editor._drag_index >= 0 or overlay.get("_dragging") or routes_snapshot(f) != baseline:
		return "Injected right click did not cancel the drag without changing the route"

	if not routes_drag(editor, start, finish):
		return "Injected second left drag did not start"
	await wait_frames(2)
	var candidate: Dictionary = editor._candidate
	if candidate.is_empty() or candidate.path == baseline[2]:
		return "Injected second left drag did not produce a valid candidate"
	routes_pointer(finish, MOUSE_BUTTON_LEFT)
	await wait_frames(2)
	if not menu.is_open() or menu.modulate.a != alpha:
		return "Committing a route drag did not restore the FOB menu"
	var committed: Dictionary = editor._current
	if committed.get("points") != candidate.points or g.supply.haul_path(f) != candidate.path:
		return "Injected left release did not commit the displayed candidate"

	var move_refresh := await routes_stationary_move(editor, f, (target - anchor).normalized())
	if not move_refresh.is_empty():
		return "Drag obstacle refresh: " + move_refresh

	var cleared: Dictionary = editor._network.preview(f, PackedVector2Array())
	if cleared.is_empty():
		return "Could not preview a route without the committed waypoint"
	var point: Vector2 = committed.points[0]
	var hit: Vector2 = camera.unproject_position(editor._road_world(point))
	routes_pointer(hit)
	routes_pointer(hit, MOUSE_BUTTON_RIGHT, true, MOUSE_BUTTON_MASK_RIGHT)
	routes_pointer(hit, MOUSE_BUTTON_RIGHT)
	await wait_frames(2)
	var after_delete := routes_snapshot(f)
	if (not editor._current.get("points", PackedVector2Array()).is_empty()
			or after_delete[0] != baseline[0] or after_delete[2] != cleared.path
			or after_delete[1] != routes_road_shape(cleared.roads)):
		return "Injected right click did not publish the recalculated route without the waypoint"
	var upstream_refresh := await routes_stationary_upstream(editor, f, network)
	if not upstream_refresh.is_empty():
		return "Upstream obstacle refresh: " + upstream_refresh
	print("PROBE routes stationary drag and upstream obstacle refresh passed")
	print("PROBE routes input candidate draw, cancel, commit and delete passed")
	return ""

func routes_gate_footprint_clear(roads: Array, rect: Rect2) -> bool:
	for road: TownPlan.Road in roads:
		if SupplyNet._first_hit(road.a, road.b, [rect.grow(road.width * 0.5)]) != null:
			return false
	return true


func routes_enclosed_gate(bp, f: Fob, points: PackedVector2Array) -> String:
	var network = bp._route_network
	var sh = bp._route_editor.shared
	var net: SupplyNet = f.net
	var seeded: Dictionary = network.preview(f, points.slice(0, 1))
	if seeded.is_empty() or not network.apply(f, seeded):
		return "Delivery gate: could not seed an editable waypoint"
	var route: Dictionary = sh.current(f)
	var gate := routes_xz(f.delivery_point())
	var first: TownPlan.Road = route.roads[0]
	var side: Vector2 = (first.b - first.a).normalized().orthogonal()
	var pad := Facility.new()
	net.add_child(pad)
	pad.game = g
	pad.net = net
	pad.kind = Facility.Kind.MEDIC_TENT
	pad.team = f.team
	pad.hp = 100
	var problem := "Delivery gate: no side placement covered the gate without crossing the old road"
	for direction: Vector2 in [side, -side, side.rotated(PI / 8.0), (-side).rotated(-PI / 8.0)]:
		var rect: Rect2 = pad.footprint_rect()
		var radius := 0.5 * minf(rect.size.x / maxf(absf(direction.x), 0.001), rect.size.y / maxf(absf(direction.y), 0.001))
		var shift := gate + direction * (radius + SupplyNet.BASE_CLEAR * 0.9) - rect.get_center()
		pad.global_position += Vector3(shift.x, 0.0, shift.y)
		if not routes_gate_footprint_clear(route.roads, pad.footprint_rect()):
			continue
		net.facilities.append(pad)
		if not SupplyNet._in_any(gate, net._obstacles(gate, Vector2.ZERO)):
			net.facilities.erase(pad)
			continue
		var to = net.links[f.get_instance_id()].get("to")
		var moved := (route.points[0] as Vector2) - direction * 8.0
		problem = "" if (not sh.preview_delete(f, route, 0).is_empty() and not sh.preview_move(f, route, 0, moved).is_empty()
				and not network.preview_upstream(f, to).is_empty()) else "Enclosed delivery gate refused delete, move, or upstream preview"
		break
	net.facilities.erase(pad)
	pad.queue_free()
	return problem


func routes_clearance_cycles(network, f: Fob, points: PackedVector2Array, witness: Vector3,
		edited_count: int) -> String:
	var way = g.arena.way
	var net: SupplyNet = f.net
	var at := routes_xz(witness)
	var cleared_count: int = way.segs.size()
	for cycle in range(5):
		if way.segs.size() != cleared_count or way.covers(at, 0.0) or not net.off_supply_road(witness, 0.0):
			return "Withdrawn route still covers its exclusive point or changed WayField count at cycle %d" % cycle
		if not way.masked(at):
			return "Withdrawn route lost its clearance mask at cycle %d" % cycle
		var restored: Dictionary = network.current(f)
		var restored_covered := false
		for road: TownPlan.Road in restored.get("roads", []):
			var mid: Vector2 = (road.a + road.b) * 0.5
			if way.covers(mid, 0.0) and not net.off_supply_road(Vector3(mid.x, 0.0, mid.y), 0.0):
				restored_covered = true
				break
		if not restored_covered:
			return "Current route lost road coverage after withdrawal at cycle %d" % cycle
		if cycle == 4:
			break
		var edited: Dictionary = network.preview(f, points)
		if edited.is_empty() or not network.apply(f, edited) or net.haul_path(f) != edited.path:
			return "Could not reapply the same branch at cycle %d" % cycle
		if way.segs.size() != edited_count or not way.covers(at, 0.0) or net.off_supply_road(witness, 0.0):
			return "Reapplied branch lost coverage or changed WayField count at cycle %d" % cycle
		var cleared: Dictionary = network.preview(f, PackedVector2Array())
		if cleared.is_empty() or not network.apply(f, cleared) or net.haul_path(f) != cleared.path:
			return "Could not withdraw the reapplied branch at cycle %d" % cycle
	return ""


func routes_editor_startup(bp) -> String:
	var supply: SupplyNet = g.supply
	var search = supply.get("_bf_route_search")
	var original = bp._route_network
	if original == null or bp._route_editor == null or search == null:
		return "Need an active route editor to test supply changes"

	var native := SupplyNet.new()
	g.supply = native
	bp._sync_route_editor()
	var blocked_native: bool = bp._route_network == null and bp._route_editor == null

	g.supply = supply
	supply.set("_bf_route_search", null)
	bp._sync_route_editor()
	var blocked_no_search: bool = (bp._route_network == null and bp._route_editor == null
		and supply.get("_bf_route_network") == null)
	supply.set("_bf_route_search", search)
	bp._sync_route_editor()
	native.free()

	if not blocked_native or not blocked_no_search:
		return "Route network or editor started without the supply extension or search"
	if (bp._route_network == null or bp._route_network == original or bp._route_editor == null
			or supply.get("_bf_route_network") != bp._route_network):
		return "Route editor did not start on the ready supply"
	return ""


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the fixture"
	var startup_problem := routes_editor_startup(bp)
	if not startup_problem.is_empty():
		return startup_problem
	var network = bp._route_network
	if network == null:
		return "Missing active Better Placement route network"
	var f := routes_fixture(bp)
	if f == null or not f.built or f.house != null or not f.has_method("_bf_gate"):
		return "Need the completed rotated field FOB at (-300, 0, 0)"

	var editor = bp.get("_route_editor")
	if editor == null or not is_instance_valid(editor.overlay):
		return "Route overlay was not attached to the command layer"
	var command: CommandLayer = g.command
	if not command.has_method("_bf_hide_supply_line"):
		return "Missing the native supply-line visibility hook"
	var loading_problem := await routes_wait_for_loading(command.get_viewport())
	if not loading_problem.is_empty():
		return loading_problem
	if g._intro_t >= 0:
		g._end_intro()

	var overlay: Control = editor.overlay
	var drawn := [false]
	var on_draw: Callable = func(): drawn[0] = true
	overlay.draw.connect(on_draw, Object.CONNECT_ONE_SHOT)
	command.selected_fob = f
	g.look_at_ground(f.global_position)
	await wait_frames(3)
	await RenderingServer.frame_post_draw
	var shown: bool = drawn[0] and overlay.is_visible_in_tree() and overlay.get("_fob") == f
	var displayed_route: Dictionary = overlay.get("_current")
	var has_roads: bool = not displayed_route.get("roads", []).is_empty()
	var ordinary: bool = (not overlay.get("_dragging") and not overlay.get("_choosing")
			and overlay.get("_hovered").is_empty())
	var hidden_while_selected: bool = command.call("_bf_hide_supply_line", f)
	command.selected_fob = null
	await wait_frames(2)
	if overlay.draw.is_connected(on_draw):
		overlay.draw.disconnect(on_draw)
	if not shown or not has_roads or not ordinary or overlay.is_visible_in_tree():
		return "Expected the overlay to draw the selected FOB's road in ordinary mode and hide on deselection"
	var hidden_after_deselection: bool = command.call("_bf_hide_supply_line", f)
	if not hidden_while_selected or hidden_after_deselection:
		return "Expected the native supply line to hide on selection and return on deselection"
	print("PROBE routes overlay and native supply-line visibility passed")

	var supply: SupplyNet = g.supply
	var before := routes_snapshot(f)
	var original: PackedVector3Array = before[2]
	var current: Dictionary = network.current(f)
	if original.size() < 2 or current.is_empty() or not current.points.is_empty():
		return "Need an untouched native supply route"
	if routes_road_shape(current.roads) != before[1] or current.path != original:
		return "Current route differs from native link or haul_path"
	if not routes_rotated_gate(f, routes_xz(original[-1])):
		return "Native haul_path does not end at a rotated gate"

	var entry: Vector2 = routes_xz(original[0])
	var door: Vector2 = routes_xz(original[-1])
	var sideways: Vector2 = (entry - door).normalized().orthogonal()
	var added: Dictionary = {}
	var moved: Dictionary = {}
	var witness := Vector3.INF
	# Try both sides of the native route, keeping the same upstream waypoint.
	var offsets: Array[float] = [16.0, -16.0, 28.0, -28.0]
	for offset in offsets:
		var near: Vector2 = door.lerp(entry, 0.25) + sideways * offset
		var far: Vector2 = door.lerp(entry, 0.55) + sideways * offset
		var points := PackedVector2Array([near, far])
		added = network.preview(f, points)
		if added.is_empty() or added.points != points or added.path == original:
			continue
		points = points.duplicate()
		points[0] = near + sideways * offset * 0.5
		moved = network.preview(f, points)
		if moved.is_empty() or moved.points != points or moved.path == added.path:
			continue
		witness = routes_new_road(moved.roads)
		if witness.is_finite():
			break
	var after_preview: Dictionary = network.current(f)
	if routes_snapshot(f) != before or after_preview.is_empty() or not after_preview.points.is_empty():
		return "Add/move previews changed the live route before apply"
	if not witness.is_finite():
		return "Could not preview two waypoints and move one onto new ground"

	# Discard the first drag, then commit the moved candidate.
	var path: PackedVector3Array = moved.path
	var points: PackedVector2Array = moved.points
	if path.size() < 2 or path[0].distance_to(original[0]) > 1.0:
		return "Candidate haul path does not start at the supply entry"
	if not routes_rotated_gate(f, routes_xz(path[-1])):
		return "Candidate haul path does not end at a rotated gate"
	var far_order := routes_point_order(path, points[1])
	var near_order := routes_point_order(path, points[0])
	if not is_finite(near_order) or far_order >= near_order:
		return "Candidate haul path misses or reverses the edited waypoints"
	var way = g.arena.way
	if way == null:
		return "Missing WayField for route clearance checks"
	var exclusive := witness
	if way.covers(routes_xz(exclusive), 2.0):
		exclusive = routes_new_road(moved.roads, way)
	if not exclusive.is_finite():
		return "Moved route has no exclusive WayField witness"
	if not network.apply(f, moved):
		return "Apply rejected the valid moved route"
	var edited_count: int = way.segs.size()
	if not way.covers(routes_xz(exclusive), 0.0):
		return "Committed route did not cover its exclusive WayField point"
	var edited := routes_snapshot(f)
	if edited[0] != before[0] or edited[1] != routes_road_shape(moved.roads) or edited[2] != path:
		return "Apply did not install candidate roads and native haul_path"
	if supply.off_supply_road(witness, 0.0):
		return "Committed route was not published to the native road network"
	if network.current(f).get("points") != points:
		return "Current route lost the committed waypoint order"
	if not routes_xz(f.delivery_point()).is_equal_approx(routes_xz(path[-1])):
		return "Committed gate and haul destination differ"
	var truck: Vehicle = supply._spawn_truck(f)
	if truck == null:
		return "Native supply could not spawn a truck for the edited route"
	if (not is_finite(routes_point_order(truck._route, points[0]))
			or not is_finite(routes_point_order(truck._route, points[1]))):
		return "A new native truck did not receive the edited haul path"

	var cleared: Dictionary = network.preview(f, PackedVector2Array())
	if cleared.is_empty() or not cleared.points.is_empty() or cleared.path.size() < 2:
		return "Delete-all did not calculate a route without waypoints"
	if routes_snapshot(f) != edited or network.current(f).get("points") != points:
		return "Delete-all preview changed the live route before apply"
	if not network.apply(f, cleared):
		return "Apply rejected the recalculated route"
	var after_delete := routes_snapshot(f)
	if (after_delete[0] != before[0] or after_delete[1] != routes_road_shape(cleared.roads)
			or after_delete[2] != cleared.path):
		return "Delete-all did not publish the recalculated roads and haul path"
	if (not routes_rotated_gate(f, routes_xz(cleared.path[-1]))
			or not routes_xz(f.delivery_point()).is_equal_approx(routes_xz(cleared.path[-1]))):
		return "Recalculated haul path does not end at the rotated delivery gate"
	if network.current(f).get("points") != PackedVector2Array():
		return "Delete-all left committed waypoints"
	var clearance_problem := routes_clearance_cycles(network, f, points, exclusive, edited_count)
	if not clearance_problem.is_empty():
		return clearance_problem
	print("PROBE routes native path ", original.size(), " -> ", path.size(), " -> ", cleared.path.size())
	var old_pointer: Vector2 = g.command.stage_pointer
	g.command.selected_fob = f
	var input_problem: String = await routes_input(f, editor, network)
	if input_problem.is_empty():
		input_problem = routes_enclosed_gate(bp, f, points)
	editor.focus_lost()
	g.command.stage_pointer = old_pointer
	g.command.selected_fob = null
	return input_problem
