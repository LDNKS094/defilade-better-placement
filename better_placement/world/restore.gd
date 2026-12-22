extends RefCounted

# SaveWorld restores metadata after adding each node to the scene.
var _bp: Node

func _init(placement: Node) -> void:
	_bp = placement

# SaveWorld restores _bf_roots itself when the map already has the extension.
# With free rotation off, recover the original root dictionaries once per loaded map.
var _checked_map_id := 0

func _world(game: Node, required := true) -> bool:
	if not game.map.has_method("_bf_solid"):
		var roots: Array[Dictionary] = []
		if _checked_map_id != game.map.get_instance_id():
			for box: Dictionary in game.arena.boxes:
				if box.has("_bf_rects") and not box.dead:
					roots.append(box)
			_checked_map_id = game.map.get_instance_id()
		if not required and roots.is_empty():
			return true
		if not _bp._attach_geometry(game.map):
			return false
		game.map._bf_roots = roots
	if not ("_bf_trench" in game.trench) and not _bp._attach_geometry(game.trench):
		return false
	if not game.cover.has_method("_bf_hits"):
		if not _bp._attach_geometry(game.cover):
			return false
		game.cover._bf_boxes = game.arena.boxes
	return true

# A cancelled placement can free the node before deferred argument conversion.
func building(node) -> void:
	if not is_instance_valid(node) or not node.has_meta("bp_tool") or "_bf_direction" in node:
		return
	if not _bp._single_process_game():
		return
	if not _world(node.game, _bp._checks._oblique(node)):
		return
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
	if node is Vehicle and node.factory_departing() and not node.has_method("_bf_align"):
		_bp._extensions.attach(node, _bp._facility.VEHICLE_EXIT)
	elif node is TankPit and not node.has_method("_bf_opening"):
		var script = _bp._extensions.persistent_script("buildings/pit.gd")
		if not _world(node.game) or _bp._extensions.install(node, script) == null:
			return
		node._bf_yaw = node.rotation.y
		node._bf_slice = _bp._collision.solid_boxes
		node._bf_cuts.assign(node.get_meta("bp_rotation"))
		node.set_meta("bp_rotation", node._bf_cuts)
