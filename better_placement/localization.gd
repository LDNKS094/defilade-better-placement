extends RefCounted

const ROTATION := "Free rotation"
const ROTATION_HELP := "Hold Ctrl while dragging to rotate freely. Release Ctrl to snap to four directions."
const MODELS := "Model previews"
const MODELS_HELP := "Preview buildings as translucent models during placement."
const RANGE_LABEL := "Placement range"
const RANGE_HELP := "Show buildable areas within 40 m of the cursor."

const ZH_CN := {
	ROTATION: "自由旋转",
	ROTATION_HELP: "拖动时按住 Ctrl 自由旋转，松开 Ctrl 恢复四向吸附。",
	MODELS: "真实模型预览",
	MODELS_HELP: "放置时显示建筑的半透明模型。",
	RANGE_LABEL: "放置范围预览",
	RANGE_HELP: "显示鼠标周围 40 米内的可建区域。",
	"ONLY OVER A DUG TRENCH": "只能铺设在已挖好的壕沟上",
	"ALREADY NETTED": "已铺设伪装网",
	"NOT OUR TRENCH": "非己方壕沟",
	"BUILT OVER": "上方已有建筑",
	"TOO NEAR THE EDGE": "距离地图边缘过近",
}

var _zh

func _init(tree: SceneTree) -> void:
	var patch := tree.root.get_node_or_null("DefiladeZhCn")
	if patch != null:
		_zh = patch.get_script().Z

func text(english: String) -> String:
	if _zh == null or not _zh.enabled:
		return english
	if english in [ROTATION, ROTATION_HELP, MODELS, MODELS_HELP, RANGE_LABEL, RANGE_HELP]:
		return ZH_CN[english]
	var translated: String = _zh.t(english)
	return ZH_CN.get(english, english) if translated == english else translated
