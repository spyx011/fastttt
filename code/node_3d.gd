extends Node3D
# Rat trap. Attach to the trap's root node (the trap model goes under it).
# Rat comes close -> sound 1 -> rat is pulled in -> BOOM (sound 2) -> rat is stuck
# -> each SHIFT press starts a long struggle (sound 3), 3 struggles to escape.

enum TrapState { ARMED, PULLING, STUCK, COOLDOWN }

@export_group("Your sounds (drag the files here)")
@export var warning_sound: AudioStream         # 1) plays when the rat comes near
@export var snap_sound: AudioStream            # 2) plays when the rat gets stuck (the boom)
@export var struggle_sound: AudioStream        # 3) plays on every Shift press
@export var escape_sound: AudioStream          # optional: plays when the rat gets free
@export_range(-40.0, 12.0) var volume_db := 0.0

@export_group("Detection")
@export var rat_node: Node3D                   # optional: drag your rat's root node here
@export var trigger_radius := 0.0              # meters, 0 = automatic (based on the trap's size)
@export var vertical_tolerance := 2.0          # how far above or below the trap still counts
@export var rat_group := "rat"

@export_group("Trap")
@export var presses_needed := 3
@export var warning_delay := 0.45              # seconds between sound 1 and the pull
@export var wait_for_warning_sound := false    # true = the pull starts after sound 1 has finished (max 4 s)
@export var pull_time := 0.5                   # seconds the rat takes to get pulled in
@export var hold_offset := Vector3.ZERO        # fine tune where the rat sits inside the trap
@export var escape_force := 6.0                # body lengths per second the rat is flung out
@export var rearm_time := 6.0                  # seconds before the trap works again (0 = one time only)
@export var camera_shake := 0.25               # body lengths, 0 = none

@export_group("Struggle (each Shift press takes a long time)")
@export var struggle_time := 0.0               # seconds per press, 0 = as long as your Shift sound
@export var min_struggle_time := 1.2           # a press never takes less than this
@export var max_struggle_time := 6.0           # and never more than this

@export_group("Prompt")
@export var prompt_title := "STUCK!"
@export var prompt_text := "Press SHIFT %d times to escape"
@export var prompt_busy_text := "Struggling..."
@export var prompt_font_size := 38
@export var follow_trap_on_screen := false     # true = prompt floats above the trap, false = bottom of the screen

@export var debug_print := true

var _state: TrapState = TrapState.ARMED
var _rat: Node3D
var _presses := 0
var _struggling := false
var _cool := 0.0
var _one_time := false
var _was_inside := false
var _search_timer := 0.0

var _box := AABB()
var _center := Vector3.ZERO
var _size := Vector3(0.3, 0.1, 0.3)
var _radius := 0.5

var _anim: AnimationPlayer
var _clip_close := ""
var _clip_open := ""
var _base_scale := Vector3.ONE
var _base_rot := Vector3.ZERO
var _scale_tw: Tween
var _wobble_tw: Tween
var _struggle_player: AudioStreamPlayer

var _snd_warning: AudioStream
var _snd_snap: AudioStream
var _snd_struggle: AudioStream
var _snd_escape: AudioStream

var _layer: CanvasLayer
var _label: Label


func _ready() -> void:
	_base_scale = scale
	_base_rot = rotation
	_one_time = rearm_time <= 0.0
	_measure()
	_find_trap_animation()

	# your sounds are used when set, otherwise a built-in placeholder plays
	_snd_warning = warning_sound if warning_sound != null else _synth_warning()
	_snd_snap = snap_sound if snap_sound != null else _synth_boom()
	_snd_struggle = struggle_sound if struggle_sound != null else _synth_rattle()
	_snd_escape = escape_sound if escape_sound != null else _synth_boing()

	_layer = CanvasLayer.new()
	_layer.layer = 90
	add_child(_layer)
	_label = Label.new()
	_label.visible = false
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", prompt_font_size)
	_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.6))
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 14)
	_layer.add_child(_label)

	_dbg("Trap ready | trigger radius: %.2f m | near sound: %s | stuck sound: %s | shift sound: %s" % [
		_radius, _sound_name(warning_sound), _sound_name(snap_sound), _sound_name(struggle_sound)])


func _sound_name(s: AudioStream) -> String:
	return "your file" if s != null else "built-in"


# ---------------------------------------------------------------- finding the rat

func _get_rat() -> Node3D:
	if _rat != null and is_instance_valid(_rat):
		return _rat

	# 1) the rat you dragged into the Inspector
	if rat_node != null and rat_node.has_method("get_trapped"):
		_rat = rat_node
		_dbg("Trap found the rat (assigned): " + str(_rat.get_path()))
		return _rat

	# 2) groups
	for group_name in [rat_group, "player"]:
		for n in get_tree().get_nodes_in_group(group_name):
			if n is Node3D and n.has_method("get_trapped"):
				_rat = n as Node3D
				_dbg("Trap found the rat (group): " + str(_rat.get_path()))
				return _rat

	# 3) every 3 seconds: scan the whole scene and report what is there
	_search_timer -= get_process_delta_time()
	if _search_timer > 0.0:
		return null
	_search_timer = 3.0

	var found := _find_with_method(get_tree().current_scene)
	if found != null:
		_rat = found
		_dbg("Trap found the rat (scan): " + str(_rat.get_path()))
		return _rat

	_dbg("No rat found. Nodes in group '%s': %d | in group 'player': %d | nothing in the scene has get_trapped()" % [
		rat_group, get_tree().get_nodes_in_group(rat_group).size(), get_tree().get_nodes_in_group("player").size()])
	for n in get_tree().get_nodes_in_group(rat_group):
		_dbg("   in '%s': %s | has get_trapped: %s" % [rat_group, str(n.get_path()), n.has_method("get_trapped")])
	for n in get_tree().get_nodes_in_group("player"):
		_dbg("   in 'player': %s | has get_trapped: %s" % [str(n.get_path()), n.has_method("get_trapped")])
	return null


func _find_with_method(n: Node) -> Node3D:
	if n is Node3D and n.has_method("get_trapped") and n.has_method("release_from_trap"):
		return n as Node3D
	for c in n.get_children():
		var r := _find_with_method(c)
		if r != null:
			return r
	return null


# ---------------------------------------------------------------- detection

func _process(delta: float) -> void:
	var rat := _get_rat()
	if rat == null:
		return

	var d: Vector3 = rat.global_position - _center
	var inside: bool = Vector2(d.x, d.z).length() <= _radius and absf(d.y) <= vertical_tolerance

	match _state:
		TrapState.ARMED:
			if inside and not _was_inside:
				_trigger()
		TrapState.COOLDOWN:
			if not _one_time:
				_cool -= delta
				if _cool <= 0.0:
					_state = TrapState.ARMED
					_dbg("Trap is armed again")
		TrapState.STUCK:
			_place_prompt()

	_was_inside = inside


# ---------------------------------------------------------------- the trap sequence

func _trigger() -> void:
	_state = TrapState.PULLING
	_presses = 0
	_struggling = false
	_measure()
	_dbg("Rat is near: sound 1")
	_play(_snd_warning)
	_rat.call("get_trapped")                       # the rat can't move any more

	var wait: float = warning_delay
	if wait_for_warning_sound and _snd_warning != null:
		wait = clampf(_snd_warning.get_length(), warning_delay, 4.0)
	await get_tree().create_timer(wait).timeout
	if not is_instance_valid(_rat):
		_state = TrapState.ARMED
		return

	# pull the rat into the middle of the trap
	var tw := create_tween()
	tw.tween_property(_rat, "global_position", _hold_position(), pull_time) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await tw.finished
	if not is_instance_valid(_rat):
		_state = TrapState.ARMED
		return

	_snap()


func _snap() -> void:
	_state = TrapState.STUCK
	_struggling = false
	_dbg("BOOM (sound 2): the rat is stuck, press SHIFT %d times" % presses_needed)
	_play(_snd_snap)
	_burst()
	_visual_close()
	if camera_shake > 0.0 and _rat.has_method("shake_camera"):
		_rat.call("shake_camera", camera_shake, 0.45)
	_label.visible = true
	_update_prompt()
	_place_prompt()


func _input(event: InputEvent) -> void:
	if _state != TrapState.STUCK:
		return
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	if k.keycode == KEY_SHIFT or k.physical_keycode == KEY_SHIFT:
		_press()


# one Shift press = one long struggle; Shift is ignored until it ends
func _press() -> void:
	if _struggling:
		return
	_struggling = true
	var dur: float = _struggle_duration()
	_dbg("Shift pressed (sound 3): struggling for %.1f s (%d of %d)" % [dur, _presses + 1, presses_needed])
	_struggle_player = _play(_snd_struggle)
	_update_prompt()
	_pop_prompt()
	_start_wobble(dur)
	if camera_shake > 0.0 and _rat != null and _rat.has_method("shake_camera"):
		_rat.call("shake_camera", camera_shake * 0.35, dur)

	await get_tree().create_timer(dur).timeout
	if _state != TrapState.STUCK:
		return
	_struggling = false
	_presses += 1
	_stop_wobble()
	_update_prompt()
	_pop_prompt()
	if _presses >= presses_needed:
		_escape()


func _struggle_duration() -> float:
	var d: float = struggle_time
	if d <= 0.0 and _snd_struggle != null:
		d = _snd_struggle.get_length()
	return clampf(d, min_struggle_time, max_struggle_time)


func _escape() -> void:
	_state = TrapState.COOLDOWN
	_cool = rearm_time
	_struggling = false
	_label.visible = false
	_dbg("The rat escaped!")
	if _struggle_player != null and is_instance_valid(_struggle_player):
		_struggle_player.stop()
	_play(_snd_escape)
	_visual_open()
	if is_instance_valid(_rat):
		var dir: Vector3 = -_rat.global_transform.basis.z   # flung the way he is facing
		_rat.call("release_from_trap", dir, escape_force)


# ---------------------------------------------------------------- measuring

func _measure() -> void:
	var have := false
	var box := AABB()
	for m in find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var b: AABB = mi.global_transform * mi.get_aabb()
		if have:
			box = box.merge(b)
		else:
			box = b
			have = true
	if not have:
		box = AABB(global_position - Vector3(0.15, 0.0, 0.15), Vector3(0.3, 0.1, 0.3))
	_box = box
	_center = box.get_center()
	_size = box.size
	_radius = trigger_radius if trigger_radius > 0.0 else maxf(maxf(_size.x, _size.z) * 1.5, 0.5)


func _hold_position() -> Vector3:
	var local_shift: Vector3 = global_transform.basis * hold_offset
	return Vector3(_center.x, _box.position.y + 0.02, _center.z) + local_shift


# ---------------------------------------------------------------- trap visuals

func _find_trap_animation() -> void:
	_anim = find_child("AnimationPlayer", true, false) as AnimationPlayer
	if _anim == null:
		return
	for clip in _anim.get_animation_list():
		var lower := String(clip).to_lower()
		for w in ["snap", "close", "trigger", "shut", "bang", "spring"]:
			if lower.contains(w) and _clip_close == "":
				_clip_close = String(clip)
		for w in ["open", "reset", "release"]:
			if lower.contains(w) and _clip_open == "":
				_clip_open = String(clip)
	_dbg("Trap animations: %s | close: '%s' | open: '%s'" % [str(_anim.get_animation_list()), _clip_close, _clip_open])


func _visual_close() -> void:
	if _anim != null and _clip_close != "":
		_anim.play(_clip_close)
		return
	# no animation: a quick squash
	if _scale_tw != null:
		_scale_tw.kill()
	_scale_tw = create_tween()
	_scale_tw.tween_property(self, "scale", _base_scale * Vector3(1.18, 0.55, 1.18), 0.06)
	_scale_tw.tween_property(self, "scale", _base_scale * Vector3(0.96, 0.88, 0.96), 0.2) \
			.set_trans(Tween.TRANS_BOUNCE).set_ease(Tween.EASE_OUT)


func _visual_open() -> void:
	_stop_wobble()
	if _anim != null and _clip_open != "":
		_anim.play(_clip_open)
		return
	if _anim != null and _clip_close != "":
		_anim.play_backwards(_clip_close)
		return
	if _scale_tw != null:
		_scale_tw.kill()
	_scale_tw = create_tween()
	_scale_tw.tween_property(self, "scale", _base_scale * 1.15, 0.08)
	_scale_tw.tween_property(self, "scale", _base_scale, 0.2)


# the trap shakes for as long as the struggle lasts
func _start_wobble(dur: float) -> void:
	if _wobble_tw != null:
		_wobble_tw.kill()
	rotation = _base_rot
	_wobble_tw = create_tween()
	_wobble_tw.set_loops(maxi(int(dur / 0.16), 1))
	_wobble_tw.tween_property(self, "rotation:z", _base_rot.z + 0.06, 0.04)
	_wobble_tw.tween_property(self, "rotation:z", _base_rot.z - 0.06, 0.08)
	_wobble_tw.tween_property(self, "rotation:z", _base_rot.z, 0.04)


func _stop_wobble() -> void:
	if _wobble_tw != null:
		_wobble_tw.kill()
	rotation = _base_rot


func _burst() -> void:
	var p := CPUParticles3D.new()
	var sm := SphereMesh.new()
	var s: float = maxf(maxf(_size.x, _size.z), 0.2)
	sm.radius = maxf(s * 0.03, 0.006)
	sm.height = sm.radius * 2.0
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.8, 0.35)
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sm.material = mat
	p.mesh = sm
	p.amount = 36
	p.one_shot = true
	p.explosiveness = 1.0
	p.lifetime = 0.8
	p.direction = Vector3.UP
	p.spread = 70.0
	p.initial_velocity_min = s * 1.5
	p.initial_velocity_max = s * 4.0
	p.gravity = Vector3(0.0, -s * 8.0, 0.0)
	p.top_level = true
	get_tree().current_scene.add_child(p)
	p.global_position = Vector3(_center.x, _box.position.y + s * 0.1, _center.z)
	p.emitting = true
	get_tree().create_timer(1.5).timeout.connect(p.queue_free)


# ---------------------------------------------------------------- prompt

func _update_prompt() -> void:
	var dots := ""
	for i in presses_needed:
		if i < _presses:
			dots += "●"
		elif i == _presses and _struggling:
			dots += "◐"
		else:
			dots += "○"
		dots += "  "
	var line: String = prompt_busy_text if _struggling else prompt_text.replace("%d", str(presses_needed))
	_label.text = "%s\n%s\n%s" % [prompt_title, line, dots.strip_edges()]


func _pop_prompt() -> void:
	_label.reset_size()
	_label.pivot_offset = _label.size * 0.5
	_label.scale = Vector2(1.18, 1.18)
	var tw := create_tween()
	tw.tween_property(_label, "scale", Vector2.ONE, 0.12)


func _place_prompt() -> void:
	if _label == null or not _label.visible:
		return
	var vp: Vector2 = get_viewport().get_visible_rect().size
	_label.reset_size()
	var sz: Vector2 = _label.size
	var pos := Vector2(vp.x * 0.5 - sz.x * 0.5, vp.y * 0.72)
	var cam := get_viewport().get_camera_3d()
	if follow_trap_on_screen and cam != null:
		var wp := Vector3(_center.x, _box.end.y + _size.y * 0.3, _center.z)
		if not cam.is_position_behind(wp):
			var sp: Vector2 = cam.unproject_position(wp)
			pos = sp - Vector2(sz.x * 0.5, sz.y + 10.0)
	pos.x = clampf(pos.x, 8.0, maxf(vp.x - sz.x - 8.0, 8.0))
	pos.y = clampf(pos.y, 8.0, maxf(vp.y - sz.y - 8.0, 8.0))
	_label.position = pos


# ---------------------------------------------------------------- sound

func _play(stream: AudioStream) -> AudioStreamPlayer:
	if stream == null:
		return null
	var p := AudioStreamPlayer.new()
	p.stream = stream
	p.volume_db = volume_db
	add_child(p)
	p.finished.connect(p.queue_free)
	p.play()
	return p


func _make_wav(samples: PackedFloat32Array, rate: int) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		var v: int = clampi(int(samples[i] * 32767.0), -32768, 32767)
		data.encode_s16(i * 2, v)
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = rate
	w.stereo = false
	w.data = data
	return w


# built-in placeholders (only used for slots you left empty)
func _synth_warning() -> AudioStreamWAV:
	var rate := 22050
	var n := int(rate * 0.42)
	var s := PackedFloat32Array()
	s.resize(n)
	for i in n:
		var t: float = float(i) / float(rate)
		var v := 0.0
		for start in [0.0, 0.16, 0.30]:
			var tt: float = t - float(start)
			if tt >= 0.0 and tt < 0.06:
				v += sin(TAU * 1800.0 * tt) * exp(-tt * 70.0) * 0.7
		s[i] = clampf(v, -1.0, 1.0)
	return _make_wav(s, rate)


func _synth_boom() -> AudioStreamWAV:
	var rate := 22050
	var n := int(rate * 0.7)
	var s := PackedFloat32Array()
	s.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var phase := 0.0
	for i in n:
		var t: float = float(i) / float(rate)
		var f: float = lerpf(140.0, 38.0, clampf(t / 0.4, 0.0, 1.0))
		phase += TAU * f / float(rate)
		var body: float = sin(phase) * exp(-t * 5.5)
		var crack: float = rng.randf_range(-1.0, 1.0) * exp(-t * 40.0) * 0.9
		s[i] = clampf(body * 0.9 + crack, -1.0, 1.0)
	return _make_wav(s, rate)


func _synth_rattle() -> AudioStreamWAV:
	var rate := 22050
	var n := int(rate * 1.4)                       # a long rattle, like a heavy struggle
	var s := PackedFloat32Array()
	s.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for i in n:
		var t: float = float(i) / float(rate)
		var pulse: float = fmod(t, 0.16)
		var noise: float = rng.randf_range(-1.0, 1.0) * exp(-pulse * 28.0) * 0.5
		var ring: float = sin(TAU * 330.0 * t) * exp(-pulse * 18.0) * 0.4
		var fade: float = 1.0 - clampf((t - 1.1) / 0.3, 0.0, 1.0)
		s[i] = clampf((noise + ring) * fade, -1.0, 1.0)
	return _make_wav(s, rate)


func _synth_boing() -> AudioStreamWAV:
	var rate := 22050
	var n := int(rate * 0.32)
	var s := PackedFloat32Array()
	s.resize(n)
	var phase := 0.0
	for i in n:
		var t: float = float(i) / float(rate)
		var f: float = lerpf(260.0, 720.0, clampf(t / 0.25, 0.0, 1.0))
		phase += TAU * f / float(rate)
		s[i] = sin(phase) * exp(-t * 7.0) * 0.8
	return _make_wav(s, rate)


func _dbg(text: String) -> void:
	if debug_print:
		print("[Trap] ", text)
