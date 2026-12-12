extends OmniLight3D

@export var max_energy: float = 3.0

func _process(_delta: float) -> void:
	if randf() < 0.1:
		light_energy = max_energy if randf() > 0.4 else randf_range(0.0, max_energy * 0.3)
