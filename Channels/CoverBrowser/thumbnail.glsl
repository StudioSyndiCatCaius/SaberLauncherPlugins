// Cover Browser: a fan of box-art cards drifting over a dark wash, the front one lit.
float box(vec2 p, vec2 b, float r) {
	vec2 d = abs(p) - b + r;
	return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}

mat2 rot(float a) { float c = cos(a), s = sin(a); return mat2(c, -s, s, c); }

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 uv = fragCoord / iResolution.xy;
	vec2 p = (fragCoord - 0.5 * iResolution.xy) / iResolution.y;
	float px = 1.5 / iResolution.y;
	float t = iTime;

	vec3 col = mix(vec3(0.05, 0.07, 0.14), vec3(0.16, 0.08, 0.22), uv.x + 0.2 * sin(t * 0.2));
	for (int i = 0; i < 5; i++) {
		float fi = float(i);
		float a = (fi - 2.0) * 0.22 + 0.05 * sin(t * 0.6 + fi);
		vec2 q = rot(a) * (p - vec2((fi - 2.0) * 0.17, -0.02 + 0.02 * sin(t + fi)));
		float d = box(q, vec2(0.15, 0.21), 0.02);
		vec3 tint = 0.5 + 0.45 * cos(6.2831 * (fi / 5.0 + vec3(0.0, 0.33, 0.67) + t * 0.02));
		vec3 card = mix(tint * 0.55, tint, smoothstep(-0.21, 0.21, q.y));
		card = mix(card, vec3(0.95), step(0.15, q.y) * 0.85); // the title strip at the top of a box
		col = mix(col, vec3(0.0), 0.3 * smoothstep(0.04, 0.0, d - 0.015));
		col = mix(col, card, smoothstep(px, 0.0, d));
	}
	// a magnifier over the front card
	vec2 m = p - vec2(0.24 + 0.05 * sin(t * 0.7), 0.12 + 0.04 * cos(t * 0.5));
	float ring = abs(length(m) - 0.1) - 0.012;
	col = mix(col, col * 1.25 + 0.06, smoothstep(0.1, 0.09, length(m)));
	col = mix(col, vec3(0.95), smoothstep(px, 0.0, ring));
	vec2 hd = rot(-0.78) * (m - vec2(0.11, -0.11));
	col = mix(col, vec3(0.9), smoothstep(px, 0.0, box(hd, vec2(0.018, 0.07), 0.015)));
	fragColor = vec4(col, 1.0);
}
