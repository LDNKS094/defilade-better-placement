extends Arena

# New boxes append to boxes. Only edits to existing indices need a notification.
signal _bf_box_changed(index: int)

func _kill_box(b: Dictionary) -> void:
	super._kill_box(b)
	_bf_box_changed.emit(b.id)

func _reshape(b: Dictionary) -> void:
	super._reshape(b)
	_bf_box_changed.emit(b.id)
