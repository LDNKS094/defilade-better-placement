var _bf_route_overlay: Control

func _bf_hide_supply_line(f: Fob) -> bool:
	if (not is_instance_valid(_bf_route_overlay) or not is_instance_valid(_bf_placement)
			or build_mode or placing_order() or game._noinput or game.match_over
			or game.view_below or spectating or out_watching):
		return false
	return _bf_route_overlay.call(&"replaces_supply_line", selected_fob, f)

func _unhandled_input(event: InputEvent) -> void:
	if is_instance_valid(_bf_placement):
		var editor = _bf_placement._route_editor
		if editor != null and editor.command == self and editor.take_unhandled(event):
			get_viewport().set_input_as_handled()
			return
	super._unhandled_input(event)
