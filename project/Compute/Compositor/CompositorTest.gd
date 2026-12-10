@tool
extends CompositorEffect
class_name TestCompositorShader

@export_file("*.glsl") var shader_path : String:
	set(value):
		shader_path = value
		_reload_shader()

@export var clouds_noise : NoiseTexture3D
@export var max_steps : int = 20
@export var max_dist : float = 100.0
@export var step_size : float = 10.0

var rd: RenderingDevice
var shader: RID
var pipeline: RID

var depth_sampler : RID
var noise_sampler : RID

func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	rd = RenderingServer.get_rendering_device()
	RenderingServer.call_on_render_thread(load_shader)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and rd:
		if shader.is_valid():
			rd.free_rid(shader)
		if pipeline.is_valid():
			rd.free_rid(pipeline)
		if depth_sampler.is_valid():
			rd.free_rid(depth_sampler)
		if noise_sampler.is_valid():
			rd.free_rid(noise_sampler)


func _reload_shader() -> void:
	if rd and not shader_path.is_empty():
		RenderingServer.call_on_render_thread(load_shader)

func load_shader():
	if not rd or shader_path.is_empty():
		return
	if shader.is_valid():
		rd.free_rid(shader) # Freeing the shader automatically frees its pipeline
	
	var new_shader: RDShaderFile = load(shader_path)
	if not new_shader:
		return
	
	var spirv: RDShaderSPIRV = new_shader.get_spirv()
	shader = rd.shader_create_from_spirv(spirv)
	pipeline = rd.compute_pipeline_create(shader)

func _ensure_samplers() -> void:
	if not depth_sampler.is_valid():
		var depth_state := RDSamplerState.new()
		depth_sampler = rd.sampler_create(depth_state)
		
	if not noise_sampler.is_valid():
		var noise_state := RDSamplerState.new()
		noise_state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		noise_state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		noise_state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		noise_state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		noise_sampler = rd.sampler_create(noise_state)


func _render_callback(p_effect_callback_type, p_render_data):
	if not (rd and p_effect_callback_type == EFFECT_CALLBACK_TYPE_POST_TRANSPARENT and pipeline.is_valid()):
		return
	
	var render_scene_buffers: RenderSceneBuffersRD = p_render_data.get_render_scene_buffers()
	if not render_scene_buffers:
		return
	# Get our render size, this is the 3D render resolution!
	var size = render_scene_buffers.get_internal_size()
	if size.x == 0 and size.y == 0:
		return
	
	_ensure_samplers()
	
	# We can use a compute shader here.
	var x_groups = (size.x - 1) / 8 + 1
	var y_groups = (size.y - 1) / 8 + 1
	var z_groups = 1
	
	var scene_data : RenderSceneData = p_render_data.get_render_scene_data()
	var cam_trans  : Transform3D = scene_data.get_cam_transform()
	var cam_proj   : Projection  = scene_data.get_cam_projection()
	var fov_tan    : float = tan(cam_proj.get_fov()/2.0)
	var b : Basis   = cam_trans.basis
	var o : Vector3 = cam_trans.origin
	
	var i: Projection = scene_data.get_cam_projection().inverse()
	
	# Push constant.
	var push_constant: PackedFloat32Array = ([
	b.x.x, b.x.y, b.x.z, 0.0,
	b.y.x, b.y.y, b.y.z, 0.0,
	b.z.x, b.z.y, b.z.z, 0.0,
	o.x,   o.y,   o.z,   1.0,
	
	i.x.x, i.x.y, i.x.z, 0.0,
	i.y.x, i.y.y, i.y.z, 0.0,
	i.z.x, i.z.y, i.z.z, 0.0,
	i.w.x, i.w.y, i.w.z, 1.0,
	])
	
	var buffer: PackedFloat32Array = ([ #TODO
		fov_tan,
		size.x,
		size.y,
		step_size,
		max_dist,
		max_steps,
	])
	
	# Loop through views just in case we're doing stereo rendering. No extra cost if this is mono.
	var view_count = render_scene_buffers.get_view_count()
	for view in range(view_count):
		# Get the RID for our color image, we will be reading from and writing to it.
		var input_image    : RID = render_scene_buffers.get_color_layer(view)
		var depth_texture  : RID = render_scene_buffers.get_depth_layer(view)
		var clouds_texture : RID = RenderingServer.texture_get_rd_texture(clouds_noise.get_rid())

		# Create a uniform set.
		# This will be cached; the cache will be cleared if our viewport's configuration is changed.
		var screen_uniform: RDUniform = RDUniform.new()
		screen_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		screen_uniform.binding = 0
		screen_uniform.add_id(input_image)
		
		var depth_uniform := RDUniform.new()
		depth_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		depth_uniform.binding = 1
		depth_uniform.add_id(depth_sampler)
		depth_uniform.add_id(depth_texture)
		
		var noise_uniform := RDUniform.new()
		noise_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		noise_uniform.binding = 2
		noise_uniform.add_id(noise_sampler)
		noise_uniform.add_id(clouds_texture)
		
		#var uniform_set = rd.uniform_set_create([screen_uniform, depth_uniform, noise_uniform], shader, 0)
		var uniform_set: RID = UniformSetCacheRD.get_cache(shader, 0, [screen_uniform, depth_uniform, noise_uniform])
		
		var compute_list:= rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
		rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
		rd.compute_list_set_push_constant(compute_list, push_constant.to_byte_array(), push_constant.size() * 4)
		rd.compute_list_dispatch(compute_list, x_groups, y_groups, z_groups)
		rd.compute_list_end()
