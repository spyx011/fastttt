extends SpotLight3D

@export var beam_length: float = 80.0
@export var beam_angle: float = 4.0          # smaller = thinner light cone
@export var beam_color: Color = Color(1.0, 0.1, 0.1)
@export var beam_energy: float = 20.0
@export var show_beam_mesh: bool = true      # glowing tube so the ray is visible without fog
@export var beam_radius_start: float = 0.05  # thickness at the lamp
@export var beam_radius_end: float = 0.4     # thickness at the far end
@export_range(0.0, 1.0) var beam_opacity: float = 0.25

func _ready() -> void:
	# --- the light itself ---
	light_color = beam_color
	light_energy = beam_energy
	spot_range = beam_length
	spot_angle = beam_angle
	spot_angle_attenuation = 0.2
	spot_attenuation = 0.2
	light_volumetric_fog_energy = 2.0

	# --- visible beam (fake glow tube) ---
	if show_beam_mesh:
		_make_beam_mesh()

func _make_beam_mesh() -> void:
	var cyl := CylinderMesh.new()
	cyl.height = beam_length
	cyl.top_radius = beam_radius_end       # far end
	cyl.bottom_radius = beam_radius_start  # near the lamp
	cyl.radial_segments = 24
	cyl.rings = 1

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = Color(beam_color.r, beam_color.g, beam_color.b, beam_opacity)
	cyl.material = mat

	var mi := MeshInstance3D.new()
	mi.mesh = cyl
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.rotation_degrees.x = -90.0          # lay it along the light's -Z direction
	mi.position.z = -beam_length / 2.0
	add_child(mi)
