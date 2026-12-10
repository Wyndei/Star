#[compute]
#version 450

// Invocations in the (x, y, z) dimension
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform image2D color_image;

layout(set = 0, binding = 1) uniform sampler2D depth_image;

layout(set = 0, binding = 2) uniform sampler3D clouds_noise;


// Our push constant
layout(push_constant, std430) uniform Params {
	mat4  cam_trans;
    mat4  inv_trans;

    float fov_tan;
    vec2  raster_size;
	float step_size;
    float max_dist;
    int   max_steps;
    float reserve;

} params;


void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(params.raster_size);


	if (p.x >= size.x || p.y >= size.y) {
		return;
	}

    vec2 uv = (vec2(p) + 0.5) / size * 2.0 - 1.0;
    uv.x *= float(size.x) / float(size.y);

    vec4 screen_color = imageLoad(color_image, p).rgba;
    float depth_raw = texelFetch(depth_image, p, 0).r;

	vec4 ndc = vec4(uv, depth_raw, 1.0); // linearize depth
	vec4 view_pos = params.inv_proj_mat * ndc;
	view_pos.xyz /= view_pos.w;
	float linear_depth = length(view_pos.xyz);

    float max_steps = params.max_steps;
    float step_size = params.step_size;
    float max_dist  = params.max_dist;
    mat4  cam_trans = params.cam_trans;

    vec3 ray_origin    = cam_trans[3].xyz;
    vec3 ray_dir_local = normalize(vec3(uv * params.fov_tan, -1.0));
    vec3 ray_dir       = normalize((cam_trans * vec4(ray_dir_local,0.0)).xyz);

    float total_density = 0.0;
    for (int s = 0; s < max_steps; s++){
        float dist = s * step_size;
        if (dist > depth_value || dist > max_dist){
            break;
        }

        vec3 ray_pos = ray_origin + (ray_dir * dist);
        float new_density = texture(clouds_noise, vec3(ray_pos)).r;
        total_density += new_density * step_size;

        if (total_density >= 1.0) {
			break;
		}
    }
    total_density = clamp(total_density,0.0,1.0);


    vec3 cloud_color = vec3(1.0,1.0,1.0);

    vec3 final_color = mix(cloud_color, screen_color.rgb, total_density);

	imageStore(color_image, p, vec4(final_color, screen_color.a));
}