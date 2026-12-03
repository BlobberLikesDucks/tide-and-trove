extends CanvasLayer
## The Fikr AI Learning Forum logo, small in the bottom-right corner of every
## screen (above all game UI). Hidden only during the intro, which shows it big.

const BADGE := preload("res://assets/branding/fikr_badge.png")
const HEIGHT := 92.0
const MARGIN := 14.0

var _logo: TextureRect


func _ready() -> void:
	layer = 120
	process_mode = Node.PROCESS_MODE_ALWAYS
	_logo = TextureRect.new()
	_logo.texture = BADGE
	_logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
	_logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var w := HEIGHT * float(BADGE.get_width()) / float(BADGE.get_height())
	_logo.anchor_left = 1.0
	_logo.anchor_right = 1.0
	_logo.anchor_top = 1.0
	_logo.anchor_bottom = 1.0
	_logo.offset_left = -MARGIN - w
	_logo.offset_right = -MARGIN
	_logo.offset_top = -MARGIN - HEIGHT
	_logo.offset_bottom = -MARGIN
	add_child(_logo)


func _process(_delta: float) -> void:
	var s := get_tree().current_scene
	visible = not (s and s.scene_file_path.ends_with("intro.tscn"))
