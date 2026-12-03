class_name Player
extends CharacterBody3D
## First-person paleontologist. Eye-height camera with Blender view-model arms
## (AN_FP_* clips) that hold whatever is selected in the hotbar. Tools are used
## with the Use button (LMB): HOLD it with the shovel / pickaxe on a dig spot (the
## bar resets if you let go), the detector scans while held, held trash is thrown.
## Interact (F) is for objects; Q drops the held item, X trashes it (never the vital
## tools). A look ray picks the object under the crosshair. Cars and buses can
## knock you over: you ragdoll in third person until you get back up.

# Movement tuning lives in GameConfig (res://data/game_config.tres).
var WALK: float:
	get: return GameConfig.get_cfg().walk_speed
var SPRINT: float:
	get: return GameConfig.get_cfg().sprint_speed
var JUMP: float:
	get: return GameConfig.get_cfg().jump_velocity
var GRAVITY: float:
	get: return GameConfig.get_cfg().gravity
var EYE: float:
	get: return GameConfig.get_cfg().eye_height
var REACH: float:
	get: return GameConfig.get_cfg().reach
const LOOP_CLIPS := ["AN_FP_Idle", "AN_FP_HoldTool", "AN_FP_Dig", "AN_FP_HoldPick", "AN_FP_Mine", "AN_FP_Detector", "AN_FP_HoldItem"]

## Third-person body (casts the player's shadow only).
@export var body_look: Dictionary = {"Skin": Color("e0ac83"), "Shirt": Color("c8b27a"), "Pants": Color("6b5a3e"), "Hat": Color("d9c08c"),
	"Hair": Color("5a3a22"), "Pack": Color("8a6a3a"), "acc": ["Hat_Safari", "Backpack"]}
## Colours of the first-person sleeves and hands.
@export var arm_skin: Color = Color("e0ac83")
@export var arm_shirt: Color = Color("c8b27a")

# Laid out in res://scenes/actors/player.tscn
@onready var head: Node3D = $Head
@onready var camera: Camera3D = $Head/Camera3D
@onready var fp: Node3D = $Head/Camera3D/ViewModel
@onready var arms: Node3D = $Head/Camera3D/ViewModel/Arms
@onready var aim: RayCast3D = $Head/Camera3D/Aim
var visual: CharVisual
var arm_anim: AnimationPlayer
var grip_r: Node3D
## The pickaxe's own animated mount in the first-person arms (see fp_arms in Blender).
var pick_mount: Node3D
var held_node: Node3D
var _held_key := ""
var focus: Interactable
var focus_dig: DigNode
var cam_yaw := PI
var cam_pitch := -0.1
var locked := false
var digging := false
var dig_node: DigNode
var dig_t := 0.0
var dig_total := 0.0
var _dig_sfx_t := 0.0
var _shove_cd := 0.0
var _oneshot_t := 0.0
var _ping_t := 0.0
var _step_t := 0.0
var _bob := 0.0
var _equip_t := 0.0
var _clip := ""
var ragdolled := false
var _rd := {}
var _rag_t := 0.0
var _rag_cam: Camera3D
var seated := false  # at the office computer


func _ready() -> void:
	visual = CharVisual.new()
	add_child(visual)
	visual.setup(body_look)
	visual.set_shadow_only(true)
	head.position.y = EYE
	aim.target_position = Vector3(0, 0, -REACH)
	Art.prepare(arms)
	grip_r = arms.find_child("GripR", true, false)
	pick_mount = arms.find_child("PickMount", true, false)
	arm_anim = arms.find_child("AnimationPlayer", true, false) as AnimationPlayer
	if arm_anim:
		for n in LOOP_CLIPS:
			if arm_anim.has_animation(n):
				arm_anim.get_animation(n).loop_mode = Animation.LOOP_LINEAR
	for mi in Art.meshes(arms):
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.layers = 2
	Art.tint(arms, "Skin", arm_skin)
	Art.tint(arms, "Shirt", arm_shirt)
	GameState.backpack_changed.connect(_on_items_changed)
	GameState.changed.connect(_on_items_changed)
	GameState.select_slot(GameState.hotbar_sel)
	_refresh_held()


func _unhandled_input(event: InputEvent) -> void:
	if locked or ragdolled:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var sens: float = 0.0024 * float(Settings.get_v("sensitivity"))
		cam_yaw -= event.relative.x * sens
		var inv := -1.0 if Settings.get_v("invert_y") else 1.0
		cam_pitch = clampf(cam_pitch - event.relative.y * sens * inv, -1.45, 1.4)
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var k: int = event.physical_keycode
		if k >= KEY_1 and k <= KEY_9:
			_select(k - KEY_1)
			return
	if event.is_action_pressed("interact"):
		_do_interact()
	elif event.is_action_pressed("use_item"):
		use_held()
	elif event.is_action_pressed("hotbar_next"):
		_select(GameState.hotbar_sel + 1)
	elif event.is_action_pressed("hotbar_prev"):
		_select(GameState.hotbar_sel - 1)
	elif event.is_action_pressed("drop_item"):
		drop_held()
	elif event.is_action_pressed("trash_item"):
		trash_held()
	elif event.is_action_pressed("jump") and is_on_floor() and not digging:
		velocity.y = JUMP


func forward() -> Vector3:
	return -camera.global_transform.basis.z


func _physics_process(delta: float) -> void:
	if ragdolled:
		_update_ragdoll(delta)
		return
	_shove_cd = maxf(0.0, _shove_cd - delta)
	var look := Input.get_vector("look_left", "look_right", "look_up", "look_down")
	if not locked and look.length() > 0.05:
		var s: float = 2.6 * float(Settings.get_v("sensitivity"))
		cam_yaw -= look.x * s * delta
		var inv := -1.0 if Settings.get_v("invert_y") else 1.0
		cam_pitch = clampf(cam_pitch - look.y * s * delta * 0.7 * inv, -1.45, 1.4)
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	var input := Vector2.ZERO if (locked or digging) else Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var dir := Basis(Vector3.UP, cam_yaw) * Vector3(input.x, 0, input.y)
	var sprinting := Input.is_action_pressed("sprint") and not locked
	var spd := (SPRINT if sprinting else WALK) * GameState.speed_mult()
	var target := dir * spd
	var accel := 14.0 if is_on_floor() else 4.0
	velocity.x = move_toward(velocity.x, target.x, accel * spd * delta)
	velocity.z = move_toward(velocity.z, target.z, accel * spd * delta)
	move_and_slide()
	head.rotation = Vector3(cam_pitch, cam_yaw, 0)
	visual.rotation.y = cam_yaw
	var hv := Vector2(velocity.x, velocity.z)
	var moving := hv.length() > 0.3 and is_on_floor()
	_hold_dig_check()
	if digging:
		_update_dig(delta)
	elif moving:
		visual.anim = "run" if sprinting else "walk"
		visual.speed = hv.length() / (SPRINT * GameState.speed_mult())
		_step_t -= delta * hv.length()
		if _step_t <= 0.0:
			_step_t = 2.2
			Audio.sfx("step", randf_range(0.8, 1.2), -14.0)
	else:
		visual.anim = "idle"
	_animate_view(delta, moving, sprinting)
	_update_focus()
	_update_detector(delta)
	if global_position.y < -20.0:
		global_position = Vector3(0, 1, -26)
		velocity = Vector3.ZERO

# ------------------------------------------------------------ view model ---
func _animate_view(delta: float, moving: bool, sprinting: bool) -> void:
	var f := 11.0 if sprinting else 7.5
	if moving:
		_bob += delta * f
	var amt := (0.022 if sprinting else 0.014) if moving else 0.0
	camera.position.y = lerpf(camera.position.y, sin(_bob * 2.0) * amt * 0.8, 0.2)
	_equip_t = maxf(0.0, _equip_t - delta * 4.0)
	var sway := Vector3(sin(_bob) * amt, -absf(cos(_bob)) * amt * 0.8 - _equip_t * 0.25, 0)
	fp.position = fp.position.lerp(sway, minf(1.0, delta * 12.0))
	_oneshot_t = maxf(0.0, _oneshot_t - delta)
	if _oneshot_t <= 0.0:
		_play(_base_clip())


func _base_clip() -> String:
	if digging and is_instance_valid(dig_node):
		return "AN_FP_Mine" if DB.NODE_TYPES[dig_node.kind]["tool"] == "pick" else "AN_FP_Dig"
	var h := GameState.held()
	if h.is_empty():
		return "AN_FP_Idle"
	if h["t"] == "tool":
		match String(h["kind"]):
			"shovel":
				return "AN_FP_HoldTool"
			"pick":
				return "AN_FP_HoldPick"
			"detector":
				return "AN_FP_Detector"
	return "AN_FP_HoldItem"


func _play(clip: String, oneshot := false) -> void:
	if arm_anim == null or not arm_anim.has_animation(clip):
		return
	if oneshot:
		arm_anim.play(clip, 0.08)
		_oneshot_t = arm_anim.get_animation(clip).length
		_clip = clip
		return
	if clip != _clip:
		# letting go mid-swing finishes the swing first: blending out of it in
		# mid-air moved the pick and the hands separately (it slid in your grip)
		if _clip == "AN_FP_Mine" and arm_anim.current_animation == "AN_FP_Mine":
			var pos := arm_anim.current_animation_position
			var left := arm_anim.current_animation_length - pos
			if pos > 0.1 and left > 0.05:  # (near either end it is already at the hold pose)
				_oneshot_t = left
				return
		arm_anim.play(clip, 0.22)
		_clip = clip


func _on_items_changed() -> void:
	_refresh_held()


## Puts the selected hotbar item into the right hand (tools, finds, trash, cups).
func _refresh_held() -> void:
	var h := GameState.held()
	var key := JSON.stringify(h)
	if key == _held_key and held_node != null:
		return
	var swapped := key != _held_key
	_held_key = key
	if held_node:
		held_node.queue_free()
		held_node = null
	var tp_tool := ""
	if not h.is_empty() and grip_r:
		var mid := ""
		var sc := 1.0
		var pos := Vector3.ZERO
		match String(h["t"]):
			"tool":
				mid = {"shovel": "shovel", "pick": "pickaxe", "detector": "detector"}.get(String(h["kind"]), "")
				tp_tool = mid
			"gem":
				mid = DB.GEMS[h["id"]]["model"] if DB.GEMS.has(h["id"]) else "gem"
				sc = 0.55
				pos = Vector3(0, 0.035, -0.005)
			"geode":
				mid = "geode"
				sc = 0.42
				pos = Vector3(0, 0.03, 0)
			"encased":
				mid = "fossil_rock"
				sc = 0.42
				pos = Vector3(0, 0.03, 0)
			"trash":
				mid = "trash"
				sc = 0.75
				pos = Vector3(0, 0.03, 0)
			"serve":
				mid = String(DB.BUILD.get(String(h.get("stand", "")), {}).get("serve", "held_cup"))
		if mid != "":
			held_node = Art.model(mid)
			Art.strip_collision(held_node)
			held_node.scale = Vector3.ONE * sc
			held_node.position = pos
			# the pickaxe rides its own animated mount (its swing is keyframed in
			# Blender, and the hands are baked onto its handle); everything else
			# sits in the right fist
			if mid == "pickaxe" and pick_mount:
				pick_mount.add_child(held_node)
			else:
				grip_r.add_child(held_node)
			for mi in Art.meshes(held_node):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.layers = 2
			if h["t"] == "tool":
				var td := GameState.tool_def(String(h["kind"]))
				Art.tint(held_node, "Blade", td.get("color", Color("b8c0c8")))
			elif h["t"] == "gem" and DB.GEMS.has(h["id"]):
				Art.tint(held_node, "Gem" if mid == "gem" else "Fleck", DB.GEMS[h["id"]]["color"], 0.6)
			elif h["t"] == "serve":
				var fill := held_node.find_child("Fill", true, false)
				if fill is Node3D:
					(fill as Node3D).visible = bool(h.get("full", false))
	visual.hold_tool(tp_tool, GameState.tool_def(String(h.get("kind", ""))).get("color", Color.TRANSPARENT) if tp_tool != "" else Color.TRANSPARENT)
	_sync_body_tool()
	# Snap straight into the new item's hold pose: blending from the old clip
	# moved the hands and the pick separately, so the pick flipped round in your
	# hands for a moment (the equip dip hides the swap instead).
	if arm_anim and swapped:
		var c := _base_clip()
		if arm_anim.has_animation(c):
			arm_anim.play(c, 0.0)
			_clip = c
			_oneshot_t = 0.0


## In first person the third-person body is only a shadow caster, and its copy of
## the tool cast a second shovel shadow swinging out of step with your own. Its
## tool now exists only while the body itself is on screen (Build Mode, ragdoll).
func _sync_body_tool() -> void:
	if visual and visual.tool_node:
		visual.tool_node.visible = not fp.visible


func _select(i: int) -> void:
	if digging:
		cancel_dig()
	var before := GameState.hotbar_sel
	GameState.select_slot(i)
	if GameState.hotbar_sel != before:
		_equip_t = 1.0
		Audio.sfx("whoosh", 1.6, -16.0)
	_refresh_held()

# ------------------------------------------------------------------- aim ---
func _interactable_of(c: Object) -> Interactable:
	if c is Interactable:
		return c
	var n := c as Node
	while n != null and not (n is World):
		if n.has_meta("tt_inter"):
			var it: Variant = n.get_meta("tt_inter")
			if it is Interactable and is_instance_valid(it):
				return it
		n = n.get_parent()
	return null


func _update_focus() -> void:
	focus = null
	focus_dig = null
	if aim.is_colliding():
		var it := _interactable_of(aim.get_collider())
		if it and it.enabled and it.is_inside_tree():
			if it.owner_node is DigNode:
				focus_dig = it.owner_node
			else:
				focus = it
	if locked:
		Events.prompt.emit("")
	elif digging:
		pass
	elif focus_dig and not focus_dig.depleted:
		Events.prompt.emit(_dig_prompt(focus_dig))
	elif focus:
		Events.prompt.emit("%s  %s" % [Settings.prompt("interact"), focus.prompt_text()])
	else:
		Events.prompt.emit("")


func _dig_prompt(n: DigNode) -> String:
	var def: Dictionary = DB.NODE_TYPES[n.kind]
	var err := n.requirement_error()
	if err != "":
		return "%s  (%s)" % [def["name"], err]
	var need: String = "shovel" if def["tool"] == "shovel" else "pick"
	if GameState.held_tool() != need:
		return "%s - hold your %s (hotbar) and press %s" % [def["name"], GameState.TOOL_NAMES[need], Settings.prompt("use_item")]
	return "%s  %s %s" % [Settings.prompt("use_item"), "Dig" if need == "shovel" else "Break", def["name"]]


func _do_interact() -> void:
	if digging:
		return
	if focus_dig and focus == null:
		Events.say(_dig_prompt(focus_dig), Color.WHITE)
		return
	if focus == null:
		return
	focus.activate(self)
	if _oneshot_t <= 0.0:
		_play("AN_FP_Grab", true)


func face(p: Vector3) -> void:
	var d := p - global_position
	cam_yaw = atan2(-d.x, -d.z)

# --------------------------------------------------------------- hotbar ---
## The Use button. Aimed at a guest or staff member it swings whatever you hold
## at them (bare hands = a shove) and ragdolls them; otherwise the held tool does
## its job. Every item has its own first-person use animation.
func use_held() -> void:
	if digging:
		return
	if _shove_target() != null:
		_do_shove()
		return
	var tool := GameState.held_tool()
	match tool:
		"shovel", "pick":
			if focus_dig and not focus_dig.depleted:
				var need: String = "shovel" if DB.NODE_TYPES[focus_dig.kind]["tool"] == "shovel" else "pick"
				if need != tool:
					Events.say("That needs your %s." % GameState.TOOL_NAMES[need], UIKit.CORAL)
					Audio.sfx("error")
					return
				start_dig(focus_dig)
				return
			Audio.sfx("whoosh", 1.2 if tool == "shovel" else 0.9, -10.0)
		"detector":
			_ping_t = 0.0
			Audio.sfx("ping", 1.0, -4.0)
		_:
			var h := GameState.held()
			if h.get("t", "") == "trash":
				throw_trash()
				return
			Audio.sfx("whoosh", 1.4, -12.0)
	_play_use()


## First-person use animation for whatever is in the hand.
func _use_clip() -> String:
	var h := GameState.held()
	if h.is_empty():
		return "AN_FP_Shove"
	match String(h.get("t", "")):
		"tool":
			return {"shovel": "AN_FP_Dig", "pick": "AN_FP_Mine", "detector": "AN_FP_Detector"}.get(String(h["kind"]), "AN_FP_Grab")
		"trash", "serve":
			return "AN_FP_Throw"
	return "AN_FP_Grab"


func _play_use() -> void:
	var clip := _use_clip()
	_play(clip, true)
	if arm_anim and arm_anim.has_animation(clip):
		# the pickaxe always plays its WHOLE swing (cutting it short left it stuck up top)
		var full := arm_anim.get_animation(clip).length
		_oneshot_t = full if clip == "AN_FP_Mine" else minf(full, 0.7)


func drop_held() -> void:
	if digging:
		return
	var h := GameState.held()
	if h.is_empty():
		return
	if h["t"] == "serve":
		Events.say("Serve it, or trash it with %s." % Settings.prompt("trash_item"), Color.WHITE)
		return
	GameState.take_held()
	var p := global_position + Vector3(forward().x, 0, forward().z).normalized() * 1.1
	Pickup.spawn(get_parent(), h, Vector3(p.x, global_position.y + 0.02, p.z))
	_play("AN_FP_Throw", true)
	Audio.sfx("whoosh", 0.9, -8.0)
	Events.say("Dropped %s.%s" % [GameState.item_name(h), "  (Lost it? Re-issue it at the gear rack in the Prep Lab.)" if GameState.is_vital(h) else ""], Color.WHITE)
	_refresh_held()


func trash_held() -> void:
	if digging:
		return
	var h := GameState.held()
	if h.is_empty():
		return
	if GameState.is_vital(h):
		Events.say("You can't trash your %s - it's vital! Drop it (%s) if you must." % [GameState.item_name(h), Settings.prompt("drop_item")], UIKit.CORAL)
		Audio.sfx("error")
		return
	if h["t"] == "trash":
		Events.say("Put trash in a trash bin - look at a bin and press %s." % Settings.prompt("interact"), UIKit.CORAL)
		Audio.sfx("error")
		return
	GameState.take_held()
	_play("AN_FP_Throw", true)
	Audio.sfx("whoosh", 0.8, -6.0)
	Events.say("Trashed %s." % GameState.item_name(h), UIKit.MUTED)
	_refresh_held()

# -------------------------------------------------------------------- dig ---
## HOLD Use on a dig spot: progress fills while the button is held and you keep
## looking at the spot; let go (or look away) and it resets to 0%.
func start_dig(node: DigNode, quiet: bool = false) -> void:
	var err := node.requirement_error()
	if err != "":
		if not quiet:
			Events.say(err, UIKit.CORAL)
			Audio.sfx("error")
		return
	if GameState.backpack_full():
		if not quiet:
			Events.say("Backpack full! Unload at the Prep Lab storage crates.", UIKit.CORAL)
			Audio.sfx("error")
		return
	digging = true
	dig_node = node
	dig_t = 0.0
	dig_total = node.dig_time()
	visual.anim = "dig"
	_dig_sfx_t = 0.0


## Keeps the hold-to-dig honest: releasing Use or looking away cancels and resets.
func _hold_dig_check() -> void:
	if hold_override:
		return
	var held := Input.is_action_pressed("use_item") and not locked
	if digging:
		if not held or focus_dig != dig_node or not is_instance_valid(dig_node):
			var pct := int(100.0 * dig_t / maxf(dig_total, 0.01))
			cancel_dig()
			if pct > 5:
				Events.prompt.emit("Dig cancelled - progress reset")
		return
	if held and _shove_cd <= 0.0 and focus_dig and not focus_dig.depleted and _shove_target() == null:
		var need: String = "shovel" if DB.NODE_TYPES[focus_dig.kind]["tool"] == "shovel" else "pick"
		if GameState.held_tool() == need:
			start_dig(focus_dig, true)


## Tests (and the autotest) dig without a physical button: they set this.
var hold_override := false


func _update_dig(delta: float) -> void:
	dig_t += delta
	_dig_sfx_t -= delta
	if not is_instance_valid(dig_node):
		cancel_dig()
		return
	if _dig_sfx_t <= 0.0:
		_dig_sfx_t = 0.4
		Audio.sfx(String(DB.NODE_TYPES[dig_node.kind]["sfx"]))
		FX.burst(dig_node.get_parent(), dig_node.global_position + Vector3(0, 0.35, 0), "rock" if String(DB.NODE_TYPES[dig_node.kind]["tool"]) == "pick" else "sand")
	var pct := int(100.0 * dig_t / maxf(dig_total, 0.01))
	Events.prompt.emit("%s  %d%%  (keep holding %s)" % ["Mining" if String(DB.NODE_TYPES[dig_node.kind]["tool"]) == "pick" else "Digging", pct, Settings.prompt("use_item")])
	if dig_t >= dig_total:
		digging = false
		visual.anim = "idle"
		dig_node.harvest(self)
		dig_node = null


func cancel_dig() -> void:
	digging = false
	dig_node = null
	dig_t = 0.0
	visual.anim = "idle"


# ------------------------------------------------------------------ trash ---
## Use with trash in your hand throws it. Aim at a bin and it goes in (if the
## bin has room); otherwise it lands on the floor as litter.
func throw_trash() -> void:
	var bin: PlacedObject = null
	if focus and focus.owner_node is PlacedObject and (focus.owner_node as PlacedObject).type == "trash_bin":
		bin = focus.owner_node
	else:
		var best := 7.0
		var fwd := forward()
		for o in World.instance.museum.objects_of("trash_bin"):
			var d: Vector3 = o.global_position + Vector3(0, 0.8, 0) - camera.global_position
			if d.length() < best and fwd.dot(d.normalized()) > 0.93:
				best = d.length()
				bin = o
	GameState.take_held()
	_play("AN_FP_Throw", true)
	Audio.sfx("whoosh", 1.1, -6.0)
	var from := camera.global_position + forward() * 0.5 + Vector3(0, -0.2, 0)
	if bin and bin.fill < PlacedObject.BIN_CAP:
		var b := bin
		Throw.arc(get_parent(), from, b.global_position + Vector3(0, 1.0, 0), "trash", 0.55, func() -> void:
			if is_instance_valid(b) and b.add_fill():
				Audio.sfx("brush", 1.3)
				Events.say("Nice shot! Trash in the bin (%d/%d)." % [b.fill, PlacedObject.BIN_CAP], UIKit.GOOD)
			else:
				World.instance.museum.add_mess("trash", from))
	else:
		var land := global_position + Vector3(forward().x, 0, forward().z).normalized() * 3.2
		Throw.arc(get_parent(), from, land + Vector3(0, 0.05, 0), "trash", 0.6, func() -> void:
			World.instance.museum.add_mess("trash", land))
		if bin:
			Events.say("That bin is full - empty it first.", UIKit.CORAL)
		else:
			Events.say("Missed! Aim at a trash bin to throw trash in.", UIKit.CORAL)
	_refresh_held()


# ------------------------------------------------------------ build view ---
## In Build Mode the top-down camera must not see the first-person arms; show
## the real body instead (in first person it is only a shadow caster).
func set_build_view(on: bool) -> void:
	fp.visible = not on
	visual.set_shadow_only(not on)
	_sync_body_tool()


# --------------------------------------------------------------- ragdoll ---
## Hit by a car or bus: ragdoll, watched from a third-person camera, then get up.
func knockback(v: Vector3, _by_player: bool = false) -> void:
	if ragdolled:
		return
	if digging:
		cancel_dig()
	ragdolled = true
	_rag_t = 0.0
	velocity = Vector3.ZERO
	fp.visible = false
	visual.set_shadow_only(false)
	_sync_body_tool()
	_rd = Ragdoll.knock(self, visual, v)
	if _rag_cam == null:
		_rag_cam = Camera3D.new()
		_rag_cam.fov = 70.0
		_rag_cam.far = 600.0
		get_parent().add_child(_rag_cam)
	_rag_cam.global_position = camera.global_position
	_rag_cam.current = true
	Events.prompt.emit("")
	Audio.sfx("bonk", 0.8)
	Events.say("Ouch! Look both ways before crossing the road...", UIKit.CORAL)


func _update_ragdoll(delta: float) -> void:
	_rag_t += delta
	var target := global_position + Vector3(0, 1.0, 0)
	var bodies: Dictionary = _rd.get("bodies", {})
	if bodies.has("Hips") and is_instance_valid(bodies["Hips"]):
		target = (bodies["Hips"] as Node3D).global_position
	var behind := Vector3(sin(cam_yaw), 0, cos(cam_yaw)) * 4.2 + Vector3(0, 2.6, 0)
	_rag_cam.global_position = _rag_cam.global_position.lerp(target + behind, minf(1.0, delta * 4.0))
	if _rag_cam.global_position.distance_to(target) > 0.1:
		_rag_cam.look_at(target, Vector3.UP)
	if _rag_t > 1.4 and (Ragdoll.settled(_rd) or _rag_t > 4.0):
		_get_up()


func _get_up() -> void:
	Ragdoll.recover(self, visual, _rd)
	_rd = {}
	ragdolled = false
	global_position.y = maxf(global_position.y, 0.05)
	visual.position = Vector3.ZERO
	visual.set_shadow_only(true)
	fp.visible = true
	_sync_body_tool()
	if _rag_cam:
		_rag_cam.current = false
	camera.current = true
	velocity = Vector3.ZERO

# ------------------------------------------------------------------ shove ---
## Nearest guest / staff member in front of you within arm's (or tool's) reach.
func _shove_target() -> Node3D:
	var fwd := forward()
	fwd.y = 0
	fwd = fwd.normalized()
	var best: Node3D = null
	var best_d := 2.8
	for a in World.instance.actors():
		if not is_instance_valid(a) or not a.has_method("knockback"):
			continue
		var d: Vector3 = a.global_position - global_position
		d.y = 0
		if d.length() < best_d and fwd.dot(d.normalized()) > 0.45:
			best_d = d.length()
			best = a
	return best


## Swing the held item (or bare hands) at whoever is in front: they ragdoll.
func _do_shove() -> void:
	if _shove_cd > 0.0 or digging:
		return
	_shove_cd = 0.7
	_play_use()
	visual.kick()
	Audio.sfx("whoosh")
	var best := _shove_target()
	if best:
		var dir := (best.global_position - global_position)
		dir.y = 0
		var force := 7.0 if GameState.held().is_empty() else 8.5  # tools hit a little harder
		best.knockback(dir.normalized() * force + Vector3.UP * 3.8, true)
		Audio.sfx("bonk")

# --------------------------------------------------------------- detector ---
func _update_detector(delta: float) -> void:
	GameState.detector_on = GameState.held_tool() == "detector" and int(GameState.tools["detector"]) > 0
	if not GameState.detector_on:
		Events.detector_ping.emit(-1.0)
		return
	var r := GameState.detector_radius()
	var nearest: DigNode = null
	var nd := r
	for n in World.instance.beach.hidden_nodes():
		var d := n.global_position.distance_to(global_position)
		if d < nd:
			nd = d
			nearest = n
	if nearest == null:
		Events.detector_ping.emit(0.0)
		return
	var strength := 1.0 - nd / r
	Events.detector_ping.emit(strength)
	_ping_t -= delta
	if _ping_t <= 0.0:
		_ping_t = lerpf(1.3, 0.12, strength)
		Audio.sfx("ping", 0.8 + strength * 0.8, -6.0)
	if nd < 2.4:
		nearest.reveal()
