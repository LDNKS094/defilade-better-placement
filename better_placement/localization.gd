extends RefCounted

const ROTATION := "Free rotation"
const ROTATION_HELP := "Hold Ctrl while dragging to rotate freely. Saved matches keep their rotation mode."
const MODELS := "Model previews"
const MODELS_HELP := "Preview buildings as translucent models during placement."
const RANGE_LABEL := "Placement range"
const RANGE_HELP := "Show buildable areas around the cursor."
const FADE_LABEL := "Fade range edges"
const FADE_HELP := "Fade the outer edge of the placement range around the cursor."

const ZH_CN := {
	ROTATION: "自由旋转",
	ROTATION_HELP: "拖动时按住 Ctrl 自由旋转。读档沿用存档的旋转模式。",
	MODELS: "真实模型预览",
	MODELS_HELP: "放置时显示建筑的半透明模型。",
	RANGE_LABEL: "放置范围预览",
	RANGE_HELP: "显示鼠标周围的可建区域。",
	FADE_LABEL: "范围边缘渐隐",
	FADE_HELP: "让跟随鼠标的放置范围在边缘逐渐变透明。",
	"ONLY OVER A DUG TRENCH": "只能铺设在已挖好的壕沟上",
	"ALREADY NETTED": "已铺设伪装网",
	"NOT OUR TRENCH": "非己方壕沟",
	"BUILT OVER": "上方已有建筑",
	"TOO NEAR THE EDGE": "距离地图边缘过近",
}

static func text(english: String) -> String:
	if Language.current == "zh_CN" and ZH_CN.has(english):
		return ZH_CN[english]
	return Language.look(english)
