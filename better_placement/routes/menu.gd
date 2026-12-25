extends RefCounted

var _menu: Object
var _fob: Fob
var _editor: WeakRef
var _choose: Button
var _restore: Button

func sync(command, f: Fob, editor, manual: bool) -> void:
	var menu = command.get("_fob_menu") if is_instance_valid(command) else null
	if not is_instance_valid(menu) or not is_instance_valid(_menu) or _menu != menu:
		_clear()
		_menu = menu if is_instance_valid(menu) else null
	if not _is_open_for(f) or not is_instance_valid(editor):
		_fob = null
		_editor = null
		if is_instance_valid(_choose):
			_choose.hide()
		if is_instance_valid(_restore):
			_restore.hide()
		return

	var template := menu.get("_buy") as Button
	if not is_instance_valid(template) or not is_instance_valid(template.get_parent()):
		_clear()
		return
	var column := template.get_parent()
	if (not is_instance_valid(_choose) or _choose.is_queued_for_deletion() or _choose.get_parent() != column
			or not is_instance_valid(_restore) or _restore.is_queued_for_deletion() or _restore.get_parent() != column):
		_clear()
		_choose = _add_button(template, "ChooseUpstream", "CHOOSE UPSTREAM",
				"Choose a supply entrance or an upstream FOB.", _choose_upstream)
		_restore = _add_button(template, "RestoreAuto", "RESTORE AUTO",
				"Let the game choose this FOB's upstream again.", _restore_auto)
	_fob = f
	if _editor == null or _editor.get_ref() != editor:
		_editor = weakref(editor)
	_choose.show()
	_restore.visible = manual

func _is_open_for(f: Fob) -> bool:
	return (is_instance_valid(f) and not f.is_queued_for_deletion() and is_instance_valid(_menu)
			and _menu.has_method(&"is_open") and _menu.call(&"is_open") and _menu.get("fob") == f)

func _add_button(template: Button, node_name: String, title: String, tip: String, action: Callable) -> Button:
	var button := template.duplicate(0) as Button
	button.name = node_name
	button.tooltip_text = tip
	button.accessibility_name = title
	button.disabled = false
	button.toggle_mode = false
	button.shortcut = null
	button.icon = null
	button.text = title
	# Stock FOB buttons render their title and cost inside a child container.
	if button.get_child_count() > 0:
		var words := button.get_child(0).get_children()
		if not words.is_empty() and words[0] is Label:
			button.text = ""
			words[0].text = title
			if words.size() > 1 and words[1] is Control:
				words[1].hide()
	button.pressed.connect(action)
	template.get_parent().add_child(button)
	return button

func _choose_upstream() -> void:
	if _is_open_for(_fob) and _editor != null:
		var editor = _editor.get_ref()
		if is_instance_valid(editor):
			editor.choose_upstream()

func _restore_auto() -> void:
	if _is_open_for(_fob) and _editor != null and is_instance_valid(_restore) and _restore.is_visible_in_tree():
		var editor = _editor.get_ref()
		if is_instance_valid(editor):
			editor.restore_auto()

func _clear() -> void:
	for button in [_choose, _restore]:
		if is_instance_valid(button) and not button.is_queued_for_deletion():
			button.hide()
			button.queue_free()
	_choose = null
	_restore = null
	_fob = null
	_editor = null

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_clear()
