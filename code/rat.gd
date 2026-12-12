extends CharacterBody3D
# Rat: WASD movement + head camera with a 180 degree look arc + torch.
# Attach to the rat's root node. The root must be a CharacterBody3D
# (right-click it > Change Type > CharacterBody3D).

@export_group("Movement (speeds are in body lengths per second)")
@export var walk_speed := 2.0
@export var run_speed := 4.0                  # hold Shift
@export var acceleration := 12.0
@export var friction := 16.0
@export var air_control := 0.3
@export var body_turn_speed_deg := 360.0      # how fast the rat turns toward where you look
@export var jump_height := 0.9                # in body lengths (Space)
@export var gravity := 20.0                   # meters per second squared
@export var coyote_time := 0.1
@export var fall_limit := -50.0               # respawn below this height

@export_group("Model")
@export var model_yaw_offset_degrees := 180.0 # rat walks backwards? change 180 to 0
@export var auto_collision := true            # builds a box collision if the rat has none

@export_group("Head camera")
@export var make_camera := true
@export var auto_head_position := true        # sits above the rat's head automatically
@export var head_offset := Vector3(0.0, 0.5, 0.0)   # used when auto is off
@export var yaw_limit_degrees := 90.0         # 90 each side = 180 degrees in total
@export var pitch_min_degrees := -50.0
@export var pitch_max_degrees := 35.0
@export var mouse_sensitivity := 0.003
@export var look_smoothing := 20.0
@export var fov := 75.0
@export var capture_mouse := true
@export var recenter_key: Key = KEY_C
@export_range(0.0, 1.0) var edge_turn := 1.0  # pushing the mouse past the edge turns the rat

@export_group("Torch")
@export var torch_offset := Vector3(0.0, -0.02, 0.0)   # relative to the camera
@export var torch_color := Color(1.0, 0.92, 0.75)
@export var torch_energy := 8.0
@export var torch_range := 18.0
@export var torch_angle := 38.0               # cone width in degrees
@export var torch_attenuation := 1.0
@export var torch_shadows := true
@export var volumetric_fog_energy := 1.0
@export var flicker := 0.05                   # 0 = steady light
@export var toggle_key: Key = KEY_F
@export var start_on := true

@export var debug_print := false

var unit := 1.0                               # body length in meters, measured from the model
var spawn_position := Vector3.ZERO

var _pivot: Node3D
var _cam: Camera3D
var _torch: SpotLight3D
var _on := true
var _look_yaw := 0.0                          # where the head looks, in world space
var _pitch := 0.0
var _cur_rel := 0.0
var _cur_pitch := 0.0
var _noise_t := 0.0
var _jump_buffer := 0.0
var _coyote := 0.0
var _body_box := AABB()
var _have_box := false
var _dbg_timer := 0.0

var _anim: AnimationPlayer
var _clips := {}
var _fallback := {"run": "walk", "walk": "idle"}


func _ready() -> void:
	spawn_position = global_position
	_rotate_model_children()
	_measure_body()
	if auto_collision:
		_ensure_collision()
	_build_head()
	_build_torch()
	_setup_animations()
	floor_snap_length = maxf(unit * 0.25, 0.1)
	_look_yaw = rotation.y
	if capture_mouse and make_camera:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	print("Rat ready | body length: %.3f m" % unit)


# ---------------------------------------------------------------- setup

# turn the model so its nose points along the rat's forward direction (-Z)
func _rotate_model_children() -> void:
	if is_zero_approx(model_yaw_offset_degrees):
		return
	var rot := Transform3D(Basis(Vector3.UP, deg_to_rad(model_yaw_offset_degrees)), Vector3.ZERO)
	for c in get_children():
		var n3 := c as Node3D
		if n3 == null:
			continue
		if n3 is CollisionShape3D or n3 is CollisionPolygon3D or n3 is Camera3D or n3 is Light3D:
			continue
		n3.transform = rot * n3.transform


func _measure_body() -> void:
	var inv := global_transform.affine_inverse()
	for m in find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var box: AABB = (inv * mi.global_transform) * mi.get_aabb()
		if _have_box:
			_body_box = _body_box.merge(box)
		else:
			_body_box = box
			_have_box = true
	if _have_box:
		var s: float = global_transform.basis.get_scale().x
		unit = maxf(maxf(_body_box.size.x, _body_box.size.z) * s, 0.05)


func _ensure_collision() -> void:
	for c in get_children():
		if c is CollisionShape3D or c is CollisionPolygon3D:
			return
	if not _have_box:
		push_warning("Rat: no mesh found to build a collision shape from, add a CollisionShape3D yourself")
		return
	var shape := BoxShape3D.new()
	shape.size = Vector3(
		maxf(_body_box.size.x, 0.05), maxf(_body_box.size.y, 0.05), maxf(_body_box.size.z, 0.05))
	var cs := CollisionShape3D.new()
	cs.name = "AutoCollision"
	cs.shape = shape
	add_child(cs)
	cs.position = _body_box.get_center()


func _build_head() -> void:
	_pivot = Node3D.new()
	_pivot.name = "HeadPivot"
	add_child(_pivot)
	if auto_head_position and _have_box:
		var c := _body_box.get_center()
		_pivot.position = Vector3(
			c.x, _body_box.end.y + _body_box.size.y * 0.35, c.z - _body_box.size.z * 0.15)
	else:
		_pivot.position = head_offset

	if make_camera:
		_cam = Camera3D.new()
		_cam.name = "HeadCamera"
		_pivot.add_child(_cam)
		_cam.fov = fov
		_cam.near = maxf(unit * 0.02, 0.01)
		_cam.current = true


func _build_torch() -> void:
	_torch = SpotLight3D.new()
	_torch.name = "Torch"
	var parent: Node = _cam if _cam != null else _pivot
	parent.add_child(_torch)
	_torch.position = torch_offset                # the beam points where the camera looks
	_torch.light_color = torch_color
	_torch.light_energy = torch_energy
	_torch.spot_range = torch_range
	_torch.spot_angle = torch_angle
	_torch.spot_attenuation = torch_attenuation
	_torch.shadow_enabled = torch_shadows
	_torch.light_volumetric_fog_energy = volumetric_fog_energy
	_on = start_on
	_torch.visible = _on


func _setup_animations() -> void:
	_anim = find_child("AnimationPlayer", true, false) as AnimationPlayer
	if _anim == null:
		print("Rat: no AnimationPlayer found, it will glide without a walk animation")
		return
	var keywords := {
		"idle": ["idle", "stand", "rest"],
		"walk": ["walk"],
		"run": ["run", "gallop", "sprint"],
	}
	for state in keywords:
		for clip_name in _anim.get_animation_list():
			var lower := String(clip_name).to_lower()
			for k in keywords[state]:
				if lower.contains(k):
					_clips[state] = String(clip_name)
					break
			if _clips.has(state):
				break
	for state in _clips:
		_anim.get_animation(_clips[state]).loop_mode = Animation.LOOP_LINEAR
	print("Rat animations: ", _anim.get_animation_list(), " | mapped: ", _clips)


# ---------------------------------------------------------------- input

func _down(k: Key) -> bool:
	return Input.is_physical_key_pressed(k)


func _input_vector() -> Vector2:
	var x := 0.0
	var y := 0.0
	if _down(KEY_D) or _down(KEY_RIGHT):
		x += 1.0
	if _down(KEY_A) or _down(KEY_LEFT):
		x -= 1.0
	if _down(KEY_W) or _down(KEY_UP):
		y += 1.0
	if _down(KEY_S) or _down(KEY_DOWN):
		y -= 1.0
	return Vector2(x, y).limit_length(1.0)


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo:
		if key.keycode == toggle_key:
			_on = not _on
			if _torch:
				_torch.visible = _on
		elif key.keycode == recenter_key:
			_look_yaw = rotation.y
			_pitch = 0.0

	var motion := event as InputEventMouseMotion
	if motion != null and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_look_yaw -= motion.relative.x * mouse_sensitivity
		_pitch = clampf(_pitch - motion.relative.y * mouse_sensitivity,
				deg_to_rad(pitch_min_degrees), deg_to_rad(pitch_max_degrees))
		_limit_head()

	var button := event as InputEventMouseButton
	if button != null and button.pressed and capture_mouse and make_camera:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	if event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE       # Esc frees the cursor


# keeps the head inside its arc; pushing past the edge turns the body instead
func _limit_head() -> void:
	var lim: float = deg_to_rad(yaw_limit_degrees)
	var r: float = wrapf(_look_yaw - rotation.y, -PI, PI)
	var clamped: float = clampf(r, -lim, lim)
	var overflow: float = r - clamped
	if overflow != 0.0 and edge_turn > 0.0:
		rotation.y += overflow * edge_turn
	_look_yaw = rotation.y + clamped


# ---------------------------------------------------------------- movement

func _physics_process(delta: float) -> void:
	if global_position.y < fall_limit:
		global_position = spawn_position
		velocity = Vector3.ZERO

	# movement is relative to where the head looks
	var inp: Vector2 = _input_vector()
	var fwd := Vector3(-sin(_look_yaw), 0.0, -cos(_look_yaw))
	var right := Vector3(cos(_look_yaw), 0.0, -sin(_look_yaw))
	var wish: Vector3 = right * inp.x + fwd * inp.y

	# gravity and jumping
	if is_on_floor():
		_coyote = coyote_time
	else:
		_coyote -= delta
		velocity.y -= gravity * delta
	if Input.is_action_just_pressed("ui_accept"):
		_jump_buffer = 0.12
	else:
		_jump_buffer -= delta
	if _jump_buffer > 0.0 and _coyote > 0.0:
		velocity.y = sqrt(2.0 * gravity * jump_height * unit)
		_jump_buffer = 0.0
		_coyote = 0.0

	# walking
	var top: float = (run_speed if _down(KEY_SHIFT) else walk_speed) * unit
	var control: float = 1.0 if is_on_floor() else air_control
	var horiz := Vector3(velocity.x, 0.0, velocity.z)
	if wish.length() > 0.05:
		horiz = horiz.move_toward(wish * top, acceleration * unit * control * delta)
	else:
		var f: float = friction * unit * (1.0 if is_on_floor() else 0.1)
		horiz = horiz.move_toward(Vector3.ZERO, f * delta)
	velocity.x = horiz.x
	velocity.z = horiz.z

	# the body turns toward where you look while walking (but not when only backing up)
	var backing_up: bool = inp.y < -0.1 and absf(inp.x) < 0.1
	if wish.length() > 0.05 and not backing_up:
		var rate: float = deg_to_rad(body_turn_speed_deg) * delta
		var diff: float = wrapf(_look_yaw - rotation.y, -PI, PI)
		rotation.y += clampf(diff, -rate, rate)

	move_and_slide()
	_update_animation()

	if debug_print:
		_dbg_timer += delta
		if _dbg_timer >= 1.0:
			_dbg_timer = 0.0
			print("Rat | y: %.2f | floor: %s | speed: %.2f" % [
				global_position.y, is_on_floor(), horiz.length()])


func _update_animation() -> void:
	if _anim == null:
		return
	var speed: float = Vector2(velocity.x, velocity.z).length() / maxf(unit, 0.001)
	var state := "idle"
	if speed > walk_speed * 1.4:
		state = "run"
	elif speed > 0.2:
		state = "walk"
	var s := state
	for i in 3:
		if _clips.has(s):
			break
		s = String(_fallback.get(s, "idle"))
	if not _clips.has(s):
		if _anim.is_playing():
			_anim.pause()
		return
	var clip: String = _clips[s]
	if _anim.current_animation != clip or not _anim.is_playing():
		_anim.play(clip, 0.2)
	if s == "walk" or s == "run":
		_anim.speed_scale = clampf(speed / walk_speed, 0.6, 1.8)
	else:
		_anim.speed_scale = 1.0


func _process(delta: float) -> void:
	# smooth head turn, relative to the body
	var t: float = 1.0 - exp(-look_smoothing * delta)
	var r: float = wrapf(_look_yaw - rotation.y, -PI, PI)
	_cur_rel = lerp_angle(_cur_rel, r, t)
	_cur_pitch = lerpf(_cur_pitch, _pitch, t)
	_pivot.rotation = Vector3(_cur_pitch, _cur_rel, 0.0)

	# torch flicker
	if _torch != null and _on:
		_noise_t += delta * 11.0
		var n: float = sin(_noise_t) * 0.5 + sin(_noise_t * 2.7 + 1.3) * 0.5
		_torch.light_energy = torch_energy * (1.0 + n * flicker)
