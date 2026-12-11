extends WorldEnvironment

@export var max_fragments: int = 12

var _dir_light: DirectionalLight3D

# Toxic colors
var toxic_fog_color = Color(0.3, 0.45, 0.35) # richer murky green
var toxic_light_color = Color(0.9, 0.85, 0.65) # Warm, slightly murky sunlight
var toxic_fog_density = 0.04

# Clean colors
var clean_fog_color = Color(0.6, 0.8, 1.0) # Clear sky blue
var clean_light_color = Color(1.0, 0.98, 0.92) # Warm natural sunlight
var clean_fog_density = 0.002

var _env_tween: Tween

func _ready() -> void:
	# ── MAKE LIGHTING APPEALING (Godot 4 Best Practices) ──
	if environment:
		# Cinematic colors
		environment.tonemap_mode = Environment.TONE_MAPPER_ACES
		environment.tonemap_exposure = 1.0
		environment.tonemap_white = 1.0
		
		# Add Ambient Light to fill in the harsh pitch-black shadows
		environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		environment.ambient_light_color = Color(0.65, 0.7, 0.8) # Muted sky blue
		environment.ambient_light_energy = 1.6 # Increased to prevent dark spots from new terrain geometry
		
		# Bloom / Glow
		environment.glow_enabled = true
		environment.glow_bloom = 0.1
		environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT

	call_deferred("_setup_scene")
	
	PlayerData.genome_collected.connect(_on_genome_collected)
	
	if SettingsManager:
		SettingsManager.settings_changed.connect(_apply_graphics_quality)
		_apply_graphics_quality()
	
	# Set initial state (in case game loaded)
	_update_environment(PlayerData.genome_fragments, true)

func _setup_scene() -> void:
	var scene = get_tree().current_scene
	if not scene:
		return
		
	_dir_light = _find_directional_light(scene)
	if _dir_light:
		_dir_light.shadow_enabled = true
		_dir_light.light_energy = 0.7 # Soften the harsh direct sunlight to balance increased ambient light
		_dir_light.shadow_bias = 0.015
		_dir_light.shadow_blur = 1.5
		
	_force_shadows(scene)
	_optimize_scene_culling(scene)
	_force_collisions(scene)
	_apply_graphics_quality()
	if SettingsManager:
		SettingsManager.call_deferred("apply_settings")
	_update_environment(PlayerData.genome_fragments, true)

func _find_directional_light(node: Node) -> DirectionalLight3D:
	if node is DirectionalLight3D:
		return node
	for child in node.get_children():
		var result = _find_directional_light(child)
		if result:
			return result
	return null

func _apply_graphics_quality() -> void:
	if not environment or not _dir_light:
		return
		
	var q = SettingsManager.graphics_quality
	
	if q == 0: # Low
		environment.ssao_enabled = false
		environment.volumetric_fog_enabled = false
		environment.fog_enabled = true
		_dir_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		_dir_light.directional_shadow_blend_splits = false
		_dir_light.directional_shadow_max_distance = minf(28.0, SettingsManager.draw_distance)
	elif q == 1: # Medium
		environment.ssao_enabled = false
		environment.volumetric_fog_enabled = false
		environment.fog_enabled = true
		_dir_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		_dir_light.directional_shadow_blend_splits = false
		_dir_light.directional_shadow_max_distance = minf(48.0, SettingsManager.draw_distance)
	elif q == 2: # High
		environment.ssao_enabled = true
		environment.ssao_radius = 1.0
		environment.ssao_intensity = 2.0
		environment.volumetric_fog_enabled = true
		environment.volumetric_fog_length = 64.0
		environment.volumetric_fog_ambient_inject = 0.2
		environment.fog_enabled = false
		_dir_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
		_dir_light.directional_shadow_blend_splits = true
		_dir_light.directional_shadow_max_distance = minf(80.0, SettingsManager.draw_distance)

const FOLIAGE_KEYWORDS := ["grass", "weed", "flower", "leaf", "leaves", "reed", "fern", "lily", "cattail", "plant", "mushroom", "bamboo", "bush", "tumbleweed"]
const GROUND_KEYWORDS := ["terrain", "ground", "floor", "plane", "water", "arena"]

func _is_keyword_match(name_lower: String, keywords: Array) -> bool:
	for kw in keywords:
		if kw in name_lower:
			return true
	return false

func _force_shadows(node: Node) -> void:
	if node is MeshInstance3D:
		var node_name_lower = node.name.to_lower()
		# Optimize performance by disabling shadow casting on foliage, small details, and ground/water planes
		if _is_keyword_match(node_name_lower, FOLIAGE_KEYWORDS) or _is_keyword_match(node_name_lower, GROUND_KEYWORDS):
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			
		var mat = node.material_override
		if mat == null and node.mesh:
			for i in range(node.mesh.get_surface_count()):
				mat = node.mesh.surface_get_material(i)
				_fix_material_for_shadows(mat, node.name)
		else:
			_fix_material_for_shadows(mat, node.name)
				
	for child in node.get_children():
		_force_shadows(child)

## Automatically applies distance culling (visibility ranges), light distance
## fade, and shadow culling across the level for low-end / mobile GPUs.
func _optimize_scene_culling(node: Node) -> void:
	if node.is_in_group("player") or node.is_in_group("enemies"):
		return

	if node is OmniLight3D or node is SpotLight3D:
		node.shadow_enabled = false
		node.distance_fade_enabled = true
		node.distance_fade_begin = 22.0
		node.distance_fade_length = 8.0
	elif node is MeshInstance3D and node.mesh != null:
		var name_lower := node.name.to_lower()
		var aabb: AABB = node.get_aabb()
		var world_scale: Vector3 = node.global_transform.basis.get_scale().abs()
		var max_extent: float = maxf(aabb.size.x * world_scale.x, maxf(aabb.size.y * world_scale.y, aabb.size.z * world_scale.z))

		var is_ground := _is_keyword_match(name_lower, GROUND_KEYWORDS) or max_extent > 35.0
		if not is_ground:
			var is_foliage := _is_keyword_match(name_lower, FOLIAGE_KEYWORDS)
			if is_foliage and not node.is_in_group("foliage_detail"):
				node.add_to_group("foliage_detail")
			if not node.is_in_group("cullable_meshes"):
				node.add_to_group("cullable_meshes")
			if is_foliage or max_extent <= 2.5:
				node.set_meta("cull_tier", "small")
				node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			else:
				node.set_meta("cull_tier", "medium")
			node.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED

	for child in node.get_children():
		_optimize_scene_culling(child)

func _force_collisions(node: Node) -> void:
	if node is MeshInstance3D and "plane_002" in node.name.to_lower():
		var has_col = false
		for c in node.get_children():
			if c is CollisionObject3D:
				has_col = true
				break
		if not has_col:
			print("Runtime: Generating missing collision for Plane_002")
			node.create_trimesh_collision()
			
	for child in node.get_children():
		_force_collisions(child)

func _fix_material_for_shadows(mat: Material, node_name: String) -> void:
	if mat is StandardMaterial3D:
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
		mat.emission_enabled = false
		# Keep backface culling ON for solid meshes (halves GPU rasterization cost);
		# only disable it on thin double-sided foliage cards.
		var name_lower := node_name.to_lower()
		if _is_keyword_match(name_lower, FOLIAGE_KEYWORDS):
			mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		else:
			mat.cull_mode = BaseMaterial3D.CULL_BACK
		
		# If the soil/ground is too dark, shadows are invisible because the lit color is already black!
		# We force extremely dark colors to be slightly brighter so the shadow has room to appear.
		var c = mat.albedo_color
		if c.v < 0.35:
			mat.albedo_color = Color.from_hsv(c.h, c.s, 0.35, c.a)
			
		if "ground" in name_lower:
			mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_DISABLED

func _on_genome_collected(current: int, _total: int) -> void:
	_update_environment(current, false)

func _update_environment(current: int, instant: bool) -> void:
	if not environment:
		return
		
	var progress = float(current) / float(max_fragments)
	progress = clamp(progress, 0.0, 1.0)
	
	var target_fog_color = toxic_fog_color.lerp(clean_fog_color, progress)
	var target_fog_density = lerpf(toxic_fog_density, clean_fog_density, progress)
	var target_light_color = toxic_light_color.lerp(clean_light_color, progress)
	
	if instant:
		environment.volumetric_fog_albedo = target_fog_color
		environment.volumetric_fog_density = target_fog_density
		environment.fog_light_color = target_fog_color
		environment.fog_density = target_fog_density * 0.1 # Standard fog needs lower density values
		if _dir_light:
			_dir_light.light_color = target_light_color
	else:
		if _env_tween and _env_tween.is_valid():
			_env_tween.kill()
		_env_tween = create_tween()
		_env_tween.set_parallel(true)
		_env_tween.tween_property(environment, "volumetric_fog_albedo", target_fog_color, 4.0).set_trans(Tween.TRANS_SINE)
		_env_tween.tween_property(environment, "volumetric_fog_density", target_fog_density, 4.0).set_trans(Tween.TRANS_SINE)
		_env_tween.tween_property(environment, "fog_light_color", target_fog_color, 4.0).set_trans(Tween.TRANS_SINE)
		_env_tween.tween_property(environment, "fog_density", target_fog_density * 0.1, 4.0).set_trans(Tween.TRANS_SINE)
		if _dir_light:
			_env_tween.tween_property(_dir_light, "light_color", target_light_color, 4.0).set_trans(Tween.TRANS_SINE)
