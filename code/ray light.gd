extends SpotLight3D

func _ready() -> void:
	spot_angle = 5.0                  # very narrow = tube / ray
	spot_angle_attenuation = 0.2      # hard, even edges
	spot_attenuation = 0.2            # little fade along the length
	spot_range = 80.0
