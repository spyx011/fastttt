extends SpotLight3D

@export var blink_speed: float = 3.0     # blinks per second
@export var max_energy: float = 3.0      # brightness when on
@export var min_energy: float = 0.0      # brightness when off
@export var smooth: bool = false         # true = fade, false = hard blink

var _timer := 0.0
var _is_on := true

func _process(delta: float) -> void:
	_timer += delta
	var half_period := 0.5 / blink_speed

	if _timer >= half_period:
		_is_on = not _is_on
		_timer = 0.0

	var target := max_energy if _is_on else min_energy

	if smooth:
		light_energy = lerp(light_energy, target, 10.0 * delta)
	else:
		light_energy = target
