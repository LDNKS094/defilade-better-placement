extends RefCounted

var _api
var _scripts := {}
var _extensions := {}
var _parents := {}

func _init(api) -> void:
	_api = api

func clear() -> void:
	_extensions.clear()
	_parents.clear()
	_scripts.clear()

# Compile the standalone script once. Replace only its first-line extends
# declaration so each live instance keeps its current parent.
func script_for(path: String) -> GDScript:
	if not _scripts.has(path):
		_scripts[path] = _api.load_script(path)
	return _scripts[path]

func persistent_script(path: String) -> GDScript:
	var script := script_for(path)
	script.set_path_cache(script.get_base_script().resource_path)
	return script

func methods(path: String) -> String:
	var source: String = script_for(path).source_code
	return source.substr(source.find("\n") + 1)

func attach_script(node: Node, path: String, extra := "") -> GDScript:
	return attach(node, methods(path), extra)

func attach(node: Node, methods: String, extra := "") -> GDScript:
	var parent := node.get_script() as GDScript
	if parent == null:
		_api.log_error("Missing GDScript on %s" % node.name)
		return null
	var extension := _extend(parent, methods, false, not extra.is_empty())
	if extension != null and not extra.is_empty():
		extension = _extend(extension, extra, true)
	if extension == null:
		return null
	# SaveGraph identifies live nodes by script path. Keep ResourceLoader's original binding.
	if parent.resource_path.begins_with("res://"):
		extension.set_path_cache(parent.resource_path)
	return install(node, extension)

func install(node: Node, extension: GDScript) -> GDScript:
	var saved := {}
	for prop in node.get_property_list():
		if (int(prop.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE) and not (int(prop.usage) & PROPERTY_USAGE_READ_ONLY):
			saved[prop.name] = node.get(prop.name)
	var processing := node.is_processing()
	var physics := node.is_physics_processing()
	node.set_script(extension)
	node.set_process(processing)
	node.set_physics_process(physics)
	if node.get_script() != extension:
		_api.log_error("Cannot attach extension to %s" % node.name)
		return null
	for key in saved:
		if key != &"force" and not is_same(node.get(key), saved[key]):
			node.set(key, saved[key])
	if saved.has(&"force"):
		node.set(&"force", saved[&"force"])
	return extension

func _extend(parent: GDScript, methods: String, own_parent := false, intermediate := false) -> GDScript:
	# Keep only the last extension per method set. A different mod may supply a new parent.
	# Intermediate scripts keep the temporary path needed to compile optional layers.
	var cache := _parents if intermediate else _extensions
	var cached := cache.get(methods) as GDScript
	if cached != null and cached.get_base_script() == parent:
		return cached
	var path := parent.resource_path
	var source_file: FileAccess
	if path.is_empty():
		source_file = FileAccess.create_temp(FileAccess.WRITE_READ, "better_placement", "gd")
		if source_file == null:
			_api.log_error("Temporary parent file: " + error_string(FileAccess.get_open_error()))
			return null
		source_file.store_string(parent.source_code)
		source_file.flush()
		path = source_file.get_path_absolute().replace("\\", "/")
		parent.take_over_path(path)
	var extension := GDScript.new()
	extension.source_code = "extends %s\n" % JSON.stringify(path) + methods
	# Godot resolves the full inheritance chain when compiling an optional layer.
	# Rebind an anonymous external script only for the duration of reload().
	var base_file: FileAccess
	if own_parent and parent.has_meta("better_placement_external"):
		base_file = parent.get_meta("better_placement_external")
		parent.get_base_script().take_over_path(base_file.get_path_absolute().replace("\\", "/"))
	var result := extension.reload(false)
	if base_file != null:
		parent.get_base_script().resource_path = ""
	if source_file != null:
		# Optional layers share our base script across matches. Keep its path stable.
		if own_parent:
			parent.set_meta("better_placement_source", source_file)
		else:
			parent.resource_path = ""
			extension.set_meta("better_placement_external", source_file)
	if result != OK or extension.get_base_script() != parent:
		_api.log_error("Cannot extend %s: %s, same parent=%s" % [
			path, error_string(result), extension.get_base_script() == parent])
		return null
	cache[methods] = extension
	return extension
