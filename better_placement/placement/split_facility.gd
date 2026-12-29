extends CommandLayer

var _bf_facility_owner: Node
var _bf_free_rotation: bool

func _commit_area() -> void:
	if (tool == Tool.RADAR and net_mouse != null and is_instance_valid(game)
			and is_instance_valid(game.supply) and is_instance_valid(_bf_facility_owner)
			and _bf_facility_owner._placement_role() == _bf_facility_owner.Role.BATTLE):
		var axis := Vector3(_pit_face.x, 0.0, _pit_face.z)
		if axis.is_finite() and not axis.is_zero_approx():
			_commit_split_radar(axis)
			return
	if (tool == Tool.TANKPIT and _bf_free_rotation and net_mouse != null
			and is_instance_valid(_bf_facility_owner) and _bf_facility_owner._placement_role() == _bf_facility_owner.Role.BATTLE):
		var yaw := atan2(_pit_face.x, _pit_face.z)
		if is_finite(yaw) and not is_zero_approx(sin(yaw)) and not is_zero_approx(cos(yaw)):
			_bf_facility_owner._pit.commit(self, yaw, _bf_facility_owner._pit, _bf_facility_owner._collision.solid_boxes)
			return
	if (tool == Tool.TOWER and net_mouse != null and is_instance_valid(_bf_facility_owner)
			and _bf_facility_owner._placement_role() == _bf_facility_owner.Role.BATTLE
			and _pit_face.is_finite() and not Vector2(_pit_face.x, _pit_face.z).is_zero_approx()):
		var yaw := atan2(_pit_face.x, _pit_face.z)
		var added: Array[Tower] = []
		var capture := _capture_split_tower.bind(added, yaw)
		get_tree().node_added.connect(capture)
		super._commit_area()
		get_tree().node_added.disconnect(capture)
		for tower in added:
			if is_instance_valid(tower):
				tower.remove_meta("bp_split_tower_yaw")
				_bf_facility_owner._apply_tower_yaw(tower, yaw)
		return
	var base := tool in [Tool.FOB, Tool.BUNKER_FORT]
	if (net_mouse == null or not is_instance_valid(_bf_facility_owner)
			or (not base and tool not in _bf_facility_owner._tools.SPLIT_FACILITY_TOOLS)
			or _bf_facility_owner._placement_role() != _bf_facility_owner.Role.BATTLE):
		super._commit_area()
		return
	var axis := Vector3(_pit_face.x, 0.0, _pit_face.z)
	var steered := axis.is_finite() and not axis.is_zero_approx()
	axis = axis.normalized() if steered else Vector3.BACK
	var scoped: bool = not base and _bf_facility_owner._checks.begin_sample(game, tool, axis)
	var added := Callable()
	if steered:
		if not base:
			added = _bf_facility_owner._on_split_facility_added.bind(game.supply, tool, axis)
		elif tool == Tool.BUNKER_FORT or FobHouse.site_of(game, _area_at()) == null:
			added = _bf_facility_owner._on_split_fob_added.bind(game.supply, tool, axis)
	if added.is_valid():
		get_tree().node_added.connect(added)
	super._commit_area()
	if added.is_valid():
		get_tree().node_added.disconnect(added)
	if scoped:
		game.remove_meta("bp_facility_turn")

func _commit_split_radar(axis: Vector3) -> void:
	var supply: SupplyNet = game.supply
	var expected_team := team
	var added: Array[Vehicle] = []
	var capture := func(called_team: int, truck: Vehicle) -> void:
		if (called_team == expected_team and is_instance_valid(truck)
				and truck.team == expected_team and truck.kind == Vehicle.Kind.RADAR and truck.radar != null):
			added.append(truck)
	supply.radar_called.connect(capture)
	super._commit_area()
	supply.radar_called.disconnect(capture)
	if added.size() == 1 and is_instance_valid(added[0]):
		_bf_facility_owner._radar.queue_deployment(added[0], axis)

func _capture_split_tower(node: Node, added: Array[Tower], yaw: float) -> void:
	if node is Tower and node.get_parent() == game:
		node.set_meta("bp_split_tower_yaw", yaw)
		added.append(node)
