extends CommandLayer

var _bf_facility_owner: Node
var _bf_free_rotation: bool

func _commit_area() -> void:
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
