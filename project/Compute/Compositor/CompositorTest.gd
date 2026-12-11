@tool
extends CompositorEffect
class_name TestCompositorShader

@export_file("*.glsl") var shader_path : String:
	set(value):
		shader_path = value
		_reload_shader()

@export var clouds_noise_a : NoiseTexture3D
@export var clouds_noise_b : NoiseTexture3D
@export var max_steps : int = 20
@export var max_dist : float = 100.0
@export var step_size : float = 10.0

var rd: RenderingDevice
var shader: RID
var pipeline: RID

var depth_sampler : RID
var noise_sampler : RID

var ubo_rid : RID

var start_time_usec: int = 0

func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	rd = RenderingServer.get_rendering_device()
	RenderingServer.call_on_render_thread(load_shader)
	
	start_time_usec = Time.get_ticks_usec()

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
		if ubo_rid.is_valid():
			rd.free_rid(ubo_rid)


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

func _ensure_resources() -> void:
	# FIX: Guarantee shader/pipeline are loaded on the render thread if _init missed them
	if not pipeline.is_valid() and not shader_path.is_empty():
		load_shader()

	if not depth_sampler.is_valid():
		var depth_state := RDSamplerState.new()
		depth_sampler = rd.sampler_create(depth_state)
		
	if not noise_sampler.is_valid():
		var noise_state := RDSamplerState.new()
		noise_state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		noise_state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		noise_state.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT # FIX: Wrap W axis for 3D noise
		noise_state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		noise_state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		noise_sampler = rd.sampler_create(noise_state)

	if not ubo_rid.is_valid():
		# 8 floats * 4 bytes = 32 bytes
		#ubo_rid = rd.uniform_buffer_create(32)
		pass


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
	
	_ensure_resources()
	if not pipeline.is_valid() or clouds_noise_a == null or clouds_noise_b == null:
		return
	
	
	# We can use a compute shader here.
	var x_groups = (size.x - 1) / 8 + 1
	var y_groups = (size.y - 1) / 8 + 1
	var z_groups = 1
	
	# Loop through views just in case we're doing stereo rendering. No extra cost if this is mono.
	var view_count = render_scene_buffers.get_view_count()
	for view in range(view_count):
		
		var scene_data : RenderSceneData = p_render_data.get_render_scene_data()
		var cam_trans  : Transform3D = scene_data.get_cam_transform()
		var cam_proj   : Projection  = scene_data.get_cam_projection()
		var fov_tan    : float       = 1.0 / abs(cam_proj.y.y)
		var b : Basis   = cam_trans.basis
		var o : Vector3 = cam_trans.origin
		
		var i: Projection = cam_proj.inverse()
		
		# Push constant.
		var push_constant: PackedFloat32Array = ([
		b.x.x, b.x.y, b.x.z, 0.0,
		b.y.x, b.y.y, b.y.z, 0.0,
		b.z.x, b.z.y, b.z.z, 0.0,
		o.x,   o.y,   o.z,   1.0,
		
		i.x.x, i.x.y, i.x.z, i.x.w,
		i.y.x, i.y.y, i.y.z, i.y.w,
		i.z.x, i.z.y, i.z.z, i.z.w,
		i.w.x, i.w.y, i.w.z, i.w.w,
		])
		
		var time_sec: float = (Time.get_ticks_usec() - start_time_usec) / 1_000_000.0
		
		var data: PackedFloat32Array = ([
			size.x,
			size.y,
			fov_tan,
			step_size,
			max_dist,
			max_steps,
			time_sec,
			0.0,
		])
		var byte_data : PackedByteArray = data.to_byte_array()
		if !ubo_rid.is_valid():
			ubo_rid = rd.uniform_buffer_create(byte_data.size(), byte_data)
		else:
			rd.buffer_update(ubo_rid, 0, byte_data.size(), byte_data)
		
		# Get the RID for our color image, we will be reading from and writing to it.
		
		var input_image    : RID = render_scene_buffers.get_color_layer(view)
		var depth_texture  : RID = render_scene_buffers.get_depth_layer(view)
		var clouds_texture_a : RID = RenderingServer.texture_get_rd_texture(clouds_noise_a.get_rid())
		var clouds_texture_b : RID = RenderingServer.texture_get_rd_texture(clouds_noise_b.get_rid())
		
		if !input_image.is_valid() or !depth_texture.is_valid() or !clouds_texture_a.is_valid() or !clouds_texture_b.is_valid() or !ubo_rid.is_valid(): 
			return 
		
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
		
		var buffer_uniform := RDUniform.new()
		buffer_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
		buffer_uniform.binding = 2
		buffer_uniform.add_id(ubo_rid)
		
		var noise_uniform_a := RDUniform.new()
		noise_uniform_a.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		noise_uniform_a.binding = 3
		noise_uniform_a.add_id(noise_sampler)
		noise_uniform_a.add_id(clouds_texture_a)
		
		var noise_uniform_b := RDUniform.new()
		noise_uniform_b.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		noise_uniform_b.binding = 4
		noise_uniform_b.add_id(noise_sampler)
		noise_uniform_b.add_id(clouds_texture_b)
		
		#var uniform_set = rd.uniform_set_create([screen_uniform, depth_uniform, noise_uniform], shader, 0)
		var uniform_set: RID = UniformSetCacheRD.get_cache(shader, 0, [screen_uniform, depth_uniform, buffer_uniform, noise_uniform_a, noise_uniform_b])
		
		var compute_list:= rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
		rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
		rd.compute_list_set_push_constant(compute_list, push_constant.to_byte_array(), push_constant.size() * 4)
		rd.compute_list_dispatch(compute_list, x_groups, y_groups, z_groups)
		rd.compute_list_end()
	
