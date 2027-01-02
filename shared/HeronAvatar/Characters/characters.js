// Heron's characters: one description of how each one looks and moves, used by the browser, the Mac app and the iPhone app.
//
// Plain JavaScript with no libraries and no page: it returns numbers, and each app draws them (three.js in the
// browser, SceneKit on Apple devices, which run this file with JavaScriptCore). Everything is made in code. The few
// surface pictures (feather barbs, wool, scales, an iris) are in pictures.json, made by scripts/build-character-pictures.
//
//   const m = HeronCharacters.build(look, { light })   the shapes, by bone and material
//   const c = HeronCharacters.actor(m)                 its movement
//   c.frame({ pose, seated, time, dt, still, mouth })  where every bone is now
//
// Sizes are in character units: the round heron is 1.78 tall. Colours come out linear.
const HeronCharacters = (() => {
  'use strict';
  const TAU = Math.PI * 2, { sin, cos, abs, min, max, hypot, pow, sign, sqrt, round, exp, floor } = Math;
  const mix = (a, b, t) => a + (b - a) * t, clamp = (x, a = 0, b = 1) => min(b, max(a, x)), smooth = (a, b, x) => { const t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t); };
  const V = (x = 0, y = 0, z = 0) => [x, y, z], add = (a, b, k = 1) => [a[0] + b[0] * k, a[1] + b[1] * k, a[2] + b[2] * k], dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]], unit = (a) => { const l = hypot(...a) || 1; return [a[0] / l, a[1] / l, a[2] / l]; }, apart = (a, b) => hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
  function dice(seed) { let s = seed >>> 0; return () => { s = s + 0x6D2B79F5 | 0; let t = Math.imul(s ^ s >>> 15, 1 | s); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; }
  /** The same number for the same words every time (FNV-1a). */
  const hash = (text) => { let h = 2166136261; for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619); return h >>> 0; };

  // ---------- turns: quaternions as [x, y, z, w] ----------
  const qmul = (a, b) => [a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1], a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0], a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3], a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2]];
  const qx = (a) => [sin(a / 2), 0, 0, cos(a / 2)], qy = (a) => [0, sin(a / 2), 0, cos(a / 2)], qz = (a) => [0, 0, sin(a / 2), cos(a / 2)];
  /** Turn about x first, then y, then z, each about the parent's axes: `yxz` for heads, `xyz` for limbs. */
  const yxz = (x, y, z) => qmul(qmul(qy(y), qx(x)), qz(z)), xyz = (x, y, z) => qmul(qmul(qx(x), qy(y)), qz(z));
  const qrot = (q, v) => { const u = [q[0], q[1], q[2]], t = cross(u, v).map((x) => x * 2), c = cross(u, t); return [v[0] + q[3] * t[0] + c[0], v[1] + q[3] * t[1] + c[1], v[2] + q[3] * t[2] + c[2]]; };

  // ---------- colours ----------
  const rgb = (hex) => { const n = parseInt(hex.slice(1), 16); return [n >> 16 & 255, n >> 8 & 255, n & 255].map((c) => { c /= 255; return c <= .04045 ? c / 12.92 : pow((c + .055) / 1.055, 2.4); }); };
  const tint = (c, k) => [c[0] * k, c[1] * k, c[2] * k], blend = (a, b, t) => [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t)];
  const WHITE = [1, 1, 1], INK = rgb('#26323D');

  // ---------- shapes: { p, n, u, i } ----------
  function normals(g, across) {
    const { p, i } = g, n = new Array(p.length).fill(0);
    for (let k = 0; k < i.length; k += 3) { const a = i[k] * 3, b = i[k + 1] * 3, c = i[k + 2] * 3, ux = p[b] - p[a], uy = p[b + 1] - p[a + 1], uz = p[b + 2] - p[a + 2], vx = p[c] - p[a], vy = p[c + 1] - p[a + 1], vz = p[c + 2] - p[a + 2], x = uy * vz - uz * vy, y = uz * vx - ux * vz, z = ux * vy - uy * vx; for (const q of [a, b, c]) { n[q] += x; n[q + 1] += y; n[q + 2] += z; } }
    // The first and last column of a closed skin are the same line, so they share a direction.
    if (across) for (let a = 0; a < p.length; a += (across + 1) * 3) { const b = a + across * 3; for (let k = 0; k < 3; k++) n[a + k] = n[b + k] = n[a + k] + n[b + k]; }
    for (let k = 0; k < n.length; k += 3) { const l = hypot(n[k], n[k + 1], n[k + 2]) || 1; n[k] /= l; n[k + 1] /= l; n[k + 2] /= l; }
    g.n = n; return g;
  }
  /** A sheet of (rows + 1) x (across + 1) points. `at(v, u)` gives each one. */
  function sheet(rows, across, at, { closed = false, tiles = [1, 1], flip = false } = {}) {
    const g = { p: [], u: [], i: [] }; for (let j = 0; j <= rows; j++) for (let k = 0; k <= across; k++) { g.p.push(...at(j / rows, k / across)); g.u.push(k / across * tiles[0], j / rows * tiles[1]); }
    for (let j = 0; j < rows; j++) for (let k = 0; k < across; k++) { const a = j * (across + 1) + k, b = a + across + 1; flip ? g.i.push(a, b, a + 1, b, b + 1, a + 1) : g.i.push(a, a + 1, b, b, a + 1, b + 1); } return normals(g, closed ? across : 0);
  }
  /** A smooth line through points that each hold any number of values. */
  function flow(points, t) { const n = points.length - 1, f = clamp(t) * n, i = min(n - 1, floor(f)), u = f - i, a = points[max(0, i - 1)], b = points[i], c = points[i + 1], d = points[min(n, i + 2)], out = []; for (let k = 0; k < b.length; k++) out.push(.5 * (2 * b[k] + (c[k] - a[k]) * u + (2 * a[k] - 5 * b[k] + 4 * c[k] - d[k]) * u * u + (3 * b[k] - a[k] - 3 * c[k] + d[k]) * u * u * u)); return out; }
  /** A spot on the skin around a line that stays in the up/forward plane. Points: [height, forward, half width, half depth]. */
  function onSkin(points, t, a) { const [y, z, rx, rz] = flow(points, t), p = flow(points, t - 1e-3), q = flow(points, t + 1e-3); let ty = q[0] - p[0], tz = q[1] - p[1]; const l = hypot(ty, tz) || 1; ty /= l; tz /= l; const s = sin(a) * max(0, rx), c = cos(a) * max(0, rz); return [s, y - tz * c, z + ty * c]; }
  const skin = (points, { along = 48, around = 32, tiles = [1, 1], from = 0, to = 1, grow = 0 } = {}) => sheet(along, around, (v, u) => { const t = mix(from, to, v), a = u * TAU, p = onSkin(points, t, a); return grow ? [p[0] + sin(a) * grow, p[1], p[2] + cos(a) * grow] : p; }, { closed: true, tiles });
  /** `y` to how far along the line it is. Heights must rise. */
  const tAt = (points, y) => { let a = 0, b = 1; for (let i = 0; i < 24; i++) { const m = (a + b) / 2; flow(points, m)[0] < y ? a = m : b = m; } return (a + b) / 2; };
  const ball = (across = 28, rows = 18, top = 1) => { const g = sheet(rows, across, (v, u) => { const b = v * Math.PI * top, a = u * TAU; return [sin(a) * sin(b), cos(b), cos(a) * sin(b)]; }, { closed: true, flip: true }); for (let i = 1; i < g.u.length; i += 2) g.u[i] = 1 - g.u[i]; return g; };
  /** Turned on a lathe: points [radius, height], from the bottom up. */
  const lathe = (points, around = 40, soft = 1) => { const n = (points.length - 1) * soft; return sheet(n, around, (v, u) => { const [r, y] = soft > 1 ? flow(points, v) : points[round(v * n)]; return [sin(u * TAU) * max(0, r), y, cos(u * TAU) * max(0, r)]; }, { closed: true }); };
  const ringOf = (r, thick, around = 48, across = 14) => sheet(around, across, (v, u) => { const a = v * TAU, b = u * TAU; return [cos(a) * (r + cos(b) * thick), sin(a) * (r + cos(b) * thick), sin(b) * thick]; }, { closed: true, flip: true });
  /** A tube along any line of points [x, y, z, radius]. */
  function tube(points, { along = 32, around = 14, tiles = [1, 1], flat = 1 } = {}) { let side = null; const rings = []; for (let j = 0; j <= along; j++) { const t = j / along, c = flow(points, t), d = unit(add(flow(points, min(1, t + .01)).slice(0, 3), flow(points, max(0, t - .01)).slice(0, 3), -1)); if (!side) side = unit(cross(abs(d[1]) > .9 ? V(0, 0, 1) : V(0, 1, 0), d)); side = unit(add(side, d, -dot(side, d))); rings.push([c, side, cross(d, side)]); }
    return sheet(along, around, (v, u) => { const [c, x, y] = rings[round(v * along)], a = u * TAU, r = max(0, c[3]); return add(add(c, x, cos(a) * r), y, sin(a) * r * flat); }, { closed: true, tiles }); }
  /** A box with soft edges. */
  function box(w, h, d, r = .02, n = 4) { r = min(r, w / 2, h / 2, d / 2); const g = { p: [], n: [], u: [], i: [] }, half = [w / 2 - r, h / 2 - r, d / 2 - r], steps = []; for (let i = 0; i <= n; i++) steps.push([-1, -Math.tan((1 - i / n) * Math.PI / 4)]); for (let i = 0; i <= n; i++) steps.push([1, Math.tan(i / n * Math.PI / 4)]);
    for (const [ax, s] of [[0, 1], [0, -1], [1, 1], [1, -1], [2, 1], [2, -1]]) { const base = g.p.length / 3, a1 = (ax + 1) % 3, a2 = (ax + 2) % 3, m = steps.length; for (const [cu, u] of steps) for (const [cv, v] of steps) { const c = [0, 0, 0], q = [0, 0, 0]; c[ax] = s * half[ax]; c[a1] = cu * half[a1]; c[a2] = cv * half[a2]; q[ax] = s; q[a1] = u; q[a2] = v; const e = unit(q); g.p.push(c[0] + e[0] * r, c[1] + e[1] * r, c[2] + e[2] * r); g.n.push(...e); g.u.push(c[a1] / w + .5, c[a2] / h + .5); }
      for (let i = 0; i < m - 1; i++) for (let j = 0; j < m - 1; j++) { const a = base + i * m + j, b = a + m; s > 0 ? g.i.push(a, b, a + 1, b, b + 1, a + 1) : g.i.push(a, a + 1, b, b, a + 1, b + 1); } } return g; }
  /** A flat outline (counter-clockwise points [x, y], star-shaped around its middle), pushed out to `depth` with a rounded edge. */
  function plate(outline, depth, edge = .25) { const n = outline.length; let cx = 0, cy = 0; for (const [x, y] of outline) { cx += x / n; cy += y / n; } const rings = [[1, 0], [1, depth * .6], [1 - edge * .3, depth * .88], [1 - edge, depth], [0, depth]]; return sheet(rings.length - 1, n, (v, u) => { const [k, z] = rings[round(v * (rings.length - 1))], [x, y] = outline[round(u * n) % n]; return [cx + (x - cx) * k, cy + (y - cy) * k, z]; }, { closed: true }); }

  // ---------- what a character is made of ----------
  /** How each surface looks. `map`, `alpha` and `normal` name pictures. */
  const MATERIALS = {
    coat: { map: 'feather', alpha: 'featherAlpha', normal: 'featherNormal', bump: .55, rough: .74, sheen: .5, twoSided: true },
    down: { map: 'down', alpha: 'downAlpha', normal: 'downNormal', bump: .55, rough: .92, sheen: .3, twoSided: true },
    fur: { map: 'fur', alpha: 'furAlpha', normal: 'furNormal', bump: .4, rough: .88, sheen: .45, twoSided: true },
    under: { rough: 1 }, soft: { rough: .62, sheen: .25 }, felt: { rough: .95, sheen: .5 }, cloth: { rough: .85, sheen: .3, normal: 'weave', bump: .35, twoSided: true },
    wool: { map: 'knit', normal: 'knitNormal', bump: 1.1, rough: .95, sheen: .8, twoSided: true },
    scales: { normal: 'scalesNormal', bump: .8, rough: .42, coat: .35 }, legs: { normal: 'platesNormal', bump: .55, rough: .55, coat: .2 }, horn: { rough: .38, coat: .45 }, shell: { rough: .3, coat: .8 }, wet: { rough: .28, coat: .9 }, mouth: { rough: .32, coat: .6 }, metal: { rough: .32, metal: .9 },
    eye: { map: 'iris', rough: .12, coat: 1 }, glass: { rough: .06, coat: 1, opacity: .15 }, dark: { rough: .08, coat: 1 }, straw: { normal: 'weave', bump: .9, rough: .8, twoSided: true }, glow: { lit: false },
  };
  /** One feather, tuft or scale: a leaf, cupped across and curved along. Its root is at 0, its tip at +y, its face at +z. */
  function leaf(cup, curl, cols, rows, root = .42) { const g = sheet(rows, cols, (t, u) => { const s = u * 2 - 1; return [s * .5, t, .05 * sin(t * Math.PI) - s * s * cup * (.4 + t) - curl * t * t]; }); g.c = []; for (let j = 0; j <= rows; j++) for (let k = 0; k <= cols; k++) { const q = mix(root, 1, smooth(0, .75, j / rows)); g.c.push(q, q, q); } return g; }

  class Model {
    constructor(light) { this.light = light; this.bones = []; this.at = {}; this.meshes = new Map(); this.tufts = new Map(); this.leaves = {}; this.bone('root', null); }
    /** A joint. `at` is where it is in the character's own space when it stands still. */
    bone(name, parent = 'root', at = V()) { const up = parent === null ? null : this.at[parent]; this.at[name] = at; this.bones.push({ name, parent, rest: up ? add(at, up, -1) : at }); return name; }
    /** Puts a shape in place. `at` is in the character's space; `color` one colour or a function of the spot. */
    put(bone, material, g, { at = V(), turn = null, size = 1, color = WHITE, shade = null } = {}) {
      const key = bone + ' ' + material; if (!this.meshes.has(key)) this.meshes.set(key, { bone, material, p: [], n: [], u: [], c: [], i: [] }); const m = this.meshes.get(key), base = m.p.length / 3, s = typeof size === 'number' ? [size, size, size] : size, o = this.at[bone], N = g.p.length / 3, neg = s[0] * s[1] * s[2] < 0;
      for (let k = 0; k < N; k++) { let p = [g.p[k * 3] * s[0], g.p[k * 3 + 1] * s[1], g.p[k * 3 + 2] * s[2]], n = unit([g.n[k * 3] / s[0], g.n[k * 3 + 1] / s[1], g.n[k * 3 + 2] / s[2]]); if (turn) { p = qrot(turn, p); n = qrot(turn, n); } p = add(p, at); m.p.push(p[0] - o[0], p[1] - o[1], p[2] - o[2]); m.n.push(...n); m.u.push(g.u[k * 2], g.u[k * 2 + 1]); let c = typeof color === 'function' ? color(p, k) : color; if (shade) c = tint(c, shade(p, k)); m.c.push(c[0], c[1], c[2]); }
      for (let k = 0; k < g.i.length; k += 3) neg ? m.i.push(base + g.i[k], base + g.i[k + 2], base + g.i[k + 1]) : m.i.push(base + g.i[k], base + g.i[k + 1], base + g.i[k + 2]); return this;
    }
    leafShape(name, cup, curl, rows = 7, root) { this.leaves[name] ||= this.light ? leaf(cup, curl, 2, Math.ceil(rows / 2.4), root) : leaf(cup, curl, 4, rows, root); }
    /** One feather or tuft of fur: root, which way is out, which way it lies, its size and colour. */
    tuft(bone, material, shape, at, out, down, length, width, color, lift = .2) {
      const key = bone + ' ' + material + ' ' + shape; if (!this.tufts.has(key)) this.tufts.set(key, { bone, material, shape, m: [], c: [] }); const t = this.tufts.get(key), n = unit(out), y0 = unit(add(down, n, -dot(down, n))), y = unit(add(tint(y0, cos(lift)), n, sin(lift))), x = unit(cross(y, n)), z = cross(x, y), o = this.at[bone];
      t.m.push(x[0] * width, x[1] * width, x[2] * width, y[0] * length, y[1] * length, y[2] * length, z[0] * length, z[1] * length, z[2] * length, at[0] - o[0], at[1] - o[1], at[2] - o[2]); t.c.push(color[0], color[1], color[2]);
    }
    done(extra) { const used = new Set([...this.tufts.values()].map((t) => t.shape)); for (const k of Object.keys(this.leaves)) if (!used.has(k)) delete this.leaves[k];
      const F = (a) => new Float32Array(a), meshes = [...this.meshes.values()].map((m) => ({ bone: m.bone, material: m.material, positions: F(m.p), normals: F(m.n), uvs: F(m.u), colors: F(m.c), indices: new Uint32Array(m.i) }));
      const leaves = {}; for (const [k, g] of Object.entries(this.leaves)) leaves[k] = { positions: F(g.p), normals: F(g.n), uvs: F(g.u), colors: F(g.c), indices: new Uint32Array(g.i) };
      // How high it reaches, and how far the head and what is on it reach to the side.
      let top = 0, wide = 0; for (const m of meshes) { const o = this.at[m.bone], side = !/^(arm|leg|wing|tail|cape|body)/.test(m.bone); for (let i = 0; i < m.positions.length; i += 3) { top = max(top, m.positions[i + 1] + o[1]); if (side) wide = max(wide, abs(m.positions[i] + o[0])); } }
      return { bones: this.bones, top, wide, meshes, leaves, tufts: [...this.tufts.values()].map((t) => ({ bone: t.bone, material: t.material, shape: t.shape, count: t.c.length / 3, matrices: F(t.m), colors: F(t.c) })), ...extra };
    }
  }

  // ---------- shared parts ----------
  const COLORS = { slate: '#3F7CAC', sky: '#8FC1E3', lagoon: '#2F9A93', reed: '#74A552', rose: '#D66F94', clay: '#CC7650', cream: '#EFE4D2', night: '#3A4656' }, SKINS = { s1: '#F6D7C0', s2: '#E6B48F', s3: '#C68B62', s4: '#96613F', s5: '#5F3B28' };
  const paint = (name, first) => (Object.hasOwn(COLORS, name) && COLORS[name]) || (/^#[0-9a-f]{6}$/i.test(name) ? name : first);
  const PALE = rgb('#FFFAF1'), GREY = rgb('#D9CFC4');
  /** The colours a coat of feathers or fur is made of. */
  const tonesOf = (hex) => { const main = rgb(hex); return { main, dark: blend(tint(main, .30), rgb('#141A24'), .35), pale: blend(main, WHITE, .24), light: PALE, shade: GREY }; };

  /** Lays feathers or fur in rows over a skin. `tone(p, a, h)` names or gives a colour, or null for none. */
  function cover(M, r, points, { bone = 'body', size, tone, tones, way, skip = () => false, material, wide = .66, from = 0, to = 1, thick = 1, lift = null, jitter = .2, shift = V(), shape = null }) {
    const steps = []; let len = 0, last = onSkin(points, from, Math.PI / 2); for (let i = 1; i <= 420; i++) { const t = mix(from, to, i / 420), p = onSkin(points, t, Math.PI / 2); len += apart(p, last); last = p; steps.push([len, t]); }
    let at = 0, row = 0; const big = M.light ? 1.45 : 1;
    for (const [d, t] of steps) { if (d < at) continue; const f = flow(points, t), L0 = size(f[0]) * big, gap = L0 * mix(.33, .27, clamp((.118 - L0) / .06)) / thick; at = d + gap; row++; const n = max(3, round(TAU * (max(f[2], .01) + f[3]) / 2 / (L0 * .40 * (wide / .66)) * thick));
      for (let i = 0; i < n; i++) { const a = (i + (row % 2) * .5 + (r() - .5) * .4) / n * TAU, p = onSkin(points, clamp(t + (r() - .5) * .004), a); if (skip(p, a)) continue; const c = tone(p, a); if (!c) continue;
        const u = add(onSkin(points, t + .004, a), onSkin(points, t - .004, a), -1), w = add(onSkin(points, t, a + .02), onSkin(points, t, a - .02), -1), out = unit(cross(w, u)); if (!(hypot(...out) > .5)) continue;
        const named = typeof c === 'string', soft = named ? c === 'light' : false, mat = material ? material(p, a, c) : soft ? 'down' : 'coat', L = L0 * mix(.88, 1.16, r()); let dir = way(p, a, out); dir = [dir[0] + (r() - .5) * jitter, dir[1], dir[2]];
        M.tuft(bone, mat, shape || mat, add(add(p, shift), out, -.004), out, dir, L * (soft ? 1.15 : 1), L * wide, tint(named ? tones[c] : c, soft ? mix(.92, 1.06, r()) : mix(.86, 1.07, r())), lift ? lift(p, r) : mix(.12, .28, r())); } }
  }
  /** The spot on the front of a skin at exactly this height and this far to the side. */
  function onFront(points, x, y) { let h = y, p; for (let i = 0; i < 4; i++) { const t = tAt(points, h); p = onSkin(points, t, Math.asin(clamp(x / (flow(points, t)[2] || 1), -.97, .97))); h += y - p[1]; } return p; }
  const leavesFor = (M) => { M.leafShape('coat', .10, .09); M.leafShape('down', .10, .10); M.leafShape('fur', .03, .12, 5, .74); M.leafShape('plume', .07, .24, 12); M.leafShape('quill', .09, .05, 8); };

  /** Eyes: a wet surface over an iris, a rim of skin, a highlight, and a lid that blinks. */
  function eyes(M, { at, turn, size, lid, iris = '#A8622C', rim = '#2A2526', sink = .40, up = 0, ringed = true }) {
    [-1, 1].forEach((s, i) => { const a = s * turn, L = i ? 'R' : 'L', c = add(at[i], V(sin(a), 0, cos(a)), -size * sink), q = qmul(qy(a * .86), qx(up)), put = (bone, mat, g, o) => M.put(bone, mat, g, { ...o, at: add(c, qrot(q, o.at || V())), turn: o.turn ? qmul(q, o.turn) : q });
      M.bone('eye' + L, 'head', c); M.bone('lid' + L, 'head', c); put('eye' + L, 'eye', ball(M.light ? 24 : 40, M.light ? 16 : 28), { size, turn: qx(Math.PI / 2), color: tint(rgb(iris), 2.2) });
      if (ringed) put('head', 'soft', ringOf(size * .93, size * .13, 40, 12), { at: V(0, 0, size * .40), color: rgb(rim) });
      M.bone('shine' + L, 'head', c); put('shine' + L, 'glow', ball(14, 10), { at: V(-s * size * .20 + size * .16, size * .30, size * .955), size: [size * .19, size * .19, size * .19 * .22] });
      // The lid is made facing up; the actor turns it down over the eye.
      M.put('lid' + L, 'soft', ball(32, 12, .5), { at: c, size: size * 1.075, color: tint(lid, .55) }); M.lidTurn ||= []; M.lidTurn[i] = q; });
  }

  /** Two knitted loops around the neck, with hanging ends and a fringe. */
  function scarf(M, r, points, neck, color, { fat = .072, long = .34, ends = [[.42, 1, .06, .062], [.05, .66, -.16, .078]], puff = .62 } = {}) {
    const c = flow(points, tAt(points, neck)), wool = tint(color, 1.25), A = M.light ? 56 : 128, D = M.light ? 12 : 24;
    const loop = (y, R0, lean, ph) => M.put('body', 'wool', sheet(A, D, (v, u) => { const a = v * TAU, b = u * TAU, R = R0 * (1 + .10 * sin(b * 3 + a * 2 + ph) + .05 * sin(a * 5 + ph * 2)), o = cos(b) * R; return [sin(a) * (c[2] + R0 * puff + o), y + sin(b) * R * .92 - cos(a) * lean + .008 * sin(a * 3 + ph), c[1] + cos(a) * (c[3] + R0 * puff + o)]; }, { closed: true, flip: true, tiles: [round(TAU * R0 / .024), round(TAU * (c[2] + R0 * puff) / .027)] }), { color: wool });
    loop(neck - .035, fat, .035, 0); loop(neck + .045, fat * .88, .012, 2);
    for (const [x0, k, tilt, out] of ends) { const L = long * k, w = fat * .98, th = .017, base = V(onSkin(points, tAt(points, neck - .02), x0)[0], neck - .03, 0), z = (t) => onSkin(points, tAt(points, neck - .03 - t * L), x0)[2] + out * mix(.75, 1.1, t) + .03 * t + .02 * (1 - t) + .008 * sin(t * 9), Z = []; for (let j = 0; j <= 40; j++) Z.push(z(j / 40));
      M.put('body', 'wool', sheet(40, 14, (t, u) => { const a = u * TAU, q = cos(a), h = sin(a), W = w * mix(.72, 1, smooth(0, .5, t)); return [sign(q) * pow(abs(q), .55) * W, -t * L, Z[round(t * 40)] + sign(h) * pow(abs(h), .6) * th - q * q * .012 + .006 * sin(q * 4 + t * 5)]; }, { closed: true, tiles: [10, L / .024] }), { at: base, turn: qz(tilt), color: wool });
      for (let i = 0; i < 9; i++) { const q = i / 8 * 2 - 1, l = mix(.045, .06, r()); M.put('body', 'wool', tube([[0, .008, 0, .0075], [0, -l * .5, .004, .0085], [0, -l, .002 + r() * .008, .003]], { along: 8, around: 8, tiles: [1, 3] }), { at: add(base, qrot(qz(tilt), V(q * w * .9, -L, z(1) + .008))), turn: qz(tilt + (r() - .5) * .16), color: wool }); } }
  }

  /** A wing at each side: small feathers over longer ones, dark flight feathers at the bottom, and an underside for when it is raised. */
  function wings(M, r, { y, x, z: fz, size: z }, tones, hang = V(0, 0, 0)) {
    for (const s of [-1, 1]) { const bone = M.bone(s < 0 ? 'armL' : 'armR', 'root', V(s * x, y, fz)), o = M.at[bone], T = (p, out, down, L, w, c, k, lift) => M.tuft(bone, 'coat', 'quill', add(o, p), out, down, L, w, tint(tones[c], k), lift);
      const wide = (u) => z * .175 * pow(sin(Math.PI * clamp(u * .72 + .16)), .8), spot = (u, q) => V(s * z * (.105 * sin(Math.PI * clamp(u * .8 + .12)) * (1 - q * q * .75) + .012), z * (.04 - u * .56), q * wide(u) - u * .07 * z);
      [[.60, 6, .30, .092, 'dark'], [.50, 7, .30, .092, 'dark'], [.40, 8, .27, .086, 'dark'], [.32, 8, .23, .082, 'main'], [.24, 9, .185, .076, 'main'], [.175, 9, .15, .068, 'pale'], [.115, 9, .125, .06, 'main'], [.06, 8, .105, .056, 'main'], [.01, 7, .09, .052, 'main'], [-.035, 5, .08, .05, 'main']].forEach(([u, n, L, w, c], j) => { for (let i = 0; i < n; i++) { const q = ((i + .5) / n * 2 - 1) * .98, back = clamp(-q); T(spot(u, q), V(s, .18 - u * .35, q * .8), V(0, -1, -q * .10 - .10 - back * .10), L * z * mix(.93, 1.05, r()) * (j < 3 ? 1 + back * .18 : 1), w * z * 1.15, c, mix(.86, 1.08, r()), .05 + j * .012); } });
      M.put(bone, 'under', ball(20, 14), { at: add(o, V(s * .012, -.215 * z, -.03)), size: [.040 * z, .24 * z, .115 * z], color: tones.dark });
      for (let i = 0; i < 26; i++) { const a = r() * TAU, q = sqrt(r()); T(V(s * .035, .055 - q * .05, sin(a) * q * .10), V(s * (.75 + .25 * r()), .9 - q * .7, sin(a) * q), V(s * .25, -1, -.25), .095 * z, .058 * z, 'main', mix(.88, 1.06, r()), .12); }
      for (const [u, n, L, w, c] of [[.46, 7, .34, .10, 'dark'], [.32, 7, .26, .09, 'pale'], [.20, 7, .20, .08, 'pale'], [.10, 6, .16, .07, 'pale'], [0, 5, .14, .07, 'pale']]) for (let i = 0; i < n; i++) { const q = (i + .5) / n * 2 - 1; T(V(-s * .022, z * (.04 - u * .56), q * wide(u) - u * .07 * z), V(-s, 0, q * .3), V(0, -1, -.1), L * z, w * z, c, mix(.84, 1.04, r()), .05); } }
  }

  /** Bird legs: scaly skin over a knee, three toes in front, one behind, each with a claw. */
  function birdLegs(M, { x: lx, top: h, r: R, z: hz }, color = '#D9793A') {
    const c = rgb(color), k = M.light ? .5 : 1, A = (n) => max(6, round(n * k));
    for (const s of [-1, 1]) { const x = s * lx, bone = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, h, hz)), at = V(x, 0, 0);
      M.put(bone, 'legs', skin([[.012, hz + .02, .004, .004], [.028, hz + .02, R * 1.3, R * 1.3], [.055, hz + .015, R * 1.12, R * 1.15], [h * .22, hz + .004, R * .9, R * .92], [h * .41, hz - .012, R, R * 1.02], [h * .50, hz - .018, R * 1.36, R * 1.42], [h * .60, hz - .012, R * .96, R * .98], [h * .82, hz - .004, R * 1.1, R * 1.1], [h + .04, hz, R * 1.5, R * 1.5]], { along: A(70), around: A(22), tiles: [3, 7] }), { at, color: c });
      for (const [turn, L] of [[-.52, .165], [0, .20], [.52, .165], [Math.PI, .095]]) { const q = 1.06 * R, line = []; for (let i = 0; i <= 12; i++) { const t = i / 12; line.push([mix(.030, .016, t) + .007 * sin(t * Math.PI), t * L, q * mix(1, .62, t) * (1 + .15 * cos(t * TAU * 3)), q * mix(.9, .52, t) * (1 + .12 * cos(t * TAU * 3))]); } line.push([.014, L * 1.03, .003, .003]); const o = { at: V(x, 0, hz + .02), turn: qy(turn + s * .10) }; M.put(bone, 'legs', skin(line, { along: A(44), around: A(16), tiles: [2, 4] }), { ...o, color: c }); M.put(bone, 'horn', skin([[.018, L * .93, .010, .010], [.020, L * 1.03, .0085, .0085], [.013, L * 1.13, .0045, .0045], [.005, L * 1.2, .0006, .0006]], { along: 10, around: 10 }), { ...o, color: rgb('#3A2A26') }); } }
  }

  /** A beak of two halves that turn at a hinge, with a mouth and a tongue inside. */
  function beak(M, { y, z, len, r: R, drop = .10, base = '#EE8A3C', tip = '#7A3B22', pit = '#B4531F' }) {
    const hinge = V(0, y, z + .02), B = rgb(base), Q = rgb(tip), P = rgb(pit), k = M.light ? .5 : 1; M.bone('jawTop', 'head', hinge); M.bone('jaw', 'head', hinge);
    for (const up of [true, false]) { const pts = []; for (let i = 0; i <= 10; i++) { const t = i / 10, q = R * pow(1 - t * .985, .82) * (up ? 1 : .74); pts.push([y + (up ? .016 : -.022) * (1 - t * .7) - len * (up ? drop : drop * .75) * t * t + (up ? .012 * sin(t * Math.PI) : 0), z + t * len * (up ? 1 : .93), q * (up ? 1 : .9), q * (up ? .82 : .62)]); }
      M.put(up ? 'jawTop' : 'jaw', 'horn', skin(pts, { along: round(40 * k), around: round(28 * k) }), { color: (p) => { const t = (p[2] - z) / len; return blend(blend(P, B, smooth(.02, .3, t)), Q, smooth(.62, 1, t) * .85); } }); }
    const inside = (bone, c, w, h, l, dy, dz) => M.put(bone, 'mouth', ball(20, 12), { at: add(hinge, V(0, dy * R, dz * len)), size: [w * R, h * R, l * len], color: rgb(c) }); inside('jaw', '#7E2A2C', .52, .11, .32, -.06, .27); inside('jawTop', '#7E2A2C', .46, .06, .30, 0, .25); M.bone('tongue', 'jaw', hinge); inside('tongue', '#E5808A', .32, .12, .26, .02, .28);
    for (const s of [-1, 1]) M.put('jawTop', 'soft', ball(12, 8), { at: V(s * R * .73, y + .016 + R * .33, z + len * .30), turn: qy(-s * .18), size: [.005 * R / .07, .005 * R / .07, .021 * R / .07], color: rgb('#4A2413') });
  }

  // ---------- the birds ----------
  const ROUND = [[.44, -.08, .01, .01], [.455, -.08, .12, .12], [.50, -.08, .215, .21], [.58, -.07, .30, .29], [.70, -.05, .35, .335], [.83, -.03, .335, .315], [.95, -.01, .275, .255], [1.04, .005, .205, .195], [1.11, .015, .175, .17], [1.18, .02, .20, .195], [1.27, .025, .27, .26], [1.38, .025, .318, .305], [1.49, .02, .328, .312], [1.59, .01, .30, .285], [1.68, 0, .235, .222], [1.745, -.005, .14, .135], [1.775, -.005, .01, .01]];
  const BUILD = {};
  function bird(M, L, r, owl) {
    const S = ROUND, neck = 1.09, high = 1.42, tones = tonesOf(paint(L.color, COLORS.slate)), eye = owl ? { y: 1.445, turn: .46, size: .098 } : { y: 1.44, turn: .62, size: .080 }, bk = owl ? { y: 1.365, len: .15, r: .055 } : { y: 1.355, len: .36, r: .085 };
    M.spine(S, neck, high); leavesFor(M); const headR = flow(S, tAt(S, eye.y))[2], eyeAt = [-1, 1].map((s) => onSkin(S, tAt(S, eye.y), s * eye.turn)), beakAt = onSkin(S, tAt(S, bk.y), 0), isHead = (y) => smooth(neck, high - .08, y);
    const tone = (p, a) => { const f = cos(a), h = isHead(p[1]), j = r() - .5;
      if (owl) { if (h > .5) { const near = min(apart(p, eyeAt[0]), apart(p, eyeAt[1])); return near < .185 + j * .02 ? 'light' : near < .215 ? 'dark' : f > .2 && p[1] < 1.36 ? 'pale' : 'main'; } return f > .30 + j * .12 ? (r() < .24 ? 'main' : 'light') : r() < .12 ? 'pale' : 'main'; }
      if (h > .5) { const line = eye.y + eye.size * mix(.62, 1.5, clamp(f)) + (f < 0 ? f * headR * .75 : 0) + j * .02; return p[1] > line + .085 || (f < -.55 && p[1] > line - .04) ? 'main' : p[1] > line ? 'dark' : 'light'; }
      return p[1] > neck ? (f > -.55 + j * .2 ? 'light' : 'main') : f > .28 + j * .16 ? 'light' : 'main'; };
    M.put('body', 'under', skin(S, { along: 90, around: 48 }), { color: (p) => tint(tones[tone(p, Math.atan2(p[0], p[2] - flow(S, tAt(S, p[1]))[1]))], .62) });
    cover(M, r, S, { tones, tone, size: (y) => mix(.118, .054, isHead(y)), wide: .66, jitter: .22, skip: (p) => isHead(p[1]) > .3 && (eyeAt.some((e) => apart(e, p) < eye.size * (M.light ? 1.16 : 1.02)) || apart(beakAt, p) < bk.r * .60),
      way: (p, a) => { const h = isHead(p[1]); let d = V(0, mix(-1, -.42, h), mix(-.18, -1, h)); if (h > .5) { if (owl) { const e = p[0] < 0 ? eyeAt[0] : eyeAt[1], n = apart(p, e); if (n < .2) return add(unit(add(p, e, -1)), V(0, -.1, 0)); } const o = add(p, beakAt, -1), n = clamp(1 - hypot(...o) / (headR * 1.5)); d = add(tint(d, 1 - n), unit(o), n); } return add(d, V(sin(a) * .25 * h, 0, 0)); },
      lift: (p, q) => mix(mix(.15, .30, q()), mix(.05, .16, q()), isHead(p[1])) });
    for (let i = 0; i < 34; i++) { const a = (r() - .5) * 1.5, p = onSkin(S, tAt(S, neck - .05 - r() * .15), a); M.tuft('body', 'down', 'down', p, V(sin(a), .1, cos(a)), V((r() - .5) * .25, -1, 0), mix(.17, .27, r()), .058, tint(tones[r() < .2 ? 'shade' : 'light'], mix(.94, 1.06, r())), .13); }
    const leg = { x: .125, top: .53, r: .03, z: -.05 }; birdLegs(M, leg);
    for (const s of [-1, 1]) for (let i = 0; i < 95; i++) { const a = r() * TAU, q = sqrt(r()), y = leg.top + .05 - q * .15, R = mix(.088, .040, q) * 1.12; M.tuft('body', 'down', 'down', V(s * leg.x + sin(a) * R, y, leg.z + cos(a) * R), V(sin(a), -.1, cos(a)), V(0, -1, 0), .092, .056, tint(tones.light, mix(.82, 1, r())), .16); }
    { const [y, z, , rz] = flow(S, tAt(S, S[3][0])); M.bone('tail', 'root', V(0, y + .03, z - rz * .7)); for (let l = 0; l < 2; l++) for (let i = 0; i < 9; i++) { const f = i / 8 * 2 - 1; M.tuft('tail', 'coat', 'plume', V(f * .075, y + .03 + l * .035, z - rz * .82), V(f * .35, .75, -.55), V(f * .42, -.62, -1), mix(.34, .27, abs(f)) * (l ? .72 : 1), .085, tint(tones[l ? 'main' : 'dark'], mix(.86, 1.05, r())), .06 + l * .03); } }
    if (owl) for (const s of [-1, 1]) for (let i = 0; i < 9; i++) M.tuft('head', 'coat', 'plume', V(s * (.15 + r() * .05), 1.655 + r() * .02, .06 + (r() - .5) * .07), V(s * .3, .2, 1), V(s * .55, 1, -.1 + (r() - .5) * .3), mix(.12, .19, r()), .045, tint(tones[i % 3 ? 'main' : 'dark'], mix(.86, 1.05, r())), .1);
    else for (let i = 0; i < 7; i++) { const f = i / 6 * 2 - 1; M.tuft('head', 'coat', 'plume', V(f * .055, 1.70 - abs(f) * .02, -.10), V(f * .25, 1, -.12), V(f * .22, .62 - abs(f) * .12, -1), .36 * mix(1, .55, abs(f)), .042, tint(tones.dark, mix(.8, 1.1, r())), .20 - abs(f) * .1); }
    wings(M, r, { y: .985, x: .275, z: -.02, size: 1 }, tones); beak(M, { y: bk.y, z: beakAt[2] - .045, len: bk.len, r: bk.r, drop: owl ? .45 : .10, ...(owl ? { base: '#D9A05A', tip: '#5A4430', pit: '#8A6438' } : {}) });
    eyes(M, { at: eyeAt, turn: eye.turn, size: eye.size, lid: tones.main, iris: owl ? '#E08A2A' : '#A8622C' });
    return { wear: { neck, fat: .072, long: .34 }, face: { eye: eyeAt, turn: eye.turn, size: eye.size, front: onSkin(S, tAt(S, eye.y), 0)[2], width: headR, nose: bk.y, chin: 1.20, points: S }, hat: { y: 1.62, r: .285, z: .005, top: 1.775 }, chest: { y: .80 }, back: { y: .98 }, leg, hand: [.03, -.52, 0], tones };
  }
  BUILD.heron = (M, L, r) => bird(M, L, r, false); BUILD.owl = (M, L, r) => bird(M, L, r, true);

  // ---------- fur, for parts that are not the head ----------
  /** Tufts all over an egg shape, and the skin under them. */
  function fuzz(M, r, bone, at, size, { tuft = .07, wide = .7, color, way = () => V(0, -1, 0), turn = null, thick = 1, skip = null, lift = .22, material = 'fur', shape = material, under = .72, base = 'under' } = {}) {
    const paint = typeof color === 'function' ? color : () => color, big = M.light ? 1.45 : 1, L = tuft * big, area = 4 * Math.PI * pow((pow(size[0] * size[1], 1.6) + pow(size[0] * size[2], 1.6) + pow(size[1] * size[2], 1.6)) / 3, 1 / 1.6), n = max(14, round(area / (L * L * wide * .115) * thick));
    M.put(bone, base, ball(M.light ? 16 : 28, M.light ? 10 : 18), { at, size: material === 'fur' ? tint(size, .95) : size, turn, color: (p) => tint(paint(p), under) });
    for (let i = 0; i < n; i++) { const y = 1 - (i + .5) / n * 2, a = i * 2.39996 + r() * .5, q = sqrt(1 - y * y), d = [cos(a) * q, y, sin(a) * q]; let p = [d[0] * size[0], d[1] * size[1], d[2] * size[2]], o = unit([d[0] / size[0], d[1] / size[1], d[2] / size[2]]); if (turn) { p = qrot(turn, p); o = qrot(turn, o); } const w = add(at, p); if (skip && skip(w, o)) continue; const v = way(w, o); M.tuft(bone, material, shape, add(w, o, -.004), o, [v[0] + (r() - .5) * .25, v[1] + (r() - .5) * .15, v[2] + (r() - .5) * .25], L * mix(.85, 1.18, r()), L * wide, tint(paint(w), mix(.86, 1.06, r())), lift * mix(.7, 1.3, r())); }
  }
  /** Tufts along a line of points [x, y, z, radius], lying toward its end. */
  function fuzzTube(M, r, bone, points, { tuft = .07, wide = .7, color, lift = .22, thick = 1, material = 'fur', shape = material, base = 'under', under = .72, along = 24 } = {}) {
    const paint = typeof color === 'function' ? color : () => color, L = tuft * (M.light ? 1.45 : 1); M.put(bone, base, tube(points, { along: M.light ? 12 : along, around: M.light ? 9 : 14 }), { color: (p, k) => tint(paint(p, floor(k / ((M.light ? 9 : 14) + 1)) / (M.light ? 12 : along)), under) });
    let len = 0, last = flow(points, 0); const S = [[0, 0]]; for (let i = 1; i <= 80; i++) { const p = flow(points, i / 80); len += apart(p, last); last = p; S.push([len, i / 80]); } const rows = max(2, round(len / (L * .30) * thick)); let side = null;
    for (let j = 0; j <= rows; j++) { const at = j / rows * len, t = (S.find((s) => s[0] >= at - 1e-9) || S[80])[1], c = flow(points, t), d = unit(add(flow(points, min(1, t + .02)).slice(0, 3), flow(points, max(0, t - .02)).slice(0, 3), -1)); side = side ? unit(add(side, d, -dot(side, d))) : unit(cross(abs(d[1]) > .9 ? V(0, 0, 1) : V(0, 1, 0), d)); const up = cross(d, side), n = max(4, round(TAU * c[3] / (L * wide * .52) * thick));
      for (let i = 0; i < n; i++) { const a = (i + (j % 2) * .5 + (r() - .5) * .5) / n * TAU, o = add(tint(side, cos(a)), up, sin(a)), p = add(c.slice(0, 3), o, max(0, c[3]) - .004); M.tuft(bone, material, shape, p, o, [d[0] + (r() - .5) * .3, d[1] + (r() - .5) * .3, d[2] + (r() - .5) * .3], L * mix(.85, 1.18, r()), L * wide, tint(paint(p, t), mix(.86, 1.06, r())), lift * mix(.7, 1.3, r())); } }
  }

  // ---------- two-legged bodies in a jumper ----------
  /** Everyone but the birds and the robot has this body. `w`, `h` and `d` shape the head. */
  const figure = (w = 1, d = 1, chin = 1, fat = 1) => [[.335, 0, .01, .01], [.35, 0, .11 * fat, .09 * fat], [.41, 0, .195 * fat, .165 * fat], [.51, .005, .232 * fat, .20 * fat], [.63, .005, .230 * fat, .198 * fat], [.75, 0, .200 * fat, .172 * fat], [.85, -.005, .160, .145], [.925, -.005, .138, .132], [.99, .005, .19 * w * chin, .18 * d], [1.08, .015, .275 * w * chin, .255 * d], [1.20, .018, .33 * w * mix(1, chin, .5), .30 * d], [1.32, .012, .335 * w, .305 * d], [1.43, .002, .30 * w, .275 * d], [1.52, -.005, .225 * w, .208 * d], [1.578, -.005, .12 * w, .112 * d], [1.60, -.005, .01, .01]];
  const NECK = .925, HIGH = 1.20;
  /** The jumper: a knitted body with a ribbed hem, a rolled collar, sleeves and cuffs. */
  function jumper(M, S, color) {
    const wool = tint(color, 1.25), k = M.light ? .5 : 1, A = round(64 * k), B = round(44 * k), t0 = tAt(S, .40), t1 = tAt(S, NECK);
    M.put('body', 'wool', skin(S, { from: t0, to: t1, along: round(40 * k), around: A, tiles: [46, 21], grow: .020 }), { color: wool });
    const band = (y, fat, grow, ribs) => { const c = flow(S, tAt(S, y)); M.put('body', 'wool', sheet(A, round(14 * k), (v, u) => { const a = v * TAU, b = u * TAU, R = fat * (1 + .07 * cos(a * ribs)), o = cos(b) * R; return [sin(a) * (c[2] + grow + o), y + sin(b) * R * 1.25, c[1] + cos(a) * (c[3] + grow + o)]; }, { closed: true, flip: true, tiles: [44, 3] }), { color: tint(wool, .92) }); }; band(.405, .026, .012, 24); band(NECK + .005, .040, .010, 16);
    for (const s of [-1, 1]) { const bone = M.bone(s < 0 ? 'armL' : 'armR', 'root', V(s * .168, .815, -.005)), o = M.at[bone]; M.put(bone, 'wool', tube([[s * -.02, .02, 0, .062], [s * .012, -.03, 0, .074], [s * .022, -.13, .004, .066], [s * .024, -.235, .012, .060]], { along: B, around: round(20 * k), tiles: [14, 11] }), { at: o, color: wool }); M.put(bone, 'wool', ringOf(.052, .020, round(28 * k), round(12 * k)), { at: add(o, V(s * .024, -.238, .012)), turn: qx(Math.PI / 2), color: tint(wool, .92) }); }
  }
  const HAND = (s) => [s * .024, -.300, .020];
  const armAt = (M, s) => M.at[s < 0 ? 'armL' : 'armR'];
  /** An open mouth that is a thin line when it is shut: the actor stretches it. */
  function mouthLine(M, S, y, w, h, color = '#6E2326') {
    const c = onFront(S, 0, y), up = onFront(S, 0, y + h), down = onFront(S, 0, y - h), tilt = Math.atan2(up[2] - down[2], up[1] - down[1]), at = V(0, y, c[2]), back = qx(-tilt); M.bone('mouth', 'head', at); M.mouthTilt = tilt;
    const g = sheet(M.light ? 5 : 8, M.light ? 14 : 26, (v, u) => { const a = u * TAU, x = sin(a) * v * w, Y = cos(a) * v * h + .28 * x * x / w, p = onFront(S, x, y + Y); return qrot(back, [x, Y, p[2] - at[2] + .007]); }, { closed: true }); M.put('mouth', 'wet', g, { at, color: (p) => blend(rgb(color), rgb('#DE7680'), smooth(-.15, -.55, (p[1] - at[1]) / h) * .9) });
  }

  /** An ear: a cupped leaf. `shape(t)` is half its width, from the root (0) to the tip (1). */
  function ear(M, r, at, turn, [w, h, deep], shape, { back, inside, tuft = .06, tip = null, fur = true, cup = .55, flop = 0, bone = 'ears', skinned = 'under' }) {
    const k = M.light ? .5 : 1, line = (t) => V(0, h * (t - flop * t * t * .9), -flop * h * .0 + flop * h * .55 * sin(t * Math.PI * .5) * 0), spot = (t, a) => { const W = max(.001, shape(t)) * w, x = cos(a) * W, z = sin(a), c = line(t); return [x, c[1], c[2] + (z > 0 ? -cup * (1 - (x / W) ** 2) * W * .35 + z * deep * .15 : z * deep) - (z > 0 ? 0 : 0)]; };
    M.put(bone, skinned, sheet(round(22 * k), round(28 * k), (v, u) => spot(v, u * TAU), { closed: true, flip: true }), { at, turn, color: (p, i) => { const n = round(28 * k) + 1, u = (i % n) / (n - 1), v = floor(i / n) / round(22 * k); return u < .5 && u > .0 ? inside : tint(tip && v > tip[1] ? tip[0] : back, .7); } }); if (!fur) return;
    const n = round(h * w * 9000 * (M.light ? .42 : 1) * pow(.06 / tuft, 2)); for (let i = 0; i < n; i++) { const t = pow(r(), .85) * .97, a = Math.PI + r() * Math.PI, rim = r() < .3, b = rim ? (r() < .5 ? .05 : Math.PI - .05) - .12 + r() * .1 : a, p = spot(t, b), o = rim ? V(cos(b), 0, .35) : V(cos(b) * .5, .1, sin(b)), c = tip && t > tip[1] + (r() - .5) * .08 ? tip[0] : back; M.tuft(bone, 'fur', 'fur', add(at, qrot(turn, p)), qrot(turn, o), qrot(turn, V(cos(b) * (rim ? .5 : .2), 1, 0)), tuft * (M.light ? 1.4 : 1) * mix(.8, 1.2, r()), tuft * .75, tint(c, mix(.86, 1.06, r())), .15); }
    if (fur) for (let i = 0; i < round(12 * k); i++) { const t = .08 + r() * .3, x = (r() - .5) * 1.4 * shape(t) * w; M.tuft(bone, 'fur', 'fur', add(at, qrot(turn, V(x, t * h, .004))), qrot(turn, V(0, 0, 1)), qrot(turn, V(x * 2, 1, .2)), tuft * 1.3, tuft * .6, tint(PALE, mix(.86, 1, r())), .2); }
  }

  const HAIRS = { s1: '#6B4526', s2: '#4B2E1E', s3: '#2E1E17', s4: '#221713', s5: '#17110F' };
  const pointed = (t) => pow(1 - t, .75) * (1 - .18 * (1 - t)), rounded = (t) => sqrt(max(0, 1 - pow(max(0, t * 1.55 - .55), 2))) * (.75 + .25 * smooth(0, .4, t)), petal = (t) => pow(sin(Math.PI * (.12 + .88 * t) ** .9), .7);
  /** What makes each animal itself. */
  const KINDS = {
    cat: { head: [1.02, .97, 1.04], eye: [1.235, .50, .078, '#8FA83A'], muzzle: [.072, .050, .062, 1.115, .048], nose: ['#D98A8C', .021, .015], whiskers: true, foot: 'light', hand: 'light', ear: (M, r, c) => { for (const s of [-1, 1]) ear(M, r, V(s * .185, 1.455, -.01), yxz(-.08, s * .30, -s * .30), [.115, .215, .035], pointed, { back: c.main, inside: rgb('#E3A5A0') }); }, tail: (M, r, c) => fuzzTube(M, r, 'tail', [[0, 0, 0, .040], [0, -.04, -.13, .040], [0, .06, -.25, .040], [0, .25, -.27, .038], [0, .40, -.20, .034], [0, .45, -.15, .012]].map((p) => [p[0], p[1] + .45, p[2] - .15, p[3]]), { tuft: .062, color: (p, t) => t > .84 ? c.light : sin(t * 26) > .55 ? c.dark : c.main }),
      tone: (p, a, c, j) => { const f = cos(a); if (f > .55 && p[1] < 1.16 + j * .03) return c.light; const x = abs(p[0]); if (p[1] > 1.36 && f > .1 && (x < .022 || abs(x - .085) < .018 + j * .01)) return c.dark; if (f < .45 && f > -.6 && p[1] < 1.33 && sin(p[1] * 62) > .45 + j * .3) return c.dark; return c.main; } },
    dog: { head: [.98, .98, 1.0], eye: [1.25, .46, .070, '#7A4A22'], muzzle: [.088, .062, .115, 1.115, .055], nose: ['#1E1A1B', .036, .026], foot: 'main', hand: 'light', wag: true, ear: (M, r, c) => { for (const s of [-1, 1]) ear(M, r, V(s * .262, 1.475, -.02), qmul(qz(s * .20), qmul(qy(s * 1.35), qx(Math.PI))), [.115, .34, .028], petal, { back: blend(c.main, c.dark, .45), inside: tint(c.main, .8), cup: .2 }); }, tail: (M, r, c) => fuzzTube(M, r, 'tail', [[0, .45, -.15, .045], [0, .50, -.24, .045], [0, .62, -.31, .038], [0, .72, -.31, .014]], { tuft: .075, color: (p, t) => t > .7 ? c.light : c.main }),
      tone: (p, a, c, j) => { const f = cos(a); if (f > .45 && (p[1] < 1.17 + j * .03 || abs(p[0]) < .045 + max(0, p[1] - 1.3) * .12 + j * .02)) return c.light; if (hypot(p[0] - .15, p[1] - 1.265) < .115 + j * .02 && f > .1) return blend(c.main, c.dark, .55); return c.main; } },
    fox: { head: [1.02, .96, 1.10], eye: [1.225, .48, .066, '#B8722A'], muzzle: [.062, .048, .185, 1.110, .036], nose: ['#1E1A1B', .026, .020], foot: 'black', hand: 'black', ear: (M, r, c) => { for (const s of [-1, 1]) ear(M, r, V(s * .190, 1.440, -.01), yxz(-.06, s * .35, -s * .26), [.125, .285, .035], pointed, { back: c.main, inside: rgb('#F3E4D4'), tip: [c.black, .55] }); }, tail: (M, r, c) => fuzzTube(M, r, 'tail', [[0, .45, -.14, .035], [0, .38, -.27, .075], [0, .42, -.42, .115], [0, .60, -.50, .120], [0, .78, -.47, .075], [0, .87, -.41, .012]], { tuft: .125, wide: .7, lift: .30, color: (p, t) => t > .72 ? c.light : c.main }),
      tone: (p, a, c, j) => { const f = cos(a), x = abs(p[0]); if (f > -.05 && p[1] < 1.15 + x * .30 + j * .03) return c.light; return c.main; } },
    bear: { head: [1.06, 1.0, 1.06], fat: 1.10, eye: [1.255, .42, .058, '#7A4A28'], muzzle: [.108, .078, .095, 1.125, .030], nose: ['#1E1A1B', .040, .028], foot: 'main', hand: 'main', blunt: true, ear: (M, r, c) => { for (const s of [-1, 1]) ear(M, r, V(s * .235, 1.440, -.02), yxz(0, s * .25, -s * .62), [.100, .165, .045], rounded, { back: c.main, inside: blend(c.main, PALE, .45) }); }, tail: (M, r, c) => fuzz(M, r, 'tail', V(0, .47, -.20), [.055, .052, .055], { color: c.main, tuft: .06 }), tone: (p, a, c, j) => c.main, snout: (c) => blend(c.main, PALE, .45) },
    rabbit: { head: [.97, .95, 1.06], eye: [1.235, .56, .074, '#7E4A3A'], muzzle: [.070, .050, .050, 1.105, .044], nose: ['#E08C92', .020, .014], whiskers: true, teeth: true, foot: 'light', hand: 'light', long: true, ear: (M, r, c) => { for (const s of [-1, 1]) ear(M, r, V(s * .105, 1.525, -.03), yxz(-.12, s * .22, -s * .13), [.072, .44, .030], petal, { back: c.main, inside: rgb('#EBAFAB'), tuft: .055 }); }, tail: (M, r, c) => fuzz(M, r, 'tail', V(0, .47, -.225), [.075, .072, .070], { color: c.light, tuft: .085, lift: .5, way: (p, o) => V(o[0], o[1] + .2, -.4) }), tone: (p, a, c, j) => { const f = cos(a); return (f > .5 && p[1] < 1.17 + j * .03) || (f > .3 && min(hypot(p[0] - .16, p[1] - 1.235), hypot(p[0] + .16, p[1] - 1.235)) < .10 + j * .02) ? c.light : c.main; } },
  };

  function mammal(M, L, r) {
    const K = KINDS[L.body], S = figure(...K.head, K.fat || 1), c = { ...tonesOf(paint(L.color, COLORS.slate)), black: rgb('#23201F') }, outfit = rgb(paint(L.outfit, COLORS.clay)), [ey, et, es, iris] = K.eye, [mw, mh, md, my, split] = K.muzzle; M.spine(S, NECK, HIGH); leavesFor(M);
    const tE = tAt(S, ey), eyeAt = [-1, 1].map((s) => onSkin(S, tE, s * et)), face = onSkin(S, tAt(S, my), 0), front = V(0, my, face[2]), tone = (p, a) => K.tone(p, a, c, r() - .5), snout = K.snout ? K.snout(c) : c.light, W = flow(S, tE)[2];
    M.put('body', 'under', skin(S, { from: tAt(S, NECK - .03), along: 60, around: 44 }), { color: (p) => tint(tone(p, Math.atan2(p[0], p[2])), .7) });
    cover(M, r, S, { from: tAt(S, NECK + .01), tones: c, tone, material: () => 'fur', wide: .62, thick: 1.12, size: (y) => mix(.125, .092, smooth(1.0, 1.25, y)), jitter: .45, skip: (p) => eyeAt.some((e) => apart(e, p) < es * (M.light ? 1.12 : .98)) || hypot(p[0] / mw, (p[1] - my) / mh, 0) < .55 && p[2] > 0,
      way: (p) => { const o = add(p, front, -1), n = clamp(1.15 - hypot(...o) / .42) * (p[2] > 0 ? 1 : 0); return add(tint(V(sign(p[0]) * .1, -.75, -.75), 1 - n), unit(o), n); }, lift: (p, q) => mix(.10, .26, q()) });
    // Cheeks that stick out a little.
    if (L.body === 'fox' || L.body === 'cat') for (const s of [-1, 1]) for (let i = 0; i < 26; i++) { const p = onSkin(S, tAt(S, 1.06 + r() * .14), s * (1.05 + r() * .6)); M.tuft('head', 'fur', 'fur', p, V(s, 0, .1), V(s * .9, -.9, -.25), mix(.11, .17, r()), .075, tint(L.body === 'fox' ? c.light : r() < .5 ? c.light : c.main, mix(.88, 1.04, r())), .28); }
    // The muzzle: two soft halves, a jaw under them and a mouth between.
    const out = (p, o) => add(V(0, -.35, -.55), o, .6), dep = md, zc = front[2] - .02 + dep * .35; for (const s of [-1, 1]) fuzz(M, r, 'head', V(s * split * .62, my, zc), [mw * .74, mh, dep], { tuft: .042, color: snout, way: out, lift: .16, thick: 1.5, skip: (p) => p[2] < front[2] - .03 || p[0] * s < -.012 });
    const hinge = V(0, my - mh * .45, front[2] - .05), jawAt = V(0, my - mh * .84, zc - dep * .12); M.bone('jaw', 'head', hinge); M.bone('tongue', 'jaw', hinge); fuzz(M, r, 'jaw', jawAt, [mw * .72, mh * .46, dep * .80], { tuft: .032, color: snout, way: out, lift: .14, thick: 1.4, skip: (p, o) => o[1] > .35 || p[2] < front[2] - .05 });
    M.put('jaw', 'mouth', ball(20, 12), { at: add(jawAt, V(0, mh * .26, dep * .04)), size: [mw * .62, mh * .34, dep * .70], color: rgb('#6E2528') }); M.put('tongue', 'mouth', ball(16, 10), { at: add(jawAt, V(0, mh * .44, dep * .16)), size: [mw * .36, mh * .22, dep * .56], color: rgb('#E5808A') }); M.put('head', 'mouth', ball(20, 12), { at: V(0, my - mh * .42, zc - dep * .06), size: [mw * .70, mh * .40, dep * .72], color: rgb('#5A1E20') });
    { const [nc, nw, nh] = K.nose, tip = zc + dep, y = my + mh * .62, g = ball(28, 20); for (let i = 0; i < g.p.length; i += 3) if (g.p[i + 1] < 0) g.p[i] *= 1 + g.p[i + 1] * .55; normals(g, 28); M.put('head', 'wet', g, { at: V(0, y, tip - nh * 1.1), size: [nw, nh, nh * 1.25], turn: qx(-.25), color: rgb(nc) }); for (const s of [-1, 1]) M.put('head', 'soft', ball(10, 8), { at: V(s * nw * .48, y - nh * .20, tip - nh * .05), size: [nw * .20, nh * .22, nh * .16], color: tint(rgb(nc), .25) });
      M.put('head', 'soft', tube([[0, y - nh * .7, tip - nh * .6, .0045], [0, my - mh * .1, tip - .004, .004], [0, my - mh * .55, tip - dep * .08, .003]], { along: 10, around: 8 }), { color: rgb('#2A2020') }); }
    if (K.teeth) for (const s of [-1, 1]) M.put('head', 'horn', box(.021, .038, .010, .005, 2), { at: V(s * .0112, my - mh * .95, zc + dep * .72), color: rgb('#FFFDF6') });
    if (K.whiskers) for (const s of [-1, 1]) for (let i = 0; i < 3; i++) { const y = my + (i - 1) * .018, x = split * .62 + mw * .55; M.put('head', 'soft', tube([[s * x, y, zc + dep * .55, .0022], [s * (x + .10), y + (1 - i) * .012 + .010, zc + dep * .45, .0018], [s * (x + .19), y + (1 - i) * .035, zc + dep * .15, .0006]], { along: 12, around: 6 }), { color: rgb('#F4EEE6') }); }
    M.bone('ears', 'head', V(0, 1.45, 0)); K.ear(M, r, c); M.bone('tail', 'root', V(0, .46, -.16)); K.tail(M, r, c);
    eyes(M, { at: eyeAt, turn: et, size: es, lid: c.main, iris }); jumper(M, S, outfit);
    const part = { main: c.main, light: c.light, black: c.black };
    for (const s of [-1, 1]) { const a = armAt(M, s), h = add(a, HAND(s)); fuzz(M, r, s < 0 ? 'armL' : 'armR', h, [.056, .062, .060], { tuft: .052, color: part[K.hand], lift: .15 }); M.put(s < 0 ? 'armL' : 'armR', 'under', ball(14, 10), { at: add(h, V(-s * .02, .012, .050)), size: [.022, .025, .016], color: tint(part[K.hand], .55) });
      const x = s * .108, bone = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, .40, 0)); fuzzTube(M, r, bone, [[x, .43, 0, .088], [x, .32, 0, .086], [x, .20, .002, .074], [x, .10, .005, .066], [x, .05, .008, .060]], { tuft: .068, color: (p) => p[1] < (K.foot === 'black' ? .26 : .13) + r() * .03 ? part[K.foot] : c.main, along: 16 }); fuzz(M, r, bone, V(x, .050, K.long ? .070 : .048), [.078, .052, K.long ? .150 : .118], { tuft: .055, color: part[K.foot], way: () => V(0, -.4, 1), lift: .10, skip: (p) => p[1] < .012 });
      for (const q of [-1, 0, 1]) M.put(bone, 'soft', ball(12, 8), { at: V(x + q * .034, .036, (K.long ? .205 : .150) - abs(q) * .012), size: [.0045, .024, .010], color: tint(part[K.foot], .35) }); }
    return person_(S, eyeAt, et, es, W, my, { top: 1.60, hatY: 1.455, hatR: .285, rig: { wag: !!K.wag, drop: .010, gape: 1.0 }, tones: c, muzzle: zc + dep });
  }
  /** What the hats and glasses need to know about a head. */
  const person_ = (S, eyeAt, turn, size, width, nose, { top, hatY, hatR, rig, tones, muzzle }) => ({ wear: { neck: NECK + .02, fat: .052, long: .30, ends: [[.36, 1, .06, .052], [.02, .70, -.14, .064]], puff: .5 }, face: { eye: eyeAt, turn, size, front: eyeAt[0][2], width, nose, chin: .99, points: S, muzzle }, hat: { y: hatY, r: hatR, z: 0, top }, chest: { y: .66 }, back: { y: .84 }, leg: { top: .40 }, hand: HAND(1), tones, rig: { arms: 'arm', wide: .22, oneLeg: false, sit: 0, ...rig } });
  for (const k of Object.keys(KINDS)) BUILD[k] = mammal;

  // ---------- a person ----------
  BUILD.person = (M, L, r) => {
    const S = figure(.92, .96, .90), flesh = rgb(SKINS[L.skin] || SKINS.s2), hair = L.color ? rgb(paint(L.color, HAIRS.s2)) : rgb(HAIRS.s2), outfit = rgb(paint(L.outfit, COLORS.clay)), ey = 1.225, et = .44, es = .056, k = M.light ? .5 : 1; M.spine(S, NECK, HIGH); leavesFor(M);
    const eyeAt = [-1, 1].map((s) => onSkin(S, tAt(S, ey), s * et)), W = flow(S, tAt(S, ey))[2], long = L.hair === 'long' || L.hair === 'bun', bald = L.hair === 'bald', line = (a) => { a = Math.atan2(sin(a), cos(a)); return mix(1.395, 1.03, smooth(.80, 1.75, abs(a))) + .012 * sin(a * 9); }, blush = (p) => blend(flesh, rgb('#D9604E'), .20 * exp(-pow(min(hypot(p[0] - .17, p[1] - 1.13), hypot(p[0] + .17, p[1] - 1.13)) / .06, 2)));
    M.put('body', 'soft', skin(S, { from: tAt(S, NECK - .03), along: round(80 * k), around: round(60 * k) }), { color: (p) => !bald && p[1] > line(Math.atan2(p[0], p[2])) + .015 ? tint(hair, .5) : blush(p) });
    if (!bald) cover(M, r, S, { from: tAt(S, 1.0), tones: {}, material: () => 'fur', wide: .62, thick: 1.1, size: () => L.hair === 'spiky' ? .16 : L.hair === 'curly' ? .10 : .13, tone: (p, a) => p[1] > line(a) + (r() - .5) * .02 ? tint(hair, r() < .2 ? 1.25 : 1) : null, jitter: L.hair === 'curly' ? 2 : .35, way: (p, a, o) => L.hair === 'spiky' ? V(p[0] * 1.2, 1, .25) : L.hair === 'bun' ? V(-p[0] * 1.5, 1, -1) : p[2] > .05 && p[1] > 1.36 ? V(p[0] > -.06 ? .9 : -.9, -.45, .15) : V(0, -1, -.15), lift: (p, q) => L.hair === 'spiky' ? mix(.5, .9, q()) : L.hair === 'curly' ? mix(.3, .9, q()) : mix(.08, .2, q()) });
    if (L.hair === 'curly') for (let i = 0, n = M.light ? 46 : 78; i < n; i++) { const y = 1 - (i + .5) / n * 1.25, a = i * 2.39996, q = sqrt(max(0, 1 - y * y)), p = V(cos(a) * q * .335, 1.32 + y * .30, sin(a) * q * .315 - .015), at = Math.atan2(p[0], p[2]); if (p[1] < line(at) + .02) continue; const o = unit(add(p, V(0, 1.3, 0), -1)), R = mix(.045, .062, r()), turn = qmul(qy(Math.atan2(o[0], o[2])), qx(-Math.asin(clamp(o[1], -1, 1)))); M.put('head', 'fur', tube(Array.from({ length: 13 }, (_, j) => { const b = j / 12 * TAU * 1.6, e = R * (1 - j / 12 * .75); return [cos(b) * e, sin(b) * e, j / 12 * R * .9 - .01, R * .42 * (1 - j / 12 * .35)]; }), { along: M.light ? 14 : 26, around: M.light ? 6 : 9, tiles: [1, 1] }), { at: p, turn, color: tint(hair, mix(.8, 1.25, r())) }); }
    if (long && L.hair === 'long') for (let i = 0, n = M.light ? 30 : 64; i < n; i++) { const a = mix(1.35, TAU - 1.35, (i + r() * .6) / n), z = flow(S, tAt(S, 1.3)), x0 = sin(a) * z[2] * 1.02, z0 = cos(a) * z[3] * 1.02, d = mix(.02, .06, r()), low = mix(.72, .80, r()); M.put('head', 'fur', tube([[x0 * .9, 1.40, z0 * .9, .010], [x0 * 1.05, 1.22, z0 * 1.05, .034], [x0 * 1.06, 1.02, z0 * 1.10 - .02, .036], [x0 * 1.0, .88, z0 * 1.12 - d, .030], [x0 * .92, low, z0 * 1.05 - d, .003]], { along: M.light ? 8 : 18, around: M.light ? 5 : 8, flat: .55 }), { color: tint(hair, mix(.75, 1.2, r())) }); }
    if (L.hair === 'bun') fuzz(M, r, 'head', V(0, 1.60, -.12), [.105, .095, .10], { tuft: .10, wide: .6, color: hair, way: (p, o) => cross(o, V(.3, .2, 1)), lift: .12 });
    eyes(M, { at: eyeAt, turn: et, size: es, lid: tint(flesh, 1.5), iris: '#8A5A34', rim: L.skin === 's1' || L.skin === 's2' ? '#4A3028' : '#221815' }); const brow = bald ? rgb('#4B2E1E') : hair;
    for (const s of [-1, 1]) { for (let i = 0; i < 12; i++) { const t = i / 11, p = onSkin(S, tAt(S, 1.325 + .018 * sin(t * Math.PI)), s * mix(.24, .60, t)); M.tuft('head', 'fur', 'fur', p, unit(V(p[0], 0, p[2])), V(s, .15 - t * .5, 0), .038, .022, tint(brow, .8), .1); }
      M.put('head', 'soft', ball(20, 14), { at: V(s * W * .985, 1.19, -.005), size: [.028, .058, .040], turn: qy(s * .4), color: flesh }); M.put('head', 'soft', ball(14, 10), { at: V(s * W * 1.05, 1.19, .012), size: [.013, .036, .022], turn: qy(s * .4), color: tint(flesh, .72) }); }
    const nz = onSkin(S, tAt(S, 1.145), 0)[2]; M.put('head', 'soft', ball(24, 16), { at: V(0, 1.150, nz + .004), size: [.032, .030, .034], color: blend(flesh, rgb('#D9604E'), .16) }); mouthLine(M, S, 1.070, .066, .032); jumper(M, S, outfit);
    const jeans = blend(rgb('#46566A'), rgb('#2F3B4C'), .4), shoe = rgb('#F4F0E8'); for (const s of [-1, 1]) { const b = s < 0 ? 'armL' : 'armR', h = add(armAt(M, s), HAND(s)); M.put(b, 'soft', ball(20, 14), { at: h, size: [.040, .050, .050], color: flesh }); M.put(b, 'soft', ball(12, 10), { at: add(h, V(-s * .022, .002, .046)), size: [.016, .032, .018], turn: qx(.4), color: flesh }); for (let i = 0; i < 4; i++) M.put(b, 'soft', ball(12, 8), { at: add(h, V(s * .010, -.042 + abs(i - 1.5) * .004, .034 - i * .023)), size: [.017, .030, .0135], color: flesh });
      const x = s * .108, bone = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, .40, 0)); M.put(bone, 'cloth', tube([[x, .47, 0, .070], [x, .40, 0, .100], [x, .24, .002, .084], [x, .125, .004, .082], [x, .095, .004, .078]], { along: round(24 * k), around: round(24 * k), tiles: [16, 12] }), { color: jeans }); M.put(bone, 'cloth', ringOf(.076, .012, 28, 10), { at: V(x, .100, .004), turn: qx(Math.PI / 2), size: [1, 1, 1.5], color: tint(jeans, 1.25) });
      M.put(bone, 'soft', ball(28, 18), { at: V(x, .055, .045), size: [.080, .066, .124], color: shoe }); M.put(bone, 'soft', box(.142, .030, .236, .014, 4), { at: V(x, .016, .045), color: tint(shoe, .82) }); for (let i = 0; i < 3; i++) M.put(bone, 'soft', tube([[x - .032, .100 - i * .010, .075 + i * .024, .0055], [x, .111 - i * .011, .080 + i * .024, .0055], [x + .032, .100 - i * .010, .075 + i * .024, .0055]], { along: 8, around: 8 }), { color: outfit }); }
    return person_(S, eyeAt, et, es, W, 1.145, { top: 1.62, hatY: 1.43, hatR: .285, rig: { lips: true }, tones: { main: hair, dark: tint(hair, .5), light: PALE, pale: hair }, muzzle: nz + .035 });
  };

  // ---------- a dragon ----------
  BUILD.dragon = (M, L, r) => {
    const S = figure(1.0, .98, 1.0), c = tonesOf(paint(L.color, COLORS.slate)), outfit = rgb(paint(L.outfit, COLORS.clay)), belly = blend(c.main, rgb('#F2DFA8'), .62), ey = 1.27, et = .50, es = .064, k = M.light ? .5 : 1; M.spine(S, NECK, HIGH); leavesFor(M); M.leaves.scale = (() => { const g = sheet(M.light ? 3 : 6, M.light ? 2 : 4, (t, u) => { const s = u * 2 - 1, w = .5 * pow(clamp(sin(Math.PI * mix(.30, 1, t) ** 1.4)), .6); return [s * w, t, .10 * sin(t * 2.6) - s * s * .10 * (1 - t * .5)]; }); g.c = Array.from({ length: g.p.length }, (_, i) => mix(.45, 1, smooth(0, .6, g.p[i - i % 3 + 1]))); return g; })();
    const eyeAt = [-1, 1].map((s) => onSkin(S, tAt(S, ey), s * et)), W = flow(S, tAt(S, ey))[2], my = 1.115, z0 = onSkin(S, tAt(S, my), 0)[2], plate_ = (o) => ({ material: 'scales', shape: 'scale', base: 'scales', wide: .95, thick: .62, lift: .10, ...o });
    M.put('body', 'scales', skin(S, { from: tAt(S, NECK - .03), along: 60, around: 44, tiles: [9, 7] }), { color: tint(c.main, .7) });
    cover(M, r, S, { from: tAt(S, NECK), tones: c, material: () => 'scales', shape: 'scale', wide: .92, thick: .78, size: () => .070, jitter: .05, tone: (p, a) => cos(a) > .5 && p[1] < 1.05 ? belly : blend(c.main, c.dark, smooth(.0, -.9, cos(a)) * .5 + (r() < .12 ? .25 : 0)), skip: (p) => eyeAt.some((e) => apart(e, p) < es * 1.0), way: (p) => V(p[0] * .5, -.8, -.8), lift: () => .10 });
    // A blunt snout with a jaw that opens.
    const zc = z0 + .035; M.put('head', 'scales', ball(40, 26), { at: V(0, my + .012, zc), size: [.150, .078, .135], color: c.main }); for (let i = 0; i < 46; i++) { const a = (r() - .5) * 2.4, t = r(), p = V(sin(a) * .148 * sqrt(1 - t * t * .8), my + .012 + .076 * mix(.25, .98, t), zc + cos(a) * .132 * sqrt(1 - t * t * .9)); M.tuft('head', 'scales', 'scale', p, unit(add(p, V(0, my, zc - .02), -1)), V(p[0], .6, -1), .045, .042, tint(c.main, mix(.85, 1.1, r())), .06); }
    const hinge = V(0, my - .03, z0 - .06), j = V(0, my - .055, zc - .008); M.bone('jaw', 'head', hinge); M.bone('tongue', 'jaw', hinge); M.put('jaw', 'scales', ball(32, 18), { at: j, size: [.128, .038, .112], color: blend(belly, c.main, .35) }); M.put('jaw', 'mouth', ball(24, 10), { at: add(j, V(0, .016, 0)), size: [.118, .030, .104], color: rgb('#6E2528') }); M.put('tongue', 'mouth', ball(18, 10), { at: add(j, V(0, .034, .018)), size: [.055, .018, .085], color: rgb('#E5808A') }); M.put('head', 'mouth', ball(24, 10), { at: V(0, my - .022, zc - .01), size: [.128, .045, .112], color: rgb('#5A1E20') });
    for (const s of [-1, 1]) { M.put('head', 'horn', ringOf(.017, .008, 18, 8), { at: V(s * .052, my + .062, zc + .108), turn: yxz(-.55, s * .3, 0), color: tint(c.main, .8) }); M.put('head', 'soft', ball(10, 8), { at: V(s * .052, my + .060, zc + .104), size: .015, color: rgb('#2A1A18') }); for (const x of [.060, .095]) M.put('head', 'horn', lathe([[.011, 0], [.008, .012], [.0005, .028]], 10), { at: V(s * x, my - .030, zc + sqrt(1 - (x / .15) ** 2) * .128), turn: qx(Math.PI), color: rgb('#FFF8E6') });
      M.put('head', 'horn', tube([[s * .115, 1.47, -.03, .042], [s * .155, 1.57, -.075, .034], [s * .175, 1.67, -.135, .024], [s * .165, 1.76, -.165, .003]], { along: 26, around: 16 }), { color: (p) => tint(rgb('#F2E6CC'), mix(.62, 1, .5 + .5 * sin(p[1] * 190)) * mix(.75, 1, smooth(1.5, 1.7, p[1]))) });
      for (let i = 0; i < 3; i++) { const g = ball(16, 10); M.put('head', 'cloth', g, { at: V(s * (W * .98 + .035), 1.235 + (i - 1) * .062, -.06 - abs(i - 1) * .02), size: [.078 - abs(i - 1) * .016, .015, .040], turn: qz(s * (i - 1) * .55), color: outfit }); } }
    for (let i = 0; i < 6; i++) { const t = i / 5, a = mix(.35, 2.5, t), y = 1.29 + cos(a) * .305, z = -.01 - sin(a) * .285 + (t < .2 ? .06 : 0); M.put('head', 'horn', ball(14, 10), { at: V(0, y, z), size: [.018, .062 * mix(1, .7, abs(t - .3)), .038], turn: qx(-a - .25), color: outfit }); }
    eyes(M, { at: eyeAt, turn: et, size: es, lid: c.main, iris: '#C9A227' }); jumper(M, S, outfit);
    for (const s of [-1, 1]) { const b = s < 0 ? 'armL' : 'armR', h = add(armAt(M, s), HAND(s)); fuzz(M, r, b, h, [.052, .058, .056], plate_({ tuft: .046, color: c.main })); for (let i = 0; i < 3; i++) M.put(b, 'horn', lathe([[.011, 0], [.008, .016], [.0005, .034]], 10), { at: add(h, V(s * .004, -.048, .030 - i * .028)), turn: qx(Math.PI - .2), color: rgb('#F2E6CC') });
      const x = s * .110, bone = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, .40, 0)); fuzzTube(M, r, bone, [[x, .43, 0, .094], [x, .30, 0, .094], [x, .18, .002, .076], [x, .07, .008, .064]], plate_({ tuft: .058, color: c.main, along: 16 })); M.put(bone, 'scales', ball(28, 16), { at: V(x, .046, .050), size: [.080, .048, .115], color: c.main }); for (const q of [-1, 0, 1]) M.put(bone, 'horn', lathe([[.016, 0], [.012, .022], [.0005, .046]], 12), { at: V(x + q * .042, .028, .146 - abs(q) * .016), turn: qx(Math.PI / 2 + .15), color: rgb('#F2E6CC') }); }
    M.bone('tail', 'root', V(0, .46, -.14)); const T_ = [[0, .47, -.12, .110], [0, .34, -.27, .094], [0, .20, -.42, .070], [0, .15, -.58, .046], [0, .20, -.72, .022], [0, .25, -.78, .006]]; fuzzTube(M, r, 'tail', T_, plate_({ tuft: .066, color: c.main, along: 28 })); for (let i = 0; i < 7; i++) { const p = flow(T_, .12 + i * .115); M.put('tail', 'horn', ball(12, 8), { at: V(0, p[1] + p[3] * .95, p[2] - .012), size: [.012, .040 * (1 - i * .08), .026], turn: qx(-.7), color: outfit }); } M.put('tail', 'cloth', ball(20, 12), { at: V(0, .272, -.800), size: [.055, .012, .070], turn: qx(.6), color: outfit });
    for (const s of [-1, 1]) { const b = M.bone(s < 0 ? 'wingL' : 'wingR', 'root', V(s * .055, .74, -.185)), o = M.at[b], tips = [[.06, .02], [.20, .36], [.42, .40], [.50, .16], [.44, -.02], [.05, -.16]], arm = [[0, 0, 0, .020], [s * .11, .20, -.03, .018], [s * .20, .36, -.05, .014]]; M.put(b, 'scales', tube(arm, { along: 16, around: 10 }), { at: o, color: c.main });
      M.put(b, 'cloth', sheet(round(16 * k), round(30 * k), (v, u) => { const q = u * 3, i = min(2, floor(q)), f = q - i, A = [[.42, .40], [.50, .16], [.40, -.06], [.06, -.18]], X = mix(A[i][0], A[i + 1][0], f), Y = mix(A[i][1], A[i + 1][1], f), dip = sin(f * Math.PI) * .16, e = [X * (1 - dip), Y * (1 - dip) + dip * .06], root = [mix(.20, 0, u), mix(.36, -.02, u)]; return [s * mix(root[0], e[0], v), mix(root[1], e[1], v), -.05 - .05 * sin(v * Math.PI) - .02 * sin(f * Math.PI) * v]; }, { tiles: [6, 6], flip: s < 0 }), { at: o, color: outfit });
      for (const [x, y] of [[.42, .40], [.50, .16], [.40, -.06]]) M.put(b, 'scales', tube([[s * .20, .36, -.05, .011], [s * mix(.20, x, .5), mix(.36, y, .5) + .02, -.105, .009], [s * x, y, -.055, .003]], { along: 14, around: 8 }), { at: o, color: c.main }); M.put(b, 'horn', lathe([[.012, 0], [.008, .018], [.0005, .04]], 10), { at: add(o, V(s * .20, .37, -.05)), color: rgb('#F2E6CC') }); }
    return person_(S, eyeAt, et, es, W, my, { top: 1.60, hatY: 1.46, hatR: .28, rig: { drop: .008, gape: 1.0 }, tones: c, muzzle: zc + .135 });
  };

  // ---------- a frog ----------
  BUILD.frog = (M, L, r) => {
    const S = [...figure().slice(0, 8), [.985, .015, .215, .19], [1.05, .035, .325, .275], [1.13, .04, .372, .315], [1.22, .03, .355, .305], [1.31, .01, .31, .275], [1.39, -.005, .235, .215], [1.44, -.01, .13, .12], [1.455, -.01, .01, .01]], c = tonesOf(paint(L.color, COLORS.reed)), outfit = rgb(paint(L.outfit, COLORS.clay)), belly = blend(c.main, rgb('#F6F2C8'), .68), k = M.light ? .5 : 1, high = 1.14; M.spine(S, NECK, high); leavesFor(M);
    const spots = []; for (let i = 0; i < 26; i++) { const a = r() * TAU, y = mix(1.14, 1.44, r()); spots.push([...onSkin(S, tAt(S, y), a), mix(.018, .045, r())]); } const colour = (p) => { const f = p[2], low = smooth(1.115, 1.085, p[1]) * smooth(-.10, .10, f); let d = 1; for (const s of spots) d = min(d, apart(p, s) / s[3]); return blend(blend(c.main, c.dark, smooth(1.0, .75, d) * .55), belly, low); };
    M.put('body', 'wet', skin(S, { from: tAt(S, NECK - .03), along: round(110 * k), around: round(90 * k) }), { color: colour }); for (const s of spots) if (s[1] > 1.2 && r() < .8) M.put('head', 'wet', ball(12, 8), { at: s.slice(0, 3), size: [s[3] * .55, s[3] * .55, s[3] * .55], color: blend(c.main, c.dark, .45) });
    const eyeAt = [-1, 1].map((s) => V(s * .185, 1.440, .150)), et = .36, es = .092; for (const s of [-1, 1]) M.put('head', 'wet', ball(32, 22), { at: V(s * .180, 1.415, .085), size: [.115, .112, .110], color: c.main }); eyes(M, { at: eyeAt, turn: et, size: es, lid: c.main, iris: '#C9952A', rim: '#2E3A1E', sink: .40 });
    // A wide smile that opens.
    const my = 1.118, face = (x, y) => onFront(S, x, y); mouthLine(M, S, my, .165, .040); M.put('head', 'soft', tube(Array.from({ length: 15 }, (_, i) => { const x = mix(-.255, .255, i / 14), y = my + .75 * x * x, p = face(x, y); return [p[0], p[1], p[2] + .003, .0055 * (1 - pow(abs(x / .255), 6) * .7)]; }), { along: 50, around: 8 }), { color: tint(c.dark, .9) });
    for (const s of [-1, 1]) { const p = face(s * .038, 1.245); M.put('head', 'soft', ball(10, 8), { at: p, size: [.008, .012, .006], color: tint(c.dark, .5) }); const cheek = face(s * .255, 1.165); M.put('head', 'soft', ball(18, 10), { at: add(cheek, V(0, 0, -.006)), size: [.036, .026, .012], turn: qy(s * .75), color: blend(c.main, rgb('#E98C7A'), .6) }); }
    jumper(M, S, outfit); for (const s of [-1, 1]) { const b = s < 0 ? 'armL' : 'armR', h = add(armAt(M, s), HAND(s)); M.put(b, 'wet', ball(20, 14), { at: h, size: [.036, .046, .042], color: c.main }); for (let i = 0; i < 4; i++) { const q = (i - 1.5) * .030; M.put(b, 'wet', tube([[0, -.02, q * .5, .014], [0, -.055, q, .011], [0, -.078, q * 1.25, .012]], { along: 8, around: 10 }), { at: h, color: c.main }); M.put(b, 'wet', ball(12, 8), { at: add(h, V(0, -.084, q * 1.28)), size: .0185, color: blend(c.main, belly, .4) }); }
      const x = s * .118, bone = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, .40, 0)); M.put(bone, 'wet', tube([[x, .46, 0, .070], [x + s * .008, .36, .008, .088], [x + s * .012, .24, .010, .072], [x + s * .006, .12, .002, .050], [x, .05, 0, .046]], { along: round(24 * k), around: round(20 * k) }), { color: c.main }); M.put(bone, 'wet', ball(20, 12), { at: V(x, .030, .035), size: [.062, .030, .085], color: c.main }); for (const q of [-1, 0, 1]) { const e = V(x + q * .080, .016, .205 - abs(q) * .030); M.put(bone, 'wet', tube([[x + q * .018, .026, .070, .021], [mix(x, e[0], .6), .022, .140, .015], [e[0], .016, e[2], .014]], { along: 8, around: 10 }), { color: c.main }); M.put(bone, 'wet', ball(14, 8), { at: e, size: [.027, .015, .027], color: blend(c.main, belly, .4) }); }
      M.put(bone, 'wet', sheet(6, 12, (v, u) => { const q = u * 2 - 1, z = mix(.05, .180 - abs(q) * .03 - .035 * (1 - pow(abs(abs(q) * 2 - 1), 2)), v); return [x + q * mix(.02, .072, v), .017, z]; }, { flip: true }), { color: blend(c.main, belly, .25) }); }
    return person_(S, eyeAt, et, es, flow(S, tAt(S, 1.3))[2], 1.245, { top: 1.52, hatY: 1.385, hatR: .20, rig: { lips: true }, tones: c, muzzle: onSkin(S, tAt(S, 1.2), 0)[2] });
  };

  // ---------- a robot ----------
  BUILD.robot = (M, L, r) => {
    leavesFor(M);
    const S = figure(1, 1, 1), c = tonesOf(paint(L.color, COLORS.slate)), outfit = rgb(paint(L.outfit, COLORS.clay)), shell = blend(c.main, WHITE, .10), deep = tint(c.main, .45), steel = rgb('#AEB8C2'), k = M.light ? .5 : 1, n = M.light ? 3 : 6; M.spine(S, NECK, HIGH);
    // Body: a shell with a seam, screws, a front plate and a lit gauge.
    M.put('body', 'shell', box(.44, .43, .35, .11, n), { at: V(0, .615, 0), color: shell }); M.put('body', 'metal', box(.400, .10, .315, .05, n), { at: V(0, .375, 0), color: steel }); const seam = (y, w, d) => M.put('body', 'soft', sheet(round(72 * k), 6, (v, u) => { const a = v * TAU, q = 4.2, x = sign(sin(a)) * pow(abs(sin(a)), 2 / q), z = sign(cos(a)) * pow(abs(cos(a)), 2 / q), b = u * TAU; return [x * (w + cos(b) * .004), y + sin(b) * .004, z * (d + cos(b) * .004)]; }, { closed: true, flip: true }), { color: tint(deep, .5) }); seam(.505, .2205, .1755);
    M.put('body', 'metal', box(.255, .175, .03, .022, n), { at: V(0, .655, .168), color: steel }); if (L.mark === 'none') { M.put('body', 'dark', box(.115, .075, .02, .012, n), { at: V(.045, .665, .180), color: rgb('#10181E') }); for (let i = 0; i < 5; i++) M.put('body', 'glow', box(.011, .014 + [.02, .034, .012, .04, .026][i], .006, .003, 2), { at: V(.009 + i * .018, .643 + [.02, .034, .012, .04, .026][i] / 2, .190), color: rgb(i === 3 ? '#FFD9B0' : '#7FE9F2') }); M.put('body', 'shell', ball(24, 14), { at: V(-.070, .680, .184), size: [.026, .026, .016], color: outfit }); M.put('body', 'shell', ball(16, 10), { at: V(-.070, .625, .184), size: [.013, .013, .010], color: rgb('#F4F0E8') }); }
    for (const x of [-.112, .112]) for (const y of [.585, .725]) M.put('body', 'metal', lathe([[.0085, 0], [.0085, .003], [.006, .006], [0, .006]], 14), { at: V(x, y, .184), turn: qx(Math.PI / 2), color: tint(steel, .7) });
    { const pts = []; for (let i = 0; i <= 24; i++) pts.push([.075 + .012 * (i % 4 < 2 ? 1 : -1), .80 + i * .0085]); M.put('body', 'soft', lathe(pts, round(32 * k), 2), { color: rgb('#39434D') }); }
    // Head: a helmet with a dark screen for a face.
    M.put('head', 'shell', box(.56, .44, .46, .15, n + 2), { at: V(0, 1.225, 0), color: shell }); M.put('head', 'soft', box(.445, .310, .10, .095, n), { at: V(0, 1.225, .196), color: tint(deep, .5) }); M.put('head', 'dark', box(.420, .285, .10, .088, n + 1), { at: V(0, 1.225, .205), color: rgb('#0D1418') }); const zf = .2575, cyan = rgb('#8CF3FA');
    for (const s of [-1, 1]) { const at = V(s * .088, 1.250, zf); M.bone(s < 0 ? 'eyeL' : 'eyeR', 'head', at); M.put(s < 0 ? 'eyeL' : 'eyeR', 'glow', ball(28, 18), { at, size: [.030, .043, .006], color: cyan }); M.put('head', 'metal', lathe([[.075, 0], [.075, .022], [.062, .032], [0, .032]], round(32 * k)), { at: V(s * .275, 1.225, 0), turn: qz(-s * Math.PI / 2), color: steel }); M.put('head', 'shell', lathe([[.052, .028], [.052, .050], [.042, .060], [0, .062]], round(28 * k)), { at: V(s * .275, 1.225, 0), turn: qz(-s * Math.PI / 2), color: outfit }); }
    M.bone('mouth', 'head', V(0, 1.155, zf)); M.put('mouth', 'glow', sheet(4, 24, (v, u) => { const a = u * TAU, x = sin(a) * v * .045; return [x, cos(a) * v * .024 + 7 * x * x, .0015]; }, { closed: true }), { at: V(0, 1.155, zf), color: cyan });
    M.bone('ears', 'head', V(0, 1.44, 0)); if (L.hat === 'none') { M.put('ears', 'metal', lathe([[.034, 0], [.034, .012], [.022, .022], [.008, .026], [.007, .13], [0, .13]], 20), { at: V(0, 1.44, 0), color: steel }); M.put('ears', 'shell', ball(22, 14), { at: V(0, 1.585, 0), size: .030, color: outfit }); }
    const joint = (bone, pts, around = 22) => M.put(bone, 'soft', tube(pts, { along: round(40 * k), around: round(around * k) }), { color: rgb('#39434D') }), ribs = (a, b, R, n_) => Array.from({ length: n_ }, (_, i) => { const t = i / (n_ - 1); return [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t), R * (i % 2 ? 1.12 : .9)]; });
    for (const s of [-1, 1]) { const b = M.bone(s < 0 ? 'armL' : 'armR', 'root', V(s * .245, .765, 0)), o = M.at[b], q = (x, y, z) => add(o, V(s * x, y, z)); M.put(b, 'metal', ball(24, 16), { at: o, size: .055, color: steel }); joint(b, ribs(q(.012, -.03, 0), q(.020, -.13, 0), .036, 9)); M.put(b, 'shell', lathe([[.036, 0], [.052, .010], [.056, .05], [.050, .10], [.036, .108], [0, .108]], round(26 * k)), { at: q(.022, -.245, .006), color: shell }); M.put(b, 'metal', lathe([[.034, 0], [.040, .006], [.040, .018], [.034, .024]], 24), { at: q(.022, -.266, .006), color: steel }); M.put(b, 'shell', ball(20, 14), { at: q(.022, -.290, .010), size: [.036, .034, .042], color: outfit }); for (const [z, x] of [[.034, .0], [-.022, .014], [-.022, -.014]]) M.put(b, 'shell', tube([[0, 0, 0, .015], [x * .6, -.026, z * .55, .014], [x, -.052, z * .35, .010], [x, -.060, z * .25, .002]], { along: 10, around: 12 }), { at: q(.022, -.298, .010 + z * .55), color: outfit });
      const x = s * .108, l = M.bone(s < 0 ? 'legL' : 'legR', 'root', V(x, .38, 0)); joint(l, ribs([x, .38, 0], [x, .245, 0], .048, 9)); M.put(l, 'shell', lathe([[.060, 0], [.074, .012], [.070, .10], [.055, .135], [0, .14]], round(28 * k)), { at: V(x, .105, 0), color: shell }); M.put(l, 'shell', box(.170, .085, .245, .038, n), { at: V(x, .062, .032), color: outfit }); M.put(l, 'soft', box(.176, .026, .252, .012, 2), { at: V(x, .015, .032), color: rgb('#39434D') }); }
    const P = person_(S, [V(-.088, 1.25, zf - .01), V(.088, 1.25, zf - .01)], .08, .050, .285, 1.18, { top: 1.445, hatY: 1.40, hatR: .285, rig: { screen: true, lips: true }, tones: c, muzzle: zf }); P.wear = { ...P.wear, neck: .925, fat: .055, out: .06 }; P.box = true; return P;
  };

  // ---------- hats, glasses, faces and what is worn ----------
  /** The outline of a badge, about 1 across. */
  const MARK = { star: () => Array.from({ length: 60 }, (_, i) => { const a = i / 60 * TAU + Math.PI / 2, k = abs((i / 6) % 2 - 1), R = mix(.23, .52, k); return [cos(a) * R, sin(a) * R]; }),
    heart: () => Array.from({ length: 56 }, (_, i) => { const a = -i / 56 * TAU; return [.030 * 16 * sin(a) ** 3, .030 * (13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)) + .06]; }).reverse().map(([x, y]) => [-x, y]).reverse(),
    bolt: () => [[.10, .52], [-.26, -.04], [-.02, -.04], [-.12, -.52], [.28, .10], [.04, .10], [.24, .52]], leaf: () => Array.from({ length: 48 }, (_, i) => { const a = i / 48 * TAU, w = cos(a), h = sin(a), q = .30 * pow(abs(w), 1.5) * sign(w), x = q, y = h * .52; return [x * cos(.5) - y * sin(.5), x * sin(.5) + y * cos(.5)]; }),
    moon: () => [...Array.from({ length: 30 }, (_, i) => { const a = Math.PI * .28 + i / 29 * Math.PI * 1.44; return [cos(a) * .48 + .10, sin(a) * .48]; }), ...Array.from({ length: 28 }, (_, i) => { const a = Math.PI * 1.66 - (i + .5) / 28 * Math.PI * 1.32; return [cos(a) * .38 + .27, sin(a) * .42]; })] };
  /** Cuts a flat outline into triangles, whatever its shape. */
  function ears_(P) { const id = P.map((_, i) => i), out = [], area = (a, b, c) => (b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1]); let guard = 4000; while (id.length > 3 && guard-- > 0) { let cut = false; for (let i = 0; i < id.length; i++) { const a = id[(i + id.length - 1) % id.length], b = id[i], c = id[(i + 1) % id.length]; if (area(P[a], P[b], P[c]) <= 1e-9) continue; if (id.some((q) => q !== a && q !== b && q !== c && area(P[a], P[b], P[q]) >= 0 && area(P[b], P[c], P[q]) >= 0 && area(P[c], P[a], P[q]) >= 0)) continue; out.push(a, b, c); id.splice(i, 1); cut = true; break; } if (!cut) id.splice(0, 1); } if (id.length === 3) out.push(...id); return out; }
  /** A badge as a slab. `onto(x, y)` says how far forward each spot is, and `out` how thick it is. */
  function badge(kind, size, out, onto = () => 0) { let P = MARK[kind](); let turn = 0; for (let i = 0; i < P.length; i++) { const a = P[i], b = P[(i + 1) % P.length]; turn += a[0] * b[1] - b[0] * a[1]; } if (turn < 0) P = P.reverse(); const n = P.length, T_ = ears_(P), g = { p: [], u: [], i: [] }, ring = (k, z) => { for (const [x, y] of P) { const X = x * size * k, Y = y * size * k; g.p.push(X, Y, onto(X, Y) + z); g.u.push(x * 6, y * 6); } }; ring(1, -.004); ring(1, out * .7); ring(1, out * .7); ring(.93, out); ring(.93, out); for (const [a, b] of [[0, n], [2 * n, 3 * n]]) for (let i = 0; i < n; i++) { const j = (i + 1) % n; g.i.push(a + i, a + j, b + i, b + i, a + j, b + j); } for (let i = 0; i < T_.length; i++) g.i.push(4 * n + T_[i]); return normals(g); }

  function hats(M, r, L, P, ink, own) {
    if (L.hat === 'none') return; const S = P.face.points, k = M.light ? .5 : 1, A = round(56 * k), H = P.hat, top = P.box ? 1.445 : H.top, c = flow(S, tAt(S, min(H.y, S[S.length - 1][0] - .01))), fluff = P.rig && P.rig.arms === 'arm' ? .028 : .022, X = (P.box ? .235 : max(c[2], H.r * .72)) + fluff, Z = (P.box ? .205 : max(c[3], H.r * .68)) + fluff, y = H.y, up = top - y + .028, tilt = qx(-.07), W = X / .26;
    const at = (x, h, z) => add(V(0, y, c[1]), qrot(tilt, V(x, h, z))), put = (mat, g, o = {}) => M.put('head', mat, g, { ...o, at: at(...(o.at || [0, 0, 0])), turn: o.turn ? qmul(tilt, o.turn) : tilt }), Q = rgb(PLAIN.white);
    /** Turned like a pot, but as wide and deep as this head. Points [width, height], 1 is the brim of the head. */
    const pot = (pts, o = {}) => { const n = round((o.rows || pts.length * 6) * k), shape = o.shape || (() => 1); return sheet(n, A, (v, u) => { const [w, h] = o.hard ? pts[round(v * (pts.length - 1))] : flow(pts, v), a = u * TAU, s = shape(a, v); return [sin(a) * X * max(0, w) * s + (o.lean ? o.lean(v)[0] : 0), h + (o.rise ? o.rise(a, v) : 0), cos(a) * Z * max(0, w) * s + (o.lean ? o.lean(v)[1] : 0)]; }, { closed: true, tiles: o.tiles || [10, 4] }); };
    const dome = (h, w = 1.02, low = -.01) => Array.from({ length: 9 }, (_, i) => { const a = i / 8 * Math.PI / 2; return [w * pow(cos(a), .62), low + (h - low) * sin(a)]; }), hoop = (h, fat, w = 1, tall = 1, o = {}) => sheet(A, round(14 * k), (v, u) => { const a = v * TAU, b = u * TAU, q = o.ribs ? 1 + .08 * cos(a * o.ribs) : 1; return [sin(a) * (X * w + cos(b) * fat * q), h + sin(b) * fat * tall, cos(a) * (Z * w + cos(b) * fat * q)]; }, { closed: true, flip: true, tiles: o.tiles || [36, 2] });
    const pompom = (p, R, col = Q) => fuzz(M, r, 'head', at(...p), [R, R, R], { tuft: R * .72, wide: .55, color: col, way: (q, o) => cross(o, V(.4, 1, .2)), lift: .7, thick: .9 });
    switch (L.hat) {
      case 'cap': put('cloth', pot(dome(up, 1.03), { tiles: [26, 8] }), { color: ink }); for (let i = 0; i < 6; i++) { const a = i / 6 * TAU + .52, pts = dome(up + .002, 1.034).map(([w, h]) => [sin(a) * X * w, h, cos(a) * Z * w, .0028]); put('cloth', tube(pts, { along: 24, around: 6 }), { color: tint(ink, .6) }); }
        put('cloth', sheet(round(16 * k), A, (v, u) => { const q = (u * 2 - 1) * 1.05, reach = 1 + v * .82 * pow(cos(q / 1.05 * Math.PI / 2), .55); return [sin(q) * X * 1.03 * (1 + (reach - 1) * .35), .004 - v * .030 - sin(q) ** 2 * .035 * v, cos(q) * Z * 1.03 * reach]; }, { tiles: [22, 8], flip: true }), { color: tint(ink, .82) }); put('cloth', sheet(round(16 * k), A, (v, u) => { const q = (u * 2 - 1) * 1.05, reach = 1 + v * .82 * pow(cos(q / 1.05 * Math.PI / 2), .55); return [sin(q) * X * 1.03 * (1 + (reach - 1) * .35), -.010 - v * .030 - sin(q) ** 2 * .035 * v, cos(q) * Z * 1.03 * reach]; }, { tiles: [22, 8] }), { color: tint(ink, .5) }); put('soft', ball(16, 10), { at: [0, up, 0], size: [.020, .011, .020], color: tint(ink, .82) }); break;
      case 'beanie': put('wool', pot(dome(up + .035, 1.06, -.02), { tiles: [44, 11], shape: (a, v) => 1 + .012 * cos(a * 22) * (1 - v) }), { color: tint(ink, 1.25) }); put('wool', hoop(-.012, .036, 1.05, 1.5, { ribs: 30, tiles: [44, 4] }), { color: tint(ink, 1.05) }); pompom([0, up + .085, 0], .068); break;
      case 'party': { const h = .40, col = (p, i) => { const q = floor((i % (A + 1)) / A * 12 + floor(i / (A + 1)) / round(18 * k) * 6 + 40) % 2; return q ? ink : Q; }; put('soft', pot([[.70, up * .45], [.35, up * .45 + h * .5], [.012, up * .45 + h]], { hard: false, rows: 18 }), { color: col }); put('soft', hoop(up * .46, .012, .70), { color: ink }); pompom([0, up * .45 + h + .02, 0], .050, blend(ink, WHITE, .3)); } break;
      case 'flower': {
        const frog = L.body === 'frog' && !P.fit;
        const p = frog ? [.19, .132, .128] : [X * .72, up * .55, Z * .58];
        const face = frog ? qmul(qy(.36), qx(-.99)) : qmul(qy(.62), qx(-.55));
        for (let i = 0; i < 8; i++) { const a = i / 8 * TAU, g = sheet(8, 10, (v, u) => { const s = u * 2 - 1, w = .036 * pow(sin(Math.PI * mix(.12, .97, v)), .7); return [s * w, .018 + v * .078, .010 * v - s * s * .010 + .016 * sin(v * 2.4)]; }); put('cloth', g, { at: p, turn: qmul(face, qz(a)), color: (q, j) => blend(rgb('#FBD5DE'), Q, smooth(0, .7, floor(j / 11) / 8)) }); }
        put('felt', ball(18, 12), { at: add(p, qrot(face, V(0, 0, .010))), turn: face, size: [.031, .031, .020], color: rgb('#E8923C') }); for (const s of [-1, 1]) put('cloth', sheet(8, 8, (v, u) => { const w = (u * 2 - 1) * .030 * sin(Math.PI * mix(.05, .98, v)); return [w, v * .115, -.012 - abs(w) * -.3]; }), { at: p, turn: qmul(face, qz(2.2 + s * .7)), color: rgb('#6BA35A') }); } break;
      case 'tophat': { const b = rgb('#2A2F38'), h = up + .23; put('felt', pot([[1.02, -.01], [1.0, .03], [.95, h * .5], [1.0, h - .012], [.97, h], [.90, h + .002], [0, h]], { rows: 40 }), { color: b }); put('felt', pot([[1.0, .012], [1.35, .004], [1.50, .022], [1.52, .030], [1.49, .034], [1.33, .018], [1.0, .026]], { rows: 24, rise: (a) => .020 * cos(2 * a) * -1 }), { color: b }); put('cloth', pot([[1.030, .022], [1.022, .085]], { rows: 4, tiles: [30, 4] }), { color: ink }); } break;
      case 'crown': { const base = up * .30, h = .115, wall = (g) => pot([[.86 + g, base - .02], [.90 + g, base + h]], { rows: 10, rise: (a, v) => v * .075 * pow(abs(cos(a * 4)), 1.2) }); put('metal', wall(.02), { color: blend(ink, WHITE, .12) }); put('metal', wall(-.02), { color: tint(ink, .7) }); put('metal', hoop(base - .012, .014, .875), { color: blend(ink, WHITE, .3) }); put('metal', hoop(base + .032, .007, .895), { color: blend(ink, WHITE, .3) }); put('felt', pot([[.86, base], [.80, up + .02], [.5, up + .05], [0, up + .055]], {}), { color: tint(ink, .5) });
        for (let i = 0; i < 8; i++) { const a = i / 8 * TAU; put('shell', ball(16, 12), { at: [sin(a) * X * .92, base + h + .088, cos(a) * Z * .92], size: .0165, color: Q }); put('wet', ball(14, 10), { at: [sin(a) * X * .905, base + .010, cos(a) * Z * .905], turn: qy(a), size: [.016, .013, .010], color: rgb(i % 2 ? '#4FB3AA' : '#E58AAA') }); } } break;
      case 'wizard': { const h = .56, lean = (v) => [pow(v, 2.4) * .13, -pow(v, 2) * .12], fold = (a, v) => 1 + .035 * sin(v * 24 + a) * v; put('felt', pot([[1.05, -.01], [.82, .13], [.52, .30], [.26, .45], [.10, .53], [.008, h]], { rows: 46, lean, shape: fold }), { color: ink }); put('felt', pot([[1.02, .010], [1.35, -.006], [1.66, .012], [1.67, .024], [1.35, .010], [1.02, .028]], { rows: 24, rise: (a) => .028 * sin(a * 3 + .6) }), { color: tint(ink, .86) }); put('cloth', pot([[1.065, .012], [.985, .068]], { rows: 4, tiles: [30, 3] }), { color: rgb('#F4E7C5') }); put('metal', box(.062, .060, .012, .008, 3), { at: [0, .040, Z * 1.04], color: rgb('#D9B45A') });
        for (const [a, hh, s] of [[.15, .17, .085], [-.75, .24, .055], [1.05, .22, .05], [2.6, .20, .07], [-2.2, .16, .06]]) { const t = hh / h, w = flow([[1.05, 0], [.82, .13], [.52, .30], [.26, .45], [.10, .53], [.008, h]], t)[0] * 1.0, l = lean(t); put('felt', badge('star', s, .008), { at: [sin(a) * X * w + l[0], hh, cos(a) * Z * w + l[1] + .004], turn: qmul(qy(a), qx(-.46)), color: rgb('#F7EFD2') }); } } break;
      case 'cowboy': { const h = up + .13, dent = (a, v) => 1 - .10 * smooth(.35, .8, v) * pow(abs(sin(a)), 2); put('felt', pot([[1.02, -.01], [.98, .05], [.93, h * .62], [.80, h * .95], [.55, h], [.25, h - .035], [0, h - .045]], { rows: 40, shape: dent }), { color: ink }); put('felt', pot([[1.0, .012], [1.35, -.002], [1.74, .020], [1.76, .030], [1.35, .012], [1.0, .028]], { rows: 28, rise: (a, v) => .115 * pow(abs(sin(a)), 2.2) * sin(clamp(v * 1.02) * Math.PI) ** .7 - .02 * pow(abs(cos(a)), 3) * sin(v * Math.PI) }), { color: ink }); put('soft', pot([[1.032, .020], [1.014, .062]], { rows: 4 }), { color: tint(ink, .32) }); put('metal', box(.040, .034, .010, .007, 3), { at: [0, .042, Z * 1.03], color: rgb('#D9C08A') }); } break;
      case 'hardhat': put('shell', pot(dome(up + .025, 1.08, -.005), { rows: 30 }), { color: ink }); put('shell', pot([[1.05, .000], [1.26, -.012], [1.27, -.004], [1.07, .014]], { rows: 14, shape: (a) => 1 + .16 * pow(max(0, cos(a)), 2) }), { color: ink }); for (const x of [-.42, 0, .42]) { const w = x ? .013 : .022, pts = Array.from({ length: 13 }, (_, i) => { const a = mix(-1.25, 1.25, i / 12), q = sqrt(1 - x * x * .8); return [x * X * 1.02, -.005 + (up + .036) * pow(cos(a), .62) * q, sin(a) * Z * 1.04 * q, w]; }); put('shell', tube(pts, { along: 36, around: 10, flat: 1 }), { color: blend(ink, WHITE, .08) }); } put('soft', badge('bolt', .07, .006), { at: [0, .055, Z * 1.13], turn: qx(-.25), color: Q }); break;
      case 'chef': put('cloth', pot([[1.02, -.01], [.98, .06], [.99, up + .035]], { rows: 12, tiles: [30, 6], shape: (a) => 1 + .012 * cos(a * 26) }), { color: Q }); put('cloth', pot([[.97, up + .02], [1.22, up + .075], [1.34, up + .15], [1.18, up + .225], [.70, up + .262], [0, up + .27]], { rows: 34, tiles: [24, 10], shape: (a, v) => 1 + .075 * cos(a * 7) * sin(clamp(v * 1.05) * Math.PI) }), { color: Q }); break;
      case 'graduate': { const b = rgb('#2A2F38'), h = up + .020; put('felt', pot([[1.02, -.015], [1.0, .03], [.93, h]], { rows: 12 }), { color: b }); put('felt', pot([[.93, h], [0, h + .004]], { rows: 4 }), { color: b }); put('felt', box(.60 * W, .018, .60 * W, .007, 3), { at: [0, h + .010, 0], turn: qy(Math.PI / 4), color: b }); put('soft', ball(14, 8), { at: [0, h + .022, 0], size: [.020, .010, .020], color: ink }); const x = .33 * W, z = .16 * W; put('cloth', tube([[0, h + .026, 0, .0055], [x * .6, h + .025, z * .6, .0055], [x, h + .018, z, .0055], [x + .012, h - .03, z + .006, .0055], [x + .012, h - .085, z + .006, .0055]], { along: 26, around: 8, tiles: [2, 30] }), { color: ink }); put('wool', ball(14, 10), { at: [x + .012, h - .090, z + .006], size: .017, color: ink }); for (let i = 0; i < 12; i++) { const a = i / 12 * TAU; put('wool', tube([[cos(a) * .010, 0, sin(a) * .010, .0058], [cos(a) * .014, -.04, sin(a) * .014, .0062], [cos(a) * .018, -.085, sin(a) * .018, .004]], { along: 6, around: 6 }), { at: [x + .012, h - .098, z + .006], color: ink }); } } break;
      case 'santa': { const red = rgb('#C23A42'), lean = (v) => [pow(v, 1.8) * .30, -pow(v, 2) * .04]; put('felt', pot([[1.03, -.01], [.95, .10], [.70, .23], [.44, .31], [.24, .32], [.13, .27], [.10, .235]], { rows: 46, lean, shape: (a, v) => 1 + .04 * sin(v * 20 + a * 2) * v }), { color: red }); for (let i = 0, n = M.light ? 14 : 26; i < n; i++) { const a = i / n * TAU; fuzz(M, r, 'head', at(sin(a) * X * 1.05, .004, cos(a) * Z * 1.05), [.045, .045, .045], { tuft: .034, wide: .6, color: Q, way: (q, o) => cross(o, V(.4, 1, .2)), lift: .6, thick: .5, skip: (q) => hypot(q[0], q[2] - c[1]) < (X + Z) / 2 }); } pompom([.30, .195, -.04], .056); } break;
      case 'headphones': { const R = P.box ? .325 : P.face.width + (P.fit ? .010 : .042), h = P.box ? 1.225 : mix(P.face.eye[0][1], 1.24, .5), z = P.box ? 0 : P.fit ? P.fit.head[2] : -.015, crown = (P.box ? 1.47 : max(P.hat.top, P.face.points[P.face.points.length - 1][0]) + .035) - h, b = rgb('#2B313A'), arc = (g, th) => Array.from({ length: 21 }, (_, i) => { const a = i / 20 * Math.PI; return [cos(a) * (R + g), h + pow(sin(a), .8) * (crown + g), z, th]; }); M.put('head', 'soft', tube(arc(0, .021), { along: 60, around: 14 }), { color: b }); M.put('head', 'felt', tube(arc(-.014, .024).slice(5, 16), { along: 40, around: 12 }), { color: ink });
        for (const s of [-1, 1]) { const o = (x) => ({ at: V(s * (R + x), h, z), turn: qz(-s * Math.PI / 2) }); M.put('head', 'felt', lathe([[0, -.030], [.062, -.030], [.082, -.016], [.082, .004], [.066, .014]], A, 3), { ...o(0), color: b }); M.put('head', 'shell', lathe([[.074, .006], [.080, .016], [.074, .038], [.056, .046], [0, .047]], A, 4), { ...o(0), color: ink }); M.put('head', 'metal', lathe([[.034, .045], [.034, .052], [.026, .054], [0, .054]], 28), { ...o(0), color: rgb('#C9D1D8') }); } if (!P.box) return; } break;
    }
  }
  const PLAIN = { white: '#FFFDF8' };

  function specs(M, r, L, P, ink) {
    const kind = L.glasses; if (kind === 'none') return; const F = P.face, k = M.light ? .5 : 1, dark = rgb('#262B33'), gold = rgb('#D9B45A'), out = P.box ? .022 : F.size * .95, R = F.size * (P.box ? 1.35 : 1.42), sit = (i) => { const s = i ? 1 : -1, a = s * F.turn; if (P.fit) return { at: F.eye[i], turn: qmul(qy(a), qx(P.fit.pitch)), s }; return { at: add(F.eye[i], V(sin(a), 0, cos(a)), out), turn: qy(a * .72), s }; }, wideAt = P.box ? .292 : F.width + .012, y = F.eye[0][1], put = (mat, g, o) => M.put('head', mat, g, o);
    const strap = (h, w, col, over = .012) => { const S = F.points; put('cloth', sheet(round(64 * k), 8, (v, u) => { const a = v * TAU, b = u * TAU, yy = h(a), c = P.box ? [0, 0, .285, .235] : flow(S, tAt(S, yy)), e = over + cos(b) * .006 + (P.box ? 0 : .012), q = P.box ? 5 : 2, sx = sign(sin(a)) * pow(abs(sin(a)), 2 / q), cz = sign(cos(a)) * pow(abs(cos(a)), 2 / q); return [sx * (c[2] + e), yy + sin(b) * w, c[1] + cz * (c[3] + e)]; }, { closed: true, flip: true, tiles: [40, 2] }), { color: col }); };
    const lens = (r_, z = 0) => sheet(6, round(34 * k), (v, u) => { const a = u * TAU, q = 1 - v; return [sin(a) * v * r_, cos(a) * v * r_, z + .012 * (1 - v * v)]; }, { closed: true }), join = (from, to, th, up = 0, col = dark, mat = 'soft') => { const m = tint(add(from, to), .5); put(mat, tube([[...from, th], [m[0], m[1] + up, m[2] + abs(up) * .5, th], [...to, th]], { along: 16, around: 10 }), { color: col }); };
    const sideAt = (angle, h, padding) => {
      const c = flow(F.points, tAt(F.points, h));
      return V(sin(angle) * (max(c[2], F.width) + padding), h, c[1] + cos(angle) * (c[3] + padding));
    };
    const edge = (i, dx, dy = 0) => { const e = sit(i); return add(e.at, qrot(e.turn, V(dx * R, dy * R, 0))); }, temples = (th, col, mat) => { for (const i of [0, 1]) { const s = i ? 1 : -1, a = edge(i, s, .25);
      if (P.fit) {
        const arm = [a, sideAt(s * .88, a[1], .020), sideAt(s * 1.30, a[1] + .008, .015),
          sideAt(s * 1.60, a[1], .007), sideAt(s * 1.86, a[1] - .032, -.002)];
        put(mat, tube(arm.map(p => [...p, th]), { along: 24, around: 10 }), { color: col });
        continue;
      }
      put(mat, tube([[...a, th], [s * mix(abs(a[0]), wideAt, .75), y + .024, mix(a[2], 0, .35), th], [s * wideAt, y + .020, .02, th], [s * (wideAt - .004), y - .012, -.075, th]], { along: 22, around: 10 }), { color: col }); } };
    const band = (patch, width, color) => {
      const path = [edge(1, patch ? 1 : 1.13)];
      // Wide-set eyes: start beside the frame, so the strap never turns back across the eye.
      const wide = max(...[0, 1].map((i) => abs(edge(i, i ? 1.13 : -1.13)[0]))), start = max(.88, Math.asin(min(.97, wide / abs(sideAt(Math.PI / 2, y, .018)[0]))));
      for (let i = 0; i <= 24; i++) {
        const angle = mix(start, TAU - start, i / 24);
        const height = y + (patch ? .103 * smooth(.45, .98, i / 24) : 0);
        path.push(sideAt(angle, height, .018));
      }
      if (patch) path.push(sideAt(-.43, y + .117, .016), sideAt(-.12, y + .105, .018), edge(1, -.64, .72));
      else path.push(edge(0, -1.13));
      put('cloth', sheet(round(64 * k), 8, (v, u) => {
        const p = flow(path, v), a = u * TAU;
        const radial = unit(V(p[0], 0, p[2] - P.fit.head[2]));
        return add(add(p, radial, .006 * cos(a)), V(0, sin(a) * width, 0));
      }, { closed: true, flip: true, tiles: [40, 2] }), { color });
    };
    const bridge = (width, dy, thickness, rise, color) => {
      if (P.fit) {
        const x = sqrt(width * width - .44 * .44);
        join(edge(0, x, .44), edge(1, -x, .44), thickness, .022, color);
      } else join(edge(0, width, dy), edge(1, -width, dy), thickness, rise, color);
    };
    if (kind === 'round') { for (const i of [0, 1]) { const e = sit(i); put('soft', ringOf(R, .0085, round(48 * k), 12), { ...e, color: dark }); put('glass', lens(R), { ...e, color: rgb('#DDEBF2') }); } bridge(1, .1, .0075, .014, dark); temples(.0065, dark, 'soft'); }
    if (kind === 'shades') { for (const i of [0, 1]) { const e = sit(i), w = (a) => { const q = 3.2; return [sign(sin(a)) * pow(abs(sin(a)), 2 / q) * R * 1.08, sign(cos(a)) * pow(abs(cos(a)), 2 / q) * R * (cos(a) > 0 ? .78 : .92)]; }; put('dark', sheet(6, round(40 * k), (v, u) => { const [x, h] = w(u * TAU); return [x * v, h * v, .016 * (1 - v * v) + .002]; }, { closed: true }), { ...e, color: rgb('#12161C') }); put('soft', sheet(round(48 * k), 10, (v, u) => { const [x, h] = w(v * TAU), b = u * TAU, l = hypot(x, h) || 1; return [x + x / l * cos(b) * .010, h + h / l * cos(b) * .010, sin(b) * .010]; }, { closed: true, flip: true }), { ...e, color: ink }); } bridge(1.05, .45, .009, .006, ink); temples(.0085, ink, 'soft'); }
    if (kind === 'goggles') { if (P.fit) band(false, .024, tint(ink, .8)); else strap(() => y, .026, tint(ink, .8)); for (const i of [0, 1]) { const e = sit(i), o = (z) => ({ at: add(e.at, qrot(e.turn, V(0, 0, z))), turn: qmul(e.turn, qx(Math.PI / 2)) }); put('soft', lathe([[R * 1.22, -.055], [R * 1.20, -.02], [R * 1.12, 0]], round(40 * k), 3), { ...o(0), color: dark }); put('metal', lathe([[R * 1.13, -.006], [R * 1.17, .004], [R * 1.13, .016], [R * .97, .018], [R * .95, .006]], round(40 * k), 3), { ...o(0), color: rgb('#D2A766') }); put('glass', lens(R), { at: add(e.at, qrot(e.turn, V(0, 0, .006))), turn: e.turn, color: rgb('#A9DDE6') }); } bridge(1.1, 0, .013, .004, dark); }
    if (kind === 'monocle') { const e = sit(P.fit ? 0 : 1); put('metal', ringOf(R * 1.05, .0085, round(48 * k), 12), { ...e, color: gold }); put('glass', lens(R * 1.04), { ...e, color: rgb('#DDEBF2') }); const a = edge(P.fit ? 0 : 1, e.s * 1.05, -.2); for (let i = 0; i < 15; i++) { const t = i / 14, q = V(mix(a[0], e.s * F.width * .98, smooth(0, 1, t)), a[1] - .155 * sin(t * Math.PI * .72) , mix(a[2], .05, t)); put('metal', ringOf(.0085, .0024, 12, 6), { at: q, turn: qmul(qy(i % 2 ? .4 : 1.7), qz(t * 2)), color: gold }); } }
    if (kind === 'eyepatch') { const e = sit(1); put('soft', sheet(8, round(34 * k), (v, u) => { const a = u * TAU, q = 1 + .10 * cos(a * 2); return [sin(a) * v * R * 1.02 * q, cos(a) * v * R * 1.02, .026 * (1 - v * v * v) - .010 * v]; }, { closed: true }), { at: add(e.at, V(0, 0, .010)), turn: e.turn, color: rgb('#2B2A2E') }); if (P.fit) band(true, .009, rgb('#2B2A2E')); else strap((a) => clamp(y + .075 * (-sin(a - .5)) + .03, 1.0, P.face.points[P.face.points.length - 1][0] - .06), .009, rgb('#2B2A2E'), .008); }
  }

  function fittedFront(P, x, y) {
    const S = P.face.points, c = flow(S, tAt(S, y)), u = x / c[2];
    return V(x, y, c[1] + c[3] * sqrt(max(0, 1 - u * u)));
  }

  function whiskers(M, L, P, base) {
    const fit = P.fit, ink = blend(base, rgb('#674637'), .64);
    const yarn = (path, shade) => M.put('head', 'cloth', tube(path, {
      along: M.light ? 10 : 16, around: M.light ? 6 : 8, tiles: [1, 5]
    }), { color: tint(ink, shade) });
    for (const s of [-1, 1]) {
      if (L.face === 'moustache') {
        const n = M.light ? 7 : 11;
        for (let i = 0; i < n; i++) {
          const v = 2 * i / (n - 1) - 1, width = M.light ? .0057 : .004;
          const path = fit.moustache.map(([x, y, z], j) => {
            const a = j / (fit.moustache.length - 1), taper = .06 + sin(Math.PI * a);
            return [fit.nose[0] + s * (x - fit.nose[0]), y + .015 * taper * v,
                    z + .009 * (1 - v * v) * taper, width * taper];
          });
          yarn(path, 1 + .21 * sin(i * 2.7));
        }
      } else {
        const n = M.light ? 18 : 30;
        for (let i = 0; i < n; i++) {
          const v = (i + .5) / n, p = flow(fit.chin, v), x = fit.chin[0][0] + s * (p[0] - fit.chin[0][0]);
          const len = .104 - .058 * v + .004 * sin(i * 2.3), w = M.light ? .010 : .006;
          yarn([[x, p[1], p[2] - .008, w * .55], [x, p[1] - .012, p[2] + .012, w],
                [x - s * .009 * v, p[1] - len * .55, p[2] + .024, w * 1.08],
                [x - s * .019 * v, p[1] - len, p[2] + .007, .0004]], .98 + .19 * cos(i * 2.4));
        }
      }
    }
  }

  function faces(M, r, L, P) {
    if (L.face === 'none') return; const F = P.face, S = F.points, bird = P.rig === undefined || P.rig.arms !== 'arm', hairy = L.body === 'person' ? P.tones.main : L.body === 'robot' ? rgb(paint(L.outfit, COLORS.clay)) : blend(P.tones.dark, rgb('#3A2A22'), .5), on = (x, y) => P.box ? V(x, y, P.face.muzzle || .258) : P.fit ? fittedFront(P, x, y) : onFront(S, x, y);
    if (P.fit && (L.face === 'moustache' || L.face === 'beard')) return whiskers(M, L, P, hairy);
    if (L.face === 'moustache') { const y = P.box ? 1.185 : bird ? F.nose - .045 : F.nose - .040, z = P.box ? .262 : bird ? on(0, y)[2] + .045 : F.muzzle + .004; for (const s of [-1, 1]) for (let i = 0, n = M.light ? 16 : 34; i < n; i++) { const t = r(), h = r() - .5; M.tuft('head', 'fur', 'fur', V(s * (.010 + t * .070), y + .012 * sin(t * Math.PI) + h * .030, z - t * t * .030 + r() * .008), V(s * .2 * t, .1, 1), V(s, -.35 + t * .9, -.15 * t), mix(.052, .070, r()), .036, tint(hairy, mix(.75, 1.15, r())), .15); } }
    if (L.face === 'beard') { const n = M.light ? 120 : 280; for (let i = 0; i < n; i++) { const a = (r() * 2 - 1) * (P.box ? .8 : 1.15), t = r(), y = mix(P.box ? 1.03 : bird ? 1.13 : .99, (P.box ? 1.10 : bird ? 1.27 : 1.075) + abs(a) * .085, t), p = P.box ? V(a * .24, y, .25) : onSkin(S, tAt(S, y), a); if (abs(a) < .24 && y > (bird ? 1.235 : P.box ? 1.09 : 1.042)) continue; M.tuft('head', 'fur', 'fur', p, unit(V(p[0], -.2, max(.02, p[2]))), V(p[0] * .4 - a * .10, -1, .15), mix(.10, .15, r()) * (1.15 - abs(a) * .35), .055, tint(hairy, mix(.72, 1.15, r())), mix(.12, .35, r())); } }
    const spot = (x, y) => { const p = on(x, y), o = P.box ? V(0, 0, 1) : unit(V(p[0], .1, p[2])); return [p, o]; };
    if (L.face === 'blush') { const x0 = P.box ? .150 : F.eye[1][0] * (bird ? 1.0 : 1.22), y0 = F.eye[0][1] - F.size * 1.62; for (const s of [-1, 1]) if (P.box) M.put('head', 'glow', ball(18, 10), { at: V(s * x0, 1.17, .256), size: [.030, .017, .004], color: rgb('#F08AA0') }); else if (/person|frog|dragon/.test(L.body)) { const [p, o] = spot(s * x0, y0); M.put('head', 'soft', ball(20, 12), { at: add(p, o, -.004), turn: qy(Math.atan2(o[0], o[2])), size: [.048, .032, .012], color: blend(rgb('#EE8C93'), P.tones.main, .15) }); } else for (let i = 0, n = M.light ? 18 : 40; i < n; i++) { const a = r() * TAU, q = sqrt(r()), [p, o] = spot(s * x0 + cos(a) * q * .046, y0 + sin(a) * q * .030); const m = bird ? 'down' : 'fur'; M.tuft('head', m, m, add(p, o, .004), o, V(s * .8, -.4, -.5), .052, .036, tint(rgb('#F09AA0'), mix(.88, 1.06, r())), .16); } }
    if (L.face === 'freckles') { const c = L.body === 'person' ? tint(rgb(SKINS[L.skin] || SKINS.s2), .48) : P.box ? rgb('#8CF3FA') : blend(P.tones.dark, rgb('#5A3A2A'), .4), lift = /person|frog|robot/.test(L.body) ? 0 : .030, x0 = P.box ? .150 : F.eye[1][0] * (bird ? .98 : 1.10), y0 = P.box ? 1.175 : F.eye[0][1] - F.size * 1.55; for (const s of [-1, 1]) for (const [x, y] of [[-.036, .008], [-.010, -.010], [.016, .010], [.040, -.006], [.004, .028]]) { const [p, o] = spot(s * (x0 + x), y0 + y); M.put('head', P.box ? 'glow' : 'soft', ball(10, 8), { at: add(p, o, lift), turn: qy(Math.atan2(o[0], o[2])), size: [.0085, .0085, P.box ? .003 : .005], color: c }); } }
  }

  function worn(M, r, L, P, ink, own) {
    const S = P.face.points, k = M.light ? .5 : 1, w = P.wear, bird = L.body === 'heron' || L.body === 'owl', front = (y, x = 0) => P.box ? .178 : (P.fit ? fittedFront(P, x, y) : onFront(S, x, y))[2] + (bird ? .034 : .026), collar = flow(S, tAt(S, w.neck)), ease = P.box ? 0 : P.fit ? .029 : bird ? .03 : .055, cx = collar[2] + ease, cz = collar[3] + ease;
    const band = (y, fat, tall, mat, col) => M.put('body', mat, sheet(round(60 * k), 10, (v, u) => { const a = v * TAU, b = u * TAU; return [sin(a) * (cx + cos(b) * fat), y + sin(b) * tall - cos(a) * .012, collar[1] + cos(a) * (cz + cos(b) * fat)]; }, { closed: true, flip: true, tiles: [34, 2] }), { color: col });
    if (L.wear === 'scarf') scarf(M, r, S, w.neck, own, w);
    if (L.wear === 'tie') { band(w.neck - .012, .010, .022, 'cloth', own); const y0 = w.neck - .035, zc = collar[1] + cz + .018, blade = [[.030, 0], [.046, .10], [.060, .24], [.064, .30], [.002, .365]]; M.put('body', 'cloth', sheet(6, 12, (v, u) => { const a = u * TAU, W = mix(.040, .026, v); return [sin(a) * W, y0 - v * .058, zc + .012 + cos(a) * .018]; }, { closed: true, flip: false, tiles: [5, 3] }), { color: tint(own, .85) });
      const g = sheet(round(26 * k), 12, (v, u) => { const a = u * TAU, t = v * 4, i = min(3, floor(t)), W = mix(blade[i][0], blade[i + 1][0], t - i), d = mix(blade[i][1], blade[i + 1][1], t - i), y = y0 - .050 - d; return [sin(a) * W, y, max(front(y) + .006, mix(zc + .008, front(y) + .006, smooth(0, .12, d))) + cos(a) * .008]; }, { closed: true, tiles: [8, 22] }); M.put('body', 'cloth', g, { color: own }); }
    if (L.wear === 'bowtie') { band(w.neck - .012, .010, .018, 'cloth', own); const y = w.neck - .040, z = collar[1] + cz + .022; for (const s of [-1, 1]) M.put('body', 'cloth', sheet(round(16 * k), round(22 * k), (v, u) => { const a = u * TAU, h = mix(.018, .058, pow(v, .8)) * (1 - .22 * smooth(.85, 1, v)), pleat = .006 * cos(a * 5) * (1 - v); return [s * (.012 + v * .098), y + cos(a) * (h + pleat) , z + sin(a) * mix(.014, .024, sin(v * Math.PI * .9)) * (v > .97 ? .2 : 1) - v * v * .018]; }, { closed: true, flip: s < 0, tiles: [8, 6] }), { color: own }); M.put('body', 'cloth', box(.036, .046, .040, .013, 4), { at: V(0, y, z + .004), color: tint(own, .8) }); }
    if (L.wear === 'cape') { band(w.neck - .006, .020, .030, 'felt', own); M.put('body', 'metal', ball(20, 14), { at: V(0, w.neck - .022, collar[1] + cz + .022), size: [.026, .026, .014], color: rgb('#D9B45A') }); const b = M.bone('cape', 'root', V(0, w.neck - .02, collar[1] - cz + .01)), o = M.at[b], long = .60, G = (z0, flip) => sheet(round(30 * k), round(60 * k), (v, u) => { const q = u * 2 - 1, spread = mix(1, 1.72, pow(v, .8)), a = q * mix(1.45, 1.30, v), fold = .024 * smooth(.05, .6, v) * cos(q * 15), y = w.neck - .02 - v * long, back = P.box ? .185 : flow(S, tAt(S, y))[3] + .035, R = max((cx + .008) * spread, P.box ? .23 : flow(S, tAt(S, y))[2] + .040), D = max(cz * mix(1, 1.3, v), back) + v * .07 + (bird ? .105 * smooth(0, .25, v) : 0); return [sin(a) * (R + fold), y - .022 * cos(q * 1.4) * v, collar[1] - cos(a) * (D + fold) + z0]; }, { tiles: [40, 34], flip }); M.put(b, 'felt', G(0, true), { color: own }); M.put(b, 'felt', G(.010, false), { color: tint(own, .5) }); }
    if (L.wear === 'backpack') { const zb = P.box ? -.175 : P.fit ? P.fit.back : -flow(S, tAt(S, .64))[3] - .02, y = P.chest.y, z = zb - .085; M.put('body', 'cloth', box(.32, .37, .17, .060, 5), { at: V(0, y, z), color: own }); M.put('body', 'cloth', box(.235, .165, .055, .026, 4), { at: V(0, y - .070, z - .095), color: tint(own, .82) }); M.put('body', 'cloth', box(.300, .125, .175, .050, 4), { at: V(0, y + .128, z - .010), color: tint(own, .82) }); M.put('body', 'soft', tube([[-.045, y + .180, z + .02, .010], [0, y + .228, z + .02, .010], [.045, y + .180, z + .02, .010]], { along: 16, around: 10 }), { color: rgb('#5B4636') }); M.put('body', 'wool', tube([[-.17, y - .215, z, .048], [0, y - .215, z, .050], [.17, y - .215, z, .048]], { along: 20, around: 16, tiles: [8, 8] }), { color: rgb('#EADFC8') });
      for (const s of [-1, 1]) { const x = s * .112, X = (yy) => front(yy, x); M.put('body', 'soft', box(.026, .090, .012, .005, 2), { at: V(s * .062, y + .055, z - .100), color: rgb('#5B4636') }); M.put('body', 'metal', box(.034, .026, .012, .005, 2), { at: V(s * .062, y + .030, z - .107), color: rgb('#D9C08A') });
        if (P.fit) {
          const shoulder = s * cx * .60, low = y - .185, waist = flow(S, tAt(S, low));
          const path = [
            [x, y + .153, zb - .030], [shoulder, w.neck + .010, collar[1] - cz],
            [shoulder, w.neck + .043, collar[1]], [shoulder, w.neck - .003, front(w.neck, shoulder)],
            [x * 1.22, y + .066, X(y + .066)], [x, y, X(y)],
            [x * 1.12, low + .046, front(low + .046, x * 1.12)],
            [s * waist[2] * .90, low, waist[1] + waist[3] * .66],
            [s * (waist[2] + .018), low, waist[1]], [x * 1.38, low, zb]
          ];
          M.put('body', 'cloth', sheet(round(80 * k), 12, (v, u) => {
            const p = flow(path, v), tangent = unit(add(flow(path, v + .001), flow(path, v - .001), -1));
            const across = unit(add(V(1, 0, 0), tangent, -tangent[0])), normal = cross(tangent, across);
            return add(add(p, across, cos(u * TAU) * .027), normal, sin(u * TAU) * .009);
          }, { closed: true, tiles: [3, 42] }), { color: tint(own, .72) });
          continue;
        }
        const path = [[x, y + .16, zb - .03], [x, .885, -.075], [x, .900, .03], [x, .84, X(.84)], [x, .72, X(.72) + .004], [x * 1.12, .60, front(.60, x * 1.12)], [x * 1.75, .53, .06], [x * 1.62, .52, zb]]; M.put('body', 'cloth', sheet(round(48 * k), 10, (v, u) => { const p = flow(path, v), a = u * TAU; return [p[0] + cos(a) * .023, p[1] + (v < .32 ? sin(a) * .008 : 0), p[2] + (v < .32 ? 0 : sin(a) * .008)]; }, { closed: true, tiles: [3, 34] }), { color: tint(own, .72) }); } }
    if (L.mark !== 'none') { const y = P.fit ? P.chest.badge : P.box ? .655 : bird ? .74 : .665, size = P.box ? .135 : .165, up = P.markLeft || L.wear === 'tie' || L.wear === 'scarf' ? bird ? [-.130, y - .085, size * .66] : [-.110, y - .05, size * .72] : [0, y, size], z0 = (X, Y) => front(up[1] + Y, up[0] + X) + (P.box ? .008 : bird ? .030 : 0); M.put('body', 'felt', badge(L.mark, up[2], .016, z0), { at: V(up[0], up[1], 0), color: bird || P.box ? ink : rgb('#FFF9EC') }); }
  }

  function accessories(M, L, r, P) {
    const ink = rgb(paint(L.outfit, COLORS.clay)), light = .3 * ink[0] + .6 * ink[1] + .1 * ink[2], plain = /heron|owl|robot/.test(L.body), own = plain ? ink : tint(ink, light > .35 ? .50 : .62); worn(M, r, L, P, ink, own); hats(M, r, L, P, ink, own); specs(M, r, L, P, ink); faces(M, r, L, P);
  }

  // ---------- movement ----------
  // States last until changed. Reactions pass by themselves.
  const STATES = ['stand', 'walk', 'sit', 'type', 'think', 'talk', 'listen', 'wave', 'cheer', 'slump', 'sip', 'sleep', 'work', 'fish', 'read', 'away'], LASTS = { tap: 1.15, hello: 2.6, party: 3.4, stop: .7, plunge: 3.2, pop: .45 };
  /** Moves a model. `id`, when given, is whose character it is, so two with the same look don't move as one. `frame` returns 11 numbers for each bone (place, turn, size, seen), then the four that bend the neck: turn, nod, tilt and breath. */
  function actor(model, id) {
    const { bones, rig } = model, own = id ? rig.key + '\n' + id : rig.key, N = bones.length, idx = {}, out = new Float32Array(N * 11 + 4), off = (hash(own) % 1000) / 100, w = {}, f = { open: 0, wide: 0, beat: 0, side: 1, from: 0, to: 0, went: -9, next: 3, quiet: 0, nod: -9, drop: 0 }; bones.forEach((b, i) => { idx[b.name] = i; }); for (const s of STATES) w[s] = 0; w.stand = 1; w.seat = 0;
    let react = null, began = -9, events = []; const hopped = { at: -99, y: 0, squash: 0, spin: 0 }, from = { y: 0, squash: 0, spin: 0 }, cheered = { from: null, lap: 0, high: 0, flat: false, soft: 1 }; const wing = rig.arms === 'wing', low = rig.low, high = rig.high, C = low + (high - low) * .35;
    // What makes a body feel alive, kept between frames: springs, where the eyes are, and when it next blinks, glances, shifts its weight or fidgets.
    const rnd = dice(hash(own) ^ 0x5BD1E995), between = (a, b) => a + (b - a) * rnd(), springs = {}, L = { pose: null, at: -99, blink: 0, twice: false, glance: 0, gaze: [0, 0], eye: [0, 0], dart: [0, 0], darts: 0, side: 0, shift: 0, bit: null, began: 0, idle: 0, way: 1, air: false, y: 0 };
    /** A value that follows `to` like a weight on a spring. `hz` is how fast; a `damp` below 1 lets it swing past and settle. */
    const spring = (key, to, hz, damp, dt, still) => { const s = springs[key] || (springs[key] = { x: to, v: 0 }); if (still) { s.x = to; s.v = 0; return to; } const n = max(1, Math.ceil(dt * 90)), h = dt / n, q = TAU * hz; for (let i = 0; i < n; i++) { s.v += (q * q * (to - s.x) - 2 * damp * q * s.v) * h; s.x += s.v * h; } return s.x; };
    const push = (key, v) => { const s = springs[key]; if (s) s.v += v; };
    const place = (name, move = V(), turn = [0, 0, 0, 1], size = [1, 1, 1], seen = 1) => { const i = idx[name]; if (i === undefined) return; const r = bones[i].rest, o = i * 11; out[o] = r[0] + move[0]; out[o + 1] = r[1] + move[1]; out[o + 2] = r[2] + move[2]; out[o + 3] = turn[0]; out[o + 4] = turn[1]; out[o + 5] = turn[2]; out[o + 6] = turn[3]; out[o + 7] = size[0]; out[o + 8] = size[1]; out[o + 9] = size[2]; out[o + 10] = seen; };
    const bend = { turn: 0, nod: 0, tilt: 0, breath: 0, low, high, chest: rig.chest };
    return {
      bend, bones: out,
      /** A reaction: tap, hello, party, stop, plunge or pop. */
      react(name, time) { if (!LASTS[name] || (react === name && name === 'tap' && time - began < .35)) return; // A reaction that cuts in on another takes over where that one was, so a body in the air does not drop or spin round in one frame.
        const on = abs(time - hopped.at) < .1 ? 1 : 0; from.y = hopped.y * on; from.squash = hopped.squash * on; from.spin = (hopped.spin - TAU * Math.round(hopped.spin / TAU)) * on; react = name; began = time; f.met = false; },
      /** What happened since the last call: 'splash' when the beak meets the water, 'rise' when it comes up. */
      events() { const e = events; events = []; return e; },
      /**
       * `pose` is a state, `seated` whether there is a chair, `time` a running clock and `dt` the seconds since the last frame. `still` puts the
       * character in its pose at once. `mouth` is { open 0..1, wide -1..1, stress 0..1 } while a voice is heard. `owner` is how loud the owner
       * speaks, 0..1, and `eye` the direction of whoever looks on, both when known.
       */
      frame({ pose = 'stand', seated = false, time: t = 0, dt = 0, still = false, mouth = null, owner = null, eye = null }) {
        if (react && t - began > LASTS[react]) react = null; const m = still ? null : react, u = m ? t - began : 0, full = m && m !== 'stop' && m !== 'pop', k = (r) => still ? 1 : 1 - exp(-dt * r);
        for (const s of STATES) w[s] += ((s === pose && !full ? 1 : 0) - w[s]) * k(s === 'sleep' ? 2.6 : s === 'walk' ? 12 : 6); w.seat += ((seated ? 1 : 0) - w.seat) * k(9);
        const T = still ? 0 : t + off, n = (a, b) => still ? 0 : sin(T * a) * .6 + sin(T * b + 1.7) * .4, S = (a) => still ? 0 : sin(T * a), ease = (len, a = .3, b = .4) => smooth(0, a, u) * (1 - smooth(len - b, len, u));
        const { walk, think, talk, listen, slump, sip, sleep, fish, read, away } = w, type = max(w.type, w.work), wave = max(w.wave, m === 'hello' ? ease(2.6, .45, .55) : 0), cheer = max(w.cheer, m === 'party' ? ease(3.4) : 0), tap = m === 'tap' ? ease(1.15, .1, .35) : 0, stop = m === 'stop' ? ease(.7, .06, .4) : 0, dive = m === 'plunge' ? smooth(.15, .75, u) * (1 - smooth(1.25, 1.9, u)) : 0, tuck = m === 'plunge' ? smooth(0, .1, u) * (1 - smooth(.14, .34, u)) : 0, buoy = m === 'plunge' ? sin(clamp((u - 1.8) / .9) * Math.PI) : 0;
        const call = max(listen, think, talk), busy = clamp(max(wave, cheer, tap, type, sleep, call, walk, slump, sip, fish, read, dive, away)), wt = m === 'hello' ? u : T;
        if (m === 'plunge' && !f.met && u > .72) { f.met = true; events.push('splash'); } if (m === 'plunge' && f.met && u > 1.42 && f.met !== 'up') { f.met = 'up'; events.push('rise'); } if (!m) f.met = false;
        // The voice: the mouth follows it closely, the body follows its beats. Without a voice, a talking mouth just moves.
        const v = mouth || (talk > .2 ? (still ? { open: .6, wide: 0, stress: 0 } : { open: .75 * abs(sin(T * 9) * sin(T * 3.7)), wide: .4 * sin(T * 5.3), stress: max(0, sin(T * 2.6)) ** 6 }) : { open: 0, wide: 0, stress: 0 });
        f.open += (v.open - f.open) * k(v.open > f.open ? 42 : 26); f.wide += (v.wide - f.wide) * k(18); if (v.stress > .6 && f.beat < .25) f.side = -f.side; f.beat += (v.stress - f.beat) * k(v.stress > f.beat ? 16 : 4.5);
        // A nod when the owner pauses, or now and then when their voice can't be heard.
        if (owner !== null && owner !== undefined) { if (owner > .12) f.quiet = 0; else if ((f.quiet += dt) > .28 && f.quiet - dt <= .28) f.nod = t; } else if (listen > .8 && t - f.nod > 2.3 + 1.2 * sin(t * 1.7)) f.nod = t; const yes = t - f.nod < .75 && !still ? listen * max(0, sin((t - f.nod) / .75 * Math.PI * 1.5)) : 0;
        // Small steps from side to side while talking on its feet.
        if (still || seated) f.from = f.to = 0; else { const free = talk > .6 && rig.steps; if (t - f.went > f.next || (!free && abs(f.to) > .01 && t - f.went > .8)) { f.from = f.to; f.to = free ? (f.to > .02 ? -1 : 1) * mix(.05, .13, (sin(t * 12.9) + 1) / 2) : 0; f.went = t; f.next = 2.6 + 1.6 * abs(sin(t * 7.7)); } } const go = clamp((t - f.went) / .72), moving = abs(f.to - f.from) > .01 && go < 1, look = eye === null || eye === undefined ? 0 : max(-.75, min(.75, Math.atan2(sin(eye), cos(eye)) * .75));

        // Life. A change of state starts with a small dip and a blink. At rest the eyes go first and the head follows, the weight moves from one leg
        // to the other, and now and then it ruffles, stretches or tilts its head. None of this shows a state, and none of it happens when `still`.
        const calm = 1 - busy, roam = still ? 0 : clamp(calm + .45 * talk + .3 * fish + .25 * sip + .22 * listen) * (1 - w.seat * .3); let blink = 0, ruffle = 0, stretch = 0, peek = 0, bu = 0;
        if (still) L.pose = pose; else {
          if (abs(t - L.at) > 20) { L.blink = t + between(.6, 2.4); L.twice = false; L.glance = t + between(1.5, 4); L.gaze = [0, 0]; L.darts = t + 1; L.shift = t + between(3, 7); L.idle = t + between(6, 11); L.bit = null; } L.at = t;
          if (L.pose !== pose) { if (L.pose !== null) { const soft = pose === 'sleep' || pose === 'slump' || pose === 'away'; push('squash', soft ? -.3 : -1.1); if (!soft) L.blink = min(L.blink, t); L.gaze = [0, 0]; L.glance = t + between(1.2, 3); L.bit = null; L.idle = t + between(7, 13); } L.pose = pose; }
          const q = (t - L.blink) / .24; if (q > 1) { L.blink = t + (L.twice ? .07 : between(2.2, 6.2)); L.twice = !L.twice && rnd() < .2; } else if (q > 0) blink = q < .3 ? smooth(0, .3, q) : q < .5 ? 1 : 1 - smooth(.5, 1, q);
          if (t > L.glance) { if (L.gaze[0] || L.gaze[1]) { L.gaze = [0, 0]; L.glance = t + between(2.4, 6.5); } else { L.gaze = [between(.45, .95) * (rnd() < .5 ? -1 : 1), between(-.24, .18)]; L.glance = t + between(.7, 2.3); if (rnd() < .45) L.blink = min(L.blink, t + .03); } }
          if (t > L.darts) { L.dart = [between(-.07, .07), between(-.045, .045)]; L.darts = t + between(.35, 1.6); } for (const i of [0, 1]) L.eye[i] += (L.gaze[i] - L.eye[i]) * k(34);
          if (t > L.shift) { L.side = L.side > 0 ? -1 : L.side < 0 ? (rnd() < .4 ? 0 : 1) : rnd() < .5 ? -1 : 1; L.shift = t + between(4, 10); }
          if (!L.bit && t > L.idle && calm > .9 && w.stand > .9 && !m && !moving) { L.bit = ['ruffle', 'stretch', 'peek'][floor(rnd() * 3)]; L.began = t; L.way = rnd() < .5 ? -1 : 1; if (L.bit === 'peek') L.gaze = [0, 0]; }
          if (L.bit) { const len = { ruffle: 1, stretch: 2.3, peek: 1.9 }[L.bit]; bu = t - L.began; if (bu > len || calm < .6) { L.bit = null; L.idle = t + between(9, 20); } else { const e = (a, b) => smooth(0, a, bu) * (1 - smooth(len - b, len, bu)) * calm; if (L.bit === 'ruffle') ruffle = e(.12, .55); else if (L.bit === 'stretch') stretch = e(.75, .6); else peek = e(.28, .45) * L.way; } }
        }
        const gx = spring('gx', L.gaze[0], 1.5, .8, dt, still) * roam, gy = spring('gy', L.gaze[1], 1.5, .8, dt, still) * roam, ex = still ? 0 : (L.eye[0] * roam - gx) + L.dart[0] * (1 - sleep), ey = still ? 0 : (L.eye[1] * roam - gy) + L.dart[1] * (1 - sleep);
        const lean = spring('lean', L.side * max(calm, .5 * listen) * (1 - w.seat), .9, .75, dt, still);

        // The whole body: hops, a lean, a crouch.
        let y = 0, squash = 0, spin = 0; const hop = (q, h, give = 1) => { if (q <= 0 || q >= 1) return; if (q < .22) squash -= .075 * give * sin(q / .22 * Math.PI); else if (q < .78) { const z = (q - .22) / .56; y += h * 4 * z * (1 - z); squash += .05 * give * (1 - abs(z * 2 - 1)); } else squash -= .065 * give * sin((q - .78) / .22 * Math.PI); };
        if (m === 'tap') hop(u / .8, .16); if (m === 'party') { hop(u / .85, .20); hop((u - .85) / .95, .34); hop((u - 1.85) / .8, .20); const wind = smooth(0, .18, u) * (1 - smooth(.7, 1.06, u)), settle = clamp((u - 1.6) / .6); spin = -.38 * wind + (TAU + .34) * smooth(1.06, 1.60, u) - .34 * settle * settle * (3 - 2 * settle); squash -= .07 * wind; } if (stop) squash -= .03 * sin(clamp(u / .3) * Math.PI); squash -= .09 * tuck; y += .035 * buoy; if (m === 'pop') { const q = sin(u / .45 * Math.PI); squash += .07 * q; }
        if (m) { const e = 1 - smooth(0, .25, u); y += from.y * e; squash += from.squash * e; spin += from.spin * e; } hopped.at = t; hopped.y = y; hopped.squash = squash; hopped.spin = spin;
        // Cheering hops count from the moment it begins. When it ends, a hop in the air is finished and one not yet begun stays on the ground.
        const cheering = !still && !full && pose === 'cheer';
        if (still) cheered.from = null; else if (cheering && cheered.from === null) { cheered.from = t; cheered.lap = -1; }
        if (cheered.from !== null) {
          const q = (t - cheered.from) * 1.05, lap = floor(q);
          if (lap !== cheered.lap) { if (cheering) { cheered.lap = lap; cheered.high = 0; cheered.flat = false; cheered.soft = 1; } else cheered.from = null; }
          if (cheered.from !== null) { if (!cheering && q - lap < .22) cheered.flat = true; if (cheered.flat) { cheered.high = 0; cheered.soft *= 1 - k(6); } else if (cheering) cheered.high = max(cheered.high, w.cheer); hop(q - lap, .2 * cheered.high, cheered.soft); }
        }
        if (y > .004) L.air = true; else if (L.air) { L.air = false; push('squash', -.8); } squash += spring('squash', 0, 2.8, .32, dt, still) + .05 * stretch;
        const pop = m === 'pop' ? 1 + .06 * sin(u / .45 * Math.PI) : 1, stride = S(9.5), bob = walk * abs(still ? 0 : cos(T * 9.5)) * (rig.companion ? .010 : .05) + (moving ? .012 * abs(sin(go * TAU)) : 0), down = -w.seat * rig.sit;
        // What hangs from the body follows it late: `drag` is how fast the body rises or falls, as a spring.
        const speed = still || dt <= 0 ? 0 : clamp((y + bob - L.y) / dt * .22, -.5, .5); L.y = y + bob; const drag = spring('drag', speed, 2.6, .34, dt, still);
        const pitch = spring('pitch', listen * .085 * (1 - w.seat * .5) - stop * .10 - think * .03 + walk * .07 + type * .06 + slump * .09 + fish * .22 + read * .04 - stretch * .06, 2.4, .5, dt, still), puff = 1 + .045 * ruffle, shake = ruffle * sin(bu * 38);
        place('root', V(mix(f.from, f.to, smooth(0, 1, go)) + .022 * lean, y + bob + down, 0), xyz(pitch + talk * .035 * f.beat + dive * 1.02 - .18 * tuck + .05 * buoy, spin + call * look * .30 * (1 - w.seat) + (still ? 0 : 1) * (1 - call) * look * .22 * (1 - w.seat) + talk * .07 * n(.9, .57) + .10 * shake, .014 * n(.7, .43) * (1 - busy) + talk * .022 * n(1.1, .73) + walk * stride * .035 + (moving ? .03 * sin(go * TAU) * sign(f.to - f.from) : 0) - .03 * lean), [(1 - squash * .6) * pop * puff, (1 + squash) * pop, (1 - squash * .6) * pop * puff]);

        // The neck and head.
        bend.breath = still ? 0 : mix(.024 * S(1.9), .032 * S(1.05), sleep) * (1 - away);
        const turn = .42 * gx + (still ? 0 : 1) * (1 - call) * look * .6 + .07 * n(.41, .67) * calm + .12 * peek + type * .13 * S(.9) + sleep * .35 + (listen + talk) * look * .70 + talk * .13 * n(.83, 1.37) + listen * .03 * n(.6, .9) + think * (look * .4 - .42 + .06 * S(.8)) + slump * .18 * S(.8) + fish * .10 * n(.5, .9) + read * .11 * S(.9);
        const nod = .05 * n(.83, 1.31) * calm - .5 * gy - .20 * stretch + walk * .04 * (still ? 0 : sin(T * 19 + .6)) + type * (.24 + .02 * S(5.5)) + sleep * (.40 + .025 * S(1.05)) - .05 * wave - .20 * cheer - .10 * tap + talk * (.13 * f.beat - .05 * f.open + .03 * n(1.7, 2.3)) + .15 * yes - think * (.15 + .03 * S(1.1)) - .12 * stop + slump * .25 + sip * (.05 - .16 * max(0, S(.8))) + fish * .34 + read * (.34 + .02 * S(.45)) + dive * .55 + away * .30;
        const tilt = .1 * n(.53, .29) * calm + .08 * gx + .03 * lean + .24 * peek + .05 * shake + .15 * wave + sleep * .16 + .22 * tap * sin(u * 9) + .10 * cheer * S(7) + listen * (.11 + .03 * S(.7)) + think * .13 + talk * (.07 * n(.97, 1.63) + .06 * f.beat * f.side);
        bend.turn = spring('turn', turn, 3.4, .6, dt, still); bend.nod = spring('nod', nod, 3.4, .6, dt, still); bend.tilt = spring('tilt', tilt, 3, .5, dt, still); const hq = yxz(bend.nod, bend.turn, bend.tilt); place('head', V(0, bend.breath * .35, 0), hq);
        const gape = max(f.open * max(talk, mouth ? 1 : 0), cheer * .75, stop * .3, tap * .4); place('jawTop', V(), qx(-.13 * gape * rig.gape), [1 + .10 * f.wide * talk, 1, 1]); place('jaw', V(0, -rig.drop * gape, 0), qx(.36 * gape * rig.gape), [1 + (rig.lips ? .28 : .10) * f.wide * talk, 1, 1]); place('tongue', V(), qx(-.18 * gape)); place('mouth', V(), qx(rig.mouthTilt), [1 + .30 * f.wide * talk - .25 * gape * (1 - max(0, f.wide)), .13 + .87 * gape, 1]);
        const shut = clamp(max(blink, sleep, away * .7, cheer * .12, tap * .15, slump * .42, stretch * .85)); ['L', 'R'].forEach((s, i) => { const q = rig.lids[i]; if (!q) { place('eye' + s, V(-.012 * think + .028 * ex, .014 * think + .02 * ey, 0), undefined, [1 + .1 * cheer, max(.10, 1 - shut * .92) * (1 - .2 * listen * 0), 1]); return; } place('lid' + s, V(), qmul(q, qx(mix(-.52 - rig.wide + type * .16, 1.16, shut) - .16 * listen - .22 * stop - .10 * talk * f.beat))); place('shine' + s, V(), undefined, undefined, shut < .3 ? 1 : 0); place('eye' + s, V(), qmul(qmul(q, xyz(-.26 * think - .5 * ey, -.30 * think + .55 * ex, 0)), [-q[0], -q[1], -q[2], q[3]])); });

        // Arms or wings. They hang down; x swings them forward, z lifts them to the side.
        for (const s of [-1, 1]) { const mine = s > 0 ? wave : 0, key = max(0, S(9) * s + .6 * S(13)), hand = talk * f.beat * (s === f.side ? 1 : .3), chin = s > 0 ? think : 0, cup = s > 0 ? sip : 0, lift = max(0, S(.8)), rest = wing ? .13 : .16, dir = wing ? 1 : 1.15;
          const ax = spring('ax' + s, -.05 - mine * .25 - type * .98 * dir - hand * .62 - chin * (wing ? 1.28 : 2.05) - listen * .06 - cup * (1.25 + lift * .75) - read * (wing ? .80 : .95) - slump * .35 - w.seat * (1 - busy) * .55 + dive * .9 + stretch * .30, 3.2, .65, dt, still);
          const az = spring('az' + s, rest * (1 - sleep * .6) + cheer * 2.25 + tap * .75 + mine * 2.15 - type * .06 + hand * .42 + talk * .07 + stop * .35 + chin * .10 + dive * .55 + stretch * .50 + ruffle * .20, 3.2, .65, dt, still);
          place(s < 0 ? 'armL' : 'armR', V(0, 0, 0), xyz(ax - type * .10 * key - walk * s * (still ? 0 : sin(T * 9.5 - .45)) * .55, -s * (type * .30 + chin * (wing ? .42 : .55) + cup * .35 + read * .34), s * max(.02, az + .026 * S(1.9) * (1 - sleep * .6) + cheer * .38 * S(17) + tap * .5 * sin(u * 26) + mine * .24 * sin(wt * 10) + .08 * shake - .45 * drag))); }

        // Legs. A sleeping bird stands on one. Seated, both point forward.
        const lift = (s) => moving ? .055 * max(0, sin(clamp(go * 2 - ((f.to > f.from ? 1 : -1) === s ? 0 : 1)) * Math.PI)) : 0; for (const s of [-1, 1]) { const one = s > 0 && rig.oneLeg ? sleep * (1 - w.seat) : 0; place(s < 0 ? 'legL' : 'legR', V(0, max(lift(s), rig.companion && !still ? .026 * walk * max(0, -s * cos(T * 9.5)) : 0), one * .02), qx(-w.seat * 1.45 + walk * s * stride * .62), [1, 1 - one * .48, 1]); }
        const glad = max(cheer, wave, talk * .5, tap); place('tail', V(), rig.wag ? xyz(0, (still ? 0 : S(mix(1.7, 1.9, 0)) * .22 * (1 - glad) + sin(T * 13) * .5 * glad), S(1.1) * .12 + .6 * drag) : xyz(-.10 * f.beat * talk - cheer * .25 * (1 + S(9)) + .9 * drag, .05 * n(.6, 1.1) + .16 * shake - .10 * lean, 0));
        place('cape', V(), qx(.03 + max(0, S(.9)) * .05 + walk * (.42 + .08 * S(7)) + (y > 0 ? y * 1.2 : 0) + w.seat * .1 + max(-.03, .8 * drag))); const spread = .30 + .08 * S(1.3) * (1 - cheer - walk) + (cheer + walk * .6 + tap) * .45 * S(12); place('wingL', V(), qy(spread)); place('wingR', V(), qy(-spread));
        place('ears', V(), qx(spring('ears', .05 * n(1.3, 2.1) - .12 * yes + slump * .3 + sleep * .2 - stop * .2 + .9 * drag + (still ? 0 : clamp(springs.nod.v * .035, -.25, .25)) + .10 * shake - .10 * stretch, 3.2, .3, dt, still))); place('body'); for (const b of rig.fixed) place(b); const o = N * 11; out[o] = bend.turn; out[o + 1] = bend.nod; out[o + 2] = bend.tilt; out[o + 3] = bend.breath; return out;
      },
      /** `frame` as plain numbers, which cross from Swift quickly. An `open` or `owner` below 0, or an `eye` above 9, means not known. */
      step(pose, seated, time, dt, still, open, wide, stress, owner, eye) { return this.frame({ pose, seated, time, dt, still, mouth: open < 0 ? null : { open, wide, stress }, owner: owner < 0 ? null : owner, eye: eye > 9 ? null : eye }); },
    };
  }

  const SIZES = { regular: [1, 1, 1], small: [.86, .84, .86], tall: [.96, 1.13, .96], round: [1.15, .97, 1.13] };
  /** The look as one model. `light` has fewer, larger, simpler feathers, for when several characters move at once. */
  function companion(M, L, fit) {
    const bird = L.body === 'heron', size = fit.radius / 1.42;
    M.bone('body');
    M.bone('head', 'root', fit.head);
    M.bone('jaw', 'head', fit.head);
    M.bone('ears', 'head', fit.head);
    for (const side of ['L', 'R']) {
      M.bone('eye' + side, 'head', fit.head);
      M.bone('lid' + side, 'head', fit.head);
      M.bone('arm' + side);
      M.bone('leg' + side);
    }
    M.lidTurn = [qx(0), qx(0)];
    M.rig = { low: fit.collar[1], high: fit.head[1] + .12, chest: fit.chest[1] };
    leavesFor(M);
    return {
      wear: { neck: fit.collar[1], fat: bird ? .061 : .055, long: .31 },
      fit,
      face: { eye: fit.lenses, size, turn: fit.yaw, width: fit.temple,
              nose: fit.nose[1], muzzle: fit.nose[2], points: fit.sections },
      hat: { y: fit.hat[1], r: fit.hatWidth, top: bird ? fit.height * .914 : fit.height },
      chest: { y: fit.chest[1], badge: fit.chest[1] - (/bear|dog|rabbit/.test(L.body) ? .087 : bird ? .004 : .022) }, tones: tonesOf(paint(L.color, COLORS.slate)),
      rig: { arms: bird ? 'wing' : 'arm', sit: .008, companion: true },
      markLeft: L.wear === 'scarf' || L.wear === 'tie'
    };
  }

  function build(look, { light = false, fit = null } = {}) {
    const L = { body: 'heron', color: 'slate', outfit: 'clay', skin: 's2', hair: 'short', hat: 'none', glasses: 'none', face: 'none', wear: look && look.body && look.body !== 'heron' ? 'none' : 'scarf', mark: 'none', build: 'regular', ...look }, M = new Model(light), r = dice(7); // A look from a newer app may name something this one can't draw.
    if (!Object.hasOwn(BUILD, L.body)) L.body = 'heron'; if (!Object.hasOwn(MARK, L.mark)) L.mark = 'none'; if (!Object.hasOwn(SKINS, L.skin)) L.skin = 's2'; if (!Object.hasOwn(SIZES, L.build)) L.build = 'regular';
    M.spine = (points, low, high) => { const c = V(0, low - .02 + (high - .06 - (low - .02)) * .35, 0); M.rig = { low: low - .02, high: high - .06, chest: mix(points[0][0], low, .62), points }; M.bone('body', 'root'); M.bone('head', 'root', c); };
    const P = fit ? companion(M, L, fit) : BUILD[L.body](M, L, r);
    accessories(M, fit ? { ...L, ...fit.taken } : L, r, P);
    const rig = { key: JSON.stringify(L), low: M.rig.low, high: M.rig.high, chest: M.rig.chest, lids: M.lidTurn || [], mouthTilt: M.mouthTilt || 0, arms: 'wing', gape: 1, drop: 0, lips: false, steps: true, oneLeg: true, wag: false, sit: .13, wide: 0, fixed: [], ...P.rig };
    const result = M.done({ rig, look: L, stretch: SIZES[L.build], hand: P.hand, eye: P.face.eye[0][1] });
    if (fit) {
      result.top = max(result.top, fit.top);
      result.wide = max(result.wide, fit.width);
    }
    return result;
  }

  /** Where a camera looks for a portrait (head and shoulders), a call (waist up) or the whole of a model: the middle, and the size to fit. */
  function framing(model, kind = 'portrait') { const [sx, sy] = model.stretch, top = model.top * sy, low = kind === 'full' ? 0 : kind === 'call' ? .50 * sy : (model.eye - .50) * sy, high = top + (kind === 'full' ? .06 : .05); return { y: (low + high) / 2, height: high - low, width: (kind === 'portrait' ? max(.80, model.wide * 2 + .06) : max(1.05, model.wide * 2 + .1)) * sx }; }

  return { build, actor, framing, MATERIALS, STATES, REACTIONS: Object.keys(LASTS), COLORS, SKINS };
})();
if (typeof globalThis !== 'undefined') globalThis.HeronCharacters = HeronCharacters;
