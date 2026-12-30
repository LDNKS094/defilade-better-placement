extends Node

signal stop_range_jobs

enum Role { DISABLED, LOCAL, WINDOW, BATTLE }

const Tool = CommandLayer.Tool
const RANGE_PREVIEW := "preview/range/mask.gd"

var _api
var _command_role := Role.DISABLED
var _role_command_id := 0
var _diagnostics
var _tools: GDScript
var _facility: GDScript
var _collision: GDScript
var _fortification: GDScript
var _pit: GDScript
var _hesco_script: GDScript
var _vanilla_fixes: GDScript
var _locale
var _preview
var _extensions
var _restore
var _command: Node
var _route_supply: SupplyNet
var _route_network
var _route_editor
var _split_routes
var _tool := -1
var _anchor := Vector3.INF
var _direction := Vector3.ZERO
var _last_drag := Vector3.ZERO
var _radar
var _checks
var _coverage: GDScript
var _range_cache: GDScript
var _atlas: GDScript
var _edge_warm: GDScript
var _edge_view: GDScript
var _range_worker: GDScript
var _range_terrain: GDScript
var _house_range: GDScript
var _trench_update: GDScript
var _scheduler: GDScript
var _sampling: GDScript
var _range_batch: GDScript
var _large_range: GDScript
var _facility_sites: GDScript
var _facility_range: GDScript
var _nest_range: GDScript

func _mod_init(api) -> void:
	_api = api
	_split_routes = api.load_script("routes/split.gd").new(api, self)
	api.register_battle_action(_split_routes.ACTION, _split_routes.battle_request)
	_extensions = api.load_script("extensions.gd").new(api)
	_restore = api.load_script("world/restore.gd").new(self)
	_tools = api.load_script("tools.gd")
	_radar = api.load_script("placement/radar.gd").new()
	_facility = api.load_script("buildings/facility.gd")
	_collision = api.load_script("world/collision.gd")
	_checks = api.load_script("placement/facility_checks.gd").new(_collision, api.load_script("placement/terrace.gd"))
	_fortification = _extensions.persistent_script("buildings/fortification.gd")
	_hesco_script = _extensions.persistent_script("buildings/hesco.gd")
	_vanilla_fixes = api.load_script("vanilla_fixes.gd")
	_preview = api.load_script("preview/preview.gd").new(_tools)
	_locale = api.load_script("localization.gd")
	api.register_setting("free_rotation", {
		"type": "bool", "label": _locale.text(_locale.ROTATION), "default": false,
		"description": _locale.text(_locale.ROTATION_HELP)
	})
	api.register_setting("building_ghost", {
		"type": "bool", "label": _locale.text(_locale.MODELS), "default": true,
		"description": _locale.text(_locale.MODELS_HELP)
	})
	api.register_setting("placement_range", {
		"type": "bool", "label": _locale.text(_locale.RANGE_LABEL), "default": true,
		"description": _locale.text(_locale.RANGE_HELP)
	})
	api.register_setting("range_fade", {
		"type": "bool", "label": _locale.text(_locale.FADE_LABEL), "default": true,
		"description": _locale.text(_locale.FADE_HELP)
	})
	_set_diagnostics(api.register_setting("diagnostics", {
		"type": "bool", "label": _locale.text(_locale.PERF), "default": false,
		"description": _locale.text(_locale.PERF_HELP), "callback": _set_diagnostics
	}))
	process_priority = 100
	get_tree().node_added.connect(_on_layer_added)
	api.log_info("Better Placement loaded (0.4.1)")

func _set_diagnostics(enabled: bool) -> void:
	if enabled == (_diagnostics != null):
		return
	if enabled:
		_diagnostics = _api.load_script("diagnostics/monitor.gd").new()
		add_child(_diagnostics)
	else:
		remove_child(_diagnostics)
		_diagnostics.queue_free()
		_diagnostics = null

func _measure(category: StringName):
	return _diagnostics.measure(category) if _diagnostics != null else null

# The menu and the local battle can run in different roles within one process.
func _placement_role() -> Role:
	if _api.is_online_mp():
		return Role.DISABLED
	if not _api.is_solo_split_active():
		return Role.LOCAL
	match _api.where():
		"window": return Role.WINDOW
		"battle": return Role.BATTLE
	return Role.DISABLED

func _single_process_game() -> bool:
	return _placement_role() == Role.LOCAL

func _on_layer_added(node: Node) -> void:
	if node is CommandLayer and not node.has_method("_bf_local_input"):
		_command_role = _placement_role()
		if _role_command_id != node.get_instance_id():
			_radar.clear()
		_role_command_id = node.get_instance_id()
		node.tree_exited.connect(_on_command_exited.bind(_role_command_id), CONNECT_ONE_SHOT)
		if _command_role != Role.LOCAL:
			_clear_route_editor()
			_clear_route_network()
		if _command_role in [Role.LOCAL, Role.WINDOW]:
			_attach_command(node, _command_role == Role.WINDOW)
		elif _command_role == Role.BATTLE:
			_attach_split_facility_command(node)
		if _command_role == Role.LOCAL:
			_api.get_game().set_meta(_restore.MODE, node.get("_bf_free_rotation"))
	elif node is Arena and not node.has_signal("_bf_box_changed"):
		if _placement_role() in [Role.LOCAL, Role.WINDOW] and _api.get_setting("placement_range", true):
			_extensions.attach_script(node, "preview/range/obstacles.gd")
	elif node is TankPit or node is Vehicle:
		_restore.unit.call_deferred(node)
	elif (node is Facility or node is Fob) and node.get_parent() is SupplyNet:
		_restore.building.call_deferred(node)
	elif node is BuildMask and node.command != null and node.command.get("_bf_placement") == self:
		if node.command.get("_bf_window_preview") and not "_bf_sampling" in node.command:
			return
		var extra := ""
		if "_bf_sampling" in node.command:
			extra = _extensions.methods(RANGE_PREVIEW)
		var extension: GDScript = _extensions.attach(node, _vanilla_fixes.PAUSED_MASK + _checks.MASK, extra)
		if extension != null and not extra.is_empty():
			# Let native setup finish assigning the foreground mask before allocating its render pass.
			_preallocate_range_mask.call_deferred(node)
	elif node is WorkFootprint or node is CoverSystem or node is TacticalMap or node is TrenchNet or node is SupplyNet:
		var role := _placement_role()
		if role == Role.LOCAL:
			_attach_world(node)
		elif role in [Role.WINDOW, Role.BATTLE]:
			_attach_split_world(node, role)

func _on_command_exited(command_id: int) -> void:
	if command_id == _role_command_id:
		_role_command_id = 0
		_command_role = Role.DISABLED
		_radar.clear()
		_clear_route_editor()
		_clear_route_network()

func _preallocate_range_mask(mask: BuildMask) -> void:
	if not is_instance_valid(mask) or not mask.is_inside_tree() or mask._n > 0:
		return
	var command: CommandLayer = mask.command
	if not is_instance_valid(command) or command.build_mask != mask or command.get("_bf_placement") != self:
		return
	var _timing = _measure(&"setup")
	mask._alloc()
	mask._pass.visible = false

func _attach_command(command: CommandLayer, window_preview := false) -> void:
	var _timing = _measure(&"setup")
	var models: bool = _api.get_setting("building_ghost", true)
	var ranges: bool = _api.get_setting("placement_range", true)
	var methods: String = _extensions.methods("preview/command.gd")
	methods += "\n" + FileAccess.get_file_as_string(_api.resolve_path("placement/crossing_command.gd"))
	methods += "\n" + FileAccess.get_file_as_string(_api.resolve_path("placement/route_input.gd"))
	if window_preview:
		methods += "\n" + FileAccess.get_file_as_string(_api.resolve_path("placement/window_pit.gd"))
	else:
		var local := FileAccess.get_file_as_string(_api.resolve_path("placement/command.gd"))
		if local.is_empty():
			_api.log_error("Missing local placement commands")
			return
		methods += "\n" + local
	var extra := ""
	var free_rotation: bool = _restore.free_rotation()
	if free_rotation:
		_pit = _extensions.persistent_script("buildings/pit.gd")
		extra += _pit.ANGLE if window_preview else _pit.COMMAND
	if models or ranges:
		extra += _extensions.methods("preview/grid.gd")
	if models:
		extra += _preview.command_methods(_api)
	if ranges:
		_range_cache = _extensions.script_for("preview/range/cache.gd")
		_atlas = _extensions.script_for("preview/range/atlas.gd")
		_edge_warm = _extensions.script_for("preview/range/edge_warm.gd")
		_edge_view = _extensions.script_for("preview/range/edge_view.gd")
		_range_worker = _extensions.script_for("preview/range/worker.gd")
		_range_terrain = _extensions.script_for("preview/range/terrain.gd")
		_house_range = _extensions.script_for("preview/range/house.gd")
		_trench_update = _extensions.script_for("preview/range/trench_update.gd")
		_scheduler = _extensions.script_for("preview/range/scheduler.gd")
		_sampling = _extensions.script_for("preview/range/sampling.gd")
		_nest_range = _extensions.script_for("preview/range/nest.gd")
		_facility_sites = _extensions.script_for("preview/range/facility_warm.gd")
		_facility_range = _extensions.script_for("preview/range/facilities.gd")
		_large_range = _extensions.script_for("preview/range/large.gd")
		_range_batch = _extensions.script_for("preview/range/batch.gd")
		_coverage = _extensions.script_for("preview/range/factory_coverage.gd")
		extra += _extensions.script_for(RANGE_PREVIEW).COMMAND_RANGE
	if _extensions.attach(command, methods, extra) != null:
		command.set("_bf_window_preview", window_preview)
		command.set("_bf_placement", self)
		command.set("_bf_free_rotation", free_rotation)
		if ranges:
			command.set("_bf_range_fade", _api.get_setting("range_fade", true))

func _attach_split_facility_command(command: CommandLayer) -> void:
	var methods: String = _extensions.methods("placement/split_facility.gd")
	methods += "\n" + FileAccess.get_file_as_string(_api.resolve_path("placement/crossing_command.gd"))
	if _extensions.attach(command, methods) != null:
		command.set("_bf_facility_owner", self)
		var free_rotation: bool = _restore.free_rotation()
		command.set("_bf_free_rotation", free_rotation)
		_api.get_game().set_meta(_restore.MODE, free_rotation)
		if free_rotation:
			_pit = _extensions.persistent_script("buildings/pit.gd")

func _attach_split_world(node: Node, role: Role) -> void:
	if node is SupplyNet:
		var methods: String = _extensions.methods("world/roads.gd")
		methods += "\n" + _extensions.methods("world/road_changes.gd")
		if _extensions.attach(node, methods) != null:
			node.set("_bf_slice", _collision.solid_boxes)
			node.set("_bf_route_search", _extensions.script_for("routes/pathfinding.gd").new())
			var reconcile := Callable(node, &"_bf_reconcile_crossings")
			if not node.is_connected(&"crossings_changed", reconcile):
				node.connect(&"crossings_changed", reconcile)
		if role == Role.WINDOW:
			node.set_meta("bp_receive_facility", _receive_split_facility.bind(node))
			node.set_meta("bp_receive_route_points", _split_routes.receive.bind(node))
			node.set_meta("bp_receive_fob", _receive_split_fob.bind(node))
			node.set_meta("bp_receive_pit", _receive_split_pit)
			node.set_meta("bp_receive_tower", _receive_split_tower.bind(node))
		else:
			node.set_meta("bp_send_facility", true)
			node.set_meta("bp_send_fob", true)
	elif role == Role.WINDOW and node is WorkFootprint and not node.has_method("_bf_pits"):
		if not _preview.is_outline(node) and _extensions.attach_script(node, "buildings/construction.gd") != null:
			node.set("_bf_native_pits", true)
	elif node is TrenchNet:
		_attach_crossing_trench(node)
	elif (node is CoverSystem or node is TacticalMap) and _restore.free_rotation():
		_attach_geometry(node)

func _receive_split_tower(tower: Tower, event: Array, supply: SupplyNet) -> Tower:
	if (_placement_role() != Role.WINDOW or supply != tower.game.get("supply")
			or event.size() != 6 or not event[4] is Dictionary or not event.back() is PackedInt32Array):
		return tower
	var yaw = event[4].get("bp_yaw")
	if yaw is float and is_finite(yaw):
		_apply_tower_yaw(tower, yaw)
	return tower

func _apply_tower_yaw(tower: Node3D, yaw: float) -> void:
	tower.rotation.y = yaw
	tower.set_meta("_bf_work_site", true)

func _receive_split_pit(yaw: float) -> TankPit:
	if (_placement_role() == Role.WINDOW and is_instance_valid(_pit) and is_finite(yaw)
			and not is_zero_approx(sin(yaw)) and not is_zero_approx(cos(yaw))):
		var pit: TankPit = _pit.new()
		pit.set("_bf_yaw", yaw)
		pit.set("_bf_slice", _collision.solid_boxes)
		return pit
	return TankPit.new()

func _receive_split_facility(facility: Facility, event: Array, supply: SupplyNet) -> Facility:
	if (_placement_role() != Role.WINDOW or supply != _api.get_game().get("supply")
			or event.size() != 8 or not event[3] is int
			or not event.back() is PackedInt32Array or not event[6] is Dictionary):
		return facility
	var tool: int = _tools.split_facility_tool(event[3])
	var yaw = event[6].get("bp_yaw")
	if tool >= 0 and yaw is float and is_finite(yaw):
		_attach_building(facility, tool, Basis(Vector3.UP, yaw).z, false)
	return facility

func _receive_split_fob(fob: Fob, event: Array, supply: SupplyNet) -> Fob:
	if (_placement_role() != Role.WINDOW or supply != _api.get_game().get("supply")
			or event.size() != 8 or not event[6] is Dictionary or not event.back() is PackedInt32Array):
		return fob
	# Bit 4 denotes native Outpost; bit 2 selects the concrete post setup.
	var flags := int(event[5])
	var tool := Tool.BUNKER_FORT if (flags & 2) != 0 else Tool.FOB
	if (flags & 4) != 0 or (tool == Tool.FOB and FobHouse.site_of(_api.get_game(), event[1]) != null):
		return fob
	var yaw = event[6].get("bp_yaw")
	if yaw is float and is_finite(yaw):
		_attach_building(fob, tool, Basis(Vector3.UP, yaw).z)
	return fob

func _on_split_fob_added(node: Node, supply: SupplyNet, tool: int, axis: Vector3) -> void:
	if (node is Fob and node.get_parent() == supply
			and node.post == (tool == Tool.BUNKER_FORT) and _attach_building(node, tool, axis)):
		node.set_meta("bp_split_fob", true)

func _on_split_facility_added(node: Node, supply: SupplyNet, tool: int, axis: Vector3) -> void:
	if node is Facility and node.get_parent() == supply and _attach_building(node, tool, axis):
		node.set_meta("bp_split_facility_kind", _tools.facility_kind(tool))

func _attach_world(node: Node) -> void:
	if node is WorkFootprint and not node.has_method("_bf_pits"):
		if not _preview.is_outline(node):
			_extensions.attach_script(node, "buildings/construction.gd")
	elif node is TrenchNet:
		_attach_crossing_trench(node)
	elif node is CoverSystem or node is TacticalMap:
		if _restore.free_rotation():
			_attach_geometry(node)
	elif node is SupplyNet:
		var methods: String = _extensions.methods("world/roads.gd")
		methods += "\n" + _extensions.methods("world/road_changes.gd")
		if _extensions.attach(node, methods) != null:
			node.set("_bf_slice", _collision.solid_boxes)
			var route_search: GDScript = _extensions.script_for("routes/pathfinding.gd")
			if route_search != null:
				node.set("_bf_route_search", route_search.new())

func _attach_crossing_trench(node: TrenchNet) -> void:
	var methods: String = _extensions.methods("world/crossing_ground.gd")
	methods += "\n" + _extensions.methods("world/plank_ground.gd")
	methods += "\n" + _extensions.methods("world/planks.gd")
	methods += "\n" + _extensions.methods("world/crossings.gd")
	if _restore.free_rotation():
		methods += "\n" + _extensions.methods("world/trench.gd")
	_extensions.attach(node, methods)

func _attach_geometry(node: Node) -> bool:
	if node is CoverSystem:
		return _extensions.attach_script(node, "world/cover.gd") != null
	if _extensions.attach_script(node, "world/navigation.gd") == null:
		return false
	node.set("_bf_slice", _collision.solid_boxes)
	return true

func _mod_unload() -> void:
	_clear_route_editor()
	_clear_route_network()
	stop_range_jobs.emit()
	_set_diagnostics(false)
	if is_inside_tree():
		get_tree().node_added.disconnect(_on_layer_added)
	set_process(false)
	set_process_input(false)
	_extensions.clear()
	_radar.clear()
	_checks.samples.free()
	_cancel()
	if is_instance_valid(_command) and _command.has_method("_bf_local_input"):
		_command._bf_placement = null
		_preview.release(_command, _tool)

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_cancel()
		if _route_editor != null:
			_route_editor.focus_lost()
	elif what == NOTIFICATION_PAUSED and _route_editor != null:
		_route_editor.cancel()

func _end_drag() -> void:
	_anchor = Vector3.INF
	_direction = Vector3.ZERO
	_last_drag = Vector3.ZERO

func _cancel() -> void:
	_preview.clear()
	if is_instance_valid(_command) and _command.has_method("_bf_managed") and _command.get("tool") == _tool:
		if _anchor.is_finite():
			_command.set("_dragging", false)
			_command.set("_pit_press", Vector3.INF)
		if _tool in [Tool.OUTPOST, Tool.TANKPIT]:
			_command.set("_pit_face", Vector3.ZERO)
	_end_drag()

func _active_tool(command: Node) -> int:
	if not is_instance_valid(command) or not command.is_inside_tree() or not command.can_process():
		return -1
	if not command.get("build_mode") or (command.get("_dragging") and command.get("_erasing")):
		return -1
	if command.get("net_mouse") != null or command.get("net_says") != null:
		return -1
	var tool := int(command.get("tool"))
	if tool == Tool.FOB and FobHouse.enabled and not _anchor.is_finite():
		var under: Vector3 = command.call("_ground_under_mouse")
		if under.is_finite() and FobHouse.site_of(command.get("game"), under) != null:
			return -1
	return tool if _tools.rotates(tool) else -1

func _sync() -> bool:
	if _api == null:
		return false
	var game: Node = _api.get_game()
	var command: Node = game.get("command") if is_instance_valid(game) else null
	if command != null and command.get("_bf_placement") != self:
		command = null
	var tool := _active_tool(command)
	if command != _command or tool != _tool:
		_cancel()
		_command = command
		_tool = tool
		var _select_time = _measure(&"model_select")
		_preview.select_tool(command, tool, _api)
	return tool >= 0

func _input(event: InputEvent) -> void:
	if _command_role != Role.LOCAL and _command_role != Role.WINDOW:
		return
	if _route_editor != null and _route_editor.take_captured(event):
		get_viewport().set_input_as_handled()
		return
	if _command_role == Role.WINDOW:
		var game: Node = _api.get_game()
		var command = game.get("command") if is_instance_valid(game) else null
		if (_placement_role() != Role.WINDOW or not is_instance_valid(command)
				or (command.tool not in [Tool.TANKPIT, Tool.TOWER, Tool.RADAR] and not _tools.is_base(command.tool)
					and command.tool not in _tools.SPLIT_FACILITY_TOOLS)):
			return
	var _timing = _measure(&"input")
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_cancel()
		return
	if not event is InputEventMouseButton or event.button_index not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		return
	if not _sync():
		return
	if event.button_index == MOUSE_BUTTON_RIGHT:
		if event.pressed:
			_cancel()
		return
	if event.pressed:
		_anchor = _command.call("_area_at")
		_last_drag = Vector3.ZERO
		_direction = Vector3.ZERO
		return
	if not _anchor.is_finite() or not _command.get("_dragging"):
		_end_drag()
		return
	get_viewport().set_input_as_handled()
	_update_direction(event.ctrl_pressed)
	_commit()

func _update_direction(ctrl_held: bool) -> void:
	if _tool == Tool.OUTPOST:
		_command.set("_pit_face", _direction)
		_command.call("_pit_motion")
		_direction = _command.get("_pit_face")
		return
	var cursor: Vector3 = _command.call("_ground_under_mouse")
	if cursor.is_finite():
		var drag := cursor - _anchor
		drag.y = 0.0
		if drag.length() >= CommandLayer.PIT_AIM_MIN:
			_last_drag = drag
	if _last_drag == Vector3.ZERO:
		return
	if ctrl_held and _command._bf_free_rotation:
		_direction = _last_drag.normalized()
	elif absf(_last_drag.x) > absf(_last_drag.z):
		_direction = Vector3(signf(_last_drag.x), 0.0, 0.0)
	else:
		_direction = Vector3(0.0, 0.0, signf(_last_drag.z))

func _axis(at: Vector3) -> Vector3:
	if _direction != Vector3.ZERO:
		return _direction
	if _tool == Tool.TANKPIT:
		var yaw: float = TankPit._yaw_for(_command.get("game"), at, _command.get("team"))
		return Basis(Vector3.UP, yaw).z
	return Vector3.BACK

func _on_added(node: Node, supply: Node, axis: Vector3) -> void:
	if node.get_parent() != supply:
		return
	var is_base: bool = _tools.is_base(_tool)
	if is_base:
		if not node is Fob or node.get("post") != (_tool == Tool.BUNKER_FORT):
			return
	elif not node is Facility:
		return
	_attach_building(node, _tool, axis)

func _attach_building(node: Node, tool: int, axis: Vector3, order_barracks := true) -> bool:
	var is_base := node is Fob
	var methods: String = _facility.FACING_STATE + (_fortification.FOB_SETUP if is_base else _facility.FACILITY_SETUP)
	if tool == Tool.FACTORY:
		methods += _facility.FACTORY_EXIT
	elif tool == Tool.BARRACKS:
		methods += _facility.BARRACKS_EXIT
		if order_barracks:
			methods += _facility.BARRACKS_ORDERS
	elif tool == Tool.HELIPAD:
		methods += _vanilla_fixes.HELIPAD_MARK
	if _extensions.attach(node, methods) == null:
		return false
	if is_base:
		node.set("_bf_slice", _collision.solid_boxes)
		node.set("_bf_overlap", _collision.building_overlap)
		node.set("_bf_bunker", _fortification)
		node.set("_bf_hesco", _hesco_script)
	if tool == Tool.FACTORY:
		node.set("_bf_register", _register_vehicle)
		node.set("_bf_lane_test", _collision.building_overlap)
	node.set("_bf_direction", axis)
	node.set_meta("bp_tool", tool)
	return true

func _register_vehicle(factory: Facility, unit: Vehicle) -> void:
	if _extensions.attach(unit, _facility.VEHICLE_EXIT) == null:
		return
	unit.set_meta("bp_rotation", true)
	unit.call("_bf_align", factory)

func _commit() -> void:
	if _command_role == Role.WINDOW:
		_command.set("_pit_face", _direction)
		_submit()
		_command.call("_refresh_ghost")
		return
	# Offline setup supplies the direction. Do not also submit a native grid turn.
	if _tool not in [Tool.TANKPIT, Tool.OUTPOST]:
		_command.set("_pit_face", Vector3.ZERO)
	match _tool:
		Tool.RADAR:
			_radar.commit(_command, _axis(_anchor), _submit, _api)
			return
		Tool.TOWER:
			var before: Dictionary = _command.get("_last_click")
			var axis := _axis(_anchor)
			_submit()
			var after: Dictionary = _command.get("_last_click")
			if after != before and after.has("node"):
				var building: Node3D = after.node.get_ref()
				if is_instance_valid(building):
					_apply_tower_yaw(building, atan2(axis.x, axis.z))
		Tool.OUTPOST, Tool.TANKPIT:
			_command.set("_pit_face", _direction)
			_submit()
		_:
			_submit(_on_added.bind(_command.get("game").get("supply"), _axis(_anchor)))
	_command.call("_refresh_ghost")

func _submit(listener := Callable()) -> void:
	var _timing = _measure(&"commit")
	if not listener.is_null():
		get_tree().node_added.connect(listener)
	var scoped: bool = _checks.begin(_command)
	_command.call("_commit")
	if scoped:
		_command.game.remove_meta("bp_facility_turn")
	if not listener.is_null():
		get_tree().node_added.disconnect(listener)
	_preview.clear()
	_end_drag()

func _sync_route_editor() -> void:
	var game: Node = _api.get_game()
	var command = game.get("command") if is_instance_valid(game) else null
	var supply = game.get("supply") if is_instance_valid(game) else null
	if not is_instance_valid(supply) or not is_instance_valid(_route_supply) or supply != _route_supply:
		_clear_route_editor()
		_clear_route_network()
		_route_supply = supply if is_instance_valid(supply) else null
	if (not is_instance_valid(supply) or not "_bf_route_network" in supply
			or supply.get("_bf_route_search") == null):
		return
	if _route_network == null:
		if (not SaveGame.pending.is_empty() or game.arena == null
				or game.arena.plan == null or game.arena.field == null):
			return
		var solver = _api.load_script("routes/solver.gd").new()
		_route_network = _api.load_script("routes/network.gd").new(
				solver, _api.load_script("routes/constraints.gd"), _api.load_script("routes/records.gd"))
		_route_network.grading = _api.load_script("routes/grading.gd").new()
		if _command_role == Role.LOCAL:
			_route_network.restore_records(supply)
		else:
			_route_network.split_mode = true
			if _command_role == Role.WINDOW:
				_route_network.split_request = _split_routes.request
		supply.set("_bf_route_network", _route_network)
	if (not is_instance_valid(command) or not command.is_inside_tree()
			or not command.has_method("_bf_local_input") or command.get("_bf_placement") != self):
		_clear_route_editor()
		return
	if _route_editor != null and not is_same(_route_editor.command, command):
		_clear_route_editor()
	if _route_editor != null:
		return
	var marks: Control = command.get("_overlay")
	if not is_instance_valid(marks):
		return
	var overlay: Control = _api.load_script("routes/overlay.gd").new()
	overlay.set("readout", _api.load_script("routes/readout.gd").new())
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.hide()
	marks.get_parent().add_child(overlay)
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_route_editor = _api.load_script("routes/editor.gd").new(command, _route_network, overlay)
	_route_editor.shared = _api.load_script("routes/shared.gd").new(_route_network)
	_route_editor.menu = _api.load_script("routes/menu.gd").new()

func _clear_route_network() -> void:
	if _split_routes != null:
		_split_routes.clear()
	if is_instance_valid(_route_supply) and "_bf_route_network" in _route_supply:
		_route_supply.set("_bf_route_network", null)
	_route_network = null
	_route_supply = null


func _clear_route_editor() -> void:
	if _route_editor == null:
		return
	if _route_editor.menu != null and is_instance_valid(_route_editor.command):
		_route_editor.menu.sync(_route_editor.command, null, _route_editor)
	var overlay = _route_editor.overlay
	if is_instance_valid(overlay):
		overlay.hide()
		overlay.queue_free()
	_route_editor = null

func _process(_delta: float) -> void:
	var _timing = _measure(&"update")
	if _command_role in [Role.LOCAL, Role.WINDOW, Role.BATTLE] and _placement_role() == _command_role:
		if _command_role != Role.WINDOW:
			_radar.update()
		_sync_route_editor()
		_split_routes.update()
		if _route_editor != null:
			_route_editor.update()
	# No area callback when the player leaves placement or switches to a brush.
	if (not is_instance_valid(_command) or not _command.is_inside_tree()
			or (_tool >= 0 and (_command.tool != _tool or not _command._bf_placing()))):
		_sync()

func _prepare_area() -> void:
	var _timing = _measure(&"rotation")
	if _anchor.is_finite():
		if not _command.get("_dragging") or not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_end_drag()
		else:
			_update_direction(Input.is_key_pressed(KEY_CTRL))
	if _tool in [Tool.TANKPIT, Tool.OUTPOST]:
		_command.set("_pit_face", _direction)
