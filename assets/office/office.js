// The office: every agent as a small 3D character who is seen doing what the agent is really doing.
//
// Loaded only when a 3D character is shown, after three.min.js (which defines `HeronThree`), characters.js and
// figure.js (which draw the characters). Everything
// here is drawn from code, its small surface textures and the view from the window too: there are no models,
// pictures or fonts to fetch. The page tells the office
// what each agent is doing (`GET /api/office`); the office never decides that itself.
//
// Cost: nothing runs unless the office is on screen. It draws 60 frames a second while something is
// moving across the room, 30 otherwise, and with reduced motion only when something changed.
(() => {
  'use strict';
  const T = globalThis.HeronThree, figures = globalThis.HeronFigures;

  // ---------- looks ----------
  // The keys here are the ones src/looks.rs accepts. Gold and violet are left out on purpose: in Heron
  // they mean "waiting for you" and "outside content".
  const COLORS = { slate: '#3F7CAC', sky: '#8FC1E3', lagoon: '#2F9A93', reed: '#74A552', rose: '#D66F94', clay: '#CC7650', cream: '#EFE4D2', night: '#3A4656' };
  const SKINS = { s1: '#F6D7C0', s2: '#E6B48F', s3: '#C68B62', s4: '#96613F', s5: '#5F3B28' };
  const OPTIONS = {
    body: ['heron', 'robot', 'cat', 'person', 'dog', 'fox', 'bear', 'rabbit', 'owl', 'dragon', 'frog'], color: Object.keys(COLORS), outfit: Object.keys(COLORS), skin: Object.keys(SKINS),
    hair: ['short', 'long', 'curly', 'bun', 'spiky', 'bald'],
    hat: ['none', 'cap', 'beanie', 'headphones', 'party', 'flower', 'tophat', 'crown', 'wizard', 'cowboy', 'hardhat', 'chef', 'graduate', 'santa'],
    glasses: ['none', 'round', 'shades', 'goggles', 'monocle', 'eyepatch'], face: ['none', 'moustache', 'beard', 'blush', 'freckles'],
    wear: ['none', 'scarf', 'tie', 'bowtie', 'cape', 'backpack'], mark: ['none', 'star', 'heart', 'bolt', 'moon', 'leaf'], build: ['regular', 'small', 'tall', 'round'],
    desk: ['plant', 'lamp', 'mug', 'books', 'duck'],
  };
  const DEFAULT = { body: 'heron', color: 'slate', outfit: 'clay', skin: 's2', hair: 'short', hat: 'none', glasses: 'none', face: 'none', wear: 'none', mark: 'none', build: 'regular', desk: 'plant' };
  /** A colour is a name from the list, or any `#rrggbb` the owner asked for. */
  const paintOf = (c, other) => (Object.hasOwn(COLORS, c) && COLORS[c]) || (/^#[0-9a-f]{6}$/i.test(c) ? c : other);
  const INK = '#1E2731', WHITE = '#F7F5F0', BEAK = '#D9743A', GOLD = '#E3A81C', VIOLET = '#8E78C8', RED = '#C8473B', GREEN = '#3FA277';

  // ---------- surfaces ----------
  // What a part is made of, carried by each of its points so that a room stays a few draw calls.
  const PLAIN = 0, BOARDS = 1, WOOD = 2, PLASTER = 3, CLOTH = 4, STONE = 5, METAL = 6;
  /** One small picture that repeats without a seam, made once: red is wood grain, green is plaster, blue is woven cloth. */
  let grain = null;
  function detail() {
    if (grain) return grain;
    const N = 256, e = document.createElement('canvas'); e.width = e.height = N; const c = e.getContext('2d'), img = c.createImageData?.(N, N);
    const rand = (x, y) => { const n = Math.sin(x * 127.1 + y * 311.7) * 43758.5453; return n - Math.floor(n); };
    /** Smooth noise with `a` by `b` cells across the picture. */
    const noise = (x, y, a, b) => { const u = x / N * a, v = y / N * b, i = Math.floor(u), j = Math.floor(v), f = u - i, g = v - j, s = f * f * (3 - 2 * f), t = g * g * (3 - 2 * g), at = (p, q) => rand(p % a, q % b); return (at(i, j) * (1 - s) + at(i + 1, j) * s) * (1 - t) + (at(i, j + 1) * (1 - s) + at(i + 1, j + 1) * s) * t; };
    if (img?.data) {
      for (let y = 0; y < N; y++) for (let x = 0; x < N; x++) {
        const k = (y * N + x) * 4, bend = noise(x, y, 3, 5), ring = Math.abs(Math.sin((y / N * 11 + bend * 2.2) * Math.PI));
        const wood = 0.2 + ring ** 0.35 * 0.34 + noise(x, y, 5, 64) * 0.26 + noise(x, y, 24, 128) * 0.14;
        const plaster = noise(x, y, 8, 8) * 0.34 + noise(x, y, 32, 32) * 0.33 + noise(x, y, 96, 96) * 0.33;
        const over = (Math.floor(x / 8) + Math.floor(y / 8)) & 1, thread = Math.sin(((over ? y : x) % 8 + 0.5) / 8 * Math.PI), cloth = 0.18 + thread * 0.52 + noise(x, y, 64, 64) * 0.3;
        img.data[k] = wood * 255; img.data[k + 1] = plaster * 255; img.data[k + 2] = cloth * 255; img.data[k + 3] = 255;
      }
      c.putImageData(img, 0, 0);
    }
    grain = new T.CanvasTexture(e); grain.wrapS = grain.wrapT = T.RepeatWrapping; grain.anisotropy = 8; return grain;
  }
  /** What a room's surfaces know about the room: where its walls are and what comes in at the windows. Off a room, none of it applies. */
  const surroundings = (room = [0, 0, 0], glow = '#000000', panes = []) => ({
    uRoom: { value: new T.Vector3(...room) }, uGlow: { value: new T.Color(glow) }, uShade: { value: panes.length ? 1 : 0 },
    uPanes: { value: Array.from({ length: 8 }, (_, i) => new T.Vector2(...(panes[i] || [99, 99]))) },
  });
  const OUTDOORS = () => surroundings();
  // Toward the sun or the moon, out through the windows. The Mac office uses the same way (`windowSun`).
  const WINDOW_SUN = [-0.439, 0.643, -0.628];
  function shaded(shader) {
    shader.vertexShader = 'attribute float surf; varying float vSurf; varying vec3 vObj, vObjN, vAt, vOut;\n' + shader.vertexShader
      .replace('#include <begin_vertex>', '#include <begin_vertex>\n vSurf = surf; vObj = position; vObjN = normal; vAt = (modelMatrix * vec4(position, 1.0)).xyz; vOut = normalize(mat3(modelMatrix) * normal);');
    shader.fragmentShader = `uniform sampler2D uDetail; uniform vec3 uRoom, uGlow; uniform vec2 uPanes[8]; uniform float uShade;
      varying float vSurf; varying vec3 vObj, vObjN, vAt, vOut; float heronHeight, heronRough;\n` + shader.fragmentShader
      .replace('#include <color_fragment>', `#include <color_fragment>
        {
          int s = int(vSurf + 0.5); vec3 a = abs(vObjN); vec2 p = a.y > max(a.x, a.z) ? vObj.xz : (a.x > a.z ? vObj.zy : vObj.xy);
          float d = 0.5, amount = 0.0; heronHeight = 0.0; heronRough = 0.78;
          if (s == 1) {
            // Floor boards: each one its own shade, its grain from its own place in the picture, and a butt joint now and then.
            float board = floor((vObj.z - uRoom.y) * uRoom.z), own = fract(sin(board * 91.7) * 4375.85), run = vObj.x * 0.42 + own * 7.0;
            d = texture2D(uDetail, vec2(run, vObj.z * 1.7 + own)).r; amount = 0.34; heronHeight = d * 0.003; heronRough = 0.5 + d * 0.2;
            diffuseColor.rgb *= 0.93 + own * 0.14; if (a.y > 0.5 && fract(run * 0.9) < 0.004) diffuseColor.rgb *= 0.72;
          } else if (s == 2) { d = texture2D(uDetail, p * vec2(0.6, 2.1)).r; amount = 0.26; heronHeight = d * 0.002; heronRough = 0.56; }
          else if (s == 3) { d = texture2D(uDetail, p * 0.4).g; amount = 0.09; heronHeight = d * 0.005; heronRough = 0.95; }
          else if (s == 4) { d = texture2D(uDetail, p * 1.5).b * 0.65 + texture2D(uDetail, p * 0.45).g * 0.35; amount = 0.36; heronHeight = d * 0.012; heronRough = 1.0; }
          else if (s == 5) { d = texture2D(uDetail, p * 0.85).g; amount = 0.34; heronHeight = d * 0.009; heronRough = 0.7; }
          else if (s == 6) heronRough = 0.42;
          else { d = texture2D(uDetail, p * 1.3).g; amount = 0.06; }
          diffuseColor.rgb *= 1.0 + (d - 0.5) * amount;
        }`)
      .replace('#include <roughnessmap_fragment>', 'float roughnessFactor = heronRough;')
      .replace('#include <normal_fragment_maps>', `#include <normal_fragment_maps>
        {
          vec3 sx = dFdx(-vViewPosition), sy = dFdy(-vViewPosition), r1 = cross(sy, normal), r2 = cross(normal, sx); float det = dot(sx, r1);
          normal = normalize(abs(det) * normal - sign(det) * (dFdx(heronHeight) * r1 + dFdy(heronHeight) * r2));
        }`)
      .replace('#include <opaque_fragment>', `
        if (uShade > 0.5) {
          // Less light reaches into the corners and along the foot of a wall.
          float left = max(vAt.x - uRoom.x, 0.0), back = max(vAt.z - uRoom.y, 0.0), shut = 1.0;
          if (vOut.y > 0.7 && vAt.y < 0.2) shut = (1.0 - 0.34 * exp(-back * 3.2)) * (1.0 - 0.34 * exp(-left * 3.2));
          else if (abs(vOut.y) < 0.5) {
            if (back < 0.25 || left < 0.25) shut = 1.0 - 0.2 * exp(-max(vAt.y, 0.0) * 3.5);
            if (back < 0.25 && vOut.z > 0.5) shut *= 1.0 - 0.2 * exp(-left * 2.4);
            if (left < 0.25 && vOut.x > 0.5) shut *= 1.0 - 0.2 * exp(-back * 2.4);
          }
          outgoingLight *= shut;
          // Sun through the panes: from each point, does the way to the sun leave through one? So it lies across floor, rugs and desks alike.
          vec3 sun = vec3(${WINDOW_SUN.join(', ')}); float reach = (vAt.z - uRoom.y) / -sun.z; vec2 hit = vAt.xy + sun.xy * reach; float soft = 0.03 + 0.025 * max(reach, 0.0), pane = 0.0;
          for (int i = 0; i < 8; i++) pane = max(pane, smoothstep(uPanes[i].x - soft, uPanes[i].x + soft, hit.x) * (1.0 - smoothstep(uPanes[i].y - soft, uPanes[i].y + soft, hit.x)));
          pane *= smoothstep(1.06 - soft, 1.06 + soft, hit.y) * (1.0 - smoothstep(2.45 - soft, 2.45 + soft, hit.y)) * step(0.0, reach);
          outgoingLight += diffuseColor.rgb * uGlow * clamp(dot(vOut, sun), 0.0, 1.0) * pane;
        }
        #include <opaque_fragment>`);
  }

  /** A soft dark patch, for where something rests on something else. */
  let patch = null;
  function shadeSheet(w, d, strength) {
    if (!patch) {
      const N = 64, e = document.createElement('canvas'); e.width = e.height = N; const c = e.getContext('2d'), img = c.createImageData?.(N, N);
      if (img?.data) { for (let y = 0; y < N; y++) for (let x = 0; x < N; x++) { const u = Math.max(0, Math.abs((x + 0.5) / N * 2 - 1) - 0.45) / 0.55, v = Math.max(0, Math.abs((y + 0.5) / N * 2 - 1) - 0.45) / 0.55, t = Math.max(0, 1 - Math.hypot(u, v)); img.data[(y * N + x) * 4 + 3] = t * t * (3 - 2 * t) * 255; } c.putImageData(img, 0, 0); }
      patch = new T.CanvasTexture(e);
    }
    const m = new T.Mesh(new T.PlaneGeometry(w, d), new T.MeshBasicMaterial({ color: '#000000', map: patch, transparent: true, opacity: strength, depthWrite: false }));
    m.rotation.x = -Math.PI / 2; m.raycast = () => {}; return m;
  }

  // ---------- building ----------
  // Shapes are collected with their colour and joined into one mesh, so a whole room is one draw call.
  class Shape {
    constructor() { this.parts = []; this.surf = PLAIN; }
    add(geo, color, x = 0, y = 0, z = 0, rx = 0, ry = 0, rz = 0, sx = 1, sy = sx, sz = sx) {
      const g = geo.index ? geo.toNonIndexed() : geo; g.deleteAttribute('uv');
      g.applyMatrix4(new T.Matrix4().compose(new T.Vector3(x, y, z), new T.Quaternion().setFromEuler(new T.Euler(rx, ry, rz)), new T.Vector3(sx, sy, sz)));
      const c = new T.Color(color), n = g.attributes.position.count, a = new Float32Array(n * 3);
      for (let i = 0; i < n; i++) { a[i * 3] = c.r; a[i * 3 + 1] = c.g; a[i * 3 + 2] = c.b; }
      g.setAttribute('color', new T.BufferAttribute(a, 3)); g.setAttribute('surf', new T.BufferAttribute(new Float32Array(n).fill(this.surf), 1)); this.parts.push(g); return this;
    }
    box(w, h, d, color, x, y, z, r = 0.04, rx, ry, rz) { return this.add(new T.RoundedBoxGeometry(w, h, d, 2, Math.min(r, w / 2.01, h / 2.01, d / 2.01)), color, x, y, z, rx, ry, rz); }
    cyl(r1, r2, h, color, x, y, z, rx, ry, rz, n = 24) { return this.add(new T.CylinderGeometry(r1, r2, h, n), color, x, y, z, rx, ry, rz); }
    ball(r, color, x, y, z, sx, sy, sz) { return this.add(new T.SphereGeometry(r, 24, 18), color, x, y, z, 0, 0, 0, sx, sy, sz); }
    pill(r, len, color, x, y, z, rx, ry, rz) { return this.add(new T.CapsuleGeometry(r, len, 6, 16), color, x, y, z, rx, ry, rz); }
    cone(r, h, color, x, y, z, rx, ry, rz) { return this.add(new T.ConeGeometry(r, h, 20), color, x, y, z, rx, ry, rz); }
    ring(r, t, color, x, y, z, rx, ry, rz, arc) { return this.add(new T.TorusGeometry(r, t, 10, 32, arc), color, x, y, z, rx, ry, rz); }
    mesh(mat, shadow = true) { const m = new T.Mesh(T.mergeGeometries(this.parts), mat); this.parts.forEach(p => p.dispose()); m.castShadow = shadow; m.receiveShadow = true; return m; }
  }
  const clay = (around = OUTDOORS()) => {
    const m = new T.MeshStandardMaterial({ vertexColors: true, roughness: 0.78, metalness: 0 });
    m.onBeforeCompile = s => { Object.assign(s.uniforms, around, { uDetail: { value: detail() } }); shaded(s); }; m.customProgramCacheKey = () => 'heron-room'; return m;
  };
  const shade = (c, by) => '#' + new T.Color(c).offsetHSL(0, 0, by).getHexString();
  const dispose = o => o.traverse(n => { n.userData.free?.(); if (n.userData.kept) return; n.geometry?.dispose(); if (n.material) for (const m of [n.material].flat()) { m.map?.dispose(); m.dispose(); } });
  const damp = (a, b, k, dt) => b + (a - b) * Math.exp(-k * dt);
  const turn = (a, b, k, dt) => a + Math.atan2(Math.sin(b - a), Math.cos(b - a)) * (1 - Math.exp(-k * dt));
  const hash = s => { let h = 2166136261; for (const c of String(s)) h = Math.imul(h ^ c.charCodeAt(0), 16777619); return h >>> 0; };

  /** A flat piece 45 mm thick, between two lines of points: `pairs` is [[one side, the other], …] along it. */
  function plate(pairs, k = 1) {
    let area = 0; pairs.forEach(([a, b], i) => { const [d, c] = pairs[i + 1] || [a, b]; area += (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]) + (c[0] - a[0]) * (d[1] - a[1]) - (c[1] - a[1]) * (d[0] - a[0]); }); if (area < 0) pairs = pairs.map(([a, b]) => [b, a]);
    const at = [], line = [...pairs.map(p => p[0]), ...pairs.map(p => p[1]).reverse()], tri = (a, b, c) => at.push(...a, ...b, ...c), up = ([x, y], z) => [x * k, y * k, z];
    for (let i = 1; i < pairs.length; i++) { const [a, b] = pairs[i - 1], [d, c] = pairs[i]; tri(up(a, 0.015), up(b, 0.015), up(c, 0.015)); tri(up(a, 0.015), up(c, 0.015), up(d, 0.015)); tri(up(a, -0.03), up(c, -0.03), up(b, -0.03)); tri(up(a, -0.03), up(d, -0.03), up(c, -0.03)); }
    line.forEach((a, i) => { const b = line[(i + 1) % line.length]; tri(up(a, 0.015), up(b, -0.03), up(b, 0.015)); tri(up(a, 0.015), up(a, -0.03), up(b, -0.03)); });
    const g = new T.BufferGeometry(); g.setAttribute('position', new T.BufferAttribute(new Float32Array(at), 3)); g.computeVertexNormals(); return g;
  }
  /** What is on a chest, or on a wizard's hat. */
  function emblem(s, kind, color, x, y, z, tilt = -0.12) {
    const many = (n, f) => Array.from({ length: n + 1 }, (_, i) => f(i / n)), turn = Math.PI * 2, arc = (r, a, x = 0) => [x + Math.cos(a) * r, Math.sin(a) * r];
    const put = (pairs, k = 1) => s.add(plate(pairs, k * 1.2), color, x, y, z + 0.012, tilt);
    if (kind === 'star') put(Array.from({ length: 11 }, (_, i) => { const r = i % 2 ? 0.036 : 0.085, a = i / 10 * turn; return [[0, 0], [-Math.sin(a) * r, Math.cos(a) * r]]; }));
    if (kind === 'heart') put(many(18, q => { const a = q * Math.PI, w = 16 * Math.sin(a) ** 3, h = 13 * Math.cos(a) - 5 * Math.cos(2 * a) - 2 * Math.cos(3 * a) - Math.cos(4 * a); return [[-w, h], [w, h]]; }), 0.0048);
    if (kind === 'bolt') { put([[[0.0, 0.09], [0.04, 0.09]], [[-0.05, -0.012], [0.012, 0.0]]]); put([[[-0.012, 0.012], [0.052, 0.022]], [[-0.025, -0.09], [-0.024, -0.09]]]); }
    if (kind === 'moon') put(many(20, q => [arc(0.08, 0.85 + q * 4.58), arc(0.062, 1.13 + q * 4.02, 0.034)].reverse()));
    if (kind === 'leaf') { put(many(12, q => { const w = Math.sin(q * Math.PI) * 0.052; return [[-w, -0.07 + q * 0.16], [w, -0.07 + q * 0.16]]; })); s.box(0.014, 0.06, 0.02, color, x, y - 0.1, z + 0.026, 0.004, tilt); }
  }

  // ---------- a character ----------
  // Drawn by figure.js from the shapes and the movement in characters.js, which the Mac and iPhone apps use too.
  // Here it is about 1.3 tall, facing +z, with its feet at 0.
  const TALL = 0.76;
  /** `kind` of `tick` is a state of characters.js: stand, walk, sit, type, think, talk, wave, cheer, slump, sip, listen, sleep. */
  function character(look, { light = true, env = null, shadows = true } = {}) {
    const f = figures.make({ ...DEFAULT, ...look }, { light, env, shadows }), root = new T.Group(); f.root.scale.setScalar(TALL); root.add(f.root); root.userData.free = f.dispose;
    return { root, model: f.model, tick: (pose, seated, time, dt, still) => f.frame({ pose, seated, time, dt, still }) };
  }

  /** The small thing an agent keeps on its desk. */
  function trinket(kind) {
    const s = new Shape();
    if (kind === 'lamp') s.cyl(0.09, 0.1, 0.03, INK, 0, 0.015, 0).cyl(0.014, 0.014, 0.32, INK, 0, 0.17, 0, 0, 0, 0.2).cone(0.12, 0.13, COLORS.clay, 0.02, 0.35, 0, 0, 0, -0.5);
    else if (kind === 'mug') s.cyl(0.065, 0.055, 0.12, WHITE, 0, 0.06, 0).cyl(0.055, 0.055, 0.01, '#5B3A29', 0, 0.118, 0).ring(0.038, 0.012, WHITE, 0.075, 0.06, 0);
    else if (kind === 'books') s.box(0.26, 0.055, 0.19, COLORS.lagoon, 0, 0.028, 0, 0.012).box(0.23, 0.05, 0.17, COLORS.cream, 0.01, 0.08, 0, 0.012, 0, 0.2).box(0.24, 0.045, 0.17, COLORS.rose, 0, 0.128, 0, 0.012, 0, -0.12);
    else if (kind === 'duck') s.ball(0.085, '#F3E27A', 0, 0.07, 0, 1.1, 0.8, 1).ball(0.058, '#F3E27A', 0.05, 0.155, 0).cone(0.022, 0.05, BEAK, 0.115, 0.15, 0, 0, 0, -Math.PI / 2).ball(0.009, INK, 0.09, 0.17, 0.032).ball(0.009, INK, 0.09, 0.17, -0.032);
    else { s.cyl(0.075, 0.055, 0.12, COLORS.clay, 0, 0.06, 0); for (let i = 0; i < 7; i++) s.add(new T.SphereGeometry(0.07, 10, 8), i % 2 ? '#5E9A56' : '#79B268', Math.cos(i * 0.9) * 0.055, 0.19 + (i % 3) * 0.03, Math.sin(i * 0.9) * 0.055, Math.sin(i) * 0.6, 0, Math.cos(i) * 0.6, 0.45, 1.25, 0.45); }
    return s.mesh(clay());
  }

  // ---------- the room ----------
  // room.js says what stands where, as the owner arranged it, and gives the shapes. Here they are drawn.
  const LIGHT = { day: { hemi: ['#F2F6FF', '#D9C6AE', 1.65], sun: ['#FFEFD6', 1.9], seen: 0.72 }, night: { hemi: ['#C3D0E6', '#5A4E4C', 1.7], sun: ['#B9CCF2', 0.95], seen: 0.32 } }, SIZE = 1.22, LAMPS = 6;
  const flagShape = (w, h) => { const g = new T.BufferGeometry(); g.setAttribute('position', new T.BufferAttribute(new Float32Array([-w / 2, 0, 0, 0, -h, 0, w / 2, 0, 0, w / 2, 0, 0, 0, -h, 0, -w / 2, 0, 0]), 3)); g.computeVertexNormals(); return g; };
  /** Which of the room's colours mean wood, cloth and metal, read off a desk as room.js gives it. */
  function materialsOf(plan, night) { const d = R3.piece(plan, { kind: 'desk', turn: 0 }, night).parts; if (d.length < 5) return null; return { wood: d[0][4], woodD: d[1][4], metal: d[2][4], cloth: d[4][4] }; }
  const SOFT = ['sofa', 'armchair', 'beanbag', 'rug', 'carpet', 'stripes', 'mat'], colorOf = (kind, v) => kind === 'box' || kind === 'cyl' ? v[3] : kind === 'ball' || kind === 'egg' || kind === 'dome' ? v[1] : v[2];
  /** What one part of a piece of furniture, or of the room itself, is made of. */
  function madeOf(piece, part, M) {
    const [kind, ...v] = part, c = colorOf(kind, v), isWood = M && (c === M.wood || c === M.woodD);
    if (piece.kind === 'shell') {
      if (kind !== 'box') return PLAIN;
      if (v[1] === 0.34) return WOOD;
      if ((v[1] === 0.04 || v[1] === 0.044) && v[5] === 0) return { planks: BOARDS, carpet: CLOTH }[piece.floor] ?? STONE;
      return c === M?.metal ? METAL : { brick: STONE, logs: WOOD }[piece.wall] ?? PLASTER;
    }
    if (SOFT.includes(piece.kind)) return isWood && kind === 'cyl' ? WOOD : CLOTH;
    if (isWood || ['wood', 'woodD'].includes(R3.KINDS[piece.kind]?.tint) && c === colorOf(piece.parts[0][0], piece.parts[0].slice(1))) return WOOD;
    if (M && c === M.cloth || piece.kind === 'table' && kind === 'cyl' && v[0] > 1.5) return CLOTH;
    return M && c === M.metal ? METAL : PLAIN;
  }
  /** Finer work than room.js gives, added only to how the browser draws it: cushions, feet, shelf boards and cupboard doors. */
  function finish(piece, M) {
    const first = piece.parts[0]; if (!first || !M) return [];
    const c = colorOf(first[0], first.slice(1)), soft = shade(c, 0.025), box = (w, h, d, color, x, y, z, r = 0.012, rx = 0) => ['box', w, h, d, color, x, y, z, r, rx, 0, 0], peg = (x, z) => ['cyl', 0.035, 0.022, 0.1, M.woodD, x, 0.05, z, 0, 0, 0, 10];
    if (piece.kind === 'sofa') return [...[-0.87, 0, 0.87].flatMap(x => [box(0.845, 0.08, 0.62, soft, x, 0.372, 0.11, 0.039), box(0.845, 0.36, 0.14, soft, x, 0.6, -0.25, 0.068, -0.12)]), ...[-1.38, 1.38].flatMap(x => [peg(x, -0.32), peg(x, 0.32)])];
    if (piece.kind === 'armchair') return [box(0.6, 0.08, 0.62, soft, 0, 0.372, 0.08, 0.039)];
    if (piece.kind === 'shelf') return [0.185, 0.715, 1.245].map(y => box(1.46, 0.035, 0.13, shade(c, 0.07), 0, y, 0.18, 0.008));
    if (piece.kind === 'coffee') return [-0.37, 0.37].flatMap(x => [box(0.69, 0.68, 0.02, shade(c, 0.04), x, 0.43, 0.275, 0.008), box(0.025, 0.14, 0.02, M.metal, x - Math.sign(x) * 0.27, 0.56, 0.292, 0.008)]);
    return [];
  }
  function solid(piece, shadow, M, around) {
    const s = new Shape(), dome = (r, c, x, y, z, sy) => s.add(new T.SphereGeometry(r, 24, 10, 0, Math.PI * 2, 0, Math.PI / 2), c, x, y, z, 0, 0, 0, 1, sy, 1);
    for (const part of [...piece.parts, ...finish(piece, M)]) { const [kind, ...v] = part; s.surf = madeOf(piece, part, M); if (kind === 'egg') s.add(new T.SphereGeometry(v[0], 14, 10), ...v.slice(1)); else if (kind === 'dome') dome(...v); else if (kind === 'flag') s.add(flagShape(v[0], v[1]), ...v.slice(2)); else if (kind === 'box' && Math.min(v[0], v[1], v[2]) < 0.05) s.add(new T.BoxGeometry(v[0], v[1], v[2]), v[3], v[4], v[5], v[6], v[8], v[9], v[10]); else s[kind](...v); }
    return s.mesh(clay(around), shadow);
  }
  /** The soft shade under a piece that stands on the floor, sized to what of it rises from the floor. */
  function standShade(mesh, piece) {
    if (piece.wall || ['rug', 'carpet', 'stripes', 'mat', 'pond'].includes(piece.kind)) return null;
    const p = mesh.geometry.attributes.position, low = [Infinity, Infinity], high = [-Infinity, -Infinity];
    if (piece.kind === 'table') { low[0] = low[1] = -1.25; high[0] = high[1] = 1.25; }
    else for (let i = 0; i < p.count; i++) if (p.getY(i) > 0.08) [p.getX(i), p.getZ(i)].forEach((v, k) => { low[k] = Math.min(low[k], v); high[k] = Math.max(high[k], v); });
    if (!(high[0] > low[0])) return null;
    const m = shadeSheet(high[0] - low[0] + 0.42, high[1] - low[1] + 0.42, 0.3); m.position.set((low[0] + high[0]) / 2, 0.043 / (piece.scale || 1), (low[1] + high[1]) / 2); return m;
  }
  /** One of room.js's flat drawings, on a canvas. */
  function drawn(list, w, h, k = 1) {
    const e = document.createElement('canvas'), c = e.getContext('2d'); e.width = w * k; e.height = h * k; c.scale(k, k); const path = at => { c.beginPath(); for (let i = 0; i < at.length; i += 2) c.lineTo(at[i], at[i + 1]); };
    for (const [kind, a, b, ...v] of list) { c.globalAlpha = 1; if (kind === 'fade') { const g = c.createLinearGradient(0, 0, 0, h); g.addColorStop(0, a); g.addColorStop(1, b); c.fillStyle = g; c.fillRect(0, 0, w, h); } else if (kind === 'line') { c.strokeStyle = a; c.lineWidth = b; c.lineCap = c.lineJoin = 'round'; path(v[0]); c.stroke(); } else { c.fillStyle = a; c.globalAlpha = b; if (kind === 'disc') { c.beginPath(); c.arc(v[0], v[1], v[2], 0, 7); } else path(v[0]); c.fill(); } }
    const map = new T.CanvasTexture(e); map.colorSpace = T.SRGBColorSpace; map.anisotropy = 4; return map;
  }
  const lit = (geo, color, more = {}) => new T.Mesh(geo, new T.MeshBasicMaterial({ color, ...more })), faint = { transparent: true, opacity: 0, depthWrite: false };
  const heartShape = w => { const at = Array.from({ length: 61 }, (_, i) => { const a = i / 60 * Math.PI * 2, k = w / 34; return new T.Vector3(16 * Math.sin(a) ** 3 * k, (13 * Math.cos(a) - 5 * Math.cos(2 * a) - 2 * Math.cos(3 * a) - Math.cos(4 * a)) * k, 0); }); return new T.TubeGeometry(new T.CatmullRomCurve3(at.slice(0, -1), true), 80, 0.022, 8, true); };
  /** What moves or glows in a piece. Each returns `tick(t, still)`, or nothing when it never changes. */
  const LIVE = {
    water(g, o, night) {
      const m = new T.Mesh(new T.CircleGeometry(1, 48), new T.MeshStandardMaterial({ color: night ? '#2F6A86' : '#6FBBD3', roughness: 0.12, metalness: 0.1 })); m.rotation.x = -Math.PI / 2; m.scale.set(o.w, o.d, 1); m.position.set(o.x, o.y, o.z); m.receiveShadow = true; g.add(m);
      const rings = [0, 1, 2].map(() => { const r = lit(new T.RingGeometry(0.94, 1, 48), '#FFFFFF', faint); r.rotation.x = -Math.PI / 2; r.position.set(o.x - 0.2, o.y + 0.007, o.z - 0.1); g.add(r); return r; });
      return (t, still) => { if (!still) rings.forEach((r, i) => { const k = (t / 4.5 + i / 3) % 1; r.scale.set(0.08 + k * 0.72, 0.05 + k * 0.48, 1); r.material.opacity = 0.5 * (1 - k); }); };
    },
    steam(g, o) { const puffs = [0, 1, 2].map(() => { const m = lit(new T.SphereGeometry(0.035, 10, 8), '#FFFFFF', faint); m.position.set(o.x, o.y, o.z); g.add(m); return m; }); return (t, still) => { if (!still) puffs.forEach((m, i) => { const k = (t / 2.6 + i / 3) % 1; m.position.y = o.y - 0.02 + k * 0.34; m.position.x = o.x + Math.sin(k * 5 + i) * 0.025; m.material.opacity = 0.42 * Math.sin(k * Math.PI); m.scale.setScalar(0.6 + k); }); }; },
    hands(g, o) { const hands = [[0.13, 0.022], [0.2, 0.014]].map(([len, w], i) => { const h = new T.Group(), m = lit(new T.BoxGeometry(w, len, 0.008), INK); m.position.y = len / 2; h.add(m); h.position.z = o.z + i * 0.004; g.add(h); return h; }); return () => { const d = new Date(); hands[0].rotation.z = -((d.getHours() % 12) + d.getMinutes() / 60) / 12 * Math.PI * 2; hands[1].rotation.z = -d.getMinutes() / 60 * Math.PI * 2; }; },
    lamp(g, o, night, glow) { if (!night) return; const m = lit(new T.SphereGeometry(0.12, 16, 12), '#FFE3B5'); m.position.set(o.x, o.y, o.z); g.add(m); glow(g, '#FFC98A', 9, 7.5, o.x, o.y - 0.2, o.z); },
    glow(g, o, night, glow) { const m = lit(new T.SphereGeometry(o.r, 16, 12), night ? '#FFE3B5' : '#FFF6E2'); m.position.set(o.x, o.y, o.z); g.add(m); if (night) glow(g, '#FFC98A', 5, o.reach, o.x, o.y, o.z); },
    bulb(g, o, night) { const m = lit(new T.SphereGeometry(o.r, 10, 8), night ? '#FFF0C9' : o.color); m.position.set(o.x, o.y, o.z); g.add(m); },
    neon(g, o, night) { const m = lit(heartShape(o.w), night ? '#' + new T.Color(o.color).lerp(new T.Color('#fff'), 0.35).getHexString() : o.color); m.position.set(o.x, o.y, o.z); g.add(m); if (night) { const h = lit(heartShape(o.w), o.color, { transparent: true, opacity: 0.3, depthWrite: false }); h.position.copy(m.position); h.scale.set(1.05, 1.05, 2.4); g.add(h); } },
    flame(g, o, night, glow) {
      const tongues = [['#E8743B', 0.13, 0.42, 0], ['#F2A25C', 0.09, 0.3, 0.03], ['#FBE3A4', 0.05, 0.18, 0.06]].map(([c, r, h, z], i) => { const m = lit(new T.SphereGeometry(1, 14, 10), c); m.position.set(o.x + (i - 1) * 0.03, o.y + h * 0.42, o.z + z); m.scale.set(r, h / 2, r * 0.7); g.add(m); return [m, r, h]; }), light = night ? glow(g, '#FF9E5E', 6, o.reach, o.x, o.y + 0.5, o.z + 0.7) : null;
      return (t, still) => { if (still) return; tongues.forEach(([m, r, h], i) => { const k = 1 + Math.sin(t * (7 + i * 2.3) + i) * 0.1 + Math.sin(t * 13.7 + i * 2) * 0.06; m.scale.set(r * (2 - k), h / 2 * k, r * 0.7); m.position.y = o.y + h * 0.42 * k; m.position.x = o.x + (i - 1) * 0.03 + Math.sin(t * 5 + i) * 0.012; }); if (light) light.intensity = 6 + Math.sin(t * 9) * 0.5 + Math.sin(t * 5.3) * 0.5; };
    },
    panel(g, o, night) { const m = lit(new T.PlaneGeometry(o.w, o.h), o.art === 'game' || !night ? '#FFFFFF' : '#A9B4C0', { map: drawn(R3.art(o.art), 180, 130, 2) }); m.position.set(o.x, o.y, o.z); m.rotation.x = o.rx || 0; g.add(m); },
    tank(g, o, night) {
      const m = new T.Mesh(new T.BoxGeometry(o.w, o.h, o.d), new T.MeshStandardMaterial({ color: night ? '#5FB2CC' : '#9ED8EA', transparent: true, opacity: 0.38, roughness: 0.1, depthWrite: false, emissive: '#3F9BBB', emissiveIntensity: night ? 0.5 : 0.1 })); m.position.set(o.x, o.y, o.z); m.renderOrder = 2; g.add(m);
      const fish = ['#E8743B', '#F2E58C', '#D66F94'].map((c, i) => { const f = new Shape().ball(0.05, c, 0, 0, 0, 1.3, 0.8, 0.5).cone(0.035, 0.06, c, -0.08, 0, 0, 0, 0, -Math.PI / 2).mesh(clay(), false); f.position.set(o.x + (i - 1) * 0.3, o.y - 0.12 + i * 0.12, o.z + (i - 1) * 0.08); g.add(f); return f; });
      return (t, still) => { if (!still) fish.forEach((f, i) => { const a = t * (0.35 + i * 0.09) + i * 2; f.position.x = o.x + Math.sin(a) * (o.w / 2 - 0.14); f.position.y = o.y - 0.12 + i * 0.12 + Math.sin(t * 0.8 + i) * 0.025; f.rotation.y = Math.cos(a) > 0 ? 0 : Math.PI; }); };
    },
  };
  const R3 = globalThis.HeronRoom;
  /** One piece of furniture, ready to stand in a scene. */
  function furniture(piece, night, glow = () => null, M = null, around = undefined) {
    const g = new T.Group(), ticks = []; if (piece.parts.length) { const mesh = solid(piece, !['rug', 'carpet', 'stripes', 'mat'].includes(piece.kind), M, around); g.add(mesh); const under = around && piece.kind !== 'shell' && standShade(mesh, piece); if (under) g.add(under); } for (const o of piece.live) { const tick = LIVE[o.kind](g, o, night, glow); if (tick) ticks.push(tick); }
    g.position.set(piece.x || 0, piece.y || 0, piece.z || 0); g.rotation.y = piece.yaw || 0; g.scale.setScalar(piece.scale || 1); g.userData.piece = piece.id; return { group: g, tick: ticks.length ? (t, still) => ticks.forEach(f => f(t, still)) : null };
  }
  // ---------- the view from the windows ----------
  // Three painted layers, far, middle and near, in the window one just behind another. Turning the room slides them at
  // different speeds, so the view has depth. Painted once for each view, by day and by night, and kept.
  const VW = 1024, VH = 208, painted = new Map();
  const dice = seed => () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  function paintView(kind, night, layer) {
    const e = document.createElement('canvas'); e.width = VW; e.height = VH; const c = e.getContext('2d'), R = dice(7 + layer * 31 + kind.length * 101);
    const disc = (x, y, r, color, a = 1) => { c.globalAlpha = a; c.fillStyle = color; c.beginPath(); c.arc(x, y, r, 0, Math.PI * 2); c.fill(); c.globalAlpha = 1; };
    const fill = (top, bottom, y0, y1) => { const g = c.createLinearGradient(0, y0, 0, y1); g.addColorStop(0, top); g.addColorStop(1, bottom); c.fillStyle = g; c.fillRect(0, y0, VW, y1 - y0); };
    const ridge = (base, tall, long, top, bottom, caps) => {
      const a = R() * 9, b = R() * 9, at = x => base - tall * (0.55 + 0.3 * Math.sin(x / long + a) + 0.15 * Math.sin(x / long * 2.7 + b));
      const g = c.createLinearGradient(0, base - tall, 0, VH); g.addColorStop(0, top); g.addColorStop(1, bottom); c.fillStyle = g; c.beginPath(); c.moveTo(0, VH); for (let x = 0; x <= VW; x += 6) c.lineTo(x, at(x)); c.lineTo(VW, VH); c.fill();
      if (caps) { c.fillStyle = caps; for (let x = 0; x <= VW; x += 6) if (at(x) < base - tall * 0.68) c.fillRect(x, at(x), 6, (base - tall * 0.68 - at(x)) * 0.8 + R() * 3); }
    };
    const leafy = (x, y, r, tones) => { c.fillStyle = tones[0]; c.fillRect(x - r * 0.08, y, r * 0.16, r * 1.5); for (let i = 0; i < 70; i++) { const a = R() * 6.28, d = Math.sqrt(R()) * r, px = x + Math.cos(a) * d, py = y + Math.sin(a) * d * 0.85, lit = (px - x) * -0.5 + (y - py) + R() * r * 0.8; disc(px, py, r * (0.16 + R() * 0.14), tones[lit > r * 0.6 ? 3 : lit > 0 ? 2 : 1]); } };
    const pine = (x, base, h, dark, light, snow) => { for (let i = 0; i < 4; i++) { const y = base - h + i * h * 0.2, w = h * (0.1 + i * 0.065); for (const [color, side] of [[light, -1], [dark, 1]]) { c.fillStyle = color; c.beginPath(); c.moveTo(x, y); c.lineTo(x + side * w, y + h * 0.34); c.lineTo(x, y + h * 0.3); c.fill(); } if (snow) { c.fillStyle = snow; c.beginPath(); c.moveTo(x, y); c.lineTo(x - w * 0.5, y + h * 0.17); c.lineTo(x + w * 0.4, y + h * 0.14); c.fill(); } } };
    const glints = (y0, y1, color, n) => { for (let i = 0; i < n; i++) { const y = y0 + R() ** 1.4 * (y1 - y0); c.globalAlpha = 0.25 + R() * 0.45; c.fillStyle = color; c.fillRect(R() * VW, y, 4 + (y - y0) * 0.35 + R() * 14, 1.5); } c.globalAlpha = 1; };
    const N = night, leaves = N ? ['#0F1A1D', '#122126', '#182B2E', '#223A3A'] : ['#5B5140', '#3E6B45', '#568A4D', '#7FAC5E'];
    if (layer === 0) {
      if (kind === 'space') { fill('#060A1A', '#1E2750', 0, VH); for (let i = 0; i < 420; i++) disc(R() * VW, R() * VH, 0.4 + R() ** 4 * 1.6, '#ffffff', 0.25 + R() * 0.7); for (let i = 0; i < 90; i++) disc(300 + R() * 520, 40 + R() * 80 + Math.sin(i) * 20, 10 + R() * 26, '#6C6FB8', 0.035); return e; }
      if (N) { fill('#0A1330', '#33477A', 0, VH * 0.75); fill('#33477A', '#3B4C78', VH * 0.75, VH); for (let i = 0; i < 170; i++) disc(R() * VW, R() * VH * 0.55, 0.4 + R() ** 3 * 1.2, '#ffffff', 0.3 + R() * 0.6); disc(236, 48, 34, '#C9D6F5', 0.08); disc(236, 48, 14, '#F4EFD8'); disc(230, 44, 3, '#D9D3B8', 0.8); }
      else { const snow = kind === 'snow'; fill(snow ? '#9FC0D8' : '#6FAEDF', snow ? '#E9F0F4' : '#DCEEF6', 0, VH * 0.7); fill(snow ? '#E9F0F4' : '#DCEEF6', '#E8F1F0', VH * 0.7, VH); disc(150, 34, 46, '#FFF3C4', 0.16); disc(150, 34, 17, '#FFF8E0', 0.9);
        for (let n = 0; n < 7; n++) { const x = R() * VW, y = 24 + R() * 54, w = 26 + R() * 46; for (let i = 0; i < 26; i++) { const u = R() * 2 - 1, r = (1 - u * u * 0.6) * (7 + R() * 9); disc(x + u * w, y - r * 0.35 + R() * 4, r, '#ffffff', 0.34); disc(x + u * w, y + 5, r * 0.6, '#C7DAE8', 0.18); } } }
      if (kind === 'snow') { ridge(140, 88, 70, N ? '#3A4A6E' : '#8FA6BF', N ? '#27344F' : '#C3D3E0', N ? '#7C8DB0' : '#F7FAFC'); ridge(146, 56, 45, N ? '#2A3856' : '#A9BDD0', N ? '#222E47' : '#D8E3EC', N ? '#6E7FA2' : '#FFFFFF'); }
      else if (kind !== 'sea') ridge(132, 52, 110, N ? '#293B62' : '#9FBCD1', N ? '#223251' : '#C4D9E2');
    } else if (layer === 1) {
      if (kind === 'space') { disc(700, 176, 84, '#2E5C86'); for (let i = 0; i < 46; i++) { const a = R() * 6.28, d = Math.sqrt(R()) * 70; disc(700 + Math.cos(a) * d, 176 + Math.sin(a) * d, 4 + R() * 12, i % 3 ? '#4E8FB5' : '#6FA36A', 0.6); } disc(678, 154, 60, '#BFE3F2', 0.12); disc(240, 72, 22, '#C9805F'); disc(232, 66, 15, '#E2A07C', 0.8); disc(470, 120, 8, '#C9CCD2'); }
      else if (kind === 'city') {
        for (const [base, c0, c1, glass] of [[150, N ? '#25324F' : '#AFC3D3', N ? '#222D47' : '#C9D8E2', 0.35], [166, N ? '#192338' : '#869FB3', N ? '#161F31' : '#A3B8C6', 0.6], [196, N ? '#111827' : '#5F7385', N ? '#0E1420' : '#7C8D9B', 1]]) for (let x = -R() * 30; x < VW;) { const w = 24 + R() * 44, h = 26 + R() * 70 * (1.25 - glass * 0.4), g = c.createLinearGradient(x, 0, x + w, 0); g.addColorStop(0, c0); g.addColorStop(1, c1); c.fillStyle = g; c.fillRect(x, base - h, w, VH - base + h); if (R() < 0.3) c.fillRect(x + w * 0.4, base - h - 12, 3, 12); for (let wx = x + 4; wx < x + w - 5; wx += 8) for (let wy = base - h + 5; wy < base + 8; wy += 9) { const on = R(); if (N ? on < 0.3 : on < 0.55) { c.globalAlpha = N ? 0.55 + on : 0.3 * glass; c.fillStyle = N ? (on < 0.07 ? '#BFE0FF' : '#FFD58A') : '#E8F4FF'; c.fillRect(wx, wy, 4, 4); c.globalAlpha = 1; } } x += w + 2 + R() * 8; }
        fill(N ? '#0F1726' : '#7F9580', N ? '#0A101B' : '#5F7A62', 188, VH);
      } else if (kind === 'sea') {
        fill(N ? '#2B4672' : '#8CC6DA', N ? '#12264A' : '#1F7FA6', 112, VH); glints(114, 190, N ? '#A9C0EE' : '#F2FCFF', 260); c.fillStyle = N ? '#27344F' : '#86A3B0'; c.beginPath(); c.moveTo(620, 113); c.lineTo(700, 96); c.lineTo(752, 104); c.lineTo(820, 113); c.fill();
      } else if (kind === 'forest') { for (let x = 0; x < VW; x += 13 + R() * 9) pine(x, 150 + R() * 8, 40 + R() * 34, N ? '#17262F' : '#5F8577', N ? '#1D3039' : '#739A88'); fill(N ? '#15232A' : '#5F8577', N ? '#0F1A1D' : '#3F6B52', 150, VH); for (let x = 5; x < VW; x += 26 + R() * 22) pine(x, 188 + R() * 12, 62 + R() * 46, N ? '#0E1A1D' : '#2F5A40', N ? '#172A2B' : '#467A52'); }
      else if (kind === 'snow') { ridge(170, 46, 90, N ? '#5B6C92' : '#F4F8FB', N ? '#3B4766' : '#CBDAE6'); for (let x = 20; x < VW; x += 40 + R() * 60) pine(x, 164 + R() * 16, 34 + R() * 32, N ? '#121F2B' : '#3F6558', N ? '#1C2D38' : '#567E6C', N ? '#8697B8' : '#FFFFFF'); }
      else {
        ridge(138, 34, 80, N ? '#1D2E45' : '#7FA68E', N ? '#1A293A' : '#8FB39A'); for (let x = 0; x < VW; x += 9 + R() * 12) disc(x, 128 + R() * 10, 7 + R() * 9, N ? '#15252F' : ['#4F7F58', '#5C8C60', '#6B9A66'][x * 7 % 3 | 0]);
        if (kind === 'lake') { fill(N ? '#2A4068' : '#A5CBD8', N ? '#14243F' : '#4A92AE', 136, VH); for (let i = 0; i < 420; i++) { const y = 137 + R() ** 2 * 22, w = 10 + R() * 26; c.globalAlpha = 0.22; c.fillStyle = N ? '#101D28' : '#4F7F68'; c.fillRect(R() * VW - w / 2, y, w, 2.5); } c.globalAlpha = 1; glints(140, 196, N ? '#9DB3E0' : '#F4FCFF', 150); c.globalAlpha = 0.8; c.fillStyle = N ? '#0F1D24' : '#6E9B62'; c.beginPath(); c.moveTo(0, VH); for (let x = 0; x <= VW; x += 8) c.lineTo(x, 184 + Math.sin(x / 61) * 5 + Math.sin(x / 23) * 2); c.lineTo(VW, VH); c.fill(); c.globalAlpha = 1; }
        else { fill(N ? '#172A28' : '#93BC6E', N ? '#0F1E1C' : '#6B9A4E', 138, VH); for (let x = 0; x < VW; x += 11) { disc(x, 162 + Math.sin(x / 40) * 3, 9 + R() * 4, N ? '#122220' : '#4C8450'); disc(x + 3, 158 + Math.sin(x / 40) * 3, 5, N ? '#1B302C' : '#68A05C'); } for (let i = 0; i < 420; i++) disc(R() * VW, 172 + R() * 34, 1.4 + R() * 1.8, ['#F1CFCB', '#F2E58C', '#F7F5F0', '#D66F94'][i % 4], N ? 0.25 : 0.95); }
      }
    } else {
      if (kind === 'space') for (let i = 0; i < 24; i++) disc(R() * VW, R() * VH, 0.8 + R(), '#DDE6FF', 0.8);
      else if (kind === 'sea') { c.fillStyle = N ? '#31405A' : '#EAD9B2'; c.beginPath(); c.moveTo(0, VH); for (let x = 0; x <= VW; x += 8) c.lineTo(x, 180 + Math.sin(x / 130) * 9 + Math.sin(x / 37) * 2); c.lineTo(VW, VH); c.fill(); c.strokeStyle = N ? '#8DA2CC' : '#FFFFFF'; c.lineWidth = 3; c.beginPath(); for (let x = 0; x <= VW; x += 8) c.lineTo(x, 178 + Math.sin(x / 130) * 9 + Math.sin(x / 37) * 2); c.stroke(); for (const x of [90, 610, 930]) { c.strokeStyle = N ? '#131C28' : '#8A6A48'; c.lineWidth = 7; c.beginPath(); c.moveTo(x, VH); c.quadraticCurveTo(x - 4, 140, x + 14, 78); c.stroke(); c.strokeStyle = leaves[2]; c.lineWidth = 6; for (let i = 0; i < 7; i++) { const a = -3.3 + i * 0.57; c.beginPath(); c.moveTo(x + 14, 78); c.quadraticCurveTo(x + 14 + Math.cos(a) * 26, 66 + Math.sin(a) * 26, x + 14 + Math.cos(a) * 48, 84 + Math.sin(a) * 30); c.stroke(); } } }
      else if (kind === 'city') for (let x = 40; x < VW; x += 90 + R() * 90) leafy(x, 188 + R() * 8, 15 + R() * 9, leaves);
      else if (kind === 'forest' || kind === 'snow') for (const x of [40, 118, 420, 664, 742, 980]) pine(x + R() * 30, VH + 16, 110 + R() * 70, N ? '#091215' : '#24493A', N ? '#112022' : '#376349', kind === 'snow' ? (N ? '#93A4C4' : '#FFFFFF') : null);
      else { for (const x of [62, 330, 446, 700, 968]) leafy(x + R() * 24, 104 + R() * 34, 30 + R() * 17, leaves); if (kind === 'lake') for (let i = 0; i < 260; i++) { const x = (i % 13) * 82 + R() * 30, h = 14 + R() * 30; c.strokeStyle = leaves[1 + i % 3]; c.lineWidth = 1.6; c.beginPath(); c.moveTo(x, VH); c.lineTo(x + R() * 8 - 4, VH - h); c.stroke(); } }
      // The glass itself: two faint slanted streaks of sky.
      c.fillStyle = '#ffffff'; for (let x = -40; x < VW; x += 210) for (const [at, w, a] of [[0, 26, 1], [40, 6, 0.7]]) { c.globalAlpha = (N ? 0.035 : 0.09) * a; c.beginPath(); c.moveTo(x + at + 70, 0); c.lineTo(x + at + 70 + w, 0); c.lineTo(x + at + w, VH); c.lineTo(x + at, VH); c.fill(); } c.globalAlpha = 1;
    }
    return e;
  }
  /** The layers for a plan, as meshes in the place of room.js's sky. `slide(yaw)` gives them their depth. */
  function outside(plan, at, night) {
    const kind = plan.view === 'hills' ? (plan.style === 'garden' ? 'garden' : 'lake') : plan.view, key = kind + (night ? ' night' : '');
    let canvases = painted.get(key); if (!canvases) painted.set(key, canvases = [0, 1, 2].map(i => paintView(kind, night, i)));
    const layers = canvases.map((e, i) => {
      const map = new T.CanvasTexture(e); map.colorSpace = T.SRGBColorSpace; map.anisotropy = 4; map.repeat.set(0.88, 1); map.offset.x = 0.06;
      const m = new T.Mesh(new T.PlaneGeometry(at.w, at.h), new T.MeshBasicMaterial({ map, transparent: i > 0, depthWrite: i === 0 })); m.position.set(at.x, at.y, at.z + i * 0.002); m.renderOrder = i - 3; return m;
    });
    return { layers, slide: yaw => layers.forEach((m, i) => { m.material.map.offset.x = 0.06 - (yaw - 0.5) * [0.07, 0.045, 0.012][i]; }) };
  }
  /** The windows of a built room, from the sills room.js puts under them: each pane as [left, right]. */
  function panesOf(parts) {
    return parts.filter(p => p[0] === 'box' && p[2] === 0.07 && p[3] === 0.34).flatMap(p => { const w = p[1] - 0.16, left = p[5] - w / 2, n = Math.max(1, Math.round(w / 1.35)); return Array.from({ length: n }, (_, i) => [left + w * i / n + 0.03, left + w * (i + 1) / n - 0.03]); });
  }

  function room(plan, rows, night) {
    const L = R3.layout(plan, rows), B = R3.build(L, night), g = new T.Group(), ticks = [], pieces = new Map(); let lamps = 0;
    // Every lamp costs the graphics chip on every surface, so only the first few light the room. The others still glow.
    const glow = (to, color, power, reach, x, y, z) => { if (lamps >= LAMPS) return null; lamps++; const l = new T.PointLight(color, power, reach, 1.7); l.position.set(x, y, z); to.add(l); return l; };
    const M = materialsOf(L.plan, night), { x0, x1, z0, z1 } = B.bounds, D = z1 - z0;
    const around = surroundings([x0, z0, Math.round(D * 1.95) / D], night ? '#6F84AC' : '#D6C6A8', panesOf(B.shell.parts));
    // The slab rests on something, so the room does not float on the page.
    const ground = shadeSheet(x1 - x0 + 1.7, D + 1.7, night ? 0.55 : 0.24); ground.position.set((x0 + x1) / 2 - 0.15, -0.375, (z0 + z1) / 2 + 0.1); ground.renderOrder = -1; g.add(ground);
    const own = furniture({ ...B.shell, kind: 'shell', floor: L.plan.floor, wall: L.plan.wall }, night, glow, M, around); g.add(own.group); if (own.tick) ticks.push(own.tick); for (const p of B.pieces) { const f = furniture(p, night, glow, M, around); g.add(f.group); pieces.set(p.id, f.group); if (f.tick) ticks.push(f.tick); }
    const view = outside(L.plan, B.sky, night); g.add(...view.layers);
    // the board shows the team's own task list
    const paper = document.createElement('canvas'); paper.width = 1024; paper.height = 536; const boardMap = new T.CanvasTexture(paper); boardMap.colorSpace = T.SRGBColorSpace; boardMap.anisotropy = 8;
    const board = new T.Mesh(new T.PlaneGeometry(B.board.w, B.board.h), new T.MeshBasicMaterial({ map: boardMap, color: night ? '#C9D2DC' : '#FFFFFF' })); board.position.set(B.board.x, B.board.y, B.board.z); g.add(board);
    const mat = lit(new T.RingGeometry(1.42, 1.62, 64), GOLD, faint); mat.rotation.x = -Math.PI / 2; mat.position.set(B.mat.x, 0.045, B.mat.z); g.add(mat);
    return { group: g, layout: L, light: LIGHT[night ? 'night' : 'day'], desks: B.desks, seats: B.seats, idle: B.idle, waits: B.waits, chats: B.chats, bounds: B.bounds, pieces, mat, paper, boardMap, slide: view.slide, go: R3.paths(B), tick: (t, still) => ticks.forEach(f => f(t, still)) };
  }

  function drawBoard(R, board) {
    const c = R.paper.getContext('2d'), W = R.paper.width, H = R.paper.height, font = 'system-ui,-apple-system,"Segoe UI",sans-serif'; c.fillStyle = '#FBFAF6'; c.fillRect(0, 0, W, H); c.textBaseline = 'middle';
    const fit = (text, max) => { text = String(text); if (c.measureText(text).width <= max) return text; while (text && c.measureText(text + '…').width > max) text = text.slice(0, -1); return text + '…'; };
    c.fillStyle = '#26323D';
    if (!board?.tasks?.length) { c.font = `600 52px ${font}`; c.textAlign = 'center'; c.fillText(board ? 'Planning…' : 'No team at work', W / 2, H / 2 - 30); c.font = `34px ${font}`; c.fillStyle = '#6A7885'; c.fillText(board ? fit(board.title || '', W - 120) : 'Start one from the Agents page', W / 2, H / 2 + 38); }
    else { c.textAlign = 'left'; const tasks = board.tasks, done = tasks.filter(t => t.state === 'done').length; c.font = `600 44px ${font}`; c.fillText(fit(board.title || 'Team', W - 270), 48, 62); c.textAlign = 'right'; c.fillStyle = '#6A7885'; c.font = `38px ${font}`; c.fillText(`${done} of ${tasks.length}`, W - 48, 62); c.textAlign = 'left';
      const live = tasks.filter(t => t.state !== 'done' && t.state !== 'dropped'), ended = tasks.filter(t => t.state === 'done'), rows = [...ended.slice(-Math.max(1, 6 - live.length)), ...live].slice(0, 6);
      rows.forEach((t, i) => { const y = 142 + i * 66, ok = t.state === 'done'; c.lineWidth = 5; c.strokeStyle = ok ? GREEN : '#93A1AD'; c.fillStyle = GREEN; c.beginPath(); c.roundRect(50, y - 18, 36, 36, 8); ok ? c.fill() : c.stroke(); if (ok) { c.strokeStyle = '#fff'; c.beginPath(); c.moveTo(58, y); c.lineTo(66, y + 8); c.lineTo(79, y - 8); c.stroke(); }
        c.fillStyle = ok ? '#8996A1' : '#26323D'; c.font = `36px ${font}`; c.fillText(fit(t.title, W - 400), 110, y); c.textAlign = 'right'; c.fillStyle = '#6A7885'; c.font = `30px ${font}`; c.fillText(fit(t.state === 'review' ? 'in review' : t.owner, 220), W - 48, y); c.textAlign = 'left'; }); }
    R.boardMap.needsUpdate = true;
  }

  function stage(host, still) {
    const renderer = new T.WebGLRenderer({ antialias: true, alpha: true, powerPreference: 'low-power' }); renderer.setPixelRatio(Math.min(2, devicePixelRatio || 1)); renderer.shadowMap.enabled = true; renderer.shadowMap.type = T.PCFShadowMap; 
    const canvas = renderer.domElement; canvas.setAttribute('aria-hidden', 'true'); canvas.style.cssText = 'display:block;width:100%;height:100%;touch-action:none'; host.append(canvas);
    return { renderer, canvas, scene: new T.Scene(), camera: new T.PerspectiveCamera(26, 1, 0.5, 90), still };
  }
  /** A stage with the light of a portrait studio, for one character seen close by. */
  function studio(host) { const S = stage(host), { renderer, scene } = S; renderer.toneMapping = T.ACESFilmicToneMapping; figures.lights(scene, figures.room(renderer), 1024); return S; }
  const calm = matchMedia('(prefers-reduced-motion: reduce)'), nightly = matchMedia('(prefers-color-scheme: dark)');
  const isNight = () => ({ dark: true, light: false })[document.documentElement.dataset.theme] ?? nightly.matches;

  // Names over heads and the look editor. The colours are the page's own.
  const CSS = `
.o-tags{position:absolute;inset:0;pointer-events:none;overflow:hidden}
.o-tag{position:absolute;left:0;top:0;pointer-events:auto;display:flex;flex-direction:column;align-items:center;max-width:200px;border:1px solid var(--line);background:var(--surface);color:var(--ink);border-radius:10px;padding:3px 9px;font-size:12.5px;line-height:1.35;cursor:pointer;box-shadow:0 1px 2px rgba(0,0,0,.05),0 4px 12px rgba(0,0,0,.07)}
.o-tag:hover,.o-tag.on{border-color:var(--slate)}
.o-tag:focus-visible{outline:2px solid var(--slate);outline-offset:2px}
.o-tag span{max-width:100%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:var(--muted)}
.o-tag span:empty{display:none}
.o-tag b{font-weight:600}
.o-tag i{position:absolute;bottom:calc(100% + 9px);left:50%;transform:translateX(-50%);width:max-content;max-width:190px;font-style:normal;font-size:14px;line-height:1.3;text-align:center;padding:8px 12px;border-radius:15px;background:var(--ink);color:var(--surface);z-index:2}
.o-tag i[hidden]{display:none}
.o-tag i:after{content:'';position:absolute;left:50%;top:calc(100% - 6px);width:10px;height:10px;margin-left:-5px;background:inherit;transform:rotate(45deg);border-radius:0 0 3px}
.o-tag:has(i:not([hidden])){z-index:3}
.o-tags.quiet .o-tag{pointer-events:none}
.o-tags.quiet .o-tag:not([data-state=waiting]){opacity:0}
.o-tag[data-state=waiting]{background:var(--talon-soft);border-color:var(--talon);color:var(--talon-ink)}
.o-tag[data-state=waiting] span{color:inherit}
.o-tag[data-state=error]{border-color:var(--danger)}
.o-tag[data-state=error] span{color:var(--danger)}
.o-look{display:grid;gap:14px}
.o-look fieldset{border:0;margin:0;padding:0;display:flex;flex-wrap:wrap;gap:6px}
.o-look legend{padding:0;margin-bottom:5px;font-weight:600;font-size:13.5px}
.o-look label{position:relative;cursor:pointer;display:inline-flex}
.o-look input{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;cursor:pointer}
.o-look .word{border:1px solid var(--line);background:var(--surface);border-radius:8px;padding:5px 11px;font-size:13.5px}
.o-look .dot{width:30px;height:30px;border-radius:50%;border:1px solid rgba(128,128,128,.45)}
.o-look fieldset[hidden]{display:none}
.o-look .any{background:conic-gradient(#c8473b,#f2d14b,#74a552,#2f9a93,#3f7cac,#b45ca0,#c8473b)}
.o-look .own .any{box-shadow:0 0 0 2px var(--surface),0 0 0 4px var(--slate)}
.o-look label:hover .word{border-color:var(--slate)}
.o-look input:checked+.word{background:var(--slate);border-color:var(--slate);color:var(--slate-ink);font-weight:600}
.o-look input:checked+.dot{box-shadow:0 0 0 2px var(--surface),0 0 0 4px var(--slate)}
.o-look input:focus-visible+span{outline:2px solid var(--slate);outline-offset:4px}`;
  const styled = () => { if (!document.getElementById('o-css')) { const e = document.createElement('style'); e.id = 'o-css'; e.textContent = CSS; document.head.append(e); } };
  const WORDS = {
    body: ['Character', { heron: 'Heron', robot: 'Robot', cat: 'Cat', person: 'Person', dog: 'Dog', fox: 'Fox', bear: 'Bear', rabbit: 'Rabbit', owl: 'Owl', dragon: 'Dragon', frog: 'Frog' }], color: ['Colour', { slate: 'Slate', sky: 'Sky', lagoon: 'Lagoon', reed: 'Reed', rose: 'Rose', clay: 'Clay', cream: 'Cream', night: 'Night' }],
    outfit: ['Outfit'], skin: ['Skin', { s1: 'Lightest', s2: 'Light', s3: 'Medium', s4: 'Deep', s5: 'Deepest' }], hat: ['On the head', { none: 'Nothing', cap: 'Cap', beanie: 'Beanie', headphones: 'Headphones', party: 'Party hat', flower: 'Flower', tophat: 'Top hat', crown: 'Crown', wizard: 'Wizard hat', cowboy: 'Cowboy hat', hardhat: 'Hard hat', chef: 'Chef’s hat', graduate: 'Graduation cap', santa: 'Santa hat' }],
    hair: ['Hair', { short: 'Short', long: 'Long', curly: 'Curly', bun: 'Bun', spiky: 'Spiky', bald: 'None' }], face: ['Face', { none: 'Plain', moustache: 'Moustache', beard: 'Beard', blush: 'Blush', freckles: 'Freckles' }],
    wear: ['Wearing', { none: 'Nothing extra', scarf: 'Scarf', tie: 'Tie', bowtie: 'Bow tie', cape: 'Cape', backpack: 'Backpack' }], mark: ['On the chest', { none: 'Nothing', star: 'Star', heart: 'Heart', bolt: 'Bolt', moon: 'Moon', leaf: 'Leaf' }], build: ['Shape', { regular: 'Regular', small: 'Small', tall: 'Tall', round: 'Round' }],
    glasses: ['Glasses', { none: 'None', round: 'Round', shades: 'Shades', goggles: 'Goggles', monocle: 'Monocle', eyepatch: 'Eyepatch' }], desk: ['On the desk', { plant: 'Plant', lamp: 'Lamp', mug: 'Mug', books: 'Books', duck: 'Duck' }],
  };
  let editors = 0;
  /** The choices for a look, as radio buttons. `onChange(look)` runs on each. Returns { get(), set(look) }. */
  function editor(host, look, onChange) {
    styled(); let L = { ...DEFAULT, ...look }; const box = document.createElement('div'), id = `o-look-${++editors}`; box.className = 'o-look'; host.append(box);
    const sync = () => { box.querySelectorAll('input').forEach(i => { if (i.type === 'radio') i.checked = L[i.dataset.key] === i.value; else { const own = L[i.dataset.key].startsWith('#'); i.value = paintOf(L[i.dataset.key], COLORS.slate).toLowerCase(); i.nextSibling.style.background = own ? L[i.dataset.key] : ''; i.parentNode.classList.toggle('own', own); } }); for (const k of ['skin', 'hair']) box.querySelector(`[data-set=${k}]`).hidden = L.body !== 'person'; };
    for (const key of ['body', 'build', 'skin', 'hair', 'color', 'outfit', 'hat', 'glasses', 'face', 'wear', 'mark', 'desk']) {
      const f = document.createElement('fieldset'), t = document.createElement('legend'), names = (WORDS[key][1] || WORDS.color[1]), paint = { color: COLORS, outfit: COLORS, skin: SKINS }[key]; f.dataset.set = key; t.textContent = WORDS[key][0]; f.append(t);
      for (const v of OPTIONS[key]) { const l = document.createElement('label'), i = document.createElement('input'), s = document.createElement('span'); i.type = 'radio'; i.name = `${id}-${key}`; i.value = v; i.dataset.key = key; if (paint) { s.className = 'dot'; s.style.background = paint[v]; i.setAttribute('aria-label', names[v]); l.title = names[v]; } else { s.className = 'word'; s.textContent = names[v]; } i.onchange = () => { L = { ...L, [key]: v }; sync(); onChange({ ...L }); }; l.append(i, s); f.append(l); }
      if (key === 'color' || key === 'outfit') { const l = document.createElement('label'), i = document.createElement('input'), s = document.createElement('span'); i.type = 'color'; i.dataset.key = key; l.title = 'Any colour'; i.setAttribute('aria-label', `${WORDS[key][0]}: any colour`); s.className = 'dot any'; i.onchange = () => { L = { ...L, [key]: i.value }; sync(); onChange({ ...L }); }; l.append(i, s); f.append(l); }
      box.append(f);
    }
    sync(); return { get: () => ({ ...L }), set(next) { L = { ...DEFAULT, ...next }; sync(); } };
  }
  const shuffle = () => { const pick = a => a[Math.floor(Math.random() * a.length)], L = Object.fromEntries(Object.entries(OPTIONS).map(([k, v]) => [k, pick(v)])); while (L.outfit === L.color) L.outfit = pick(OPTIONS.outfit); return L; };

  // ---------- the office ----------
  const DESK_WORK = new Set(['working', 'thinking', 'talking', 'error']), TEAM_WORK = new Set(['working', 'thinking', 'talking', 'listening']);
  const MAX = 12;

  /**
   * Put the office in `host`. `onPick(id)` is called when an agent is chosen. `still`: no movement.
   * Returns { update(data), select(id), resize(), frame(dt), destroy() }.
   */
  function mount(host, { onPick = () => {}, manual = false, still = calm.matches, night = isNight(), plan = null } = {}) {
    styled();
    const S = stage(host), { renderer, scene, camera, canvas } = S, env = figures.room(renderer), tags = document.createElement('div'); tags.className = 'o-tags'; host.append(tags);
    const hemi = new T.HemisphereLight(), sun = new T.DirectionalLight(); sun.castShadow = true; sun.shadow.mapSize.set(2048, 2048); sun.shadow.radius = 5; sun.shadow.normalBias = 0.03; sun.shadow.bias = -0.0004; scene.add(hemi, sun, sun.target);
    let R = null, rows = 0, layoutOf = R3.clean(plan), hand = null, data = { agents: [] }, t = 0, alive = true, raf = 0, last = 0, dirty = true, picked = null, width = 1, height = 1;
    const people = new Map(), view = { yaw: 0.5, pitch: 0.62, zoom: 1, x: 0, y: 0, z: 0 }, aim = { ...view }, pace = {};
    // The camera follows its aim on a spring, so it eases away, glides and settles. Where it looks swings a touch past; turning and zoom don't, so a drag stays under the hand.
    function glide(k, dt) { if (still) { pace[k] = 0; return aim[k]; } const far = k === 'x' || k === 'y' || k === 'z', q = 6.2832 * (far ? 1.05 : 1.6), d = far ? 0.82 : 1, n = Math.max(1, Math.ceil(dt * 90)), h = dt / n; let v = pace[k] || 0, x = view[k]; for (let i = 0; i < n; i++) { v += (q * q * (aim[k] - x) - 2 * d * q * v) * h; x += v * h; } pace[k] = v; return x; }

    // confetti for a finished piece of work
    const N = 90, bits = new T.InstancedMesh(new T.PlaneGeometry(0.07, 0.1), new T.MeshBasicMaterial({ side: T.DoubleSide }), N), bit = Array.from({ length: N }, () => ({ life: 0, p: new T.Vector3(), v: new T.Vector3(), r: new T.Vector3() })), hidden = new T.Matrix4().makeScale(0, 0, 0); bits.frustumCulled = false; const mixed = Object.values(COLORS); bit.forEach((_, i) => { bits.setMatrixAt(i, hidden); bits.setColorAt(i, new T.Color(mixed[i % 6])); }); scene.add(bits);
    function burst(p) { if (still) return; let n = 30; for (const b of bit) { if (b.life > 0 || !n) continue; n--; const a = Math.random() * 6.28, v = 0.6 + Math.random() * 1.3; b.life = 1.7 + Math.random() * 0.6; b.p.set(p.x, 1.25, p.z); b.v.set(Math.cos(a) * v, 2.4 + Math.random() * 1.7, Math.sin(a) * v); b.r.set(Math.random() * 9, Math.random() * 9, Math.random() * 9); } }

    function build() {
      if (R) { scene.remove(R.group); dispose(R.group); }
      R = room(layoutOf, rows, night); scene.add(R.group); const P = R.light, { x0, x1, z0, z1 } = R.bounds;
      hemi.color.set(P.hemi[0]); hemi.groundColor.set(P.hemi[1]); hemi.intensity = P.hemi[2]; sun.color.set(P.sun[0]); sun.intensity = P.sun[1]; sun.position.set(5.5, 12, z1 + 3); sun.target.position.set((x0 + x1) / 2, 0, (z0 + z1) / 2);
      // The shadow picture covers the room and no more, so its edges stay as fine as they can.
      const to = sun.position.clone().sub(sun.target.position).normalize(), right = new T.Vector3(0, 1, 0).cross(to).normalize(), up = to.clone().cross(right), c = sun.shadow.camera, edge = new T.Vector3(); c.left = c.bottom = Infinity; c.right = c.top = -Infinity;
      for (const x of [x0 - 0.3, x1 + 0.3]) for (const y of [-0.4, R.bounds.h + 0.4]) for (const z of [z0 - 0.3, z1 + 0.3]) { edge.set(x, y, z).sub(sun.target.position); const u = edge.dot(right), v = edge.dot(up); c.left = Math.min(c.left, u); c.right = Math.max(c.right, u); c.bottom = Math.min(c.bottom, v); c.top = Math.max(c.top, v); }
      c.near = 1; c.far = 34; c.updateProjectionMatrix(); drawBoard(R, data.board);
      // Everyone goes back to the same spot, wherever it is now. A spot that is gone leaves its agent to find another.
      const at = new Map([...R.desks, ...R.seats, ...R.waits, ...R.idle].map(s => [s.key, s])); people.forEach(p => { const had = p.spot, now = had && at.get(had.key); p.item = null; if (now && !p.path.length && Math.hypot(now.x - had.x, now.z - had.z) < 0.02 && now.yaw === had.yaw) { p.spot = now; return; } p.spot = null; p.path = []; if (now) send(p, now); });
    }

    function person(a) {
      const p = { id: a.id, spot: null, path: [], state: null, since: 0, x: 0, z: 0, yaw: 0, mood: null, look: null, tag: document.createElement('button') }; p.tag.type = 'button'; p.tag.className = 'o-tag'; p.name = document.createElement('b'); p.says = document.createElement('span'); p.bubble = document.createElement('i'); p.bubble.hidden = true; p.tag.append(p.bubble, p.says, p.name); p.tag.onclick = () => onPick(p.id); tags.append(p.tag);
      p.halo = new T.Mesh(new T.RingGeometry(0.36, 0.43, 40), new T.MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false })); p.halo.rotation.x = -Math.PI / 2; p.halo.position.y = 0.055; scene.add(p.halo); people.set(a.id, p); return p;
    }
    function dress(p, look, desk) {
      const key = JSON.stringify(look); if (p.look !== key) { if (p.body) { scene.remove(p.body.root); dispose(p.body.root); } p.body = character(look, { env }); p.body.root.userData.id = p.id; const seen = LIGHT[night ? 'night' : 'day'].seen;
        // The shine on them comes from a pale studio. Turned down to the room's own light, so they don't glow in it.
        p.body.root.traverse(n => { for (const m of [n.material ?? []].flat()) m.envMapIntensity = seen; }); p.body.root.scale.setScalar(SIZE); scene.add(p.body.root); p.look = key; }
      const want = (look.desk || 'plant') + desk; if (p.item !== want) { if (p.thing) { scene.remove(p.thing); dispose(p.thing); } p.thing = new T.Group(); const own = trinket(look.desk); const D = R.desks[desk]; own.position.set(...D.item); own.rotation.y = D.turn; p.lid = new T.Mesh(new T.CircleGeometry(0.05, 20), new T.MeshBasicMaterial({ color: '#7FD6EE' })); p.lid.position.set(...D.lid); p.lid.rotation.order = 'YXZ'; p.lid.rotation.set(0.25, D.turn, 0); p.thing.add(own, p.lid); scene.add(p.thing); p.item = want; }
    }
    function drop(p) { scene.remove(p.body.root, p.halo, p.thing); dispose(p.body.root); dispose(p.halo); dispose(p.thing); p.tag.remove(); people.delete(p.id); }

    function send(p, spot) {
      if (p.spot === spot) return; const first = !p.here, leave = p.spot; p.here = true; p.spot = spot;
      if (first || still) { p.x = spot.x; p.z = spot.z; p.yaw = spot.yaw; p.path = []; return; }
      const up = leave?.sit && !p.path.length, here = up ? leave.from : [p.x, p.z]; p.path = [...(up ? [here] : []), ...R.go(here, spot.from)]; if (spot.sit) p.path.push(spot.from); p.path.push([spot.x, spot.z]);
    }
    const free = (list, p) => { const taken = new Set([...people.values()].filter(q => q !== p).map(q => q.spot)); return list.filter(s => !taken.has(s)); };
    // Where a pair chats: the place it was given, or another when the room has none like it. Everybody else keeps clear.
    const pairOf = chat => { const all = R.chats || {}; return chat && (all[chat.place] || Object.values(all)[0]) || null; };
    const crowds = (p, s) => [...people.values()].some(o => o !== p && o.chat && pairOf(o.chat)?.some(c => Math.hypot(c.x - s.x, c.z - s.z) < 1.05));
    function rest(p) { const open = free(R.idle, p).filter(s => !crowds(p, s)); if (!open.length) return send(p, R.desks[p.desk]); send(p, open[p.spot || !open.length ? Math.floor(Math.random() * open.length) : hash(p.id) % open.length]); p.move = t + 22 + Math.random() * 40; }
    function place(p) {
      const st = p.state;
      if (st === 'waiting') { if (!R.waits.includes(p.spot)) send(p, free(R.waits, p)[0] || R.desks[p.desk]); }
      else if (p.voice && p.spot) { /* speaks or listens where it already is */ }
      else if (p.team && TEAM_WORK.has(st)) { if (!R.seats.includes(p.spot)) send(p, free(R.seats, p)[0] || R.desks[p.desk]); }
      else if (DESK_WORK.has(st)) send(p, R.desks[p.desk]);
      else if (p.chat) { const s = pairOf(p.chat)[p.chat.side]; if (p.spot !== s) send(p, s); }
      else if (st === 'done' && p.spot) { p.move = t + 6; }
      else if (!p.spot || !R.idle.includes(p.spot)) rest(p);
    }

    /** `{ agents: [{id, name, look, state, doing, outside, team}], board: {title, tasks} | null }` */
    function update(next) {
      data = next; const shown = next.agents.slice(0, MAX), need = Math.max(2, Math.ceil(shown.length / R3.DESKS_A_ROW)); if (need !== rows) { rows = need; build(); fit(); }
      const ids = new Set(shown.map(a => a.id)); [...people.values()].forEach(p => ids.has(p.id) || drop(p));
      const used = new Set([...people.values()].map(p => p.desk)); let speaker = null;
      for (const a of shown) {
        const p = people.get(a.id) || person(a); if (p.desk == null || p.desk >= R.desks.length) { p.desk = R.desks.findIndex((_, i) => !used.has(i)); used.add(p.desk); }
        dress(p, { ...DEFAULT, ...a.look }, p.desk); p.team = a.team || null; p.chat = a.state === 'idle' && pairOf(a.chat) ? a.chat : null; p.outside = !!a.outside;
        if (p.state !== a.state) { const had = p.state; p.state = a.state; p.since = t; if (a.state === 'done' && had && had !== 'idle' && !p.voice) burst(p); } p.voice = a.voice || null;
        if (p.team && ['working', 'thinking', 'talking'].includes(a.state)) speaker = p;
        place(p); p.name.textContent = a.name; const says = { working: a.doing || 'Working', thinking: 'Thinking…', talking: a.doing || 'Writing a reply', waiting: a.doing || 'Needs your OK', done: 'Done', listening: a.doing || '', error: a.doing || 'Stopped by a problem' }[a.state] || a.title || '';
        p.says.textContent = says; p.tag.dataset.state = a.state; p.tag.classList.toggle('outside', p.outside); p.tag.classList.toggle('on', p.id === picked); p.tag.setAttribute('aria-label', `${a.name}: ${says || (a.state === 'listening' ? 'With the team' : 'Free')}${p.outside ? '. Has read outside content' : ''}`);
      }
      // Whoever was chosen may have lost their place to somebody new.
      if (picked && !people.has(picked)) choose(null);
      people.forEach(p => { if (p.state === 'idle' && !p.chat && R.idle.includes(p.spot) && crowds(p, p.spot)) rest(p); });
      people.forEach(p => { p.watch = p.state === 'listening' ? speaker : p.chat ? people.get(p.chat.with) || null : null; p.bubble.hidden = !p.chat?.says; if (p.chat?.says && p.bubble.textContent !== p.chat.says) p.bubble.textContent = p.chat.says; }); drawBoard(R, next.board); dirty = true;
    }

    const mood = { working: 'type', thinking: 'think', talking: 'talk', listening: 'listen', waiting: 'wave', error: 'slump', done: 'cheer' };
    function live(p, dt) {
      let kind = mood[p.state] || p.spot?.how || (p.spot?.sit ? 'sit' : 'stand'), walking = false, target = p.spot.yaw;
      if (p.state === 'done' && t - p.since > 4) kind = 'stand';
      if ((p.state === 'idle' || p.state === 'done') && !p.chat && !still && !p.path.length && t > p.move) rest(p);
      if (p.chat && !p.path.length) kind = p.chat.says ? 'talk' : 'listen'; else if (p.cheer > t) kind = 'cheer';
      let left = dt * (p.state === 'waiting' ? 2.3 : 1.55);
      while (p.path.length && left > 0) { const [x, z] = p.path[0], dx = x - p.x, dz = z - p.z, d = Math.hypot(dx, dz); walking = true; if (d > 0.02) target = Math.atan2(dx, dz); if (d <= left) { p.x = x; p.z = z; left -= d; p.path.shift(); } else { p.x += dx / d * left; p.z += dz / d * left; left = 0; } }
      if (!walking && p.watch && p.watch !== p) target = Math.atan2(p.watch.x - p.x, p.watch.z - p.z);
      if (!walking && kind === 'talk' && p.team) target = p.spot.yaw + Math.sin(t * 0.6) * 0.35;
      p.yaw = still ? target : turn(p.yaw, target, 9, dt); p.moving = walking; const r = p.body.root; r.position.set(p.x, 0.02, p.z); r.rotation.y = p.yaw;
      p.body.tick(walking ? 'walk' : kind === 'type' && p.spot.how && p.state !== 'idle' ? 'stand' : kind, !walking && p.spot.sit && kind !== 'cheer', t, dt, still);
      p.lid.visible = DESK_WORK.has(p.state) && p.state !== 'error' && !p.moving && p.spot === R.desks[p.desk]; const h = p.halo, on = p.state === 'waiting' ? GOLD : p.state === 'error' ? RED : p.outside && p.state !== 'idle' ? VIOLET : p.id === picked ? '#5A9BC8' : null; h.position.x = p.x; h.position.z = p.z; if (on) h.material.color.set(on); h.material.opacity = on ? 0.9 : 0; h.visible = !!on;
    }

    // ----- the camera -----
    const corner = new T.Vector3(); let base = 24;
    function put(v, dist) { camera.position.set(v.x + Math.sin(v.yaw) * Math.cos(v.pitch) * dist, v.y + Math.sin(v.pitch) * dist, v.z + Math.cos(v.yaw) * Math.cos(v.pitch) * dist); camera.lookAt(v.x, v.y, v.z); camera.updateMatrixWorld(); }
    function home() { const b = R.bounds; return { x: 0, y: 0.55, z: (b.z0 + b.z1) / 2 }; }
    function fit() {
      width = Math.max(1, host.clientWidth); height = Math.max(1, host.clientHeight); renderer.setSize(width, height, false); camera.aspect = width / height; camera.updateProjectionMatrix(); const b = R.bounds, v = { ...home(), yaw: 0.5, pitch: 0.62 };
      for (base = 12; base < 80; base += 0.5) { put(v, base); let ok = true; for (const x of [b.x0, b.x1]) for (const z of [b.z0, b.z1]) for (const y of [-0.3, x === b.x0 || z === b.z0 ? b.h : 0]) { if (x === b.x1 && z === b.z1 && y > 0) continue; corner.set(x, y, z).project(camera); if (Math.abs(corner.x) > 0.96 || corner.y > 0.93 || corner.y < -0.95) ok = false; } if (ok) break; }
      if (!picked) Object.assign(aim, home()); dirty = true;
    }
    function cheer(id) { const p = people.get(id); if (p && !still) { p.cheer = t + 3.2; burst(p); } dirty = true; }
    /** Both have arrived and can talk. */
    const ready = (...ids) => ids.every(id => { const p = people.get(id); return p && p.chat && !p.path.length; });
    function choose(id) { picked = id && people.has(id) ? id : null; if (picked) aim.zoom = Math.max(aim.zoom, Math.min(2.1, base / 12)); else { Object.assign(aim, home()); aim.zoom = 1; } people.forEach(p => p.tag.classList.toggle('on', p.id === picked)); dirty = true; }

    const v3 = new T.Vector3(), one = new T.Vector3(1, 1, 1), m4 = new T.Matrix4(), q4 = new T.Quaternion(), e3 = new T.Euler();
    function frame(dt) {
      t += dt; people.forEach(p => live(p, dt));
      if (picked) { const p = people.get(picked); aim.x = p.x; aim.y = 0.75; aim.z = p.z; }
      for (const k in view) view[k] = glide(k, dt); put(view, base / view.zoom);
      const gold = [...people.values()].some(p => p.state === 'waiting'); R.mat.material.opacity = gold ? (still ? 0.8 : 0.62 + Math.sin(t * 3) * 0.25) : 0;
      R.tick(t, still); R.slide(still ? 0.5 : view.yaw);
      let flying = false; bit.forEach((b, i) => { if (b.life <= 0) return; flying = true; b.life -= dt; b.v.y -= 5.2 * dt; b.v.multiplyScalar(1 - 0.9 * dt); b.p.addScaledVector(b.v, dt); if (b.p.y < 0.06) { b.p.y = 0.06; b.v.set(0, 0, 0); } bits.setMatrixAt(i, b.life <= 0 ? hidden : m4.compose(b.p, q4.setFromEuler(e3.set(b.r.x + b.life * 7, b.r.y + b.life * 5, b.r.z)), one)); }); if (flying) bits.instanceMatrix.needsUpdate = true;
      renderer.render(scene, camera); label(); dirty = false; return flying;
    }
    // names follow their agents, and move up when two would overlap
    function label() {
      const all = [...people.values()].map(p => { v3.set(p.x, 1.85, p.z).project(camera); return { p, x: (v3.x + 1) / 2 * width, y: (1 - v3.y) / 2 * height, w: p.tag.offsetWidth, h: p.tag.offsetHeight, d: v3.z }; }).filter(a => { const out = a.x < 0 || a.x > width || a.y < 0 || a.y > height + 40; a.p.tag.style.visibility = out ? 'hidden' : ''; return !out; }).sort((a, b) => b.y - a.y), set = [];
      for (const a of all) { for (let k = 0; k < 6; k++) { const hit = set.find(b => Math.abs(a.x - b.x) < (a.w + b.w) / 2 + 3 && a.y > b.y - b.h - 3 && a.y - a.h < b.y); if (!hit) break; a.y = hit.y - hit.h - 4; } set.push(a); const x = Math.min(width - a.w / 2 - 4, Math.max(a.w / 2 + 4, a.x)); a.p.tag.style.transform = `translate(${(x - a.w / 2).toFixed(1)}px,${Math.max(2, a.y - a.h).toFixed(1)}px)`; }
    }

    function loop(now) {
      raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000), busy = [...people.values()].some(p => p.moving) || drag || Math.abs(view.zoom - aim.zoom) + Math.abs(view.yaw - aim.yaw) + Math.abs(view.x - aim.x) + Math.abs(pace.x || 0) + Math.abs(pace.yaw || 0) + Math.abs(pace.zoom || 0) > 0.01;
      if (still ? dirty : busy || dt >= 0.03) { last = now; if (R) frame(still ? 0.016 : dt); }
      raf = requestAnimationFrame(loop);
    }
    const onScreen = () => !document.hidden && host.offsetParent !== null;
    function wake() { if (manual) return; if (onScreen() && alive) { if (!raf) { last = performance.now(); dirty = true; raf = requestAnimationFrame(loop); } } else { cancelAnimationFrame(raf); raf = 0; } }

    // ----- moving furniture: only while the owner is changing the room -----
    const OK = '#2C7BE5', mark = lit(new T.PlaneGeometry(1, 1), OK, { transparent: true, opacity: 0.34, depthWrite: false, depthTest: false, side: T.DoubleSide }); mark.renderOrder = 5; mark.visible = false; scene.add(mark);
    function outline(o, bad) {
      mark.visible = !!o; if (!o) return; const [a, b, c, d] = R3.footprint(o), w = b - a, h = d - c, u = (a + b) / 2, v = (c + d) / 2; mark.material.color.set(bad ? RED : OK); mark.scale.set(w, h, 1);
      if (!o.wall) { mark.rotation.set(-Math.PI / 2, 0, 0); mark.position.set(u, 0.06, v); } else if (o.wall === 'back') { mark.rotation.set(0, 0, 0); mark.position.set(u, v, R3.Z0 + 0.14); } else { mark.rotation.set(0, Math.PI / 2, 0); mark.position.set(R3.X0 + 0.14, v, u); }
    }
    /** `on` is null, or { onPick(id), onChange(plan), onRefuse(sentence) }. */
    function edit(on) { hand = on ? { ...on, id: null, held: null } : null; tags.classList.toggle('quiet', !!on); tags.toggleAttribute('inert', !!on); outline(null); if (on) choose(null); dirty = true; }
    function pick(id) { if (!hand) return; const o = R.layout.pieces.find(p => p.id === id); hand.id = o ? o.id : null; outline(o); dirty = true; }
    function setPlan(next) { layoutOf = R3.clean(next); const deep = R.bounds.z1; build(); if (R.bounds.z1 !== deep) fit(); update(data); if (hand) pick(hand.id); dirty = true; }
    const aimRay = e => { const b = canvas.getBoundingClientRect(); ray.setFromCamera(new T.Vector2((e.clientX - b.left) / b.width * 2 - 1, 1 - (e.clientY - b.top) / b.height * 2), camera); return ray.ray; };
    const onPlane = (r, axis, at) => { const k = (at - r.origin[axis]) / r.direction[axis]; return k > 0 ? r.origin.clone().addScaledVector(r.direction, k) : null; };
    /** Where the pointer is for a piece: a point on the floor, or on the wall it points at. */
    function under(e, o) {
      const r = aimRay(e); if (!o.wall) { const p = onPlane(r, 'y', 0); return p && { x: p.x, z: p.z }; } const l = onPlane(r, 'x', R3.X0), b = onPlane(r, 'z', R3.Z0);
      if (b && (!l || b.x >= R3.X0)) return { wall: 'back', x: b.x, z: R3.Z0, y: b.y }; return l && { wall: 'left', x: R3.X0, z: l.z, y: l.y };
    }
    function grab(e) {
      aimRay(e); let o = ray.intersectObjects([...R.pieces.values()], true)[0]?.object; while (o && !o.userData.piece) o = o.parent; const id = o?.userData.piece || null, piece = id && R.layout.pieces.find(p => p.id === id); if (!piece) return false;
      pick(id); hand.onPick(id); const at = under(e, piece); if (at) hand.held = { piece, off: { x: piece.x - at.x, z: piece.z - at.z, y: (piece.y || 0) - (at.y || 0) }, to: null, x: e.clientX, y: e.clientY }; return true;
    }
    function carry(e) {
      const h = hand.held, at = under(e, h.piece); if (!at || (!h.to && Math.hypot(e.clientX - h.x, e.clientY - h.y) < 5)) return; const snap = v => Math.round(v * 20) / 20, same = at.wall === h.piece.wall, B = R.bounds;
      h.to = { ...h.piece, ...at, x: at.wall ? (at.wall === 'back' ? snap(at.x + (same ? h.off.x : 0)) : at.x) : clamp(snap(at.x + h.off.x), B.x0, B.x1), z: at.wall === 'back' ? at.z : clamp(snap(at.z + h.off.z * (same ? 1 : 0)), B.z0, B.z1) }; if (at.wall) h.to.y = clamp(snap(at.y + h.off.y), 0.4, 2.7);
      h.why = R3.refuse(R.layout, h.to); const g = R.pieces.get(h.piece.id); g.position.set(h.to.x, h.to.wall ? h.to.y : 0.05, h.to.z); if (h.to.wall) g.rotation.y = h.to.wall === 'left' ? Math.PI / 2 : 0; outline(h.to, h.why); dirty = true;
    }
    function let_go() {
      const h = hand.held; hand.held = null; if (!h.to) return; const { x, y, z, wall } = h.to, got = R3.move(layoutOf, rows, h.piece.id, wall ? { x, y, z, wall } : { x, z });
      if (got.why) { const g = R.pieces.get(h.piece.id), o = h.piece; g.position.set(o.x, o.wall ? o.y : 0, o.z); if (o.wall) g.rotation.y = o.wall === 'left' ? Math.PI / 2 : 0; outline(o); dirty = true; hand.onRefuse(R3.WHY[got.why]); } else { setPlan(got.plan); hand.onChange(layoutOf); }
    }

    // ----- hands on: drag to turn, wheel or pinch to come closer, click an agent -----
    let drag = null; const fingers = new Map(), ray = new T.Raycaster(), clamp = (v, a, b) => Math.min(b, Math.max(a, v));
    const spread = () => { const [a, b] = [...fingers.values()]; return Math.hypot(a.x - b.x, a.y - b.y); };
    const on = (el, ev, fn, o) => { el.addEventListener(ev, fn, o); off.push(() => el.removeEventListener(ev, fn, o)); }, off = [];
    on(canvas, 'pointerdown', e => { canvas.setPointerCapture(e.pointerId); fingers.set(e.pointerId, { x: e.clientX, y: e.clientY }); drag = { x: e.clientX, y: e.clientY, yaw: aim.yaw, pitch: aim.pitch, far: fingers.size > 1, gap: fingers.size > 1 ? spread() : 0, zoom: aim.zoom }; if (hand?.held && fingers.size > 1) { hand.held.to = null; setPlan(layoutOf); hand.held = null; } else if (hand && fingers.size === 1) grab(e); });
    on(canvas, 'pointermove', e => { if (!drag || !fingers.has(e.pointerId)) return; fingers.set(e.pointerId, { x: e.clientX, y: e.clientY }); if (hand?.held) return carry(e); if (fingers.size > 1) aim.zoom = clamp(drag.zoom * spread() / Math.max(1, drag.gap), 1, 3.2); else { const dx = e.clientX - drag.x, dy = e.clientY - drag.y; if (Math.hypot(dx, dy) > 5) drag.far = true; if (drag.far) { aim.yaw = clamp(drag.yaw - dx * 0.006, -0.15, 1.35); aim.pitch = clamp(drag.pitch + dy * 0.004, 0.3, 1.15); } } dirty = true; });
    const up = e => { fingers.delete(e.pointerId); if (hand) { if (hand.held) { if (e.type !== 'pointerup' && hand.held.to) { hand.held = null; setPlan(layoutOf); } else let_go(); } else if (drag && !drag.far && e.type === 'pointerup') { pick(null); hand.onPick(null); } } else if (drag && !drag.far && e.type === 'pointerup') { const b = canvas.getBoundingClientRect(); ray.setFromCamera(new T.Vector2((e.clientX - b.left) / b.width * 2 - 1, 1 - (e.clientY - b.top) / b.height * 2), camera); let o = ray.intersectObjects([...people.values()].map(p => p.body.root), true)[0]?.object; while (o && !o.userData.id) o = o.parent; onPick(o ? o.userData.id : null); } if (!fingers.size) drag = null; }; on(canvas, 'pointerup', up); on(canvas, 'pointercancel', up);
    on(canvas, 'wheel', e => { e.preventDefault(); aim.zoom = clamp(aim.zoom * Math.exp(-e.deltaY * 0.0015), 1, 3.2); dirty = true; }, { passive: false });
    on(document, 'visibilitychange', wake); on(calm, 'change', () => { still = calm.matches; dirty = true; }); on(nightly, 'change', () => { night = isNight(); if (rows) { build(); people.forEach(p => { const seen = LIGHT[night ? 'night' : 'day'].seen; p.body?.root.traverse(n => { for (const m of [n.material ?? []].flat()) m.envMapIntensity = seen; }); p.item = null; }); update(data); fit(); } });
    const size = new ResizeObserver(() => { if (R && host.clientWidth) fit(); wake(); }); size.observe(host); off.push(() => size.disconnect());

    figures.ready.then(() => { dirty = true; }); update({ agents: [], board: null }); Object.assign(view, aim, still ? {} : { zoom: 0.72, yaw: 0.95 }); wake();
    return { update, select: choose, cheer, ready, frame, resize: fit, edit, setPlan, pick, get plan() { return layoutOf; }, get layout() { return R.layout; }, get alive() { return !!raf; }, destroy() { alive = false; cancelAnimationFrame(raf); off.forEach(f => f()); [...people.values()].forEach(drop); dispose(scene); grain?.dispose(); patch?.dispose(); grain = patch = null; env.dispose(); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); tags.remove(); } };
  }

  /** One character on a turntable, for choosing a look. Returns { set(look), destroy() }. */
  function preview(host, look, { manual = false } = {}) {
    let still = calm.matches; const { renderer, scene, camera, canvas } = studio(host), env = scene.environment, calmer = () => { still = calm.matches; dirty = true; };
    scene.add(new Shape().cyl(0.78, 0.84, 0.1, '#D9C3A2', 0, -0.05, 0, 0, 0, 0, 56).cyl(0.7, 0.7, 0.012, '#E7D5B9', 0, -0.002, 0, 0, 0, 0, 56).mesh(clay(), false));
    let body = null, item = null, spin = 0.35, want = 0.35, raf = 0, last = performance.now(), t = 0, hello = 0, drag = null, alive = true, dirty = true;
    function set(next) { const L = { ...DEFAULT, ...next }; for (const o of [body?.root, item]) if (o) { scene.remove(o); dispose(o); } body = character(L, { light: false }); item = trinket(L.desk); item.position.set(0.52, 0.01, 0.3); scene.add(body.root, item); if (!drag) want = 0.35 + Math.round((want - 0.35) / (Math.PI * 2)) * Math.PI * 2; hello = t + 1.6; if (host.clientWidth) aim(); dirty = true; }
    function fit() { const w = Math.max(1, host.clientWidth), h = Math.max(1, host.clientHeight); renderer.setSize(w, h, false); camera.aspect = w / h; aim(); dirty = true; }
    function aim() { figures.aim(camera, body.model, 'full', { scale: TALL, turn: 0, near: 0.92 }); }
    function frame(dt) { t += dt; if (!drag && !still) want += dt * 0.28; spin = still ? want : damp(spin, want, 9, dt); body.root.rotation.y = spin; body.tick(t < hello ? 'cheer' : 'stand', false, t, dt, still); renderer.render(scene, camera); dirty = false; }
    function loop(now) { raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000); if (still ? dirty : dt >= 0.015) { last = now; if (!document.hidden && host.offsetParent) frame(dt); } raf = requestAnimationFrame(loop); }
    canvas.addEventListener('pointerdown', e => { canvas.setPointerCapture(e.pointerId); drag = { x: e.clientX, w: want }; }); canvas.addEventListener('pointermove', e => { if (drag) { want = drag.w + (e.clientX - drag.x) * 0.012; dirty = true; } }); canvas.addEventListener('pointerup', () => { drag = null; }); canvas.addEventListener('pointercancel', () => { drag = null; });
    calm.addEventListener('change', calmer); const size = new ResizeObserver(fit); size.observe(host); set(look); hello = 0; fit(); figures.ready.then(() => { dirty = true; }); if (!manual) raf = requestAnimationFrame(loop);
    return { set, frame, destroy() { alive = false; cancelAnimationFrame(raf); calm.removeEventListener('change', calmer); size.disconnect(); dispose(scene); grain?.dispose(); grain = null; env.dispose(); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); } };
  }

  // ---------- faces: an agent's avatar outside the office ----------
  const MOODS = { idle: 'stand', thinking: 'think', speaking: 'talk', listening: 'listen', waiting: 'wave', error: 'slump', done: 'cheer', working: 'work', sleeping: 'sleep' };
  let shutter = null; const album = new Map();
  function darkroom() { const r = new T.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true }); r.toneMapping = T.ACESFilmicToneMapping; const scene = new T.Scene(); figures.lights(scene, figures.room(r)); return { r, scene, camera: new T.PerspectiveCamera(22, 1, 0.5, 30) }; }
  /** A still picture of a look, as a data address: for lists and other small places. Each is drawn once. */
  function picture(look, { size = 96, mood = 'idle', face = true } = {}) {
    const key = JSON.stringify([{ ...DEFAULT, ...look, desk: '' }, size, mood, face]); let url = album.get(key); if (url) return url;
    shutter ||= darkroom();
    const { scene, camera } = shutter, body = character(look, { shadows: false }); figures.aim(camera, body.model, face ? 'portrait' : 'full', { scale: TALL }); body.tick(MOODS[mood] || 'stand', false, 0, 10, true); scene.add(body.root); shutter.r.setSize(size, size, false); shutter.r.render(scene, camera); url = shutter.r.domElement.toDataURL(); scene.remove(body.root);
    // The one before is let go only now, so the graphics chip keeps its programs from one picture to the next.
    if (shutter.last) dispose(shutter.last); shutter.last = body.root;
    if (album.size > 200) album.clear(); album.set(key, url); return url;
  }
  /** A small avatar that moves with its mood. It draws only while it is on screen and has something to show. */
  function avatar(host, look, mood = 'idle') {
    const { renderer, scene, camera, canvas } = studio(host), env = scene.environment; camera.fov = 22; renderer.shadowMap.enabled = false;
    let body = null, worn = look, big = false, raf = 0, last = 0, t = 0, alive = true, since = 0, seen = true, still = calm.matches;
    const rests = () => still || (mood === 'idle' && t - since > 1.5);
    function draw(dt) { t += dt; body.tick(MOODS[mood] || 'stand', false, t, dt, still); renderer.render(scene, camera); }
    // At rest it wakes for a moment now and then, to blink and look around.
    let nap = 0; function loop(now) { raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000); if (dt >= 0.03) { last = now; draw(dt); } if (rests()) { nap = still ? 0 : setTimeout(() => { since = t; wake(); }, 9000); return; } raf = requestAnimationFrame(loop); }
    function wake() { clearTimeout(nap); if (!alive || raf || !seen || document.hidden) return; last = performance.now() - 33; raf = requestAnimationFrame(loop); }
    function fit() { const w = Math.max(1, host.clientWidth), h = Math.max(1, host.clientHeight); renderer.setSize(w, h, false); camera.aspect = w / h; if (big !== w > 220) { big = w > 220; setLook(worn); } else { aim(); draw(still ? 10 : 0.001); } }
    const aim = () => figures.aim(camera, body.model, 'portrait', { scale: TALL });
    const setLook = next => { worn = next; if (body) { scene.remove(body.root); dispose(body.root); } body = character(next, { light: !big, shadows: false }); scene.add(body.root); aim(); since = t; draw(still ? 10 : 0.001); wake(); };
    const eye = new IntersectionObserver(es => { seen = es[es.length - 1].isIntersecting; if (seen) wake(); else { cancelAnimationFrame(raf); raf = 0; clearTimeout(nap); } }), size = new ResizeObserver(fit), calmer = () => { still = calm.matches; draw(10); wake(); }, shown = () => { if (document.hidden) { cancelAnimationFrame(raf); raf = 0; clearTimeout(nap); } else wake(); };
    calm.addEventListener('change', calmer); document.addEventListener('visibilitychange', shown); setLook(look); figures.ready.then(() => { if (alive) draw(still ? 10 : 0.001); }); size.observe(host); eye.observe(host);
    return { look: setLook, mood(next) { if (next === mood) return; mood = next; since = t; if (still) draw(10); wake(); }, destroy() { alive = false; cancelAnimationFrame(raf); clearTimeout(nap); eye.disconnect(); size.disconnect(); calm.removeEventListener('change', calmer); document.removeEventListener('visibilitychange', shown); dispose(scene); env.dispose(); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); } };
  }

  /** A still picture of a piece of furniture, in the colours of a plan. */
  function thing(kind, plan, size = 160) {
    shutter ||= darkroom(); const { r, scene, camera } = shutter, K = R3.KINDS[kind], f = furniture({ kind, ...R3.piece(R3.clean(plan), { kind, turn: 0, size: 1 }, false) }, false, undefined, materialsOf(R3.clean(plan), false)), box = f.group.children.filter(m => m.geometry && m.scale.x === 1).map(m => { m.geometry.computeBoundingBox(); return m.geometry.boundingBox.clone().translate(m.position); }).reduce((p, q) => p.union(q)), c = box.getCenter(new T.Vector3()), far = box.getSize(new T.Vector3()).length() / 2 / Math.sin(11 * Math.PI / 180) * 0.92;
    const [a, b] = K.wall ? [0.35, 0.12] : K.flat ? [0.4, 0.75] : [0.6, 0.4]; camera.position.set(c.x + Math.sin(a) * Math.cos(b) * far, c.y + Math.sin(b) * far, c.z + Math.cos(a) * Math.cos(b) * far); camera.near = 0.1; camera.far = 60; camera.lookAt(c); camera.updateProjectionMatrix();
    f.tick?.(1.3, false); scene.add(f.group); r.setSize(size, size, false); r.render(scene, camera); const url = r.domElement.toDataURL(); scene.remove(f.group); dispose(f.group); camera.near = 0.5; camera.far = 30; return url;
  }

  globalThis.HeronOffice = { thing, ready: figures.ready, mount, preview, picture, avatar, editor, shuffle, OPTIONS, COLORS, SKINS, DEFAULT };
})();
