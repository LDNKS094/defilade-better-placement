func upstream_build(bp, net: SupplyNet, at: Vector3) -> Fob:
	var tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(net, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = net.build_fob(at, g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = tool
	if f != null:
		f._raise()
	return f


func upstream_target(network, f: Fob, to: Fob) -> bool:
	for target: Dictionary in network.targets(f):
		if target.has("to") and target.to == to and target.get("at") is Vector3:
			var at: Vector3 = target.at
			if at.is_finite():
				return true
	return false


func upstream_waypoint(network, f: Fob, current: Dictionary) -> Dictionary:
	var roads: Array = current.roads
	var count: int = current.editable_count
	if count < 1:
		return {}
	var start: Vector2 = roads.front().a
	var finish: Vector2 = roads[count - 1].b
	var side := (finish - start).normalized().orthogonal()
	for offset: float in [16.0, -16.0, 28.0, -28.0]:
		var point := start.lerp(finish, 0.35) + side * offset
		var candidate: Dictionary = network.preview(f, PackedVector2Array([point]))
		if not candidate.is_empty() and candidate.path != current.path:
			return candidate
	return {}


func upstream_editor_cycle(bp, net: SupplyNet, parent: Fob, child: Fob) -> String:
	var editor = bp.get("_route_editor")
	var command: CommandLayer = g.command
	if g._intro_t >= 0:
		g._end_intro()
	command.selected_fob = parent
	g.look_at_ground(child.global_position)
	await wait_frames(3)
	var camera := command.get_viewport().get_camera_3d()
	if editor == null or camera == null:
		return "Missing route editor or camera for upstream input"
	editor.choose_upstream()
	editor.update()
	var center: Vector3 = editor.overlay._target_center({"to": child})
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = camera.unproject_position(center)
	editor._update_upstream(click.position)
	if (editor._hovered.get("to") != child
			or editor._hovered.get("refusal") != "WOULD CREATE A SUPPLY LOOP"
			or not editor._candidate.is_empty()):
		return "Hovering the downstream FOB did not refuse the supply loop"
	var parent_id := parent.get_instance_id()
	var before: Dictionary = net.links[parent_id].duplicate(true)
	var before_path := net.haul_path(parent)
	if not editor.take_unhandled(click):
		return "The editor did not handle the refused upstream click"
	click.pressed = false
	editor.take_captured(click)
	if (not editor._choosing_upstream or not editor._candidate.is_empty()
			or net.links[parent_id] != before or net.haul_path(parent) != before_path):
		return "Clicking the loop target changed the route or ended upstream selection"
	var entry: Vector3 = editor._targets[0].at
	g.look_at_ground(entry)
	g._apply_camera()
	camera.force_update_transform()
	var entry_behind := camera.is_position_behind(entry)
	var entry_screen := camera.unproject_position(entry)
	if not entry_behind:
		editor._update_upstream(entry_screen)
	var candidate_empty: bool = editor._candidate.is_empty()
	if entry_behind or editor._hovered.is_empty() or editor._hovered.to != null or candidate_empty:
		return ("Could not preview the supply entry after rejecting the loop "
				+ "(behind=%s, entry_screen=%s, hovered=%s, candidate_empty=%s)") % [
			entry_behind, entry_screen, editor._hovered, candidate_empty]
	editor.cancel()
	command.selected_fob = null
	return ""


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the upstream fixture"
	var network = bp._route_network
	if network == null:
		return "Missing Better Placement route network"
	var net: SupplyNet = g.supply
	var f := upstream_build(bp, net, Vector3(-300, 0, 0))
	if f == null or not f.built or f.house != null:
		return "Need the completed SOVIET CITY field FOB at (-300, 0, 0)"
	var path := net.haul_path(f)
	if path.size() < 2:
		return "Need a completed native route to the supply entry"
	var entry := path[0]
	var id := f.get_instance_id()
	var original: Dictionary = net.links[id].duplicate(true)
	if network.is_manual(f) or not upstream_target(network, f, null):
		return "Expected an automatic route with an available supply entry"
	var direct: Dictionary = network.preview_upstream(f, null)
	if direct.is_empty():
		return "Could not preview a direct route to the supply entry"
	if network.is_manual(f) or net.links[id] != original or net.haul_path(f) != path:
		return "Supply entry preview changed the live route"
	if not network.apply(f, direct):
		return "Could not commit the supply entry as upstream"
	if net.links[id].get("to") != null or not network.is_manual(f) or net.haul_path(f) != direct.path:
		return "The committed supply entry did not publish a manual direct route"

	var parent: Fob = null
	for target: Dictionary in network.targets(f):
		var other = target.get("to")
		if other is Fob and other != f and other.team == f.team:
			parent = other
			break
	if parent == null:
		return "Targets omitted the other friendly FOB"
	var direct_link: Dictionary = net.links[id].duplicate(true)
	var switched: Dictionary = network.preview_upstream(f, parent)
	if switched.is_empty():
		return "Could not preview a switch to the friendly FOB"
	if not network.is_manual(f) or net.links[id] != direct_link or net.haul_path(f) != direct.path:
		return "Upstream preview changed the live route"
	if not network.apply(f, switched):
		return "Could not commit the upstream switch"
	if net.links[id].get("to") != parent or not network.is_manual(f) or net.haul_path(f) != switched.path:
		return "Upstream switch did not publish the selected FOB and haul path"

	if upstream_target(network, f, f) or not network.preview_upstream(f, f).is_empty():
		return "The selected FOB was allowed as its own upstream"
	if not network.preview_upstream(parent, f).is_empty():
		return "The reverse connection was allowed to form a cycle"
	var editor_problem := await upstream_editor_cycle(bp, net, parent, f)
	if not editor_problem.is_empty():
		return editor_problem

	var waypoint := upstream_waypoint(network, f, network.current(f))
	if waypoint.is_empty() or not network.apply(f, waypoint):
		return "Could not add a waypoint to the manual route"
	if network.current(f).get("points") != waypoint.points or waypoint.points.size() != 1:
		return "The waypoint was not recorded on the manual route"
	var cleared: Dictionary = network.preview(f, PackedVector2Array())
	if cleared.is_empty() or not network.apply(f, cleared):
		return "Could not remove the last waypoint"
	if (network.current(f).get("points") != PackedVector2Array()
			or net.links[id].get("to") != parent or not network.is_manual(f)
			or net.haul_path(f) != cleared.path):
		return "Removing the last waypoint lost the selected upstream or its haul path"

	waypoint = upstream_waypoint(network, f, network.current(f))
	if waypoint.is_empty() or not network.apply(f, waypoint):
		return "Could not add a waypoint before reselecting the supply entry"
	var with_waypoint: Dictionary = net.links[id].duplicate(true)
	if not network.preview_upstream(f, f).is_empty():
		return "A FOB with a waypoint accepted itself as upstream"
	if (network.current(f).points != waypoint.points or net.links[id] != with_waypoint
			or net.haul_path(f) != waypoint.path):
		return "Refusing upstream reselection discarded the existing waypoint"
	var reselected: Dictionary = network.preview_upstream(f, null)
	if reselected.is_empty() or not reselected.points.is_empty():
		return "Reselecting the supply entry did not clear the old waypoint in preview"
	if (network.current(f).get("points") != waypoint.points or net.links[id] != with_waypoint
			or net.haul_path(f) != waypoint.path):
		return "Upstream reselection preview changed the live route"
	if not network.apply(f, reselected):
		return "Could not commit the supply entry reselection"
	if (network.current(f).get("points") != PackedVector2Array() or not network.is_manual(f)
			or net.links[id].get("to") != null or net.haul_path(f) != reselected.path
			or reselected.path[0].distance_to(entry) > 1.0):
		return "Reselecting the entry did not install its route without the old waypoint"

	print("PROBE upstream entry selection, cycle rejection, waypoint removal, refusal retaining points and successful reselection clearing points passed")
	return ""
