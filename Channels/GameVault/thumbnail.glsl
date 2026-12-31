// Game Vault: a steel vault door, its wheel turning now and then, gold light around the edge.
float ring(vec2 p, float r, float w) { return abs(length(p) - r) - w; }

float bar(vec2 p, vec2 b, float r) {
	vec2 d = abs(p) - b + r;
	return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}

mat2 rot(float a) { float c = cos(a), s = sin(a); return mat2(c, -s, s, c); }

vec3 steel(vec2 p, float v) {
	float brushed = 0.5 + 0.5 * sin(atan(p.y, p.x) * 4.0 + 0.8);
	return mix(vec3(0.20, 0.23, 0.29), vec3(0.62, 0.67, 0.75), brushed * 0.55 + v);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 p = (fragCoord - 0.5 * iResolution.xy) / iResolution.y;
	float px = 1.5 / iResolution.y;
	float t = iTime;

	// wall plates
	vec3 col = mix(vec3(0.05, 0.06, 0.09), vec3(0.11, 0.13, 0.18), p.y + 0.5);
	vec2 q = abs(fract(p * 3.0 + vec2(0.0, 0.5)) - 0.5);
	col *= 1.0 - 0.35 * smoothstep(0.47, 0.5, max(q.x, q.y));

	// light leaking around the door
	float r = length(p);
	float glow = 0.75 + 0.25 * sin(t * 1.3);
	col += vec3(1.0, 0.76, 0.22) * glow * 0.055 / (abs(r - 0.42) + 0.05);

	// door
	col = mix(col, steel(p, 0.05), smoothstep(px, 0.0, r - 0.40));
	col = mix(col, vec3(0.08, 0.09, 0.12), smoothstep(px, 0.0, ring(p, 0.345, 0.006)));
	for (int i = 0; i < 12; i++) {
		float a = 6.28318 * float(i) / 12.0;
		vec2 b = p - 0.373 * vec2(cos(a), sin(a));
		col = mix(col, vec3(0.80, 0.84, 0.90) * (0.7 + 6.0 * (b.y + 0.01)), smoothstep(px, 0.0, length(b) - 0.013));
	}
	col = mix(col, steel(p * rot(1.2), -0.08) * 0.8, smoothstep(px, 0.0, r - 0.25));

	// wheel: a quarter turn every few seconds
	float turn = floor(t / 4.0) + smoothstep(0.0, 1.0, clamp(fract(t / 4.0) * 3.0, 0.0, 1.0));
	vec2 w = rot(turn * 1.5708) * p;
	vec3 gold = mix(vec3(0.62, 0.40, 0.08), vec3(1.0, 0.85, 0.38), clamp(p.y * 2.2 + 0.55, 0.0, 1.0));
	float d = ring(p, 0.165, 0.016);
	for (int i = 0; i < 3; i++) d = min(d, bar(rot(1.0472 * float(i)) * w, vec2(0.215, 0.011), 0.011));
	d = min(d, r - 0.05);
	col = mix(col, col * 0.35, smoothstep(0.03, 0.0, d - 0.004));
	col = mix(col, gold, smoothstep(px, 0.0, d));
	col = mix(col, vec3(0.16, 0.11, 0.03), smoothstep(px, 0.0, bar(p, vec2(0.008, 0.022), 0.006)));

	fragColor = vec4(col, 1.0);
}
