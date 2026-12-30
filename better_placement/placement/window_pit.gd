# Appended to the split window command only.
func _pit_motion() -> void:
	if not (_bf_window_preview and tool == Tool.TANKPIT and _bf_has_anchor()):
		super._pit_motion()

func _pit_yaw() -> float:
	if _bf_window_preview and tool == Tool.TANKPIT and _bf_has_anchor() and _pit_face != Vector3.ZERO:
		return atan2(_pit_face.x, _pit_face.z)
	return super._pit_yaw()
