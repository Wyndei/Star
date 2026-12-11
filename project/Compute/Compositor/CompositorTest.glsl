#[compute]
#version 450

// Invocations in the (x, y, z) dimension
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform image2D color_image;

layout(set = 0, binding = 1) uniform sampler2D depth_image;

layout (set = 0, binding = 2, std140) uniform DataBuffer {
    vec2  raster_size;
    float fov_tan;
	float step_size;
    float max_dist;
    int   max_steps;
    float time; // in seconds
    float reserve;
} data;

layout(set = 0, binding = 3) uniform sampler3D clouds_noise_a;

layout(set = 0, binding = 4) uniform sampler3D clouds_noise_b;

layout(push_constant, std430) uniform Params {
	mat4 cam_trans;
    mat4 inv_proj; 
} params;

const float MIN = 300.0; 
const float MAX = 1000.0; 

vec3 sun_dir = vec3(0.3,0.3,0.3);
vec3 sun_color = vec3(1.0, 1.0, 1.0);
float cloud_absorption = 0.25;

int max_light_steps = 6;
float light_step_size = 4.0;
float light_absorption = 0.5;
vec3 shadow_color = vec3(0.2, 0.2, 0.2);

float PI = 3.14159;
float planet_radius = 6371000/2.0; // earth's radius

vec2 intersectSphere(vec3 ro, vec3 rd, vec3 center, float radius) {
    vec3 oc = ro - center;
    float b = dot(oc, rd);
    float c = dot(oc, oc) - radius * radius;
    float h = b * b - c;
    if (h < 0.0) return vec2(-1.0);
    h = sqrt(h);
    return vec2(-b - h, -b + h);
}

float ign(vec2 pixel_pos) {
    return fract(52.9829189 * fract(dot(pixel_pos, vec2(0.06711056, 0.00583715))));
}

float sampleDensity(vec3 pos){
    return (texture(clouds_noise_a, vec3(pos.x + data.time * 50.0, pos.y, pos.z)* 0.0001).r * 
           texture(clouds_noise_b, vec3(pos.x + data.time * 20.0, pos.y, pos.z)* 0.00025).r) / 1.0;
}

float light_march(vec3 pos, vec3 light_dir){
    
    float total_density = 0.0;
    for (int s = 0; s < max_light_steps; s++){
        pos += light_dir * light_step_size;
        total_density += sampleDensity(pos) * light_step_size;
    }

    float transmittence = exp(-total_density * light_absorption);
    return transmittence;
}

void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(data.raster_size);


	if (p.x >= size.x || p.y >= size.y) {
		return;
	}

    vec2 uv = (vec2(p) + 0.5) / size * 2.0 - 1.0;

    vec4 screen_color = imageLoad(color_image, p).rgba;
    float depth_raw = texelFetch(depth_image, p, 0).r;

    bool is_sky = (depth_raw <= 0.00001);
	vec4 ndc = vec4(uv, is_sky ? 0.0001 : depth_raw, 1.0);
	vec4 view_pos = params.inv_proj * ndc;
	view_pos.xyz /= view_pos.w;

	float linear_depth = is_sky ? data.max_dist : length(view_pos.xyz);

    int max_steps = data.max_steps;
    float step_size = data.step_size;
    float max_dist  = data.max_dist;
    mat4  cam_trans = params.cam_trans;

    vec3 ray_dir_local = normalize(view_pos.xyz);
    vec3 ray_origin    = cam_trans[3].xyz;
    vec3 ray_dir       = normalize((cam_trans * vec4(ray_dir_local, 0.0)).xyz);

    vec3 planet_center = vec3(ray_origin.x, -planet_radius, ray_origin.z);
    float inner_radius = planet_radius + MIN;
    float outer_radius = planet_radius + MAX;

    vec2 hit_inner = intersectSphere(ray_origin, ray_dir, planet_center, inner_radius);
    vec2 hit_outer = intersectSphere(ray_origin, ray_dir, planet_center, outer_radius);
    float cam_r = length(ray_origin - planet_center);

    float t_near = 0.0;
    float t_far  = 0.0;

    if (cam_r < inner_radius) { // below
        if (hit_inner.y < 0.0) return;
        t_near = max(0.0, hit_inner.y);
        t_far  = hit_outer.y;
    } 
    else if (cam_r > outer_radius) { // above
        if (hit_outer.x < 0.0) return;
        t_near = max(0.0, hit_outer.x);
        t_far  = (hit_inner.x > t_near) ? hit_inner.x : hit_outer.y;
    } 
    else { // inside
        t_near = 0.0;
        t_far  = (hit_inner.x > 0.0) ? hit_inner.x : hit_outer.y;
    }
    float stop_dist = min(linear_depth, min(max_dist, t_far));
    if (t_near >= stop_dist || t_far <= 0.0){ return; }// skip all if whole thing obscured

    float jitter = ign(p);
    float t = t_near + jitter * step_size;

    float transmittance = 1.0;
    vec3 total_light    = vec3(0.0);    
    float current_step = step_size;

    for (int s = 0; s < max_steps; s++){
        if (t >= stop_dist) break;
        if (t + current_step > stop_dist) {current_step = stop_dist - t;}

        vec3 ray_pos = ray_origin + ray_dir * (t + current_step * 0.5); //ray_origin + ray_dir * t; 
        
        vec2 horizon_offset = ray_pos.xz - ray_origin.xz;
        float dist_sq = dot(horizon_offset, horizon_offset);
        float p_curve = dist_sq / (2.0 * planet_radius);
        vec3 curved_pos = ray_pos + vec3(0.0, p_curve, 0.0);
        float density = sampleDensity(curved_pos);


        if (density > 0.001){
            float light_energy = light_march(curved_pos, sun_dir);
            vec3 light_color = mix(shadow_color, sun_color, vec3(light_energy));

            float step_transmittance = exp(-density * current_step  * cloud_absorption);
            total_light += transmittance * light_color * (1.0 - step_transmittance);
            transmittance *= step_transmittance;

            if (transmittance < 0.01) {
                transmittance = 0.0;
                break;
            }
        }   
    t += current_step;
    current_step *= 1.02;
    }
    
    transmittance = clamp(transmittance,0.0,1.0);

    float alpha = clamp(1.0 - transmittance, 0.0, 1.0);
    vec3 final_color = screen_color.rgb * transmittance + total_light;

	imageStore(color_image, p, vec4(final_color, screen_color.a));
}