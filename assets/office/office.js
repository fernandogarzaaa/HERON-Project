// The office: every agent as a small 3D character who is seen doing what the agent is really doing.
//
// Loaded only when the Office is opened, after three.min.js (which defines `HeronThree`). Everything
// here is drawn from code: there are no models, textures or fonts to fetch. The page tells the office
// what each agent is doing (`GET /api/office`); the office never decides that itself.
//
// Cost: nothing runs unless the office is on screen. It draws 60 frames a second while something is
// moving across the room, 30 otherwise, and with reduced motion only when something changed.
(() => {
  'use strict';
  const T = globalThis.HeronThree;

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
  const paintOf = (c, other) => COLORS[c] || (/^#[0-9a-f]{6}$/i.test(c) ? c : other);
  const BUILDS = { regular: [1, 1, 1], small: [0.84, 0.8, 0.84], tall: [0.97, 1.13, 0.97], round: [1.17, 0.97, 1.17] };
  const INK = '#1E2731', WHITE = '#F7F5F0', BEAK = '#D9743A', GOLD = '#E3A81C', VIOLET = '#8E78C8', RED = '#C8473B', GREEN = '#3FA277';

  // ---------- building ----------
  // Shapes are collected with their colour and joined into one mesh, so a whole room is one draw call.
  class Shape {
    constructor() { this.parts = []; }
    add(geo, color, x = 0, y = 0, z = 0, rx = 0, ry = 0, rz = 0, sx = 1, sy = sx, sz = sx) {
      const g = geo.index ? geo.toNonIndexed() : geo; g.deleteAttribute('uv');
      g.applyMatrix4(new T.Matrix4().compose(new T.Vector3(x, y, z), new T.Quaternion().setFromEuler(new T.Euler(rx, ry, rz)), new T.Vector3(sx, sy, sz)));
      const c = new T.Color(color), n = g.attributes.position.count, a = new Float32Array(n * 3);
      for (let i = 0; i < n; i++) { a[i * 3] = c.r; a[i * 3 + 1] = c.g; a[i * 3 + 2] = c.b; }
      g.setAttribute('color', new T.BufferAttribute(a, 3)); this.parts.push(g); return this;
    }
    box(w, h, d, color, x, y, z, r = 0.04, rx, ry, rz) { return this.add(new T.RoundedBoxGeometry(w, h, d, 2, Math.min(r, w / 2.01, h / 2.01, d / 2.01)), color, x, y, z, rx, ry, rz); }
    cyl(r1, r2, h, color, x, y, z, rx, ry, rz, n = 24) { return this.add(new T.CylinderGeometry(r1, r2, h, n), color, x, y, z, rx, ry, rz); }
    ball(r, color, x, y, z, sx, sy, sz) { return this.add(new T.SphereGeometry(r, 24, 18), color, x, y, z, 0, 0, 0, sx, sy, sz); }
    pill(r, len, color, x, y, z, rx, ry, rz) { return this.add(new T.CapsuleGeometry(r, len, 6, 16), color, x, y, z, rx, ry, rz); }
    cone(r, h, color, x, y, z, rx, ry, rz) { return this.add(new T.ConeGeometry(r, h, 20), color, x, y, z, rx, ry, rz); }
    ring(r, t, color, x, y, z, rx, ry, rz, arc) { return this.add(new T.TorusGeometry(r, t, 10, 32, arc), color, x, y, z, rx, ry, rz); }
    mesh(mat, shadow = true) { const m = new T.Mesh(T.mergeGeometries(this.parts), mat); this.parts.forEach(p => p.dispose()); m.castShadow = shadow; m.receiveShadow = true; return m; }
  }
  const clay = () => new T.MeshStandardMaterial({ vertexColors: true, roughness: 0.78, metalness: 0 });
  const shade = (c, by) => '#' + new T.Color(c).offsetHSL(0, 0, by).getHexString();
  const dispose = o => o.traverse(n => { n.geometry?.dispose(); if (n.material) for (const m of [n.material].flat()) { m.map?.dispose(); m.dispose(); } });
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
  // About 1.3 tall and facing +z. Joints: root > hips > (torso, head, arms, legs). `pose()` sets where
  // each joint is going and `tick()` eases it there, so every change of mind is a smooth movement.
  function character(look) {
    const L = { ...DEFAULT, ...look }, main = paintOf(L.color, COLORS.slate), fit = paintOf(L.outfit, COLORS.clay), mat = clay();
    const root = new T.Group(), hips = new T.Group(), head = new T.Group(), torso = new T.Group(); root.add(hips); hips.add(torso); torso.add(head);
    const joint = (parent, x, y, z, shape) => { const g = new T.Group(); g.position.set(x, y, z); g.add(shape.mesh(mat)); parent.add(g); return g; };
    const heron = L.body === 'heron', owl = L.body === 'owl', bird = heron || owl, robot = L.body === 'robot', cat = L.body === 'cat', person = L.body === 'person', frog = L.body === 'frog', dragon = L.body === 'dragon', is = b => L.body === b;
    const skin = SKINS[L.skin] || SKINS.s2, face = person ? skin : robot ? '#25303B' : heron ? WHITE : main, pale = L.color === 'cream' ? WHITE : shade(main, 0.2);

    // legs
    const leg = side => {
      const s = new Shape();
      if (bird) s.cyl(0.028, 0.028, 0.28, BEAK, 0, -0.13, 0).box(0.13, 0.035, 0.19, BEAK, 0, -0.283, 0.05, 0.017);
      else s.pill(0.078, 0.13, person ? '#46566A' : robot ? shade(main, -0.12) : main, 0, -0.13, 0).box(0.16, 0.09, 0.22, person ? WHITE : robot ? shade(fit, -0.05) : frog || dragon || is('bear') ? shade(main, -0.08) : person ? INK : is('fox') ? INK : WHITE, 0, -0.255, 0.035, 0.044);
      return joint(hips, side * (bird ? 0.085 : 0.105), 0.30, 0, s);
    };
    const legL = leg(-1), legR = leg(1);

    // torso
    const b = new Shape(); torso.position.y = 0.30;
    if (robot) { b.box(0.46, 0.44, 0.36, main, 0, 0.23, 0, 0.12).box(0.26, 0.18, 0.05, shade(main, 0.12), 0, 0.27, 0.17, 0.024); if (L.mark === 'none') b.ball(0.034, fit, -0.06, 0.27, 0.2).box(0.09, 0.03, 0.02, INK, 0.05, 0.29, 0.198, 0.009).box(0.09, 0.03, 0.02, INK, 0.05, 0.245, 0.198, 0.009); b.cyl(0.09, 0.09, 0.1, shade(main, -0.15), 0, 0.47, 0); }
    else if (heron) b.ball(0.25, main, 0, 0.21, -0.03, 1, 0.98, 1.08).ball(0.2, WHITE, 0, 0.2, 0.09, 0.95, 1.05, 0.85).cone(0.13, 0.3, shade(main, -0.08), 0, 0.17, -0.33, -1.9).cyl(0.085, 0.13, 0.2, WHITE, 0, 0.44, 0.02);
    else if (owl) { b.ball(0.265, main, 0, 0.24, -0.02, 1, 1.12, 0.98).ball(0.21, pale, 0, 0.2, 0.09, 0.95, 1.1, 0.85).cone(0.12, 0.24, shade(main, -0.1), 0, 0.06, -0.27, -2.2);
      for (const [x, y] of [[-0.09, 0.27], [0, 0.27], [0.09, 0.27], [-0.05, 0.18], [0.05, 0.18]]) b.ball(0.022, shade(main, -0.06), x, y, 0.262 - Math.abs(x) * 0.25, 1.3, 0.7, 0.5); }
    else b.add(new T.CapsuleGeometry(0.215, 0.13, 8, 24), fit, 0, 0.24, 0, 0, 0, 0, 1, 1, 0.88).ring(0.12, 0.035, shade(fit, 0.08), 0, 0.445, 0, Math.PI / 2);
    // what is worn, over whatever the body is. `front` is where the chest is, `neck` where the head sits on it.
    const neck = robot ? 0.475 : heron ? 0.46 : 0.45, collar = robot ? 0.155 : heron ? 0.112 : 0.135, front = robot ? 0.205 : heron ? 0.155 : owl ? 0.235 : 0.2, half = Math.PI / 2;
    // on somebody dressed in the outfit's colour, what is worn needs a shade of its own
    const own = robot || bird ? fit : shade(fit, new T.Color(fit).getHSL({}).l > 0.6 ? -0.28 : -0.16);
    if (L.wear === 'scarf') b.ring(collar, 0.045, own, 0, neck, 0.02, half).box(0.09, 0.2, 0.04, own, 0.09, neck - 0.11, heron ? 0.15 : front + 0.01, 0.019, -0.25, 0, 0.2);
    if (L.wear === 'tie') b.box(0.075, 0.055, 0.04, own, 0, neck - 0.045, front - 0.01, 0.018, -0.2).box(0.085, 0.2, 0.028, own, 0, neck - 0.17, front + 0.018, 0.013, -0.1);
    if (L.wear === 'bowtie') { for (const s of [-1, 1]) b.cone(0.062, 0.1, own, s * 0.052, neck - 0.045, front + 0.012, 0, 0, s * half); b.ball(0.028, shade(own, 0.08), 0, neck - 0.045, front + 0.02); }
    if (L.wear === 'cape') { b.ring(collar + 0.02, 0.035, own, 0, neck - 0.02, 0, half).ball(0.03, WHITE, 0, neck - 0.03, collar + 0.045); }
    if (L.wear === 'backpack') { b.box(0.34, 0.34, 0.17, own, 0, 0.24, -front - 0.1, 0.07).box(0.24, 0.13, 0.06, shade(own, 0.08), 0, 0.17, -front - 0.19, 0.028); for (const s of [-1, 1]) b.box(0.05, 0.27, 0.03, own, s * 0.13, 0.3, front - 0.005, 0.014, -0.12); }
    if (L.mark !== 'none' && !robot) emblem(b, L.mark, bird ? fit : WHITE, 0, bird ? 0.2 : 0.24, front + (heron ? 0.11 : owl ? 0.045 : 0.004));
    if (L.mark !== 'none' && robot) emblem(b, L.mark, fit, 0, 0.27, 0.198);
    torso.add(b.mesh(mat));
    let cape = null;
    if (L.wear === 'cape') { cape = new T.Group(); cape.position.set(0, neck - 0.02, -collar - 0.02); const cloth = new Shape(), wide = robot ? 0.5 : 0.46; for (let i = 0; i < 7; i++) { const x = (i - 3) / 3; cloth.box(wide / 6.2, 0.5, 0.03, i % 2 ? own : shade(own, 0.03), x * wide * 0.44, -0.24, -0.13 + Math.abs(x) * 0.05, 0.014, 0.3, x * 0.35, x * 0.12); } cape.add(cloth.mesh(mat)); torso.add(cape); }
    let tail = null;
    if (cat) { tail = joint(torso, 0, 0.06, -0.17, new Shape().add(new T.TubeGeometry(new T.CatmullRomCurve3([[0, 0, 0], [0, 0.02, -0.16], [0, 0.18, -0.26], [0, 0.36, -0.2]].map(p => new T.Vector3(...p))), 20, 0.042, 10), main).ball(0.048, WHITE, 0, 0.36, -0.2)); }

    const tailed = shape => { tail = joint(torso, 0, 0.06, -0.17, shape); };
    if (is('dog')) tailed(new Shape().cone(0.05, 0.26, main, 0, 0.1, -0.1, -0.7).ball(0.042, WHITE, 0, 0.21, -0.19));
    if (is('fox')) tailed(new Shape().ball(0.12, main, 0, 0.08, -0.18, 0.85, 0.95, 1.5).ball(0.1, main, 0, 0.19, -0.32, 0.9, 1.25, 0.95).ball(0.075, WHITE, 0, 0.31, -0.35, 0.9, 1.25, 0.9));
    if (is('bear')) tailed(new Shape().ball(0.06, main, 0, 0.02, -0.05));
    if (is('rabbit')) tailed(new Shape().ball(0.085, WHITE, 0, 0.02, -0.06));
    if (dragon) { tailed(new Shape().cone(0.12, 0.5, main, 0, 0, -0.2, -half - 0.15).cone(0.07, 0.13, fit, 0, 0.06, -0.47, -half + 0.2)); }
    let wings = [];
    if (dragon) wings = [-1, 1].map(side => { const w = new Shape(), at = (x, y) => [side * x, y]; w.add(plate([[at(0, 0.05), at(0, -0.1)], [at(0.14, 0.2), at(0.11, -0.05)], [at(0.27, 0.3), at(0.2, -0.13)], [at(0.36, 0.25), at(0.3, -0.02)], [at(0.46, 0.08), at(0.44, 0.03)]]), fit).pill(0.02, 0.32, shade(fit, -0.12), side * 0.13, 0.17, 0, 0, 0, -side * 0.83); return joint(torso, side * 0.1, 0.36, -0.22, w); });

    // arms, or wings
    const arm = side => {
      const s = new Shape();
      if (bird) s.add(new T.SphereGeometry(0.17, 20, 14), shade(main, -0.06), 0, -0.13, -0.01, 0, 0, 0, 0.4, 1.12, 0.78).add(new T.SphereGeometry(0.12, 16, 12), owl ? shade(main, -0.14) : INK, 0, -0.27, -0.02, 0, 0, 0, 0.35, 0.8, 0.7);
      else s.pill(0.062, 0.17, robot ? shade(main, -0.12) : fit, 0, -0.12, 0).ball(0.073, robot ? fit : person ? skin : dragon || frog || is('bear') ? main : is('fox') ? INK : WHITE, 0, -0.27, 0);
      const g = joint(torso, side * (robot ? 0.29 : bird ? 0.235 : 0.245), 0.38, 0, s); g.rotation.order = 'ZXY'; return g;
    };
    const armL = arm(-1), armR = arm(1);

    // head
    head.position.y = robot ? 0.5 : heron ? 0.55 : 0.46;
    const h = new Shape(); let eyeZ = 0.262, eyeY = 0.27, eyeX = 0.105, top = 0.55, wide = 0.3;
    if (robot) { h.box(0.62, 0.48, 0.46, main, 0, 0.26, 0, 0.15).box(0.5, 0.33, 0.06, face, 0, 0.26, 0.215, 0.028).cyl(0.06, 0.06, 0.06, fit, -0.325, 0.26, 0, 0, 0, Math.PI / 2).cyl(0.06, 0.06, 0.06, fit, 0.325, 0.26, 0, 0, 0, Math.PI / 2); top = 0.49; wide = 0.34; eyeZ = 0.247; eyeY = 0.29;
      if (L.hat === 'none') h.cyl(0.014, 0.014, 0.16, INK, 0, 0.57, 0).ball(0.045, fit, 0, 0.67, 0); }
    else if (heron) { top = 0.45; wide = 0.235; eyeZ = 0.178; eyeY = 0.255; eyeX = 0.115;
      h.ball(0.235, WHITE, 0, 0.22, 0, 1, 0.97, 1).add(new T.SphereGeometry(0.242, 24, 12, 0, Math.PI * 2, 0, 1.15), main, 0, 0.222, -0.012, -0.35)
        .cone(0.062, 0.46, BEAK, 0, 0.185, 0.41, Math.PI / 2 + 0.06);
      if (['none', 'headphones', 'flower'].includes(L.hat)) for (const [x, r] of [[-0.03, -0.15], [0.03, 0.15], [0, 0]]) h.cone(0.03, 0.34, x ? main : INK, x, 0.38, -0.29, -2.0, 0, r); }
    else { h.ball(0.3, face, 0, 0.26, 0, 1, 0.94, 0.94);
      const bareTop = ['none', 'headphones', 'flower'].includes(L.hat);
      if (owl) { eyeX = 0.118; eyeZ = 0.29; eyeY = 0.28; top = 0.53; for (const s of [-1, 1]) h.ball(0.125, WHITE, s * 0.112, 0.275, 0.2, 1, 1, 0.55).cone(0.07, 0.2, shade(main, -0.08), s * 0.19, 0.52, 0.02, 0, 0, -s * 0.5); }
      if (is('dog')) { top = 0.54; for (const s of [-1, 1]) h.ball(0.115, shade(main, -0.16), s * 0.29, 0.29, 0.0, 0.42, 1.45, 0.85); h.ball(0.13, WHITE, 0, 0.175, 0.21, 1.05, 0.74, 0.85).ball(0.042, INK, 0, 0.225, 0.315, 1.25, 0.85, 0.8).ball(0.1, shade(main, -0.16), 0.1, 0.3, 0.2, 0.95, 1.1, 0.6); }
      if (is('fox')) { top = 0.53; for (const s of [-1, 1]) h.cone(0.115, 0.26, main, s * 0.185, 0.54, 0, 0, 0, -s * 0.24).cone(0.07, 0.17, INK, s * 0.183, 0.525, 0.045, 0.1, 0, -s * 0.24).ball(0.125, WHITE, s * 0.13, 0.175, 0.17, 1.1, 0.72, 0.75); h.cone(0.115, 0.24, main, 0, 0.2, 0.32, half + 0.1).ball(0.034, INK, 0, 0.19, 0.44); }
      if (is('bear')) { top = 0.54; for (const s of [-1, 1]) h.ball(0.105, main, s * 0.215, 0.48, -0.01, 1, 1, 0.6).ball(0.062, pale, s * 0.215, 0.48, 0.045, 1, 1, 0.5); h.ball(0.125, pale, 0, 0.18, 0.21, 1.1, 0.8, 0.8).ball(0.038, INK, 0, 0.225, 0.305, 1.35, 0.9, 0.8); }
      if (is('rabbit')) { top = 0.53; for (const s of [-1, 1]) h.ball(0.09, main, s * 0.13, bareTop ? 0.68 : 0.6, -0.05, 0.75, 2.5, 0.5, 0).ball(0.055, '#EBA9B0', s * 0.13, bareTop ? 0.67 : 0.59, -0.012, 0.72, 3.0, 0.4); h.ball(0.1, WHITE, 0, 0.175, 0.22, 1.25, 0.75, 0.75).ball(0.026, '#D97F8B', 0, 0.225, 0.29, 1.3, 0.8, 0.8).box(0.05, 0.05, 0.02, WHITE, 0, 0.105, 0.285, 0.008); }
      if (dragon) { top = 0.53; for (const s of [-1, 1]) h.cone(0.05, 0.2, WHITE, s * 0.16, 0.55, -0.05, -0.35, 0, -s * 0.2).cone(0.07, 0.2, fit, s * 0.32, 0.3, -0.06, -0.3, 0, -s * 1.25).ball(0.018, shade(main, -0.25), s * 0.05, 0.215, 0.36); h.ball(0.15, main, 0, 0.17, 0.22, 1.1, 0.68, 1).ball(0.13, pale, 0, 0.135, 0.22, 1.1, 0.55, 1); if (bareTop) for (const [y, z] of [[0.55, -0.06], [0.48, -0.2], [0.35, -0.29]]) h.cone(0.045, 0.12, fit, 0, y, z, -0.3 - (0.55 - y) * 4); }
      if (frog) { top = 0.5; eyeX = 0.15; eyeY = 0.5; eyeZ = 0.175; for (const s of [-1, 1]) h.ball(0.105, main, s * 0.15, 0.48, 0.08).ball(0.078, WHITE, s * 0.15, 0.495, 0.118); h.ball(0.2, pale, 0, 0.13, 0.13, 1.15, 0.6, 0.85); }
      if (cat) { for (const s of [-1, 1]) h.cone(0.12, 0.2, main, s * 0.175, 0.53, 0, 0, 0, -s * 0.28).cone(0.075, 0.14, '#EBA9B0', s * 0.172, 0.515, 0.045, 0.1, 0, -s * 0.28); h.ball(0.12, WHITE, 0, 0.18, 0.2, 1.15, 0.72, 0.7).ball(0.028, '#D97F8B', 0, 0.225, 0.285, 1.2, 0.8, 0.8); top = 0.53; }
      if (person) { for (const s of [-1, 1]) h.ball(0.05, skin, s * 0.295, 0.25, 0);
        h.ball(0.028, shade(skin, -0.05), 0, 0.215, 0.285);
        if (L.hair !== 'bald') h.add(new T.SphereGeometry(0.318, 28, 16, 0, Math.PI * 2, 0, 1.5), main, 0, 0.275, -0.03, -0.5);
        if (bareTop && ['short', 'long', 'bun'].includes(L.hair)) h.ball(0.12, main, -0.09, 0.49, 0.17, 1.5, 0.62, 0.8);
        if (L.hair === 'long') { h.ball(0.27, main, 0, 0.1, -0.16, 1.1, 1.2, 0.62); for (const s of [-1, 1]) h.pill(0.075, 0.26, main, s * 0.28, 0.12, -0.02, 0, 0, s * 0.06); }
        if (L.hair === 'bun') h.ball(0.13, main, 0, bareTop ? 0.62 : 0.42, bareTop ? -0.1 : -0.33);
        if (L.hair === 'curly') for (let i = 0; i < 26; i++) { const a = i * 2.4, up = 1 - i / 26 * 1.25, r = Math.sqrt(Math.max(0, 1 - up * up)), z = Math.cos(a) * r; if ((z > 0.45 && up < 0.62) || (!bareTop && up > 0.45)) continue; h.ball(0.105, i % 3 ? main : shade(main, 0.03), Math.sin(a) * r * 0.31, 0.27 + up * 0.29, z * 0.29 - 0.02); }
        if (L.hair === 'spiky' && bareTop) for (let i = 0; i < 11; i++) { const x = (i % 4 - 1.5) * 0.12 + (i > 7 ? 0.06 : 0), z = 0.14 - Math.floor(i / 4) * 0.16; h.cone(0.075, 0.24, main, x * 1.1, 0.56 - Math.abs(x) * 0.42 - Math.max(0, -z) * 0.25, z, z * 1.6 + 0.12, 0, -x * 2.6); }
        top = 0.56; } }
    // hats sit on the top of the head, whatever its height
    const y = top, w = wide / 0.3, hat = L.hat;
    if (hat === 'cap') h.add(new T.SphereGeometry(0.27 * w, 24, 12, 0, Math.PI * 2, 0, Math.PI / 2), fit, 0, y - 0.15, -0.01, 0, 0, 0, 1.05, 0.8, 1.05).box(0.34 * w, 0.03, 0.24, shade(fit, -0.08), 0, y - 0.13, 0.33 * w, 0.014, 0.12).ball(0.028, WHITE, 0, y + 0.065, -0.01);
    if (hat === 'beanie') h.add(new T.SphereGeometry(0.28 * w, 24, 12, 0, Math.PI * 2, 0, Math.PI / 2), fit, 0, y - 0.16, -0.02, -0.08, 0, 0, 1.06, 0.98, 1.06).ring(0.28 * w, 0.042, shade(fit, 0.1), 0, y - 0.15, -0.02, Math.PI / 2 - 0.08).ball(0.07, WHITE, 0, y + 0.13, -0.04);
    if (hat === 'party') h.cone(0.15 * w, 0.34, fit, 0.03, y + 0.1, 0, 0, 0, -0.1).ball(0.05, WHITE, 0.047, y + 0.275, 0).ring(0.115 * w, 0.017, WHITE, 0.022, y + 0.02, 0, Math.PI / 2, 0.1);
    if (hat === 'tophat') h.cyl(0.3 * w, 0.3 * w, 0.03, INK, 0, y - 0.045, 0).cyl(0.2 * w, 0.185 * w, 0.27, INK, 0, y + 0.09, 0).cyl(0.193 * w, 0.193 * w, 0.06, fit, 0, y, 0);
    if (hat === 'flower') { const fx = 0.19 * w, fy = y - 0.08, fz = 0.13 * w; for (let i = 0; i < 6; i++) h.ball(0.045, WHITE, fx + Math.cos(i * 1.047) * 0.062, fy + Math.sin(i * 1.047) * 0.062, fz + 0.02, 1, 1, 0.6); h.ball(0.04, BEAK, fx, fy, fz + 0.045); }
    if (hat === 'crown') { h.add(new T.CylinderGeometry(0.21 * w, 0.19 * w, 0.1, 32), fit, 0, y + 0.0, 0).ring(0.2 * w, 0.022, shade(fit, 0.06), 0, y - 0.045, 0, half); h.cyl(0.19 * w, 0.185 * w, 0.06, shade(fit, -0.12), 0, y - 0.03, 0); for (let i = 0; i < 6; i++) { const a = i * Math.PI / 3; h.cone(0.062 * w, 0.14, fit, Math.sin(a) * 0.195 * w, y + 0.095, Math.cos(a) * 0.195 * w).ball(0.026, WHITE, Math.sin(a) * 0.195 * w, y + 0.175, Math.cos(a) * 0.195 * w); } }
    if (hat === 'wizard') { h.cyl(0.4 * w, 0.41 * w, 0.03, shade(fit, -0.05), 0, y - 0.07, 0, -0.05).cone(0.23 * w, 0.42, fit, 0, y + 0.13, -0.02, -0.1).cone(0.1 * w, 0.22, fit, 0.02, y + 0.37, -0.09, -0.6, 0, -0.2).ring(0.205 * w, 0.025, WHITE, 0, y - 0.025, 0, half - 0.05); emblem(h, 'star', WHITE, 0, y + 0.12, 0.145 * w, -0.5); }
    if (hat === 'cowboy') { h.cyl(0.42 * w, 0.4 * w, 0.03, fit, 0, y - 0.07, 0).ball(0.2 * w, fit, 0, y + 0.04, 0, 0.92, 0.95, 1.1).ring(0.2 * w, 0.02, shade(fit, -0.2), 0, y - 0.035, 0, half); for (const s of [-1, 1]) h.pill(0.032, 0.36 * w, shade(fit, 0.03), s * 0.385 * w, y - 0.045, 0, half); h.ball(0.07 * w, shade(fit, -0.08), 0, y + 0.215, 0, 0.7, 0.4, 2); }
    if (hat === 'hardhat') { h.add(new T.SphereGeometry(0.29 * w, 24, 12, 0, Math.PI * 2, 0, half), fit, 0, y - 0.14, 0, 0, 0, 0, 1.04, 0.86, 1.06).cyl(0.35 * w, 0.35 * w, 0.03, shade(fit, -0.05), 0, y - 0.135, 0.03).box(0.07, 0.05, 0.5 * w, shade(fit, 0.08), 0, y + 0.1, 0, 0.022); }
    if (hat === 'chef') { h.cyl(0.215 * w, 0.205 * w, 0.17, WHITE, 0, y + 0.01, 0); for (let i = 0; i < 6; i++) h.ball(0.115 * w, WHITE, Math.sin(i * 1.047) * 0.14 * w, y + 0.15, Math.cos(i * 1.047) * 0.14 * w); h.ball(0.15 * w, WHITE, 0, y + 0.19, 0); }
    if (hat === 'graduate') { h.cyl(0.215 * w, 0.23 * w, 0.13, INK, 0, y - 0.025, 0).box(0.52 * w, 0.028, 0.52 * w, INK, 0, y + 0.05, 0, 0.012, 0, Math.PI / 4).ball(0.022, fit, 0, y + 0.07, 0).cyl(0.009, 0.009, 0.3 * w, fit, 0.13 * w, y + 0.069, 0.08, 0, 1.0, half).cyl(0.024, 0.034, 0.12, fit, 0.27 * w, y - 0.01, 0.16 * w); }
    if (hat === 'santa') { const red = '#B8343C'; h.cone(0.27 * w, 0.36, red, 0, y + 0.09, -0.02, -0.1).cone(0.13 * w, 0.28, red, 0.09, y + 0.235, -0.06, -0.3, 0, -1.0).ring(0.255 * w, 0.055, WHITE, 0, y - 0.07, 0, half).ball(0.065, WHITE, 0.23, y + 0.3, -0.09); }
    if (hat === 'headphones') { const r = robot ? 0.37 : wide + 0.035, cy = robot ? 0.26 : heron ? 0.22 : 0.25; h.ring(r, 0.027, INK, 0, cy, 0, 0, 0, 0, Math.PI); for (const s of [-1, 1]) h.cyl(0.1, 0.1, 0.08, fit, s * r, cy, 0, 0, 0, Math.PI / 2).cyl(0.07, 0.07, 0.1, INK, s * r, cy, 0, 0, 0, Math.PI / 2); }
    if (L.glasses !== 'none') { const gz = eyeZ + (owl || frog ? 0.03 : 0.045), dark = L.glasses === 'shades', r = heron ? 0.075 : 0.088, rim = robot ? WHITE : INK;
      if (dark || L.glasses === 'round') { for (const s of [-1, 1]) dark ? h.box(0.17, 0.12, 0.03, robot ? fit : INK, s * eyeX, eyeY, gz, 0.014) : h.ring(r * 0.9, 0.013, rim, s * eyeX, eyeY, gz); h.box(0.06, 0.02, 0.02, !robot ? INK : dark ? fit : WHITE, 0, eyeY + 0.01, gz, 0.009); }
      if (L.glasses === 'goggles') { for (const s of [-1, 1]) h.ring(r, 0.028, fit, s * eyeX, eyeY, gz - 0.005); h.box(0.06, 0.035, 0.03, fit, 0, eyeY, gz, 0.014); if (!frog) h.add(new T.TorusGeometry(robot ? 0.34 : wide + 0.005, 0.02, 8, 40, Math.PI * 1.36), INK, 0, eyeY, 0, half, 0, -Math.PI * 1.18, 1, robot ? 0.8 : 0.95, 1.2); }
      if (L.glasses === 'monocle') { h.ring(r, 0.015, rim, eyeX, eyeY, gz); for (let i = 0; i < 6; i++) h.ball(0.009, rim, eyeX + r + 0.01 * i, eyeY - 0.05 - i * 0.035, gz - 0.015 - i * 0.012); }
      if (L.glasses === 'eyepatch') { h.ball(0.078, INK, eyeX, eyeY, gz - 0.03, 1, 1, 0.35); if (!frog) h.add(new T.TorusGeometry(robot ? 0.345 : wide * 0.99, 0.011, 8, 48), INK, 0, eyeY + 0.03, 0, half + 0.02, robot ? 0 : 0.28, 0, 1, robot ? 0.76 : 0.94, 1); } }
    // the front of the face: under the nose, or the beak's root
    const my = robot ? 0.2 : heron ? 0.16 : owl ? 0.17 : 0.17, mz = robot ? 0.25 : heron ? 0.2 : person ? 0.275 : owl ? 0.285 : frog ? 0.27 : 0.31, whisker = person ? (L.hair === 'bald' ? '#6B5344' : shade(main, -0.05)) : robot ? fit : is('bear') ? INK : shade(main, -0.22);
    if (L.face === 'moustache') for (const s of [-1, 1]) h.pill(0.026, 0.075, whisker, s * 0.052, my + 0.004, mz + 0.012, 0, 0, s * 1.15);
    if (L.face === 'beard') { if (robot) h.box(0.34, 0.1, 0.05, fit, 0, 0.09, 0.235, 0.024); else { for (let i = -3; i <= 3; i++) h.ball(0.075, whisker, i * 0.062, 0.075 + i * i * 0.0125, (heron ? 0.15 : 0.22) - i * i * 0.011, 1, 1.15, 0.8); for (const s of [-1, 1]) if (person) h.pill(0.024, 0.06, whisker, s * 0.045, my + 0.006, mz + 0.005, 0, 0, s * 1.2); } }
    if (L.face === 'blush') for (const s of [-1, 1]) h.ball(0.045, '#E88C93', s * (heron ? 0.155 : robot ? 0.18 : 0.185), robot ? 0.2 : heron ? 0.19 : 0.185, heron ? 0.145 : robot ? 0.243 : 0.215, 1, 0.62, 0.35);
    if (L.face === 'freckles') for (const s of [-1, 1]) for (const [x, y] of [[0.13, 0.2], [0.17, 0.185], [0.15, 0.165]]) h.ball(0.0105, person ? shade(skin, -0.2) : robot ? '#8FE3F2' : INK, s * (x + (heron ? -0.02 : 0)), y, heron ? 0.175 : robot ? 0.247 : 0.292 - (x - 0.1) * 0.6);
    head.add(h.mesh(mat));

    // the face moves, so it is apart
    const inkMat = new T.MeshStandardMaterial({ color: robot ? '#8FE3F2' : INK, roughness: 0.3, emissive: robot ? '#5CCBE0' : '#000', emissiveIntensity: robot ? 0.9 : 0 });
    const eyes = [-1, 1].map(s => { const e = new T.Mesh(new T.SphereGeometry(owl ? 0.055 : robot || frog ? 0.045 : 0.034, 14, 12), inkMat); e.position.set(s * eyeX, eyeY, eyeZ); e.scale.set(1, 1.25, 0.5); head.add(e); return e; });
    let mouth = null;
    if (!bird) { mouth = new T.Mesh(new T.SphereGeometry(0.036, 14, 10), inkMat); mouth.position.set(0, robot ? 0.185 : cat ? 0.165 : is('dog') ? 0.13 : is('bear') ? 0.14 : is('fox') ? 0.12 : dragon ? 0.115 : 0.145, robot ? 0.247 : is('dog') ? 0.312 : is('bear') ? 0.302 : is('fox') ? 0.29 : dragon ? 0.355 : is('rabbit') ? 0.289 : frog ? 0.292 : 0.268); const grin = frog ? 2.6 : 1.1; mouth.scale.set(grin, 0.22, 0.4); head.add(mouth); }
    const beak = bird ? new T.Group() : null;
    if (beak) { const m = (heron ? new Shape().cone(0.045, 0.34, shade(BEAK, -0.1), 0, 0, 0.17, half) : new Shape().cone(0.036, 0.09, shade(BEAK, -0.1), 0, -0.012, 0.035, half + 0.6)).mesh(mat); beak.position.set(0, owl ? 0.2 : 0.155, owl ? 0.27 : 0.17); if (owl) head.add(new Shape().cone(0.05, 0.13, BEAK, 0, 0.205, 0.31, half + 0.75).mesh(mat)); beak.add(m); head.add(beak); }

    // what the pose is easing towards
    const seed = hash(JSON.stringify(L)) % 1000 / 100, now = { y: 0, lean: 0, hx: 0, hy: 0, hz: 0, lx: 0, rx: 0, lz: 0, rz: 0, ll: 0, lr: 0, hop: 0, open: 0 };
    let blink = 1 + seed % 3;
    /** One step. `kind`: stand, walk, sit, type, think, talk, wave, cheer, slump, sip, listen. */
    function tick(kind, seated, t, dt, still) {
      t += seed; const w = still ? 0 : 1, s = f => Math.sin(t * f) * w, p = { y: seated ? 0.02 : 0, lean: 0, hx: 0, hy: 0, hz: 0, lx: 0.05, rx: 0.05, lz: 0.12, rz: 0.12, ll: 0, lr: 0, hop: 0, open: 0 };
      if (seated) { p.ll = p.lr = -1.5; p.lx = p.rx = -0.55; }
      p.hop = s(2) * 0.006; p.hy = s(0.43) * 0.22;
      if (kind === 'walk') { const f = 9.5; p.ll = Math.sin(t * f) * 0.75; p.lr = -p.ll; p.lx = p.lr * 0.8; p.rx = p.ll * 0.8; p.hop = Math.abs(Math.cos(t * f)) * 0.045; p.lean = 0.07; p.hy = 0; p.hz = Math.sin(t * f) * 0.03; }
      if (kind === 'type') { p.lx = -1.12 + s(17) * 0.13; p.rx = -1.12 + Math.sin(t * 17 + 2.2) * 0.13 * w; p.lz = p.rz = -0.12; p.lean = 0.1; p.hx = 0.14 + s(1.3) * 0.05; p.hy = s(0.7) * 0.12; }
      if (kind === 'think') { p.rx = -2.0; p.rz = -0.42; p.lx = seated ? -0.95 : -0.4; p.hz = 0.16 + s(0.9) * 0.05; p.hx = -0.12; p.hy = 0.22 + s(0.6) * 0.15; }
      if (kind === 'talk') { p.lx = -0.9 + s(3.1) * 0.35; p.rx = -1.0 + s(2.3) * 0.45; p.lz = 0.3 + s(1.9) * 0.15; p.rz = 0.3 + s(2.7) * 0.15; p.hx = s(4.3) * 0.06; p.hy = s(1.1) * 0.25; p.open = still ? 0.6 : 0.35 + 0.65 * Math.abs(Math.sin(t * 9) * Math.sin(t * 3.7)); }
      if (kind === 'listen') { p.hx = 0.03 + Math.max(0, s(1.6)) * 0.09; p.hy = 0; p.hz = s(0.5) * 0.08; }
      if (kind === 'wave') { p.rz = 2.65 + s(7) * 0.32; p.rx = 0; p.hz = -0.1 + s(3.5) * 0.05; p.hop = Math.max(0, s(3.5)) * 0.035; p.hy = 0; p.hx = -0.12; }
      if (kind === 'cheer') { p.lz = p.rz = 2.6 + s(11) * 0.2; p.lx = p.rx = 0; p.hop = still ? 0 : Math.abs(Math.sin(t * 6.5)) * 0.2; p.hx = -0.15; p.open = 0.8; p.hy = 0; }
      if (kind === 'slump') { p.lean = 0.3; p.hx = 0.42; p.hy = s(0.8) * 0.18; p.lx = p.rx = -0.75; }
      if (kind === 'sip') { p.rx = -1.45 - Math.max(0, s(0.8)) * 0.65; p.rz = -0.32; p.hx = -Math.max(0, s(0.8)) * 0.12; }
      const k = still ? 1e6 : kind === 'walk' || kind === 'type' ? 22 : 10;
      for (const j in now) now[j] = damp(now[j], p[j], j === 'y' ? 9 * (still ? 1e6 : 1) : k, dt);
      hips.position.y = now.y + now.hop; torso.rotation.x = now.lean; head.rotation.set(now.hx, now.hy, now.hz);
      armL.rotation.set(now.lx, 0, -now.lz); armR.rotation.set(now.rx, 0, now.rz); legL.rotation.x = now.ll; legR.rotation.x = now.lr;
      if (!still && (blink -= dt) < -0.13) blink = 1.6 + Math.random() * 3.5;
      const lid = blink < 0 && !still ? 0.12 : kind === 'slump' ? 0.5 : 1.25; eyes.forEach(e => { e.scale.y = lid; });
      if (mouth) mouth.scale.y = 0.22 + now.open * 0.85; if (beak) beak.rotation.x = now.open * 0.3;
      if (tail) tail.rotation.set(0, s(is('dog') && (kind === 'wave' || kind === 'cheer' || kind === 'talk') ? 13 : 1.7) * 0.4, s(1.1) * 0.25);
      if (cape) cape.rotation.x = (kind === 'walk' ? 0.55 + s(7) * 0.08 : seated ? 0.12 : 0.02 + Math.max(0, s(0.9)) * 0.07) + now.hop * 2;
      wings.forEach((g, i) => { g.rotation.y = (i ? 1 : -1) * (0.35 + (kind === 'cheer' || kind === 'walk' ? s(12) * 0.45 : s(1.3) * 0.1)); });
    }
    hips.scale.set(...(BUILDS[L.build] || BUILDS.regular));
    tick('stand', false, 0, 10, true);
    return { root, tick, hand: armR };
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
  const PALETTES = {
    light: { floor: '#DDBE95', plank: '#D3B287', edge: '#B99468', wall: '#F3EEE5', wall2: '#E8E1D4', trim: '#FFFFFF', skyTop: '#8FC7EA', skyLow: '#DDF0F7', hemi: ['#FFFFFF', '#E2D6C6', 2.05], sun: ['#FFF3DF', 1.75], glow: 0.0, screen: '#DDF2FF' },
    dark: { floor: '#7C6552', plank: '#735C4A', edge: '#4B3B30', wall: '#465261', wall2: '#3B4653', trim: '#64717F', skyTop: '#0F1B34', skyLow: '#3B4C78', hemi: ['#C3D0E6', '#5A4E4C', 1.75], sun: ['#B9CCF2', 0.9], glow: 1.0, screen: '#9FDCFF' },
  };
  const X0 = -7, X1 = 7, Z0 = -4.6, COLS = [-5.7, -3.75, -1.8, 0.15], ROW = 2.3, DESK_Z = -2.5, TABLE = [4.75, -1.55], SIZE = 1.22;

  function room(rows, night) {
    const P = PALETTES[night ? 'dark' : 'light'], g = new T.Group(), s = new Shape(), front = DESK_Z + rows * ROW - 0.35, Z1 = front + 3.55, W = X1 - X0, D = Z1 - Z0, cz = (Z0 + Z1) / 2;
    const block = [], solid = (x, z, w, d) => block.push([x - w / 2, x + w / 2, z - d / 2, z + d / 2]);
    // floor and two walls: a dolls' house, open towards the viewer
    s.box(W + 0.5, 0.34, D + 0.5, P.edge, 0, -0.19, cz, 0.12);
    for (let i = 0, n = 20, w = D / n; i < n; i++) s.box(W, 0.04, w - 0.018, i % 2 ? P.floor : P.plank, 0, 0, Z0 + w * (i + 0.5), 0.005);
    const H = 2.9, wall = (x, y, z, w, h, d) => s.box(w, h, d, P.wall, x, y, z, 0.03);
    // back wall, with two wide windows cut out of it
    const wins = [[-2.7, 5.0], [2.05, 1.6]]; let at = X0 - 0.2;
    for (const [c, w] of wins) { wall((at + c - w / 2) / 2, H / 2, Z0 - 0.1, c - w / 2 - at, H, 0.2); at = c + w / 2; wall(c, 0.5, Z0 - 0.1, w, 1.0, 0.2); wall(c, H - 0.2, Z0 - 0.1, w, 0.4, 0.2);
      s.box(w + 0.16, 0.07, 0.34, P.trim, c, 1.02, Z0 + 0.02, 0.02).box(w, 0.06, 0.1, P.trim, c, H - 0.42, Z0 - 0.06, 0.02); for (let i = 0, n = Math.round(w / 1.35); i <= n; i++) s.box(0.06, H - 1.4, 0.1, P.trim, c - w / 2 + w * i / n, (H + 0.6) / 2, Z0 - 0.06, 0.02); }
    wall((at + X1 + 0.2) / 2, H / 2, Z0 - 0.1, X1 + 0.2 - at, H, 0.2); s.box(0.2, H, D + 0.2, P.wall2, X0 - 0.1, H / 2, cz - 0.1, 0.03);
    s.box(W, 0.13, 0.05, P.trim, 0, 0.08, Z0 + 0.02, 0.01).box(0.05, 0.13, D, P.trim, X0 + 0.02, 0.08, cz, 0.01);

    const wood = night ? '#A98564' : '#E7CFAC', woodD = night ? '#86684D' : '#CDAE86', metal = night ? '#2B333D' : '#4A5563', soft = night ? '#4C6F8C' : '#6E9CC0', leaf = ['#5E9A56', '#79B268', '#4C8450'];
    const plant = (x, z, h = 1, pot = COLORS.clay) => { s.cyl(0.2 * h, 0.15 * h, 0.32 * h, pot, x, 0.18 * h, z); for (let i = 0; i < 9; i++) { const a = i * 2.4, r = 0.13 * h + (i % 3) * 0.055 * h; s.add(new T.SphereGeometry(0.17 * h, 12, 9), leaf[i % 3], x + Math.cos(a) * r, (0.55 + i * 0.065) * h, z + Math.sin(a) * r, Math.sin(a) * 0.7, 0, -Math.cos(a) * 0.7, 0.42, 1.35, 0.42); } solid(x, z, 0.4 * h, 0.4 * h); };
    // desks: the agent sits behind, facing us
    const desks = [];
    for (let i = 0; i < rows * COLS.length; i++) {
      const x = COLS[i % COLS.length], z = DESK_Z + Math.floor(i / COLS.length) * ROW;
      s.box(1.4, 0.06, 0.72, wood, x, 0.68, z, 0.028).box(1.24, 0.28, 0.03, woodD, x, 0.52, z + 0.31, 0.012); for (const a of [-0.63, 0.63]) s.box(0.05, 0.66, 0.6, metal, x + a, 0.33, z, 0.02);
      const cx = x, cy = z - 0.8; s.cyl(0.24, 0.24, 0.07, soft, cx, 0.32, cy).cyl(0.03, 0.03, 0.26, metal, cx, 0.16, cy).cyl(0.2, 0.22, 0.04, metal, cx, 0.03, cy).box(0.44, 0.4, 0.07, soft, cx, 0.62, cy - 0.27, 0.034, -0.1).box(0.05, 0.3, 0.04, metal, cx, 0.42, cy - 0.27, 0.015);
      s.box(0.46, 0.022, 0.3, '#C9D1D8', x, 0.722, z - 0.08, 0.01).box(0.46, 0.3, 0.02, '#C9D1D8', x, 0.86, z + 0.115, 0.009, 0.25);
      solid(x, z, 1.4, 0.72); solid(cx, cy, 0.42, 0.42);
      desks.push({ x: cx, z: cy, yaw: 0, sit: true, from: [x + 0.62, cy - 0.1], screen: [x, z], item: [x + 0.47, 0.71, z + 0.08] });
    }
    // the team's table and its board
    const [tx, tz] = TABLE; s.cyl(1.02, 1.02, 0.07, wood, tx, 0.7, tz, 0, 0, 0, 48).cyl(0.13, 0.13, 0.66, metal, tx, 0.35, tz).cyl(0.5, 0.55, 0.04, metal, tx, 0.04, tz).cyl(1.95, 1.95, 0.02, night ? '#3F5266' : '#C9DCE8', tx, 0.026, tz, 0, 0, 0, 56).cyl(1.8, 1.8, 0.022, night ? '#485E74' : '#D8E7F0', tx, 0.028, tz, 0, 0, 0, 56); solid(tx, tz, 1.75, 1.75);
    const seats = [3.12, 4.17, 2.07, 5.21, 1.03, 6.26].map(a => { const x = tx + Math.sin(a) * 1.36, z = tz + Math.cos(a) * 1.36; s.cyl(0.23, 0.23, 0.08, soft, x, 0.31, z).cyl(0.03, 0.03, 0.28, metal, x, 0.15, z).cyl(0.17, 0.19, 0.03, metal, x, 0.04, z); return { x, z, yaw: a + Math.PI, sit: true, from: [tx + Math.sin(a) * 1.85, tz + Math.cos(a) * 1.85] }; });
    s.box(3.0, 1.62, 0.06, metal, tx, 1.75, Z0 + 0.06, 0.025);
    // coffee
    s.box(1.5, 0.85, 0.55, woodD, 2.05, 0.43, Z0 + 0.36, 0.03).box(1.6, 0.06, 0.62, P.trim, 2.05, 0.88, Z0 + 0.37, 0.02).box(0.42, 0.46, 0.36, metal, 1.8, 1.14, Z0 + 0.36, 0.05).box(0.26, 0.05, 0.12, '#C9D1D8', 1.8, 1.04, Z0 + 0.56, 0.02).cyl(0.05, 0.042, 0.1, WHITE, 1.8, 0.96, Z0 + 0.58).cyl(0.05, 0.042, 0.1, COLORS.rose, 2.32, 0.96, Z0 + 0.36).cyl(0.05, 0.042, 0.1, COLORS.lagoon, 2.48, 0.96, Z0 + 0.42); solid(2.05, Z0 + 0.36, 1.6, 0.6);
    // the lounge
    const lz = front + 1.8; s.cyl(1.7, 1.7, 0.02, night ? '#6B4A4F' : '#EFD6CF', -4.35, 0.026, lz, 0, 0, 0, 56).cyl(1.47, 1.47, 0.022, night ? '#795459' : '#F5E3DD', -4.35, 0.028, lz, 0, 0, 0, 56);
    s.box(0.86, 0.3, 2.7, soft, -6.2, 0.24, lz, 0.1).box(0.26, 0.62, 2.7, shade(soft, -0.04), -6.6, 0.5, lz, 0.11); for (const a of [-1.38, 1.38]) s.box(0.86, 0.5, 0.24, shade(soft, -0.04), -6.2, 0.33, lz + a, 0.1); s.box(0.14, 0.36, 0.36, COLORS.cream, -6.34, 0.56, lz + 1.0, 0.065, 0, 0, 0.25).box(0.14, 0.36, 0.36, COLORS.rose, -6.34, 0.56, lz - 1.05, 0.065, 0, 0, 0.25); solid(-6.3, lz, 1.0, 3.0);
    s.cyl(0.52, 0.52, 0.05, wood, -4.35, 0.33, lz, 0, 0, 0, 40).cyl(0.05, 0.05, 0.3, metal, -4.35, 0.17, lz).cyl(0.26, 0.28, 0.03, metal, -4.35, 0.045, lz).box(0.24, 0.03, 0.17, COLORS.lagoon, -4.45, 0.37, lz + 0.1, 0.01, 0, 0.4).cyl(0.045, 0.04, 0.09, WHITE, -4.15, 0.4, lz - 0.12); solid(-4.35, lz, 0.85, 0.85);
    // shelves on the left wall
    s.box(0.34, 1.7, 1.5, woodD, X0 + 0.2, 0.86, front - 0.55, 0.02); for (let r = 0; r < 3; r++) for (let i = 0; i < 8; i++) { const bh = 0.26 + (i * 7 + r * 3) % 4 * 0.03; s.box(0.2, bh, 0.1, [COLORS.lagoon, COLORS.cream, COLORS.clay, COLORS.slate, COLORS.rose, COLORS.reed][(i * 5 + r * 2) % 6], X0 + 0.31, 0.2 + r * 0.53 + bh / 2, front - 1.13 + i * 0.155, 0.012); } solid(X0 + 0.2, front - 0.55, 0.45, 1.55);
    // the pond: a heron's office has one
    const px = -0.6, pz = front + 1.95; for (let i = 0; i < 17; i++) { const a = i / 17 * Math.PI * 2; s.add(new T.SphereGeometry(0.2, 10, 8), ['#A9A79F', '#BDBAB0', '#96958F'][i % 3], px + Math.cos(a) * 1.18, 0.06, pz + Math.sin(a) * 0.82, 0, a, 0, 1, 0.62, 0.8); }
    for (let i = 0; i < 9; i++) { const a = 3.5 + i * 0.17, x = px + Math.cos(a) * 1.0, z = pz + Math.sin(a) * 0.68; s.cyl(0.014, 0.018, 0.7 + (i % 3) * 0.17, leaf[i % 3], x, 0.4, z, 0, 0, (i % 3 - 1) * 0.1); if (i % 2) s.pill(0.032, 0.1, '#7A5238', x - (i % 3 - 1) * 0.045, 0.86 + (i % 3) * 0.06, z); }
    for (const [x, z, r] of [[0.45, 0.2, 0.17], [0.1, 0.42, 0.12], [-0.35, 0.25, 0.14]]) s.cyl(r, r, 0.015, leaf[1], px + x, 0.087, pz + z); s.ball(0.045, '#F0B9C6', px + 0.45, 0.12, pz + 0.2, 1, 0.8, 1); solid(px, pz, 2.5, 1.8);
    // the spot where an agent stands when it needs you
    const wx = 4.55, wz = front + 1.85; s.cyl(1.7, 1.7, 0.02, night ? '#4A4F57' : '#E6E2DA', wx, 0.026, wz, 0, 0, 0, 56);
    plant(X1 - 0.55, Z0 + 0.6, 1.25, COLORS.lagoon); plant(X0 + 0.55, Z0 + 0.6, 1.1); plant(X1 - 0.6, front + 0.3, 1.0, WHITE); plant(X0 + 0.6, Z1 - 0.55, 0.95, COLORS.slate); plant(1.95, front - 0.15, 0.8);
    // hanging lamps
    const lamps = [[-4.7, DESK_Z], [-0.8, DESK_Z], [tx, tz]]; for (const [x, z] of lamps) { s.cyl(0.012, 0.012, 0.7, metal, x, 3.25, z); s.add(new T.SphereGeometry(0.34, 24, 10, 0, Math.PI * 2, 0, Math.PI / 2), COLORS.clay, x, 2.72, z, 0, 0, 0, 1, 0.75, 1); }
    // a clock that tells the time
    s.cyl(0.33, 0.33, 0.05, metal, X0 + 0.04, 2.15, front - 0.55, 0, 0, Math.PI / 2).cyl(0.28, 0.28, 0.06, WHITE, X0 + 0.045, 2.15, front - 0.55, 0, 0, Math.PI / 2);
    g.add(s.mesh(clay()));

    const flat = (geo, color, x, y, z, o = {}) => { const m = new T.Mesh(geo, new T.MeshBasicMaterial({ color, ...o })); m.position.set(x, y, z); g.add(m); return m; };
    // the sky behind the windows
    const sky = document.createElement('canvas'); sky.width = 512; sky.height = 128; const c = sky.getContext('2d'), grad = c.createLinearGradient(0, 0, 0, 128); grad.addColorStop(0, P.skyTop); grad.addColorStop(1, P.skyLow); c.fillStyle = grad; c.fillRect(0, 0, 512, 128);
    if (night) { c.fillStyle = '#fff'; for (let i = 0; i < 70; i++) { c.globalAlpha = 0.3 + (i * 37 % 60) / 100; c.fillRect(i * 149 % 512, i * 61 % 84, 1.6, 1.6); } c.globalAlpha = 1; c.fillStyle = '#F4EFD8'; c.beginPath(); c.arc(120, 34, 12, 0, 7); c.fill(); }
    else { c.fillStyle = 'rgba(255,255,255,.85)'; for (const [x, y, r] of [[80, 46, 1], [250, 32, 0.8], [410, 52, 1.1]]) for (const [a, b, q] of [[-20, 4, 11], [0, 0, 16], [20, 4, 12]]) { c.beginPath(); c.arc(x + a * r, y + b * r, q * r, 0, 7); c.fill(); } }
    c.fillStyle = night ? '#24344C' : '#A8CDBB'; c.beginPath(); c.moveTo(0, 128); for (let x = 0; x <= 512; x += 8) c.lineTo(x, 98 - Math.sin(x / 38) * 9 - Math.sin(x / 17) * 4); c.lineTo(512, 128); c.fill();
    const skyMap = new T.CanvasTexture(sky); skyMap.colorSpace = T.SRGBColorSpace; const skyMesh = new T.Mesh(new T.PlaneGeometry(9.4, 1.9), new T.MeshBasicMaterial({ map: skyMap })); skyMesh.position.set(-0.9, 1.75, Z0 - 0.19); g.add(skyMesh);
    // the board shows the team's own task list
    const paper = document.createElement('canvas'); paper.width = 1024; paper.height = 536; const boardMap = new T.CanvasTexture(paper); boardMap.colorSpace = T.SRGBColorSpace; boardMap.anisotropy = 8;
    const boardMesh = new T.Mesh(new T.PlaneGeometry(2.88, 1.5), new T.MeshBasicMaterial({ map: boardMap, color: night ? '#C9D2DC' : '#FFFFFF' })); boardMesh.position.set(tx, 1.75, Z0 + 0.1); g.add(boardMesh);
    const water = new T.Mesh(new T.CircleGeometry(1, 48), new T.MeshStandardMaterial({ color: night ? '#2F6A86' : '#6FBBD3', roughness: 0.12, metalness: 0.1 })); water.rotation.x = -Math.PI / 2; water.scale.set(1.12, 0.77, 1); water.position.set(px, 0.075, pz); water.receiveShadow = true; g.add(water);
    const ripples = [0, 1, 2].map(() => { const r = flat(new T.RingGeometry(0.94, 1, 48), '#FFFFFF', px - 0.2, 0.082, pz - 0.1, { transparent: true, opacity: 0, depthWrite: false }); r.rotation.x = -Math.PI / 2; return r; });
    const mat = flat(new T.RingGeometry(1.42, 1.62, 64), GOLD, wx, 0.045, wz, { transparent: true, opacity: 0, depthWrite: false }); mat.rotation.x = -Math.PI / 2;
    const steam = [0, 1, 2].map(() => flat(new T.SphereGeometry(0.035, 10, 8), '#FFFFFF', 1.8, 1.05, Z0 + 0.58, { transparent: true, opacity: 0, depthWrite: false }));
    const hands = [[0.13, 0.022], [0.2, 0.014]].map(([len, w]) => { const h = new T.Group(), m = new T.Mesh(new T.BoxGeometry(0.008, len, w), new T.MeshBasicMaterial({ color: INK })); m.position.y = len / 2; h.add(m); h.position.set(X0 + 0.085, 2.15, front - 0.55); g.add(h); return h; });
    const lights = []; if (P.glow) for (const [x, z] of lamps) { const l = new T.PointLight('#FFC98A', 9, 7.5, 1.7); l.position.set(x, 2.5, z); g.add(l); lights.push(l); flat(new T.SphereGeometry(0.12, 16, 12), '#FFE3B5', x, 2.7, z); }

    const stand = (x, z, yaw, how = 'stand') => ({ x, z, yaw, sit: false, from: [x, z], how });
    const idle = [
      ...[-0.8, 0, 0.8].map(a => ({ x: -6.05, z: lz + a, yaw: Math.PI / 2, sit: true, from: [-5.25, lz + a] })),
      stand(2.05, Z0 + 1.2, 0.4, 'sip'), stand(px + 1.65, pz - 0.25, -Math.PI / 2 + 0.35), stand(-3.0, Z0 + 0.55, 2.7), stand(-3.35, lz + 0.75, -1.9, 'sip'), stand(px - 0.15, pz - 1.25, 0.2), stand(X0 + 0.95, front - 0.5, -Math.PI / 2 + 0.6), stand(-3.1, lz - 0.75, -1.3),
    ];
    const waits = [[0, 0.1], [-0.85, -0.2], [0.85, -0.2], [-0.42, -0.95], [0.42, -0.95], [0, -1.35]].map(([x, z]) => stand(wx + x, wz + z, 0.42));
    return { group: g, P, desks, seats, idle, waits, block, bounds: { x0: X0, x1: X1, z0: Z0, z1: Z1, h: H }, water, ripples, mat, steam, hands, paper, boardMap };
  }

  // ---------- walking ----------
  // A* over a 25 cm grid with the furniture marked, then the corners cut.
  function paths(R) {
    const S = 0.25, { x0, x1, z0, z1 } = R.bounds, w = Math.ceil((x1 - x0) / S), h = Math.ceil((z1 - z0) / S), shut = new Uint8Array(w * h);
    for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) { const x = x0 + (i + 0.5) * S, z = z0 + (j + 0.5) * S; if (x < x0 + 0.25 || x > x1 - 0.25 || z < z0 + 0.25 || z > z1 - 0.25 || R.block.some(b => x > b[0] - 0.17 && x < b[1] + 0.17 && z > b[2] - 0.17 && z < b[3] + 0.17)) shut[j * w + i] = 1; }
    const cell = (x, z) => { let i = Math.min(w - 1, Math.max(0, Math.floor((x - x0) / S))), j = Math.min(h - 1, Math.max(0, Math.floor((z - z0) / S))); if (!shut[j * w + i]) return j * w + i;
      let best = -1, far = 1e9; for (let k = 0; k < shut.length; k++) if (!shut[k]) { const d = (k % w - i) ** 2 + (Math.floor(k / w) - j) ** 2; if (d < far) { far = d; best = k; } } return best; };
    const clear = (a, b) => { const n = Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / 0.1); for (let k = 0; k <= n; k++) { const i = Math.floor((a[0] + (b[0] - a[0]) * k / n - x0) / S), j = Math.floor((a[1] + (b[1] - a[1]) * k / n - z0) / S); if (shut[j * w + i]) return false; } return true; };
    return (from, to) => {
      const a = cell(...from), b = cell(...to), cost = new Float32Array(w * h).fill(1e9), prev = new Int32Array(w * h).fill(-1), open = [a], bx = b % w, bz = Math.floor(b / w), guess = k => Math.hypot(k % w - bx, Math.floor(k / w) - bz); cost[a] = 0;
      while (open.length) {
        let m = 0; for (let k = 1; k < open.length; k++) if (cost[open[k]] + guess(open[k]) < cost[open[m]] + guess(open[m])) m = k;
        const k = open.splice(m, 1)[0]; if (k === b) break; const i = k % w, j = Math.floor(k / w);
        for (const [di, dj] of [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [1, -1], [-1, 1], [-1, -1]]) { const x = i + di, z = j + dj; if (x < 0 || z < 0 || x >= w || z >= h || shut[z * w + x] || (di && dj && (shut[j * w + x] || shut[z * w + i]))) continue;
          const n = z * w + x, c = cost[k] + Math.hypot(di, dj); if (c < cost[n] - 1e-6) { cost[n] = c; prev[n] = k; if (!open.includes(n)) open.push(n); } }
      }
      const cells = []; for (let k = b; k !== -1; k = prev[k]) cells.unshift([x0 + (k % w + 0.5) * S, z0 + (Math.floor(k / w) + 0.5) * S]);
      const out = []; let i = 0; while (i < cells.length - 1) { let j = cells.length - 1; while (j > i + 1 && !clear(cells[i], cells[j])) j--; out.push(cells[j]); i = j; }
      return out;
    };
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
  function mount(host, { onPick = () => {}, manual = false, still = calm.matches, night = isNight() } = {}) {
    styled();
    const S = stage(host), { renderer, scene, camera, canvas } = S, tags = document.createElement('div'); tags.className = 'o-tags'; host.append(tags);
    const hemi = new T.HemisphereLight(), sun = new T.DirectionalLight(); sun.castShadow = true; sun.shadow.mapSize.set(2048, 2048); sun.shadow.radius = 4; sun.shadow.normalBias = 0.03; sun.shadow.bias = -0.0004; scene.add(hemi, sun, sun.target);
    let R = null, go = null, rows = 0, data = { agents: [] }, t = 0, alive = true, raf = 0, last = 0, dirty = true, picked = null, width = 1, height = 1;
    const people = new Map(), view = { yaw: 0.5, pitch: 0.62, zoom: 1, x: 0, y: 0, z: 0 }, aim = { ...view };

    // confetti for a finished piece of work
    const N = 90, bits = new T.InstancedMesh(new T.PlaneGeometry(0.07, 0.1), new T.MeshBasicMaterial({ side: T.DoubleSide }), N), bit = Array.from({ length: N }, () => ({ life: 0, p: new T.Vector3(), v: new T.Vector3(), r: new T.Vector3() })), hidden = new T.Matrix4().makeScale(0, 0, 0); bits.frustumCulled = false; const mixed = Object.values(COLORS); bit.forEach((_, i) => { bits.setMatrixAt(i, hidden); bits.setColorAt(i, new T.Color(mixed[i % 6])); }); scene.add(bits);
    function burst(p) { if (still) return; let n = 30; for (const b of bit) { if (b.life > 0 || !n) continue; n--; const a = Math.random() * 6.28, v = 0.6 + Math.random() * 1.3; b.life = 1.7 + Math.random() * 0.6; b.p.set(p.x, 1.25, p.z); b.v.set(Math.cos(a) * v, 2.4 + Math.random() * 1.7, Math.sin(a) * v); b.r.set(Math.random() * 9, Math.random() * 9, Math.random() * 9); } }

    function build() {
      if (R) { scene.remove(R.group); dispose(R.group); }
      R = room(rows, night); go = paths(R); scene.add(R.group); const P = R.P, { x0, x1, z0, z1 } = R.bounds;
      hemi.color.set(P.hemi[0]); hemi.groundColor.set(P.hemi[1]); hemi.intensity = P.hemi[2]; sun.color.set(P.sun[0]); sun.intensity = P.sun[1]; sun.position.set(5.5, 12, z1 + 3); sun.target.position.set((x0 + x1) / 2, 0, (z0 + z1) / 2);
      const c = sun.shadow.camera; c.left = -11.5; c.right = 11.5; c.top = 11; c.bottom = -11; c.near = 1; c.far = 34; c.updateProjectionMatrix(); drawBoard(R, data.board);
      people.forEach(p => { p.spot = null; p.path = []; });
    }

    function person(a) {
      const p = { id: a.id, spot: null, path: [], state: null, since: 0, x: 0, z: 0, yaw: 0, mood: null, look: null, tag: document.createElement('button') }; p.tag.type = 'button'; p.tag.className = 'o-tag'; p.name = document.createElement('b'); p.says = document.createElement('span'); p.tag.append(p.says, p.name); p.tag.onclick = () => onPick(p.id); tags.append(p.tag);
      p.halo = new T.Mesh(new T.RingGeometry(0.36, 0.43, 40), new T.MeshBasicMaterial({ transparent: true, opacity: 0, depthWrite: false })); p.halo.rotation.x = -Math.PI / 2; p.halo.position.y = 0.055; scene.add(p.halo); people.set(a.id, p); return p;
    }
    function dress(p, look, desk) {
      const key = JSON.stringify(look); if (p.look !== key) { if (p.body) { scene.remove(p.body.root); dispose(p.body.root); } p.body = character(look); p.body.root.userData.id = p.id; p.body.root.scale.setScalar(SIZE); scene.add(p.body.root); p.look = key; }
      const want = (look.desk || 'plant') + desk + rows; if (p.item !== want) { if (p.thing) { scene.remove(p.thing); dispose(p.thing); } p.thing = new T.Group(); const own = trinket(look.desk); own.position.set(...R.desks[desk].item); p.lid = new T.Mesh(new T.CircleGeometry(0.05, 20), new T.MeshBasicMaterial({ color: '#7FD6EE' })); p.lid.position.set(R.desks[desk].screen[0], 0.87, R.desks[desk].screen[1] + 0.132); p.lid.rotation.x = 0.25; p.thing.add(own, p.lid); scene.add(p.thing); p.item = want; }
    }
    function drop(p) { scene.remove(p.body.root, p.halo, p.thing); dispose(p.body.root); dispose(p.halo); dispose(p.thing); p.tag.remove(); people.delete(p.id); }

    function send(p, spot) {
      if (p.spot === spot) return; const first = !p.spot, leave = p.spot; p.spot = spot;
      if (first || still) { p.x = spot.x; p.z = spot.z; p.yaw = spot.yaw; p.path = []; return; }
      const here = leave.sit && !p.path.length ? leave.from : [p.x, p.z]; p.path = [...(here === leave.from ? [here] : []), ...go(here, spot.from)]; if (spot.sit) p.path.push(spot.from); p.path.push([spot.x, spot.z]);
    }
    const free = (list, p) => { const taken = new Set([...people.values()].filter(q => q !== p).map(q => q.spot)); return list.filter(s => !taken.has(s)); };
    function rest(p) { const open = free(R.idle, p); if (!open.length) return send(p, R.desks[p.desk]); send(p, open[p.spot || !open.length ? Math.floor(Math.random() * open.length) : hash(p.id) % open.length]); p.move = t + 22 + Math.random() * 40; }
    function place(p) {
      const st = p.state;
      if (st === 'waiting') { if (!R.waits.includes(p.spot)) send(p, free(R.waits, p)[0] || R.desks[p.desk]); }
      else if (p.voice && p.spot) { /* speaks or listens where it already is */ }
      else if (p.team && TEAM_WORK.has(st)) { if (!R.seats.includes(p.spot)) send(p, free(R.seats, p)[0] || R.desks[p.desk]); }
      else if (DESK_WORK.has(st)) send(p, R.desks[p.desk]);
      else if (st === 'done' && p.spot) { p.move = t + 6; }
      else if (!p.spot || !R.idle.includes(p.spot)) rest(p);
    }

    /** `{ agents: [{id, name, look, state, doing, outside, team}], board: {title, tasks} | null }` */
    function update(next) {
      data = next; const shown = next.agents.slice(0, MAX), need = Math.max(2, Math.ceil(shown.length / COLS.length)); if (need !== rows) { rows = need; build(); fit(); }
      const ids = new Set(shown.map(a => a.id)); [...people.values()].forEach(p => ids.has(p.id) || drop(p));
      const used = new Set([...people.values()].map(p => p.desk)); let speaker = null;
      for (const a of shown) {
        const p = people.get(a.id) || person(a); if (p.desk == null || p.desk >= R.desks.length) { p.desk = R.desks.findIndex((_, i) => !used.has(i)); used.add(p.desk); }
        dress(p, { ...DEFAULT, ...a.look }, p.desk); p.team = a.team || null; p.outside = !!a.outside;
        if (p.state !== a.state) { const had = p.state; p.state = a.state; p.since = t; if (a.state === 'done' && had && had !== 'idle' && !p.voice) burst(p); } p.voice = a.voice || null;
        if (p.team && ['working', 'thinking', 'talking'].includes(a.state)) speaker = p;
        place(p); p.name.textContent = a.name; const says = { working: a.doing || 'Working', thinking: 'Thinking…', talking: a.doing || 'Writing a reply', waiting: a.doing || 'Needs your OK', done: 'Done', listening: a.doing || '', error: a.doing || 'Stopped by a problem' }[a.state] || '';
        p.says.textContent = says; p.tag.dataset.state = a.state; p.tag.classList.toggle('outside', p.outside); p.tag.classList.toggle('on', p.id === picked); p.tag.setAttribute('aria-label', `${a.name}: ${says || (a.state === 'listening' ? 'With the team' : 'Free')}${p.outside ? '. Has read outside content' : ''}`);
      }
      people.forEach(p => { p.watch = p.state === 'listening' ? speaker : null; }); drawBoard(R, next.board); dirty = true;
    }

    const mood = { working: 'type', thinking: 'think', talking: 'talk', listening: 'listen', waiting: 'wave', error: 'slump', done: 'cheer' };
    function live(p, dt) {
      let kind = mood[p.state] || p.spot?.how || (p.spot?.sit ? 'sit' : 'stand'), walking = false, target = p.spot.yaw;
      if (p.state === 'done' && t - p.since > 4) kind = 'stand';
      if ((p.state === 'idle' || p.state === 'done') && !still && !p.path.length && t > p.move) rest(p);
      let left = dt * (p.state === 'waiting' ? 2.3 : 1.55);
      while (p.path.length && left > 0) { const [x, z] = p.path[0], dx = x - p.x, dz = z - p.z, d = Math.hypot(dx, dz); walking = true; if (d > 0.02) target = Math.atan2(dx, dz); if (d <= left) { p.x = x; p.z = z; left -= d; p.path.shift(); } else { p.x += dx / d * left; p.z += dz / d * left; left = 0; } }
      if (!walking && p.watch && p.watch !== p) target = Math.atan2(p.watch.x - p.x, p.watch.z - p.z);
      if (!walking && kind === 'talk' && p.team) target = p.spot.yaw + Math.sin(t * 0.6) * 0.35;
      p.yaw = still ? target : turn(p.yaw, target, 9, dt); p.moving = walking; const r = p.body.root; r.position.set(p.x, 0.02, p.z); r.rotation.y = p.yaw;
      p.body.tick(walking ? 'walk' : kind === 'type' && p.spot.how ? 'stand' : kind, !walking && p.spot.sit && kind !== 'cheer', t, dt, still);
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
    function select(id) { picked = id && people.has(id) ? id : null; if (picked) aim.zoom = Math.max(aim.zoom, Math.min(2.1, base / 12)); else { Object.assign(aim, home()); aim.zoom = 1; } people.forEach(p => p.tag.classList.toggle('on', p.id === picked)); dirty = true; }

    const v3 = new T.Vector3(), one = new T.Vector3(1, 1, 1), m4 = new T.Matrix4(), q4 = new T.Quaternion(), e3 = new T.Euler();
    function frame(dt) {
      t += dt; people.forEach(p => live(p, dt));
      if (picked) { const p = people.get(picked); aim.x = p.x; aim.y = 0.75; aim.z = p.z; }
      for (const k in view) view[k] = still ? aim[k] : damp(view[k], aim[k], 5, dt); put(view, base / view.zoom);
      const gold = [...people.values()].some(p => p.state === 'waiting'); R.mat.material.opacity = gold ? (still ? 0.8 : 0.62 + Math.sin(t * 3) * 0.25) : 0;
      if (!still) { R.ripples.forEach((r, i) => { const k = (t / 4.5 + i / 3) % 1; r.scale.set(0.08 + k * 0.72, 0.05 + k * 0.48, 1); r.material.opacity = 0.5 * (1 - k); }); R.steam.forEach((m, i) => { const k = (t / 2.6 + i / 3) % 1; m.position.y = 1.03 + k * 0.34; m.position.x = 1.8 + Math.sin(k * 5 + i) * 0.025; m.material.opacity = 0.42 * Math.sin(k * Math.PI); m.scale.setScalar(0.6 + k); }); }
      const d = new Date(); R.hands[0].rotation.x = -((d.getHours() % 12) + d.getMinutes() / 60) / 12 * Math.PI * 2; R.hands[1].rotation.x = -d.getMinutes() / 60 * Math.PI * 2;
      let flying = false; bit.forEach((b, i) => { if (b.life <= 0) return; flying = true; b.life -= dt; b.v.y -= 5.2 * dt; b.v.multiplyScalar(1 - 0.9 * dt); b.p.addScaledVector(b.v, dt); if (b.p.y < 0.06) { b.p.y = 0.06; b.v.set(0, 0, 0); } bits.setMatrixAt(i, b.life <= 0 ? hidden : m4.compose(b.p, q4.setFromEuler(e3.set(b.r.x + b.life * 7, b.r.y + b.life * 5, b.r.z)), one)); }); if (flying) bits.instanceMatrix.needsUpdate = true;
      renderer.render(scene, camera); label(); dirty = false; return flying;
    }
    // names follow their agents, and move up when two would overlap
    function label() {
      const all = [...people.values()].map(p => { v3.set(p.x, 1.85, p.z).project(camera); return { p, x: (v3.x + 1) / 2 * width, y: (1 - v3.y) / 2 * height, w: p.tag.offsetWidth, h: p.tag.offsetHeight, d: v3.z }; }).filter(a => { const out = a.x < 0 || a.x > width || a.y < 0 || a.y > height + 40; a.p.tag.style.visibility = out ? 'hidden' : ''; return !out; }).sort((a, b) => b.y - a.y), set = [];
      for (const a of all) { for (let k = 0; k < 6; k++) { const hit = set.find(b => Math.abs(a.x - b.x) < (a.w + b.w) / 2 + 3 && a.y > b.y - b.h - 3 && a.y - a.h < b.y); if (!hit) break; a.y = hit.y - hit.h - 4; } set.push(a); const x = Math.min(width - a.w / 2 - 4, Math.max(a.w / 2 + 4, a.x)); a.p.tag.style.transform = `translate(${(x - a.w / 2).toFixed(1)}px,${Math.max(2, a.y - a.h).toFixed(1)}px)`; }
    }

    function loop(now) {
      raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000), busy = [...people.values()].some(p => p.moving) || drag || Math.abs(view.zoom - aim.zoom) + Math.abs(view.yaw - aim.yaw) + Math.abs(view.x - aim.x) > 0.01;
      if (still ? dirty : busy || dt >= 0.03) { last = now; if (R) frame(still ? 0.016 : dt); }
      raf = requestAnimationFrame(loop);
    }
    const onScreen = () => !document.hidden && host.offsetParent !== null;
    function wake() { if (manual) return; if (onScreen() && alive) { if (!raf) { last = performance.now(); dirty = true; raf = requestAnimationFrame(loop); } } else { cancelAnimationFrame(raf); raf = 0; } }

    // ----- hands on: drag to turn, wheel or pinch to come closer, click an agent -----
    let drag = null; const fingers = new Map(), ray = new T.Raycaster(), clamp = (v, a, b) => Math.min(b, Math.max(a, v));
    const spread = () => { const [a, b] = [...fingers.values()]; return Math.hypot(a.x - b.x, a.y - b.y); };
    const on = (el, ev, fn, o) => { el.addEventListener(ev, fn, o); off.push(() => el.removeEventListener(ev, fn, o)); }, off = [];
    on(canvas, 'pointerdown', e => { canvas.setPointerCapture(e.pointerId); fingers.set(e.pointerId, { x: e.clientX, y: e.clientY }); drag = { x: e.clientX, y: e.clientY, yaw: aim.yaw, pitch: aim.pitch, far: fingers.size > 1, gap: fingers.size > 1 ? spread() : 0, zoom: aim.zoom }; });
    on(canvas, 'pointermove', e => { if (!drag || !fingers.has(e.pointerId)) return; fingers.set(e.pointerId, { x: e.clientX, y: e.clientY }); if (fingers.size > 1) aim.zoom = clamp(drag.zoom * spread() / Math.max(1, drag.gap), 1, 3.2); else { const dx = e.clientX - drag.x, dy = e.clientY - drag.y; if (Math.hypot(dx, dy) > 5) drag.far = true; if (drag.far) { aim.yaw = clamp(drag.yaw - dx * 0.006, -0.15, 1.35); aim.pitch = clamp(drag.pitch + dy * 0.004, 0.3, 1.15); } } dirty = true; });
    const up = e => { fingers.delete(e.pointerId); if (drag && !drag.far && e.type === 'pointerup') { const b = canvas.getBoundingClientRect(); ray.setFromCamera(new T.Vector2((e.clientX - b.left) / b.width * 2 - 1, 1 - (e.clientY - b.top) / b.height * 2), camera); let o = ray.intersectObjects([...people.values()].map(p => p.body.root), true)[0]?.object; while (o && !o.userData.id) o = o.parent; onPick(o ? o.userData.id : null); } if (!fingers.size) drag = null; }; on(canvas, 'pointerup', up); on(canvas, 'pointercancel', up);
    on(canvas, 'wheel', e => { e.preventDefault(); aim.zoom = clamp(aim.zoom * Math.exp(-e.deltaY * 0.0015), 1, 3.2); dirty = true; }, { passive: false });
    on(document, 'visibilitychange', wake); on(calm, 'change', () => { still = calm.matches; dirty = true; }); on(nightly, 'change', () => { night = isNight(); if (rows) { build(); people.forEach(place); fit(); } });
    const size = new ResizeObserver(() => { if (R && host.clientWidth) fit(); wake(); }); size.observe(host); off.push(() => size.disconnect());

    update({ agents: [], board: null }); Object.assign(view, aim, still ? {} : { zoom: 0.72, yaw: 0.95 }); wake();
    return { update, select, frame, resize: fit, get alive() { return !!raf; }, destroy() { alive = false; cancelAnimationFrame(raf); off.forEach(f => f()); [...people.values()].forEach(drop); dispose(scene); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); tags.remove(); } };
  }

  /** One character on a turntable, for choosing a look. Returns { set(look), destroy() }. */
  function preview(host, look, { manual = false } = {}) {
    const still = calm.matches, { renderer, scene, camera, canvas } = stage(host), hemi = new T.HemisphereLight('#FFFFFF', '#C9BBA8', 1.9), sun = new T.DirectionalLight('#FFF3DF', 2.4); sun.position.set(2.5, 5, 4); sun.castShadow = true; sun.shadow.mapSize.set(1024, 1024); sun.shadow.radius = 5; Object.assign(sun.shadow.camera, { left: -1.5, right: 1.5, top: 2, bottom: -1.5 }); scene.add(hemi, sun);
    scene.add(new Shape().cyl(0.78, 0.84, 0.1, '#D9C3A2', 0, -0.05, 0, 0, 0, 0, 56).cyl(0.7, 0.7, 0.012, '#E7D5B9', 0, 0.004, 0, 0, 0, 0, 56).mesh(clay(), false));
    let body = null, item = null, spin = 0.35, want = 0.35, raf = 0, last = performance.now(), t = 0, hello = 0, drag = null, alive = true, dirty = true;
    function set(next) { const L = { ...DEFAULT, ...next }; for (const o of [body?.root, item]) if (o) { scene.remove(o); dispose(o); } body = character(L); item = trinket(L.desk); item.position.set(0.52, 0.01, 0.3); scene.add(body.root, item); if (!drag) want = 0.35 + Math.round((want - 0.35) / (Math.PI * 2)) * Math.PI * 2; hello = t + 1.6; dirty = true; }
    function fit() { const w = Math.max(1, host.clientWidth), h = Math.max(1, host.clientHeight); renderer.setSize(w, h, false); camera.aspect = w / h; camera.position.set(0, 1.35, 5.1 * Math.max(1, 0.85 / camera.aspect)); camera.lookAt(0, 0.68, 0); camera.updateProjectionMatrix(); dirty = true; }
    function frame(dt) { t += dt; if (!drag && !still) want += dt * 0.28; spin = still ? want : damp(spin, want, 9, dt); body.root.rotation.y = spin; body.tick(t < hello ? 'cheer' : 'stand', false, t, dt, still); renderer.render(scene, camera); dirty = false; }
    function loop(now) { raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000); if (still ? dirty : dt >= 0.015) { last = now; if (!document.hidden && host.offsetParent) frame(dt); } raf = requestAnimationFrame(loop); }
    canvas.addEventListener('pointerdown', e => { canvas.setPointerCapture(e.pointerId); drag = { x: e.clientX, w: want }; }); canvas.addEventListener('pointermove', e => { if (drag) { want = drag.w + (e.clientX - drag.x) * 0.012; dirty = true; } }); canvas.addEventListener('pointerup', () => { drag = null; }); canvas.addEventListener('pointercancel', () => { drag = null; });
    const size = new ResizeObserver(fit); size.observe(host); set(look); hello = 0; fit(); if (!manual) raf = requestAnimationFrame(loop);
    return { set, frame, destroy() { alive = false; cancelAnimationFrame(raf); size.disconnect(); dispose(scene); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); } };
  }

  // ---------- faces: an agent's avatar outside the office ----------
  const MOODS = { idle: 'stand', thinking: 'think', speaking: 'talk', listening: 'listen', waiting: 'wave', error: 'slump', done: 'cheer' };
  /** Lights and a camera for one character. `face`: head and shoulders, otherwise all of it. */
  function booth(face) {
    const scene = new T.Scene(), sun = new T.DirectionalLight('#FFF3DF', 2.3), camera = new T.PerspectiveCamera(22, 1, 0.5, 30); sun.position.set(2.5, 4, 5); scene.add(new T.HemisphereLight('#FFFFFF', '#C9BBA8', 2), sun);
    const [far, y] = face ? [2.95, 1.05] : [5.4, 0.84]; camera.position.set(Math.sin(0.3) * far, y + 0.18, Math.cos(0.3) * far); camera.lookAt(face ? 0.03 : 0, y, 0); return { scene, camera };
  }
  let shutter = null; const album = new Map();
  /** A still picture of a look, as a data address: for lists and other small places. Each is drawn once. */
  function picture(look, { size = 96, mood = 'idle', face = true } = {}) {
    const key = JSON.stringify([{ ...DEFAULT, ...look, desk: '' }, size, mood, face]); let url = album.get(key); if (url) return url;
    if (!shutter) { const r = new T.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true }); shutter = { r, true: booth(true), false: booth(false) }; }
    const { scene, camera } = shutter[face], body = character(look); body.tick(MOODS[mood] || 'stand', false, 0, 10, true); scene.add(body.root); shutter.r.setSize(size, size, false); shutter.r.render(scene, camera); url = shutter.r.domElement.toDataURL(); scene.remove(body.root); dispose(body.root);
    if (album.size > 200) album.clear(); album.set(key, url); return url;
  }
  /** A small avatar that moves with its mood. It draws only while it is on screen and has something to show. */
  function avatar(host, look, mood = 'idle') {
    const { renderer, canvas } = stage(host), { scene, camera } = booth(true); renderer.shadowMap.enabled = false;
    let body = null, raf = 0, last = 0, t = 0, alive = true, since = 0, seen = true, still = calm.matches;
    const rests = () => still || (mood === 'idle' && t - since > 1.5);
    function draw(dt) { t += dt; body.tick(MOODS[mood] || 'stand', false, t, dt, still); renderer.render(scene, camera); }
    // At rest it wakes for a moment now and then, to blink and look around.
    let nap = 0; function loop(now) { raf = 0; if (!alive) return; const dt = Math.min(0.1, Math.max(0, now - last) / 1000); if (dt >= 0.03) { last = now; draw(dt); } if (rests()) { nap = still ? 0 : setTimeout(() => { since = t; wake(); }, 9000); return; } raf = requestAnimationFrame(loop); }
    function wake() { clearTimeout(nap); if (!alive || raf || !seen || document.hidden) return; last = performance.now() - 33; raf = requestAnimationFrame(loop); }
    function fit() { const w = Math.max(1, host.clientWidth), h = Math.max(1, host.clientHeight); renderer.setSize(w, h, false); camera.aspect = w / h; camera.updateProjectionMatrix(); draw(still ? 10 : 0.001); }
    const setLook = next => { if (body) { scene.remove(body.root); dispose(body.root); } body = character(next); scene.add(body.root); since = t; draw(still ? 10 : 0.001); wake(); };
    const eye = new IntersectionObserver(es => { seen = es[es.length - 1].isIntersecting; if (seen) wake(); else { cancelAnimationFrame(raf); raf = 0; clearTimeout(nap); } }), size = new ResizeObserver(fit), calmer = () => { still = calm.matches; draw(10); wake(); }, shown = () => { if (document.hidden) { cancelAnimationFrame(raf); raf = 0; clearTimeout(nap); } else wake(); };
    calm.addEventListener('change', calmer); document.addEventListener('visibilitychange', shown); setLook(look); size.observe(host); eye.observe(host);
    return { look: setLook, mood(next) { if (next === mood) return; mood = next; since = t; if (still) draw(10); wake(); }, destroy() { alive = false; cancelAnimationFrame(raf); clearTimeout(nap); eye.disconnect(); size.disconnect(); calm.removeEventListener('change', calmer); document.removeEventListener('visibilitychange', shown); dispose(scene); renderer.dispose(); renderer.forceContextLoss(); canvas.remove(); } };
  }

  globalThis.HeronOffice = { mount, preview, picture, avatar, editor, shuffle, OPTIONS, COLORS, SKINS, DEFAULT };
})();
