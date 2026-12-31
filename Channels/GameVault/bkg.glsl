// Game Vault's backdrop: a dark steel wall, with the vault door only just showing in the corner.
float plate(vec2 p) { vec2 q = abs(fract(p) - 0.5); return smoothstep(0.485, 0.5, max(q.x, q.y)); }

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
	vec2 p = (fragCoord - 0.5 * iResolution.xy) / iResolution.y;
	vec3 col = mix(vec3(0.045, 0.053, 0.075), vec3(0.092, 0.108, 0.145), p.y + 0.55);
	col *= 1.0 - 0.30 * plate(p * 2.2 + vec2(0.0, 0.25));
	col += 0.012 * sin(p.y * 900.0) * (0.4 + p.y);

	vec2 d = p - vec2(0.62, -0.18);
	float r = length(d), a = atan(d.y, d.x) + iTime * 0.02;
	float line = 0.0;
	line += smoothstep(0.004, 0.0, abs(r - 0.52)) + 0.7 * smoothstep(0.003, 0.0, abs(r - 0.44));
	line += 0.6 * smoothstep(0.003, 0.0, abs(r - 0.20));
	float spoke = abs(fract(a / 1.0472) - 0.5) * 1.0472 * r;
	line += 0.45 * smoothstep(0.52, 0.525, abs(r - 0.0) + 0.52 - 0.20) * smoothstep(0.012, 0.009, spoke) * step(r, 0.28);
	col += vec3(0.42, 0.50, 0.62) * line * 0.075;
	col += vec3(1.0, 0.74, 0.25) * 0.012 * (0.8 + 0.2 * sin(iTime * 0.6)) / (abs(r - 0.53) + 0.12);
	fragColor = vec4(col, 1.0);
}
