extends RefCounted

const Tool = CommandLayer.Tool

static func preview_only(api) -> bool:
	return api.is_online_mp() or api.is_solo_split_active()

static func _grid_facing(tool: int) -> bool:
	return Engine.has_meta("community_build_rotation") and Engine.get_meta("community_build_rotation").uses_grid_facing(tool)

# Read the local game's placement result. Only its own command path sends orders.
static func draw(placement: Node) -> void:
	var c: CommandLayer = placement._command
	var held := c._dragging and c._pit_press.is_finite()
	var axis := Vector3.BACK
	var arrow := Vector3.ZERO
	var at := c._area_at()
	if c.tool == Tool.TANKPIT and at.is_finite():
		var yaw := c._pit_yaw()
		if not is_finite(yaw):
			yaw = TankPit._yaw_for(c.game, at, c.team)
		axis = Basis(Vector3.UP, yaw).z
		# The native pit block already has a drag arrow.
		if not held or c.has_method("_bf_clear_models"):
			arrow = axis
	elif _grid_facing(c.tool):
		arrow = c._pit_face if held and c._pit_face != Vector3.ZERO else Vector3.BACK
		# An ordinary FOB uses this direction for entrance selection only.
		if c.tool != Tool.FOB:
			axis = arrow
	elif c.tool != Tool.OUTPOST and not c.has_method("_bf_clear_models"):
		placement._preview.clear()
		return
	placement._preview.draw(placement, at, held, axis, arrow)
