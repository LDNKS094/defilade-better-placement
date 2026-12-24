extends RefCounted

# SaveGame exposes the pending world before building the map and command layer.
# SaveGraph restores the game node's metadata later, including on an unmarked save.
const MODE := "bp_free_rotation"

var _bp: Node

func _init(placement: Node) -> void:
	_bp = placement

func free_rotation() -> bool:
	var setting: bool = _bp._api.get_setting("free_rotation", false)
	if SaveGame.pending.is_empty():
		return setting
	var world: Dictionary = SaveGame.pending.world
	var record: Dictionary = world.objs[world.game]
	var metadata: Dictionary = record.get_or_add("m", {})
	return metadata.get_or_add(MODE, setting)

# A cancelled placement can free the node before deferred argument conversion.
func building(node) -> void:
	if not is_instance_valid(node) or not node.has_meta("bp_tool") or "_bf_direction" in node:
		return
	if not _bp._single_process_game():
		return
	var _timing = _bp._measure(&"restore")
	if not _bp._attach_building(node, node.get_meta("bp_tool"), node.basis.z):
		return
	if node is Fob:
		if node.hesco != null:
			node._bf_offsets = FobDoors.offs(node)
			node.hesco = _restore_part(node.hesco, _bp._hesco_script.new(node, node.og))
			var groups = node.get_meta("bp_walls")
			node.hesco._groups = groups[0]
			node.hesco._local_boxes = groups[1]
		elif node.dug != null:
			node.dug = _restore_part(node.dug, _bp._fortification.new(node))

func _restore_part(part, replacement):
	for prop in part.get_property_list():
		if (prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE) and not (prop.usage & PROPERTY_USAGE_READ_ONLY):
			replacement.set(prop.name, part.get(prop.name))
	return replacement

func unit(node) -> void:
	if not is_instance_valid(node) or not node.has_meta("bp_rotation") or not _bp._single_process_game():
		return
	var _timing = _bp._measure(&"restore")
	if node is Vehicle and node.factory_departing() and not node.has_method("_bf_align"):
		_bp._extensions.attach(node, _bp._facility.VEHICLE_EXIT)
	elif node is TankPit and not node.has_method("_bf_opening"):
		var script = _bp._extensions.persistent_script("buildings/pit.gd")
		if _bp._extensions.install(node, script) == null:
			return
		node._bf_yaw = node.rotation.y
		node._bf_slice = _bp._collision.solid_boxes
		node._bf_cuts.assign(node.get_meta("bp_rotation"))
		node.set_meta("bp_rotation", node._bf_cuts)
