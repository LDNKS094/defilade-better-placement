extends RefCounted

var _menu: Object
var _fob: Fob
var _editor: WeakRef
var _choose: Button
var _drag_panel: Control
var _drag_alpha: float
var _drag_mouse_behavior: Control.MouseBehaviorRecursive
var _drag_focus_behavior: Control.FocusBehaviorRecursive

func sync(command, f: Fob, editor) -> void:
	var menu = command.get("_fob_menu") if is_instance_valid(command) else null
	if not is_instance_valid(menu) or not is_instance_valid(_menu) or _menu != menu:
		_clear()
		_menu = menu if is_instance_valid(menu) else null
	if not _is_open_for(f) or not is_instance_valid(editor):
		end_drag()
		_fob = null
		_editor = null
		if is_instance_valid(_choose):
			_choose.hide()
		return

	var template := menu.get("_buy") as Button
	var column := template.get_parent() as VBoxContainer if is_instance_valid(template) else null
	if not is_instance_valid(column):
		_clear()
		return
	if not is_instance_valid(_choose) or _choose.is_queued_for_deletion() or _choose.get_parent() != column:
		_clear()
		# Keep the delivery spacer between the route action and the purchase section.
		var separator_index := template.get_index() - 1
		if separator_index < 2 or not (column.get_child(separator_index) is ColorRect):
			return
		var row := column.get_child(separator_index - 2) as HBoxContainer
		var heading := row.get_child(0) as Label if row != null and row.get_child_count() > 0 else null
		if heading == null:
			return
		_choose = _add_choose_button(template, heading, row.get_combined_minimum_size().y)
		column.move_child(_choose, separator_index - 1)
	_fob = f
	if _editor == null or _editor.get_ref() != editor:
		_editor = weakref(editor)
	_choose.show()

func begin_drag(f: Fob) -> void:
	if is_instance_valid(_drag_panel) or not _is_open_for(f):
		return
	var panel := _menu as Control
	if not is_instance_valid(panel) or not panel.is_visible_in_tree():
		return
	_drag_panel = panel
	_drag_alpha = panel.modulate.a
	_drag_mouse_behavior = panel.mouse_behavior_recursive
	_drag_focus_behavior = panel.focus_behavior_recursive
	# Keep native visibility intact so the menu can still close during the drag.
	panel.modulate.a = 0.0
	panel.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
	panel.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED

func end_drag() -> void:
	if is_instance_valid(_drag_panel):
		_drag_panel.modulate.a = _drag_alpha
		_drag_panel.mouse_behavior_recursive = _drag_mouse_behavior
		_drag_panel.focus_behavior_recursive = _drag_focus_behavior
	_drag_panel = null

func _is_open_for(f: Fob) -> bool:
	return (is_instance_valid(f) and not f.is_queued_for_deletion() and is_instance_valid(_menu)
			and _menu.has_method(&"is_open") and _menu.call(&"is_open") and _menu.get("fob") == f)

func _add_choose_button(template: Button, heading: Label, min_height: float) -> Button:
	var button := template.duplicate(0) as Button
	for child in button.get_children():
		button.remove_child(child)
		child.free()
	button.name = "ChooseUpstream"
	button.tooltip_text = "Choose a supply entrance or an upstream FOB."
	button.accessibility_name = "RESELECT SUPPLY BASE"
	button.disabled = false
	button.toggle_mode = false
	button.shortcut = null
	button.icon = null
	button.text = button.accessibility_name
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.custom_minimum_size.y = min_height
	var settings := heading.label_settings
	var font := settings.font if settings != null and settings.font != null else heading.get_theme_font(&"font")
	var font_size := settings.font_size if settings != null else heading.get_theme_font_size(&"font_size")
	button.add_theme_font_override(&"font", font)
	button.add_theme_font_size_override(&"font_size", font_size)
	button.add_theme_color_override(&"font_color", Color.WHITE)
	for state in [&"normal", &"hover", &"pressed", &"hover_pressed"]:
		if not template.has_theme_stylebox(state):
			continue
		var style := template.get_theme_stylebox(state).duplicate() as StyleBox
		style.content_margin_left = 0.0
		style.content_margin_top = 0.0
		style.content_margin_bottom = 0.0
		var flat_style := style as StyleBoxFlat
		if flat_style != null and flat_style.border_width_left > 0:
			flat_style.expand_margin_left = 6.0
		button.add_theme_stylebox_override(state, style)
	button.pressed.connect(_choose_upstream)
	template.get_parent().add_child(button)
	return button

func _choose_upstream() -> void:
	if _is_open_for(_fob) and _editor != null:
		var editor = _editor.get_ref()
		if is_instance_valid(editor):
			editor.choose_upstream()

func _clear() -> void:
	end_drag()
	if is_instance_valid(_choose) and not _choose.is_queued_for_deletion():
		_choose.hide()
		_choose.queue_free()
	_choose = null
	_fob = null
	_editor = null

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_clear()
