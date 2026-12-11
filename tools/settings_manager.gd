extends Node

const SAVE_PATH = "user://settings.cfg"

signal settings_changed

var resolution_scale: float = 1.0
var graphics_quality: int = 1 # 0: Low, 1: Medium, 2: High
var glow_enabled: bool = true
var draw_distance: float = 60.0
var shadows_enabled: bool = true
var foliage_enabled: bool = true

var camera_fov: float = 75.0
var camera_zoom: float = 3.5
var camera_sensitivity: float = 0.003

func _ready() -> void:
	load_settings()
	# Apply once at startup
	call_deferred("apply_settings")

func save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("graphics", "resolution_scale", resolution_scale)
	config.set_value("graphics", "graphics_quality", graphics_quality)
	config.set_value("graphics", "glow", glow_enabled)
	config.set_value("graphics", "draw_distance", draw_distance)
	config.set_value("graphics", "shadows", shadows_enabled)
	config.set_value("graphics", "foliage", foliage_enabled)
	config.set_value("perspective", "camera_fov", camera_fov)
	config.set_value("perspective", "camera_zoom", camera_zoom)
	config.set_value("perspective", "camera_sensitivity", camera_sensitivity)
	config.save(SAVE_PATH)

func load_settings() -> void:
	var config := ConfigFile.new()
	var is_mobile: bool = OS.has_feature("android") or OS.has_feature("ios") or OS.get_name() in ["Android", "iOS"]
	var default_res: float = 0.75 if is_mobile else 1.0
	var default_quality: int = 0 if is_mobile else 1
	var default_glow: bool = not is_mobile
	var default_draw: float = 45.0 if is_mobile else 60.0

	if config.load(SAVE_PATH) == OK:
		resolution_scale = config.get_value("graphics", "resolution_scale", default_res)
		graphics_quality = config.get_value("graphics", "graphics_quality", default_quality)
		glow_enabled = config.get_value("graphics", "glow", default_glow)
		draw_distance = config.get_value("graphics", "draw_distance", default_draw)
		shadows_enabled = config.get_value("graphics", "shadows", true)
		foliage_enabled = config.get_value("graphics", "foliage", true)
		camera_fov = config.get_value("perspective", "camera_fov", 75.0)
		camera_zoom = config.get_value("perspective", "camera_zoom", 3.5)
		camera_sensitivity = config.get_value("perspective", "camera_sensitivity", 0.003)
	else:
		resolution_scale = default_res
		graphics_quality = default_quality
		glow_enabled = default_glow
		draw_distance = default_draw

func apply_settings() -> void:
	var vp := get_viewport()
	if vp:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = resolution_scale
		# Disabled MSAA completely for better performance
		vp.msaa_3d = Viewport.MSAA_DISABLED
		# Aggressive Mesh LOD simplification on Low quality for low-end GPUs
		if graphics_quality == 0:
			vp.mesh_lod_threshold = 2.5
		elif graphics_quality == 1:
			vp.mesh_lod_threshold = 1.2
		else:
			vp.mesh_lod_threshold = 0.6
	
	# Apply glow to WorldEnvironment if present
	_apply_glow_to_tree(get_tree().root)
	
	_apply_draw_distance()
			
	_apply_shadows_to_tree(get_tree().root)
	
	var foliage = get_tree().get_nodes_in_group("foliage_detail")
	for f in foliage:
		if f is Node3D:
			f.visible = foliage_enabled
			
	# Update camera settings if we have a current camera
	var cam = get_viewport().get_camera_3d()
	if cam:
		cam.fov = camera_fov
		if "tp_distance_back" in cam:
			cam.tp_distance_back = camera_zoom
			
	settings_changed.emit()

func _apply_draw_distance() -> void:
	# Camera3D's far plane is the reliable global draw-distance control. Godot's
	# renderer then performs its native frustum culling for every visible 3D
	# object before issuing draw calls. Do not hide gameplay nodes manually:
	# they must continue simulating even when their visuals are out of view.
	var camera := get_viewport().get_camera_3d()
	if camera:
		camera.far = maxf(10.0, draw_distance)

	# Tiered distance culling: small clutter & foliage cull much closer than
	# medium props/trees, while large terrain stays visible to camera.far.
	var quality_mult: float = 0.75 if graphics_quality == 0 else (1.0 if graphics_quality == 1 else 1.15)
	var effective_dist: float = maxf(18.0, draw_distance * quality_mult)
	var small_dist: float = minf(effective_dist * 0.55, 32.0)

	for mesh in get_tree().get_nodes_in_group("cullable_meshes"):
		if mesh is GeometryInstance3D:
			var tier: String = str(mesh.get_meta("cull_tier", "medium"))
			var cutoff: float = small_dist if tier == "small" else effective_dist
			mesh.visibility_range_end = cutoff
			mesh.visibility_range_end_margin = minf(6.0, cutoff * 0.1)
			mesh.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED

func _apply_glow_to_tree(node: Node) -> void:
	if node is WorldEnvironment and node.environment != null:
		node.environment.glow_enabled = glow_enabled
	for child in node.get_children():
		_apply_glow_to_tree(child)

func _apply_shadows_to_tree(node: Node) -> void:
	if node is DirectionalLight3D:
		node.shadow_enabled = shadows_enabled
		node.directional_shadow_max_distance = minf(28.0 if graphics_quality == 0 else (48.0 if graphics_quality == 1 else 80.0), draw_distance)
	elif node is OmniLight3D or node is SpotLight3D:
		# Never cast shadows from point/spot lights on Low quality (major mobile GPU win)
		node.shadow_enabled = shadows_enabled and graphics_quality >= 2
	for child in node.get_children():
		_apply_shadows_to_tree(child)
