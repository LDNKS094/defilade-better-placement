extends CommandLayer

var _bf_factory_owner: Node
var _bf_free_rotation: bool

func _commit_area() -> void:
	if (tool != Tool.FACTORY or net_mouse == null or not is_instance_valid(_bf_factory_owner)
			or _bf_factory_owner._placement_role() != _bf_factory_owner.Role.BATTLE):
		super._commit_area()
		return
	var axis := Vector3(_pit_face.x, 0.0, _pit_face.z)
	var steered := axis.is_finite() and not axis.is_zero_approx()
	axis = axis.normalized() if steered else Vector3.BACK
	var scoped: bool = _bf_factory_owner._checks.begin_sample(game, tool, axis)
	var added := Callable()
	if steered:
		added = _bf_factory_owner._on_split_factory_added.bind(game.supply, axis)
		get_tree().node_added.connect(added)
	super._commit_area()
	if steered:
		get_tree().node_added.disconnect(added)
	if scoped:
		game.remove_meta("bp_facility_turn")
