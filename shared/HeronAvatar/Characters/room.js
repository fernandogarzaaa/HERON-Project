// The agents' office as its owner arranged it: one description of every wall, floor and piece of furniture, used by
// the browser and the Mac app.
//
// Plain JavaScript with no libraries and no page, like characters.js: it returns shapes and numbers, and each app draws them.
//
//   const plan = HeronRoom.clean(saved)              what the owner chose; anything unknown is left out
//   HeronRoom.brief(plan)                           what to save
//   const L = HeronRoom.layout(plan, rows)           where every piece stands, for this many rows of desks
//   const R = HeronRoom.build(L, night)              the shapes, the spots agents use, and what is in their way
//   HeronRoom.move / add / remove / apply            change a plan, and say why when something can't be done
//
// Desks, the team's table, its board and the spot where an agent waits for the owner are always there: they show
// what is really going on, so they can move but never leave. No piece may block the way to them.
//
// Sizes are metres. A piece faces +z; `turn` counts quarter turns. The back wall is at Z0, the left wall at X0.
const HeronRoom = (() => {
  'use strict';
  const { PI, sin, cos, abs, min, max, hypot, floor, ceil, round } = Math, TAU = PI * 2, QUARTER = PI / 2;
  const clamp = (x, a, b) => min(b, max(a, x)), near = (x, step = 0.05) => round(x / step) * step, many = (n, f) => Array.from({ length: n }, (_, i) => f(i));

  // ---------- colours ----------
  const COLORS = { slate: '#3F7CAC', sky: '#8FC1E3', lagoon: '#2F9A93', reed: '#74A552', rose: '#D66F94', clay: '#CC7650', cream: '#EFE4D2', night: '#3A4656', white: '#F7F5F0', brick: '#B4614B', forest: '#3F6B52', stone: '#9AA3A8', oak: '#DDBE95', walnut: '#8A5F43', charcoal: '#4B5058', mint: '#BFE0CF', blush: '#F1CFCB', lemon: '#F2E58C' };
  const INK = '#1E2731', WHITE = '#F7F5F0', PEBBLE = ['#A9A79F', '#BDBAB0', '#96958F'];
  const split = c => [1, 3, 5].map(i => parseInt(c.slice(i, i + 2), 16)), join = v => '#' + v.map(x => clamp(round(x), 0, 255).toString(16).padStart(2, '0')).join('');
  const mixed = (a, b, t) => { const p = split(a), q = split(b); return join(p.map((x, i) => x + (q[i] - x) * t)); }, darker = (c, k = 0.9) => join(split(c).map(x => x * k)), lighter = (c, t = 0.3) => mixed(c, '#ffffff', t);
  /** Any `#rrggbb`. Gold means "waiting for you" and violet "outside content", so those two become the nearest yellow or plum (as in src/looks.rs). */
  function own(value) {
    if (!/^#[0-9a-f]{6}$/i.test(value)) return null; const [r, g, b] = split(value).map(x => x / 255), high = max(r, g, b), spread = high - min(r, g, b), wrap = x => ((x % 6) + 6) % 6;
    let hue = !spread ? 0 : high === r ? 60 * wrap((g - b) / spread) : high === g ? 60 * ((b - r) / spread + 2) : 60 * ((r - g) / spread + 4); const strength = high ? spread / high : 0;
    if (high > 0.45 && strength > 0.45 && hue >= 36 && hue < 51) hue = 53; else if (high > 0.45 && strength > 0.22 && hue >= 246 && hue < 292) hue = 304; else return value.toLowerCase();
    return join([5, 3, 1].map(n => { const k = wrap(n + hue / 60); return 255 * (high - high * strength * clamp(min(k, 4 - k), 0, 1)); }));
  }
  const color = c => COLORS[c] ? c : typeof c === 'string' ? own(c) : null, paint = (c, other = WHITE) => COLORS[c] || (typeof c === 'string' && own(c)) || other;
  /** How a surface looks when the lamps are on. Dark colours lose less, so they never sink into black. */
  const DUSK = { floor: [0.56, 0.53, 0.55], wall: [0.29, 0.34, 0.42], wood: [0.73, 0.64, 0.58], cloth: [0.69, 0.71, 0.73], thing: [0.84, 0.84, 0.87] };
  function dusk(c, kind) { const v = split(c), light = max(...v) / 255, keep = clamp(1.5 - light * 1.6, 0, 0.75); return join(v.map((x, i) => x * (DUSK[kind][i] + (1 - DUSK[kind][i]) * keep))); }

  // ---------- the lists ----------
  const WALLS = { plain: 'Plain', half: 'Two colours', slats: 'Panels', stripes: 'Stripes', brick: 'Bricks', logs: 'Logs' }, FLOORS = { planks: 'Boards', tiles: 'Tiles', carpet: 'Carpet', stone: 'Stone', grass: 'Grass' };
  const VIEWS = { hills: 'Hills', sea: 'Sea', city: 'City', forest: 'Forest', snow: 'Snow peaks', space: 'Space' }, ARTS = { heron: 'Heron', lake: 'Lake', mountain: 'Mountain', shapes: 'Shapes', rainbow: 'Rainbow' };
  const SIZES = [0.8, 1, 1.25], MOST = 40;
  const X0 = -7, X1 = 7, Z0 = -4.6, COLS = [-5.7, -3.75, -1.8, 0.15], ROW = 2.3, DESK_Z = -2.5, BOARD = 4.75, H = 2.9, WINDOWS = [[-2.7, 5.0], [2.05, 1.6]], RESERVED = [[-5.35, -0.05, 0.9, 2.55], [1.1, 3.0, 0.9, 2.55], [3.15, 6.35, 0.85, 2.65]];

  const sit = (x, z, yaw = 0, reach = 0.8) => ({ x, z, yaw, sit: true, from: [x + sin(yaw) * reach, z + cos(yaw) * reach], how: null }), stand = (x, z, yaw = PI, how = 'stand') => ({ x, z, yaw, sit: false, from: [x, z], how });
  const pair = (z, gap = 1, x = 0) => [stand(x - gap / 2, z, QUARTER), stand(x + gap / 2, z, -QUARTER)];
  const leaves = (p, C, x, y, z, k, n = 9) => { for (let i = 0; i < n; i++) { const a = i * 2.4, r = (0.13 + (i % 3) * 0.055) * k; p.egg(0.17 * k, C.leaf[i % 3], x + cos(a) * r, y + i * 0.065 * k, z + sin(a) * r, sin(a) * 0.7, 0, -cos(a) * 0.7, 0.42, 1.35, 0.42); } };
  const legs = (p, c, w, d, h, t = 0.05) => { for (const x of [-1, 1]) for (const z of [-1, 1]) p.box(t, h, t, c, x * (w / 2 - t), h / 2, z * (d / 2 - t), 0.015); };
  const frame = (p, c, w, h) => p.box(w + 0.12, h + 0.12, 0.05, c, 0, 0, 0.025, 0.02);

  /**
   * Every piece: its name, group, `size` (floor it needs, width and depth), `solid` ([x, z, w, d] boxes nobody walks through),
   * the colour it has when the owner chose none (`tint`), `spots` where free agents go, `chat` for two who talk, and `draw(p, C, piece)`.
   * `back: true` belongs against a wall. `wall: [w, h, y]` hangs on one. `flat` is a rug: everything may stand on it.
   */
  const KINDS = {
    desk: { name: 'Desk', core: true, size: [1.44, 1.86], mid: -0.42, solid: [[0, 0, 1.4, 0.72], [0, -0.8, 0.42, 0.42]], draw(p, C) {
      p.box(1.4, 0.06, 0.72, C.wood, 0, 0.68, 0, 0.028).box(1.24, 0.28, 0.03, C.woodD, 0, 0.52, 0.31, 0.012); for (const a of [-0.63, 0.63]) p.box(0.05, 0.66, 0.6, C.metal, a, 0.33, 0, 0.02);
      p.cyl(0.24, 0.24, 0.07, C.cloth, 0, 0.32, -0.8).cyl(0.03, 0.03, 0.26, C.metal, 0, 0.16, -0.8).cyl(0.2, 0.22, 0.04, C.metal, 0, 0.03, -0.8).box(0.44, 0.4, 0.07, C.cloth, 0, 0.62, -1.07, 0.034, -0.1).box(0.05, 0.3, 0.04, C.metal, 0, 0.42, -1.07, 0.015);
      p.box(0.46, 0.022, 0.3, '#C9D1D8', 0, 0.722, -0.08, 0.01).box(0.46, 0.3, 0.02, '#C9D1D8', 0, 0.86, 0.115, 0.009, 0.25); } },
    table: { name: 'Team table', core: true, size: [3.3, 3.3], solid: [[0, 0, 1.75, 1.75]], draw(p, C) {
      p.cyl(1.02, 1.02, 0.07, C.wood, 0, 0.7, 0, 0, 0, 0, 48).cyl(0.13, 0.13, 0.66, C.metal, 0, 0.35, 0).cyl(0.5, 0.55, 0.04, C.metal, 0, 0.04, 0).cyl(1.95, 1.95, 0.02, C.rugD, 0, 0.026, 0, 0, 0, 0, 56).cyl(1.8, 1.8, 0.022, C.rug, 0, 0.028, 0, 0, 0, 0, 56);
      for (const s of SEATS) p.cyl(0.23, 0.23, 0.08, C.cloth, s.x, 0.31, s.z).cyl(0.03, 0.03, 0.28, C.metal, s.x, 0.15, s.z).cyl(0.17, 0.19, 0.03, C.metal, s.x, 0.04, s.z); } },
    mat: { name: 'Where agents wait for you', core: true, size: [2.7, 2.7], mid: -0.35, solid: [], keep: [0, -0.55, 2.2, 1.9], draw(p, C) { p.cyl(1.7, 1.7, 0.02, C.night ? '#4A4F57' : '#E6E2DA', 0, 0.027, 0, 0, 0, 0, 56); } },

    sofa: { name: 'Sofa', group: 'Sit', tint: 'cloth', back: true, size: [3.0, 1.05], mid: -0.05, solid: [[0, -0.1, 3.0, 0.95]], spots: [-0.8, 0, 0.8].map(x => sit(x, 0.15)), chat: ['lounge', pair(1.02, 1, 0.9)], draw(p, C) {
      const d = darker(C.tint, 0.93); p.box(2.7, 0.3, 0.86, C.tint, 0, 0.24, 0, 0.1).box(2.7, 0.62, 0.26, d, 0, 0.5, -0.4, 0.11); for (const a of [-1.38, 1.38]) p.box(0.24, 0.5, 0.86, d, a, 0.33, 0, 0.1);
      p.box(0.36, 0.36, 0.14, C.paint('cream'), -1.0, 0.56, -0.14, 0.065, -0.25).box(0.36, 0.36, 0.14, C.accent, 1.05, 0.56, -0.14, 0.065, -0.25); } },
    armchair: { name: 'Armchair', group: 'Sit', tint: 'cloth', size: [1.05, 1.0], solid: [[0, -0.08, 1.0, 0.9]], spots: [sit(0, 0.13)], draw(p, C) {
      const d = darker(C.tint, 0.92); p.box(0.72, 0.3, 0.76, C.tint, 0, 0.24, 0.03, 0.1).box(0.8, 0.72, 0.24, d, 0, 0.56, -0.36, 0.11, -0.08); for (const a of [-0.42, 0.42]) p.box(0.2, 0.48, 0.78, d, a, 0.31, 0, 0.09); for (const x of [-0.36, 0.36]) for (const z of [-0.3, 0.3]) p.cyl(0.03, 0.02, 0.1, C.woodD, x, 0.05, z); } },
    beanbag: { name: 'Beanbag', group: 'Sit', tint: 'accent', size: [0.95, 0.95], solid: [[0, -0.05, 0.8, 0.8]], spots: [sit(0, 0.08)], draw(p, C) { p.egg(0.46, C.tint, 0, 0.24, 0, 0, 0, 0, 1, 0.56, 1).egg(0.34, darker(C.tint, 0.95), 0, 0.42, -0.24, -0.45, 0, 0, 1.05, 0.95, 0.55); } },
    bench: { name: 'Bench', group: 'Sit', tint: 'wood', size: [1.7, 0.55], solid: [[0, 0, 1.6, 0.42]], spots: [-0.42, 0.42].map(x => sit(x, 0.02, 0, 0.65)), draw(p, C) { for (const z of [-0.14, 0, 0.14]) p.box(1.6, 0.05, 0.12, C.tint, 0, 0.34, z, 0.02); for (const x of [-0.62, 0.62]) p.box(0.06, 0.32, 0.38, C.metal, x, 0.16, 0, 0.02); } },
    lowtable: { name: 'Low table', group: 'Sit', tint: 'wood', size: [1.05, 1.05], solid: [[0, 0, 0.85, 0.85]], spots: [stand(1.0, 0.75, -1.9, 'sip'), stand(1.25, -0.75, -1.3)], draw(p, C) {
      p.cyl(0.52, 0.52, 0.05, C.tint, 0, 0.33, 0, 0, 0, 0, 40).cyl(0.05, 0.05, 0.3, C.metal, 0, 0.17, 0).cyl(0.26, 0.28, 0.03, C.metal, 0, 0.045, 0).box(0.24, 0.03, 0.17, C.paint('lagoon'), -0.1, 0.37, 0.1, 0.01, 0, 0.4).cyl(0.045, 0.04, 0.09, WHITE, 0.2, 0.4, -0.12); } },
    hightable: { name: 'High table', group: 'Sit', tint: 'wood', size: [1.0, 1.0], solid: [[0, 0, 0.62, 0.62]], spots: [stand(-0.62, 0, QUARTER, 'sip'), stand(0.62, 0, -QUARTER)], draw(p, C) { p.cyl(0.38, 0.38, 0.05, C.tint, 0, 0.86, 0, 0, 0, 0, 40).cyl(0.04, 0.04, 0.84, C.metal, 0, 0.43, 0).cyl(0.24, 0.27, 0.04, C.metal, 0, 0.04, 0).cyl(0.045, 0.04, 0.1, WHITE, -0.16, 0.935, 0.05).cyl(0.045, 0.04, 0.1, C.accent, 0.17, 0.935, -0.05); } },

    coffee: { name: 'Coffee bar', group: 'Useful', tint: 'woodD', back: true, size: [1.7, 0.7], solid: [[0, 0, 1.6, 0.6]], spots: [stand(0, 0.84, PI - 0.4, 'sip')], chat: ['coffee', pair(1.2)], draw(p, C) {
      p.box(1.5, 0.85, 0.55, C.tint, 0, 0.43, 0, 0.03).box(1.6, 0.06, 0.62, C.trim, 0, 0.88, 0.01, 0.02).box(0.42, 0.46, 0.36, C.metal, -0.25, 1.14, 0, 0.05).box(0.26, 0.05, 0.12, '#C9D1D8', -0.25, 1.04, 0.2, 0.02);
      p.cyl(0.05, 0.042, 0.1, WHITE, -0.25, 0.96, 0.22).cyl(0.05, 0.042, 0.1, C.paint('rose'), 0.27, 0.96, 0).cyl(0.05, 0.042, 0.1, C.paint('lagoon'), 0.43, 0.96, 0.06); p.live('steam', { x: -0.25, y: 1.05, z: 0.22 }); } },
    shelf: { name: 'Bookshelf', group: 'Useful', tint: 'woodD', back: true, size: [1.55, 0.45], solid: [[0, 0, 1.55, 0.45]], spots: [stand(0.05, 0.75, PI + 0.6)], draw(p, C) {
      p.box(1.5, 1.7, 0.34, C.tint, 0, 0.86, 0, 0.02); for (let r = 0; r < 3; r++) for (let i = 0; i < 8; i++) { const h = 0.26 + (i * 7 + r * 3) % 4 * 0.03; p.box(0.1, h, 0.2, C.paint(['lagoon', 'cream', 'clay', 'slate', 'rose', 'reed'][(i * 5 + r * 2) % 6]), 0.58 - i * 0.155, 0.2 + r * 0.53 + h / 2, 0.11, 0.012); } } },
    cooler: { name: 'Water cooler', group: 'Useful', tint: 'white', back: true, size: [0.5, 0.5], solid: [[0, 0, 0.42, 0.42]], spots: [stand(0, 0.75, PI, 'sip')], draw(p, C) { p.box(0.36, 0.92, 0.34, C.tint, 0, 0.46, 0, 0.05).box(0.22, 0.2, 0.05, C.metal, 0, 0.66, 0.16, 0.02).cyl(0.15, 0.15, 0.3, C.night ? '#5C93AE' : '#A9D6EA', 0, 1.09, 0).cyl(0.06, 0.13, 0.07, C.night ? '#5C93AE' : '#A9D6EA', 0, 1.27, 0).cyl(0.018, 0.018, 0.05, C.paint('sky'), -0.05, 0.72, 0.2, QUARTER).cyl(0.018, 0.018, 0.05, C.paint('brick'), 0.05, 0.72, 0.2, QUARTER); } },
    lamp: { name: 'Floor lamp', group: 'Useful', tint: 'accent', size: [0.5, 0.5], solid: [[0, 0, 0.34, 0.34]], draw(p, C) { p.cyl(0.17, 0.19, 0.04, C.metal, 0, 0.03, 0).cyl(0.016, 0.016, 1.5, C.metal, 0, 0.78, 0).cyl(0.15, 0.25, 0.3, C.tint, 0, 1.6, 0); p.live('glow', { x: 0, y: 1.52, z: 0, r: 0.1, reach: 4.5 }); } },
    fireplace: { name: 'Fireplace', group: 'Useful', tint: 'brick', back: true, size: [1.7, 0.65], solid: [[0, 0, 1.6, 0.55]], spots: [stand(-0.5, 0.95, PI - 0.3), stand(0.55, 0.95, PI + 0.35, 'sip')], draw(p, C) {
      for (let r = 0; r < 6; r++) for (let i = 0; i < 7; i++) { const x = -0.66 + i * 0.22 + (r % 2 ? 0.05 : -0.05); if (abs(x) < 0.42 && r < 4) continue; p.box(0.205, 0.165, 0.44, i * 3 + r & 1 ? C.tint : darker(C.tint, 0.92), x, 0.1 + r * 0.18, 0, 0.02); }
      p.box(0.98, 0.72, 0.1, '#2A2624', 0, 0.37, -0.14, 0.01).box(1.72, 0.09, 0.56, C.wood, 0, 1.17, 0.02, 0.02).box(0.7, 1.55, 0.3, darker(C.tint, 0.96), 0, 1.98, -0.05, 0.02).box(1.0, 0.05, 0.3, PEBBLE[0], 0, 0.045, 0.33, 0.015);
      for (const a of [-0.35, 0.35, 0]) p.cyl(0.055, 0.055, 0.5, '#6B4A33', a * 0.3, a ? 0.12 : 0.2, 0.05, 0, a, QUARTER, 12); p.live('flame', { x: 0, y: 0.2, z: 0.08, reach: 5 }); } },

    plant: { name: 'Plant', group: 'Green', tint: 'accent', sizes: true, size: [0.5, 0.5], solid: [[0, 0, 0.4, 0.4]], draw(p, C) { p.cyl(0.2, 0.15, 0.32, C.tint, 0, 0.18, 0); leaves(p, C, 0, 0.55, 0, 1); } },
    tree: { name: 'Tree in a pot', group: 'Green', tint: 'cream', sizes: true, size: [0.8, 0.8], solid: [[0, 0, 0.55, 0.55]], draw(p, C) { p.box(0.5, 0.42, 0.5, C.tint, 0, 0.22, 0, 0.05).cyl(0.04, 0.06, 0.8, '#7A5B40', 0, 0.8, 0, 0, 0, 0.04); for (const [x, y, z, r] of [[0, 1.45, 0, 0.42], [-0.24, 1.25, 0.1, 0.3], [0.25, 1.28, -0.05, 0.32], [0.04, 1.75, 0.02, 0.28], [0.05, 1.3, 0.24, 0.28]]) p.ball(r, C.leaf[(r * 100 | 0) % 3], x, y, z, 1, 0.9, 1); } },
    cactus: { name: 'Cactus', group: 'Green', tint: 'clay', sizes: true, size: [0.5, 0.5], solid: [[0, 0, 0.36, 0.36]], draw(p, C) { const g = C.leaf[2]; p.cyl(0.19, 0.15, 0.26, C.tint, 0, 0.15, 0).pill(0.12, 0.62, g, 0, 0.65, 0).pill(0.065, 0.14, g, -0.2, 0.68, 0, 0, 0, QUARTER).pill(0.065, 0.2, g, -0.27, 0.82, 0).pill(0.06, 0.12, g, 0.19, 0.55, 0, 0, 0, QUARTER).pill(0.06, 0.16, g, 0.25, 0.68, 0).ball(0.06, C.paint('rose'), 0, 1.1, 0, 1, 0.7, 1); } },
    flowers: { name: 'Flower box', group: 'Green', tint: 'wood', size: [1.2, 0.4], solid: [[0, 0, 1.1, 0.32]], draw(p, C) { p.box(1.1, 0.34, 0.3, C.tint, 0, 0.18, 0, 0.03).box(1.0, 0.03, 0.22, '#5B4636', 0, 0.345, 0, 0.01); for (let i = 0; i < 9; i++) { const x = -0.44 + i * 0.11, z = (i % 3 - 1) * 0.07, h = 0.2 + (i * 5 % 4) * 0.04; p.cyl(0.01, 0.01, h, C.leaf[0], x, 0.35 + h / 2, z).egg(0.05, C.leaf[1], x + 0.03, 0.42, z, 0, 0, 0.8, 0.4, 1, 0.4).ball(0.055, C.paint(['rose', 'lemon', 'white', 'brick', 'sky'][i % 5]), x, 0.37 + h, z, 1, 0.75, 1).ball(0.022, '#F2E58C', x, 0.4 + h, z + 0.02); } } },
    pond: { name: 'Pond', group: 'Green', size: [2.7, 2.0], solid: [[0, 0, 2.5, 1.8]], spots: [stand(1.65, -0.25, -QUARTER + 0.35), stand(-0.15, -1.25, 0.2)], chat: ['pond', pair(1.35, 1, -0.55)], draw(p, C) {
      for (let i = 0; i < 17; i++) { const a = i / 17 * TAU; p.egg(0.2, PEBBLE[i % 3], cos(a) * 1.18, 0.06, sin(a) * 0.82, 0, a, 0, 1, 0.62, 0.8); }
      for (let i = 0; i < 9; i++) { const a = 3.5 + i * 0.17, x = cos(a), z = sin(a) * 0.68; p.cyl(0.014, 0.018, 0.7 + (i % 3) * 0.17, C.leaf[i % 3], x, 0.4, z, 0, 0, (i % 3 - 1) * 0.1); if (i % 2) p.pill(0.032, 0.1, '#7A5238', x - (i % 3 - 1) * 0.045, 0.86 + (i % 3) * 0.06, z); }
      for (const [x, z, r] of [[0.45, 0.2, 0.17], [0.1, 0.42, 0.12], [-0.35, 0.25, 0.14]]) p.cyl(r, r, 0.015, C.leaf[1], x, 0.087, z); p.ball(0.045, '#F0B9C6', 0.45, 0.12, 0.2, 1, 0.8, 1); p.live('water', { x: 0, y: 0.075, z: 0, w: 1.12, d: 0.77 }); } },

    arcade: { name: 'Arcade machine', group: 'Fun', tint: 'slate', back: true, size: [0.85, 0.85], solid: [[0, 0, 0.75, 0.75]], spots: [stand(0, 0.78, PI, 'type')], draw(p, C) {
      const d = darker(C.tint, 0.75); for (const x of [-0.36, 0.36]) p.box(0.05, 1.75, 0.62, C.tint, x, 0.89, -0.04, 0.02); p.box(0.68, 0.72, 0.56, d, 0, 0.38, -0.05, 0.02).box(0.68, 0.06, 0.4, d, 0, 0.8, 0.14, 0.02, 0.22).box(0.68, 0.62, 0.08, INK, 0, 1.18, -0.08, 0.02, -0.18).box(0.7, 0.22, 0.5, C.accent, 0, 1.64, 0, 0.03).box(0.68, 0.9, 0.06, d, 0, 1.25, -0.32, 0.01);
      p.cyl(0.014, 0.014, 0.1, C.metal, -0.18, 0.88, 0.17).ball(0.035, C.paint('brick'), -0.18, 0.94, 0.17).cyl(0.03, 0.03, 0.03, C.paint('lagoon'), 0.08, 0.845, 0.17).cyl(0.03, 0.03, 0.03, C.paint('lemon'), 0.18, 0.845, 0.17); p.live('panel', { art: 'game', w: 0.6, h: 0.48, x: 0, y: 1.19, z: -0.028, rx: -0.18 }); } },
    pingpong: { name: 'Ping-pong table', group: 'Fun', tint: 'lagoon', size: [3.4, 1.4], solid: [[0, 0, 2.2, 1.2]], spots: [stand(-1.42, 0, QUARTER), stand(1.42, 0, -QUARTER)], draw(p, C) { p.box(2.2, 0.06, 1.2, C.tint, 0, 0.68, 0, 0.015).box(2.2, 0.064, 0.03, WHITE, 0, 0.68, 0, 0.004); for (const z of [-0.585, 0.585]) p.box(2.2, 0.064, 0.03, WHITE, 0, 0.68, z, 0.004); p.box(0.02, 0.14, 1.3, WHITE, 0, 0.78, 0, 0.005); legs(p, C.metal, 2.0, 1.0, 0.65); for (const [x, c] of [[-0.7, 'brick'], [0.75, 'night']]) p.cyl(0.085, 0.085, 0.02, C.paint(c), x, 0.725, 0.25).box(0.1, 0.02, 0.03, C.wood, x + 0.12, 0.725, 0.25, 0.008); p.ball(0.022, WHITE, -0.45, 0.735, 0.1); } },
    telescope: { name: 'Telescope', group: 'Fun', tint: 'white', size: [0.9, 0.9], solid: [[0, 0, 0.55, 0.55]], spots: [stand(0.12, 0.72, PI)], draw(p, C) { for (let i = 0; i < 3; i++) { const a = i / 3 * TAU + 0.5; p.cyl(0.018, 0.022, 0.95, C.wood, cos(a) * 0.18, 0.46, sin(a) * 0.18, sin(a) * 0.38, 0, -cos(a) * 0.38, 10); } p.cyl(0.05, 0.05, 0.08, C.metal, 0, 0.94, 0).cyl(0.085, 0.065, 0.85, C.tint, 0, 1.12, -0.05, -1.05).cyl(0.095, 0.095, 0.08, C.accent, 0, 1.32, -0.4, -1.05).cyl(0.03, 0.03, 0.14, C.metal, 0, 0.9, 0.33, -1.05); } },
    fishtank: { name: 'Fish tank', group: 'Fun', tint: 'woodD', back: true, size: [1.35, 0.55], solid: [[0, 0, 1.3, 0.5]], spots: [stand(0.1, 0.85, PI)], draw(p, C) { p.box(1.3, 0.6, 0.48, C.tint, 0, 0.31, 0, 0.03).box(1.26, 0.05, 0.46, C.metal, 0, 1.23, 0, 0.015).box(1.2, 0.05, 0.4, '#D9C7A0', 0, 0.65, 0, 0.02); for (const [x, h] of [[-0.45, 0.32], [-0.36, 0.24], [0.42, 0.36]]) p.egg(0.05, C.leaf[1], x, 0.66 + h / 2, -0.08, 0, 0, 0, 0.6, h * 8, 0.4); p.ball(0.09, PEBBLE[2], 0.15, 0.7, -0.05, 1, 0.7, 1); p.live('tank', { x: 0, y: 0.92, z: 0, w: 1.22, h: 0.58, d: 0.42 }); } },
    piano: { name: 'Piano', group: 'Fun', tint: 'night', back: true, size: [1.5, 1.35], mid: 0.35, solid: [[0, 0, 1.42, 0.6]], spots: [{ ...sit(0, 0.72, PI, 0), from: [0.55, 0.95] }], draw(p, C) { p.box(1.4, 1.05, 0.34, C.tint, 0, 0.55, -0.1, 0.03).box(1.46, 0.05, 0.42, darker(C.tint, 0.85), 0, 1.09, -0.08, 0.02).box(1.4, 0.1, 0.32, C.tint, 0, 0.66, 0.2, 0.02).box(1.24, 0.03, 0.17, WHITE, 0, 0.72, 0.24, 0.006); for (let i = 0; i < 17; i++) if (![2, 6, 9, 13, 16].includes(i)) p.box(0.03, 0.03, 0.1, INK, -0.56 + i * 0.07, 0.74, 0.2, 0.005); for (const x of [-0.64, 0.64]) p.box(0.07, 0.62, 0.07, C.tint, x, 0.31, 0.3, 0.015); p.box(0.62, 0.08, 0.32, C.accent, 0, 0.35, 0.74, 0.03); for (const x of [-0.25, 0.25]) p.box(0.05, 0.32, 0.26, C.metal, x, 0.16, 0.74, 0.015); } },
    records: { name: 'Record player', group: 'Fun', tint: 'wood', back: true, size: [1.0, 0.5], solid: [[0, 0, 0.95, 0.45]], spots: [stand(0, 0.78, PI)], draw(p, C) { p.box(0.92, 0.5, 0.42, C.tint, 0, 0.35, 0, 0.03); legs(p, C.metal, 0.9, 0.4, 0.12); p.box(0.82, 0.36, 0.02, darker(C.tint, 0.8), 0, 0.35, 0.21, 0.01); for (let i = 0; i < 14; i++) p.box(0.03, 0.3, 0.02, C.paint(['rose', 'cream', 'slate', 'clay', 'lagoon'][i * 3 % 5]), -0.33 + i * 0.05, 0.34, 0.215, 0.004); p.box(0.44, 0.07, 0.34, C.accent, 0, 0.635, 0, 0.02).cyl(0.15, 0.15, 0.015, INK, -0.04, 0.68, 0, 0, 0, 0, 32).cyl(0.05, 0.05, 0.018, C.paint('rose'), -0.04, 0.681, 0).cyl(0.008, 0.008, 0.18, '#C9D1D8', 0.13, 0.7, 0.02, QUARTER, 0, 0.3); } },
    globe: { name: 'Globe', group: 'Fun', tint: 'wood', size: [0.6, 0.6], solid: [[0, 0, 0.42, 0.42]], spots: [stand(0, 0.72, PI)], draw(p, C) { p.cyl(0.2, 0.23, 0.05, C.tint, 0, 0.035, 0).cyl(0.03, 0.03, 0.4, C.tint, 0, 0.24, 0).ring(0.33, 0.016, C.tint, 0, 0.78, 0, 0, 0, 0.4).ball(0.3, C.night ? '#3E7C9E' : '#6FB3D6', 0, 0.78, 0); for (const [a, b, r, s] of [[0.2, 0.3, 0.14, 1.2], [1.3, -0.1, 0.12, 0.8], [2.6, 0.4, 0.16, 1], [3.9, -0.3, 0.13, 1.3], [5.1, 0.2, 0.12, 1]]) p.ball(r, C.leaf[1], sin(a) * cos(b) * 0.2, 0.78 + sin(b) * 0.2, cos(a) * cos(b) * 0.2, 1, s, 1); } },
    easel: { name: 'Easel', group: 'Fun', tint: 'wood', size: [0.85, 0.8], solid: [[0, 0, 0.6, 0.5]], spots: [stand(0.1, 0.75, PI)], draw(p, C) { for (const x of [-0.22, 0.22]) p.cyl(0.018, 0.018, 1.4, C.tint, x, 0.68, 0.02, -0.12, 0, x > 0 ? 0.1 : -0.1, 10); p.cyl(0.018, 0.018, 1.3, C.tint, 0, 0.62, -0.18, 0.25, 0, 0, 10).box(0.62, 0.04, 0.09, C.tint, 0, 0.62, 0.1, 0.01).box(0.62, 0.62, 0.03, WHITE, 0, 0.95, 0.04, 0.008, -0.12); p.live('panel', { art: 'rainbow', w: 0.56, h: 0.56, x: 0, y: 0.953, z: 0.058, rx: -0.12 }); } },
    statue: { name: 'Heron statue', group: 'Fun', tint: 'stone', sizes: true, size: [0.7, 0.7], solid: [[0, 0, 0.5, 0.5]], draw(p, C) { const c = C.tint; p.box(0.46, 0.3, 0.46, darker(c, 0.85), 0, 0.16, 0, 0.03); for (const x of [-0.06, 0.06]) p.cyl(0.013, 0.013, 0.42, c, x, 0.5, 0, 0, 0, 0, 8); p.egg(0.2, c, 0, 0.82, -0.04, 0.5, 0, 0, 0.72, 0.8, 1.25).pill(0.045, 0.34, c, 0, 1.08, 0.17, 0.25).ball(0.085, c, 0, 1.33, 0.22, 0.9, 0.9, 1.1).cone(0.032, 0.28, c, 0, 1.32, 0.42, QUARTER); } },
    snowman: { name: 'Snowman', group: 'Fun', tint: 'brick', size: [0.75, 0.75], solid: [[0, 0, 0.6, 0.6]], draw(p, C) { p.ball(0.34, WHITE, 0, 0.3, 0, 1, 0.9, 1).ball(0.25, WHITE, 0, 0.78, 0, 1, 0.95, 1).ball(0.18, WHITE, 0, 1.13, 0).cone(0.03, 0.18, C.paint('clay'), 0, 1.13, 0.24, QUARTER).ring(0.18, 0.045, C.tint, 0, 0.98, 0, QUARTER).box(0.09, 0.24, 0.04, C.tint, 0.1, 0.86, 0.21, 0.02, -0.15); for (const x of [-0.06, 0.06]) p.ball(0.018, INK, x, 1.19, 0.165); for (const y of [0.72, 0.84]) p.ball(0.022, INK, 0, y, 0.245); p.cyl(0.21, 0.21, 0.02, INK, 0, 1.28, 0).cyl(0.13, 0.13, 0.2, INK, 0, 1.38, 0); for (const s of [-1, 1]) p.cyl(0.013, 0.018, 0.42, '#7A5B40', s * 0.38, 0.92, 0, 0, 0, -s * 1.1, 8); } },
    xmas: { name: 'Festive tree', group: 'Fun', tint: 'brick', sizes: true, size: [1.1, 1.1], solid: [[0, 0, 0.8, 0.8]], draw(p, C) { p.cyl(0.06, 0.07, 0.3, '#7A5B40', 0, 0.16, 0); for (const [y, r, h] of [[0.6, 0.56, 0.7], [1.0, 0.44, 0.62], [1.38, 0.31, 0.52]]) p.cone(r, h, C.leaf[2], 0, y, 0); for (let i = 0; i < 18; i++) { const a = i * 2.4, y = 0.42 + i * 0.062, r = 0.5 - (y - 0.42) * 0.38; p.ball(0.04, C.paint(['brick', 'lemon', 'sky', 'white'][i % 4]), cos(a) * r, y, sin(a) * r); } p.ball(0.075, '#F2E58C', 0, 1.7, 0); for (const [x, z, c] of [[0.42, 0.3, 'tint'], [-0.35, 0.4, 'accent']]) p.box(0.22, 0.18, 0.22, C[c], x, 0.1, z, 0.015).box(0.23, 0.185, 0.04, WHITE, x, 0.1, z, 0.01); } },

    rug: { name: 'Round rug', group: 'Rugs', tint: 'blush', sizes: true, flat: true, size: [3.4, 3.4], solid: [], draw(p, C) { p.cyl(1.7, 1.7, 0.02, darker(C.tint, 0.95), 0, 0.026, 0, 0, 0, 0, 56).cyl(1.47, 1.47, 0.022, lighter(C.tint, C.night ? 0.06 : 0.25), 0, 0.028, 0, 0, 0, 0, 56); } },
    carpet: { name: 'Long rug', group: 'Rugs', tint: 'sky', sizes: true, flat: true, size: [3.2, 2.0], solid: [], draw(p, C) { p.box(3.2, 0.02, 2.0, darker(C.tint, 0.93), 0, 0.027, 0, 0.009).box(2.9, 0.022, 1.7, lighter(C.tint, C.night ? 0.06 : 0.25), 0, 0.03, 0, 0.009); for (const x of [-1.1, 1.1]) p.box(0.12, 0.024, 1.7, C.tint, x, 0.032, 0, 0.009); } },
    stripes: { name: 'Striped rug', group: 'Rugs', tint: 'clay', sizes: true, flat: true, size: [2.8, 1.8], solid: [], draw(p, C) { for (let i = 0; i < 10; i++) p.box(0.28, 0.02, 1.8, i % 2 ? C.tint : C.paint('cream'), -1.26 + i * 0.28, 0.028, 0, 0.006); } },

    clock: { name: 'Clock', group: 'Walls', tint: 'night', wall: [0.68, 0.68, 2.15], draw(p, C) { p.cyl(0.33, 0.33, 0.05, C.tint, 0, 0, 0.04, QUARTER).cyl(0.28, 0.28, 0.06, WHITE, 0, 0, 0.045, QUARTER); p.live('hands', { z: 0.085 }); } },
    picture: { name: 'Picture', group: 'Walls', tint: 'wood', sizes: true, arts: true, wall: [1.0, 0.75, 1.85], draw(p, C, o) { frame(p, C.tint, 0.9, 0.65); p.live('panel', { art: o.art || 'heron', w: 0.9, h: 0.65, x: 0, y: 0, z: 0.056 }); } },
    wallshelf: { name: 'Wall shelf', group: 'Walls', tint: 'wood', wall: [1.1, 0.5, 1.7], draw(p, C) { p.box(1.05, 0.045, 0.24, C.tint, 0, -0.18, 0.13, 0.012); for (const [x, h, c] of [[-0.42, 0.26, 'lagoon'], [-0.34, 0.3, 'cream'], [-0.26, 0.24, 'rose']]) p.box(0.07, h, 0.16, C.paint(c), x, -0.155 + h / 2, 0.13, 0.01); p.cyl(0.07, 0.055, 0.11, C.accent, 0.3, -0.1, 0.13); for (let i = 0; i < 6; i++) p.egg(0.06, C.leaf[i % 3], 0.3 + cos(i * 2.4) * 0.05, 0.0 + i * 0.018, 0.13 + sin(i * 2.4) * 0.05, sin(i) * 0.7, 0, cos(i) * 0.7, 0.45, 1.2, 0.45); } },
    bunting: { name: 'Bunting', group: 'Walls', tint: 'rose', wall: [2.0, 0.45, 2.45], draw(p, C) { for (let i = 0; i < 9; i++) { const u = i / 8 * 2 - 1, y = 0.15 - (1 - u * u) * 0.2; p.ball(0.012, C.metal, u * 0.95, y, 0.03).flag(0.17, 0.2, i % 3 === 0 ? C.tint : C.paint(['lemon', 'sky'][i % 3 - 1]), u * 0.95, y, 0.03); if (i) { const v = (i - 1) / 8 * 2 - 1, w = 0.15 - (1 - v * v) * 0.2, dx = (u - v) * 0.95, dy = y - w; p.cyl(0.006, 0.006, hypot(dx, dy), C.metal, (u + v) * 0.475, (y + w) / 2, 0.03, 0, 0, Math.atan2(-dx, dy), 6); } } } },
    lights: { name: 'String lights', group: 'Walls', tint: 'lemon', wall: [2.4, 0.5, 2.4], draw(p, C) { for (let i = 0; i < 13; i++) { const u = i / 12 * 2 - 1, x = u * 1.15, y = 0.15 - (1 - (abs(u) * 2 % 1 * 2 - 1) ** 2) * 0.16; if (i) { const a = (i - 1) / 12 * 2 - 1, b = 0.15 - (1 - (abs(a) * 2 % 1 * 2 - 1) ** 2) * 0.16, dx = (u - a) * 1.15, dy = y - b; p.cyl(0.006, 0.006, hypot(dx, dy), C.metal, (u + a) * 0.575, (y + b) / 2, 0.04, 0, 0, Math.atan2(-dx, dy), 6); } p.cyl(0.016, 0.016, 0.04, C.metal, x, y - 0.03, 0.04, 0, 0, 0, 8); p.live('bulb', { x, y: y - 0.075, z: 0.04, r: 0.034, color: C.tint }); } } },
    neon: { name: 'Glowing heart', group: 'Walls', tint: 'rose', wall: [0.8, 0.75, 1.9], draw(p, C) { p.live('neon', { x: 0, y: 0, z: 0.06, w: 0.62, color: C.tint }); } },
    surfboard: { name: 'Surfboard', group: 'Walls', tint: 'sky', wall: [0.5, 1.9, 1.5], draw(p, C) { p.egg(0.9, C.tint, 0, 0, 0.06, 0, 0, 0, 0.24, 1, 0.035).box(0.03, 1.5, 0.02, WHITE, 0, 0, 0.088, 0.005).box(0.4, 0.08, 0.02, C.accent, 0, 0.2, 0.085, 0.005); } },
  };
  const SEATS = [3.12, 4.17, 2.07, 5.21, 1.03, 6.26].map(a => ({ x: sin(a) * 1.36, z: cos(a) * 1.36, yaw: a + PI, sit: true, from: [sin(a) * 1.85, cos(a) * 1.85], how: null }));
  const WAITS = [[0, 0.1], [-0.85, -0.2], [0.85, -0.2], [-0.42, -0.95], [0.42, -0.95], [0, -1.35]];

  // ---------- plans ----------
  // Where a piece stands is kept from the back wall, or (`end: 'front'`) from the line where the desks stop, so a
  // new row of desks makes the room longer and what was in front of the desks stays in front of them.
  const F = (kind, x, z, turn = 0, more = {}) => ({ kind, x, z, turn, end: 'front', ...more }), B = (kind, x, z, turn = 0, more = {}) => ({ kind, x, z, turn, ...more }), LEFT = (kind, z, y, more = {}) => ({ kind, wall: 'left', x: X0, z, y, end: 'front', ...more }), BACK = (kind, x, y, more = {}) => ({ kind, wall: 'back', x, z: Z0, y, ...more });
  const CORNERS = [B('plant', 6.45, -4.0, 0, { size: 1.25, color: 'lagoon' }), B('plant', -6.45, -4.0)], COFFEE = B('coffee', 2.05, -4.24), SHELF = F('shelf', -6.8, -0.55, 1), CLOCK = LEFT('clock', -0.55, 2.15), SOFA = F('sofa', -6.2, 1.8, 1), LOW = F('lowtable', -4.35, 1.8), RUG = F('rug', -4.35, 1.8);
  const STYLES = {
    lakeside: { name: 'Lakeside', wall: 'plain', wallColor: '#f3eee5', floor: 'planks', floorColor: 'oak', wood: '#e7cfac', cloth: '#6e9cc0', accent: 'clay', view: 'hills',
      things: [RUG, SOFA, LOW, COFFEE, F('pond', -0.6, 1.95), SHELF, CLOCK, ...CORNERS, F('plant', 6.4, 0.3, 0, { color: 'white' }), F('plant', -5.35, 3.2, 0, { color: 'slate' }), F('plant', 1.95, -0.15, 0, { size: 0.8 })] },
    cabin: { name: 'Cabin', wall: 'logs', wallColor: '#c99b6d', floor: 'planks', floorColor: '#a9764f', wood: '#b98458', cloth: 'forest', accent: 'brick', view: 'forest',
      things: [F('rug', -3.9, 1.8, 0, { color: 'brick' }), F('fireplace', -6.7, 1.7, 1), F('armchair', -4.6, 0.65, 0), F('armchair', -4.6, 3.05, 2), F('lowtable', -3.1, 1.9), F('bench', -1.35, 1.0), F('tree', -0.2, 3.0), COFFEE, SHELF, LEFT('picture', -0.55, 2.2, { art: 'mountain', size: 0.8 }), BACK('clock', 0.55, 2.05), ...CORNERS, F('cactus', 1.95, 0.0), F('lamp', -6.5, 3.1)] },
    loft: { name: 'City loft', wall: 'brick', wallColor: '#b9705a', floor: 'stone', floorColor: '#a7a5a1', wood: 'walnut', cloth: 'charcoal', accent: 'lagoon', view: 'city',
      things: [F('carpet', -4.2, 1.8, 1, { color: 'slate' }), SOFA, LOW, F('pingpong', 0.0, 2.3), COFFEE, F('arcade', -6.55, -0.7, 1), LEFT('neon', 1.8, 1.95), BACK('clock', 0.55, 2.05), ...CORNERS, F('plant', 6.4, 0.3, 0, { color: 'charcoal' }), F('lamp', -5.35, 3.25)] },
    garden: { name: 'Garden room', wall: 'half', wallColor: 'mint', floor: 'grass', floorColor: 'reed', wood: '#e2c9a0', cloth: 'cream', accent: 'clay', view: 'hills',
      things: [F('pond', -0.6, 2.0), F('bench', -4.4, 0.75), F('bench', -4.4, 3.15, 2), F('lowtable', -4.4, 1.95), F('flowers', -6.75, 0.4, 1), F('flowers', -6.75, 1.65, 1, { color: 'white' }), F('flowers', -6.75, 2.9, 1), F('tree', -6.45, -0.85), F('tree', 6.35, 0.4), F('plant', 1.95, -0.05), COFFEE, BACK('clock', 0.55, 2.05), LEFT('bunting', 1.9, 2.4), ...CORNERS] },
    seaside: { name: 'Beach house', wall: 'slats', wallColor: '#e9f1f3', floor: 'planks', floorColor: '#e6d6bb', wood: '#efe0c4', cloth: 'sky', accent: '#e58a72', view: 'sea',
      things: [F('stripes', -4.3, 1.9, 1, { color: 'sky' }), F('beanbag', -5.4, 1.2, 1), F('beanbag', -5.4, 2.6, 1, { color: 'lagoon' }), F('lowtable', -4.0, 1.9), F('fishtank', -6.7, -0.55, 1), F('pond', -0.6, 1.95), COFFEE, LEFT('surfboard', 1.3, 1.5), LEFT('surfboard', 2.0, 1.5, { color: '#e58a72' }), BACK('clock', 0.55, 2.05), F('cactus', 1.95, -0.1), ...CORNERS, F('plant', 6.4, 0.3)] },
    space: { name: 'Space station', wall: 'slats', wallColor: '#56657d', floor: 'tiles', floorColor: '#8c98a8', wood: '#d5dce3', cloth: '#4e8fb0', accent: '#e2705c', view: 'space',
      things: [F('rug', -4.35, 1.8, 0, { color: 'night' }), SOFA, LOW, F('telescope', -1.5, 2.7, 1), F('globe', 0.2, 1.4), F('arcade', -6.55, -0.7, 1), COFFEE, LEFT('picture', 1.8, 1.95, { art: 'mountain' }), BACK('clock', 0.55, 2.05), ...CORNERS, F('lamp', 6.45, 0.35)] },
    snowday: { name: 'Snow day', wall: 'stripes', wallColor: '#dfe9ea', floor: 'planks', floorColor: '#c9ad8a', wood: '#d9b98f', cloth: 'brick', accent: 'forest', view: 'snow',
      things: [F('rug', -4.2, 1.8, 0, { color: 'cream' }), F('fireplace', -6.7, 1.8, 1), F('sofa', -4.0, 3.0, 2), F('xmas', -0.9, 2.6), F('snowman', 0.75, 1.5), F('armchair', -4.5, 0.6, 0), COFFEE, SHELF, LEFT('lights', -0.4, 2.45), BACK('clock', 0.55, 2.05), ...CORNERS, F('plant', 6.4, 0.3, 0, { color: 'white' })] },
  };
  const LOOK = ['wall', 'wallColor', 'floor', 'floorColor', 'wood', 'cloth', 'accent', 'view'], PAINTS = ['wallColor', 'floorColor', 'wood', 'cloth', 'accent'];
  const numbered = things => things.map((t, i) => ({ id: 't' + (i + 1), ...t }));
  const styled = key => { const { name, things, ...look } = STYLES[key]; return { style: key, big: false, ...look, moved: {}, things: tidy(numbered(things)) }; };
  const number = (v, a, b) => Number.isFinite(v) ? clamp(v, a, b) : null, place = t => { const x = number(t.x, X0, X1), z = number(t.z, -9, 12); return x === null || z === null ? null : { x, z, turn: ((number(round(t.turn || 0), -8, 8) % 4) + 4) % 4, ...(t.end === 'front' ? { end: 'front' } : {}) }; };

  /** Furniture with only what this version knows, each piece written the same way. */
  function tidy(things) {
    const seen = new Set(), out = []; for (const t of things) { if (out.length >= MOST) break; const K = t && Object.hasOwn(KINDS, t.kind) && KINDS[t.kind], at = K && !K.core && place(t); if (!at) continue; let id = /^t\d{1,4}$/.test(t.id) ? t.id : fresh([...seen]); if (seen.has(id)) id = fresh([...seen]); seen.add(id);
      const one = { id, kind: t.kind, ...at }; if (K.wall) { one.wall = t.wall === 'back' ? 'back' : 'left'; one.y = number(t.y, 0.4, 2.7) ?? K.wall[2]; one.turn = 0; } if (color(t.color)) one.color = color(t.color); if (K.sizes && SIZES.includes(t.size)) one.size = t.size; if (K.arts && Object.hasOwn(ARTS, t.art)) one.art = t.art; out.push(one); }
    return out;
  }

  /** A saved plan, with only what this version knows. Works on anything, also on nothing. */
  function clean(raw) {
    const from = raw && typeof raw === 'object' ? raw : {}, base = styled(Object.hasOwn(STYLES, from.style || '') ? from.style : 'lakeside'), out = { ...base, big: from.big === true };
    for (const [k, list] of [['wall', WALLS], ['floor', FLOORS], ['view', VIEWS]]) if (Object.hasOwn(list, from[k])) out[k] = from[k]; for (const k of PAINTS) out[k] = color(from[k]) || base[k];
    if (from.moved && typeof from.moved === 'object') for (const [id, t] of Object.entries(from.moved)) if (/^(desk([0-9]|1[01])|table|mat)$/.test(id) && t && place(t)) out.moved[id] = place(t);
    if (Array.isArray(from.things)) out.things = tidy(from.things);
    return out;
  }
  /** A plan without what its style would give it anyway. This is what is saved: a later change of style then brings its own furniture. */
  function brief(plan) {
    const from = styled(plan.style), out = { style: plan.style }; if (plan.big) out.big = true; for (const k of LOOK) if (plan[k] !== from[k]) out[k] = plan[k];
    if (Object.keys(plan.moved).length) out.moved = plan.moved; if (arranged({ ...plan, moved: {} })) out.things = plan.things; return out;
  }
  const fresh = ids => 't' + (ids.reduce((m, id) => max(m, +id.slice(1) || 0), 0) + 1);

  // ---------- where things stand ----------
  const spun = (x, z, turn) => { const s = [0, 1, 0, -1][turn & 3], c = [1, 0, -1, 0][turn & 3]; return [x * c + z * s, z * c - x * s]; };
  const rect = (o, [x, z, w, d], k = 1) => { const [a, b] = spun(x * k, z * k, o.turn), odd = o.turn & 1, u = (odd ? d : w) * k / 2, v = (odd ? w : d) * k / 2; return [o.x + a - u, o.x + a + u, o.z + b - v, o.z + b + v]; };
  const hits = (a, b, gap = 0.015) => a[0] < b[1] - gap && a[1] > b[0] + gap && a[2] < b[3] - gap && a[3] > b[2] + gap;
  const kindOf = o => KINDS[o.kind], solids = o => (kindOf(o).solid || []).map(s => rect(o, s, o.size || 1)), extent = o => { const K = kindOf(o); return rect(o, [0, K.mid || 0, ...K.size], o.size || 1); };
  const patch = o => { const [w, h] = kindOf(o).wall, k = o.size || 1, at = o.wall === 'back' ? o.x : o.z; return [at - w * k / 2, at + w * k / 2, o.y - h * k / 2, o.y + h * k / 2]; };

  /** Why a piece can't stand where it is, or null: 'edge' (outside the room) or 'busy' (something is there). */
  function clash(L, o) {
    const { x0, x1, z0, z1 } = L.bounds, K = kindOf(o), others = L.pieces.filter(p => p.id !== o.id);
    if (K.wall) { const r = patch(o), [a, b] = o.wall === 'back' ? [x0, x1] : [z0, z1]; if (r[0] < a + 0.05 || r[1] > b - 0.05 || r[2] < 0.35 || r[3] > H - 0.03) return 'edge'; if (o.wall === 'back' && RESERVED.some(q => hits(r, q))) return 'busy'; return others.some(p => p.wall === o.wall && kindOf(p).wall && hits(r, patch(p))) ? 'busy' : null; }
    const e = extent(o); if (e[0] < x0 - 0.03 || e[1] > x1 + 0.03 || e[2] < z0 - 0.03 || e[3] > z1 + 0.03) return 'edge'; if (K.flat) return null;
    const mine = solids(o), keep = K.keep && rect(o, K.keep);
    for (const p of others) { const P = kindOf(p); if (P.wall || P.flat) continue; const theirs = solids(p), k2 = P.keep && rect(p, P.keep); if (mine.some(a => theirs.some(b => hits(a, b)) || (k2 && hits(a, k2))) || (keep && theirs.some(b => hits(keep, b)))) return 'busy'; }
    return null;
  }

  const S = 0.25;
  /** The floor as a grid of 25 cm squares: 1 where nobody can walk. */
  function grid(L) {
    const { x0, x1, z0, z1 } = L.bounds, w = ceil((x1 - x0) / S), h = ceil((z1 - z0) / S), shut = new Uint8Array(w * h), M = 0.17;
    for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) { const x = x0 + (i + 0.5) * S, z = z0 + (j + 0.5) * S; if (x < x0 + 0.25 || x > x1 - 0.25 || z < z0 + 0.25 || z > z1 - 0.25) shut[j * w + i] = 1; }
    for (const b of L.pieces.flatMap(o => kindOf(o).wall ? [] : solids(o))) for (let j = max(0, floor((b[2] - M - z0) / S)); j < h; j++) { const z = z0 + (j + 0.5) * S; if (z >= b[3] + M) break; if (z <= b[2] - M) continue; for (let i = max(0, floor((b[0] - M - x0) / S)); i < w; i++) { const x = x0 + (i + 0.5) * S; if (x >= b[1] + M) break; if (x > b[0] - M) shut[j * w + i] = 1; } }
    const cell = (x, z) => { const i = clamp(floor((x - x0) / S), 0, w - 1), j = clamp(floor((z - z0) / S), 0, h - 1); if (!shut[j * w + i]) return j * w + i; let best = -1, far = 1e9; for (let k = 0; k < shut.length; k++) if (!shut[k]) { const d = (k % w - i) ** 2 + (floor(k / w) - j) ** 2; if (d < far) { far = d; best = k; } } return best; };
    return { w, h, x0, z0, shut, cell, mid: k => [x0 + (k % w + 0.5) * S, z0 + (floor(k / w) + 0.5) * S] };
  }
  /** Everywhere an agent can walk to from the waiting spot. */
  function flood(G, from) {
    const seen = new Uint8Array(G.w * G.h), open = [G.cell(...from)]; if (open[0] < 0) return seen; seen[open[0]] = 1;
    while (open.length) { const k = open.pop(), i = k % G.w, j = floor(k / G.w); for (const [a, b] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) { const x = i + a, z = j + b, n = z * G.w + x; if (x >= 0 && z >= 0 && x < G.w && z < G.h && !G.shut[n] && !seen[n]) { seen[n] = 1; open.push(n); } } } return seen;
  }
  const spot = (o, s, key) => { const k = o.size || 1, [x, z] = spun(s.x * k, s.z * k, o.turn), [a, b] = spun(s.from[0] * k, s.from[1] * k, o.turn); return { ...s, x: o.x + x, z: o.z + z, yaw: s.yaw + o.turn * QUARTER, from: [o.x + a, o.z + b], piece: o.id, key }; };
  function spots(L) {
    const G = grid(L), of = id => L.pieces.find(p => p.id === id), mat = of('mat'), table = of('table'), sea = flood(G, [mat.x, mat.z]), open = ([x, z], reach) => { const k = G.cell(x, z); if (k < 0 || !sea[k]) return false; const [a, b] = G.mid(k); return hypot(a - x, b - z) <= reach; };
    const desks = L.pieces.filter(p => p.kind === 'desk').map(o => ({ ...spot(o, { x: 0, z: -0.8, yaw: 0, sit: true, from: [0.62, -0.9], how: null }, o.id), desk: o })), seats = SEATS.map((s, i) => spot(table, s, 'seat' + i)), waits = WAITS.map(([x, z], i) => spot(mat, stand(x, z, 0.42), 'wait' + i));
    const idle = [], chats = {}, window = { ...stand(-3.0, Z0 + 0.55, 2.7), piece: 'window', key: 'window' };
    for (const o of L.pieces) { const K = kindOf(o); if (K.wall) continue; (K.spots || []).forEach((s, i) => { const at = spot(o, s, `${o.id}.${i}`); if (open(at.from, 0.35)) idle.push(at); });
      if (K.chat && !chats[K.chat[0]]) { const two = K.chat[1].map((s, i) => spot(o, s, `${o.id}.chat${i}`)); if (two.every(s => open(s.from, 0.3))) chats[K.chat[0]] = two; } }
    if (open(window.from, 0.3)) idle.push(window);
    const way = desks.every(d => open(d.from, 0.62)) && seats.filter(s => open(s.from, 0.62)).length >= 5 && waits.every(s => open(s.from, 0.3));
    return { G, desks, seats, waits, idle, chats, way };
  }

  /** Where everything stands, in room coordinates. What no longer fits moves to the nearest free place; `lost` lists what found none. */
  function layout(plan, rows) {
    rows = clamp(round(rows) || 2, 2, 3); const front = DESK_Z + rows * ROW - 0.35, L = { plan, rows, front, bounds: { x0: X0, x1: X1, z0: Z0, z1: front + 3.55 + (plan.big ? 2 : 0), h: H }, pieces: [], lost: [] }, world = t => ({ ...t, z: t.end === 'front' ? t.z + front : t.z, turn: t.turn || 0 });
    const put = (o, may) => { let at = clash(L, o) ? settle(L, o) : o; if (!at && !may) at = o; if (at) L.pieces.push(at); else L.lost.push(o.id); };
    const core = (id, kind, home) => ({ ...world(plan.moved[id] || home), id, kind });
    for (let i = 0; i < rows * COLS.length; i++) put(core('desk' + i, 'desk', { x: COLS[i % COLS.length], z: DESK_Z + floor(i / COLS.length) * ROW }), false);
    put(core('table', 'table', { x: BOARD, z: -1.55 }), false); put(core('mat', 'mat', { x: 4.55, z: 1.85, end: 'front' }), false);
    for (const t of plan.things) put(world(t), true);
    while (!spots(L).way) { const i = L.pieces.findLastIndex(o => !kindOf(o).core && kindOf(o).solid?.length); if (i < 0) break; L.lost.push(L.pieces.splice(i, 1)[0].id); }
    return L;
  }
  /** The nearest free place to where `o` is, or null. */
  function settle(L, o, reach = 4) {
    const K = kindOf(o); for (let r = 0.25; r <= reach; r += 0.25) { const n = K.wall ? 2 : max(8, round(r * 10)); for (let i = 0; i < n; i++) { const a = i / n * TAU, at = K.wall ? { ...o, [o.wall === 'back' ? 'x' : 'z']: (o.wall === 'back' ? o.x : o.z) + (i ? r : -r) } : { ...o, x: o.x + sin(a) * r, z: o.z + cos(a) * r }; if (!clash(L, at)) return at; } } return null;
  }

  // ---------- changing a plan ----------
  const WHY = { edge: 'That is outside the room.', busy: 'Something is already there.', way: 'That would block the way to a desk, the team table or the spot where agents wait for you.', full: `The office is full: it can hold ${MOST} things.`, room: 'There is no free place for it. Take something out, or make the room bigger.', core: 'Agents need that one, so it can move but not leave.' };
  /** Back from room coordinates to what a plan keeps. */
  const stored = (L, o) => { const last = max(...L.pieces.filter(p => p.kind === 'desk').map((p, i) => DESK_Z + floor(i / 4) * ROW)), front = o.z > last + 0.6 && o.wall !== 'back', { id, kind, ...rest } = o, out = { id, kind, ...rest, x: near(o.x, 0.01), z: near(front ? o.z - L.front : o.z, 0.01) }; delete out.end; if (front) out.end = 'front'; return out; };
  function write(plan, L, o) { const one = stored(L, o); if (kindOf(o).core) { const { id, kind, ...at } = one; return { ...plan, moved: { ...plan.moved, [o.id]: at } }; } return { ...plan, things: plan.things.some(t => t.id === o.id) ? plan.things.map(t => t.id === o.id ? one : t) : [...plan.things, one] }; }
  /** May `o` stand there? `null`, or a key of WHY. */
  function refuse(L, o) { const why = clash(L, o); if (why || kindOf(o).wall || kindOf(o).flat) return why; const next = { ...L, pieces: [...L.pieces.filter(p => p.id !== o.id), o].sort((a, b) => order(a) - order(b)) }; return spots(next).way ? null : 'way'; }
  const order = o => o.kind === 'desk' ? +o.id.slice(4) : 99;
  /** Everything as it now stands is kept, so moving one piece never makes another jump. */
  const settled = L => L.pieces.reduce((plan, o) => { const was = kindOf(o).core ? plan.moved[o.id] : plan.things.find(t => t.id === o.id), at = was && (was.end === 'front' ? was.z + L.front : was.z); return !was || (abs(was.x - o.x) < 0.01 && abs(at - o.z) < 0.01) ? plan : write(plan, L, o); }, L.plan);
  function move(plan, rows, id, to) {
    const L = layout(plan, rows), o = L.pieces.find(p => p.id === id); if (!o) return { plan, why: 'room' }; const at = { ...o, ...to }; at.turn = ((at.turn % 4) + 4) % 4; if (at.wall === 'back') at.z = Z0; else if (at.wall === 'left') at.x = X0;
    const why = refuse(L, at); return why ? { plan, why } : { plan: write(settled(L), L, at), why: null };
  }
  /** Quarter turn in place, or as near as it fits. */
  function rotate(plan, rows, id) { const L = layout(plan, rows), o = L.pieces.find(p => p.id === id); if (!o || o.wall) return { plan, why: null }; let at = { ...o, turn: (o.turn + 1) % 4 }, why = refuse(L, at); if (why) { const near = settle(L, at, 1); if (near && !refuse(L, near)) { at = near; why = null; } } return why ? { plan, why } : { plan: write(settled(L), L, at), why: null }; }
  /** Change what a thing looks like: its `color`, `size` or `art`. */
  function restyle(plan, rows, id, look) { const t = plan.things.find(o => o.id === id); if (!t) return { plan, why: null }; const one = { ...t, ...look }, next = clean({ ...plan, things: plan.things.map(o => o.id === id ? one : o) }); if (look.size) { const L = layout(plan, rows), o = L.pieces.find(p => p.id === id), why = o && refuse(L, { ...o, size: look.size }); if (why) return { plan, why }; } return { plan: next, why: null }; }
  const remove = (plan, id) => KINDS[plan.things.find(t => t.id === id)?.kind] ? { plan: { ...plan, things: plan.things.filter(t => t.id !== id) }, why: null } : { plan, why: 'core' };
  /** A new piece, in the best free place: beside a wall if it belongs there, otherwise in the open part of the room. */
  function add(plan, rows, kind, look = {}) {
    const K = KINDS[kind]; if (!K || K.core) return { plan, why: 'room' }; if (plan.things.length >= MOST) return { plan, why: 'full' };
    const L = layout(plan, rows), { x0, x1, z0, z1 } = L.bounds, id = fresh(plan.things.map(t => t.id)), base = { id, kind, turn: 0, ...look }, tries = [], had = spots(L).idle.length, open = L.front + 1.7;
    if (K.wall) { const y = K.wall[2]; for (let z = z1 - 0.6; z > z0; z -= 0.2) for (const dy of [0, 0.25, -0.35]) tries.push([abs(z - open) + abs(dy), { ...base, wall: 'left', x: X0, z, y: y + dy }]); for (let x = x0 + 0.5; x < x1; x += 0.2) for (const dy of [0, 0.25, -0.35]) tries.push([3 + abs(x) * 0.2 + abs(dy), { ...base, wall: 'back', x, z: Z0, y: y + dy }]); }
    else { const deep = K.size[1] / 2 - (K.mid || 0) + 0.02; if (K.back) { for (let z = z0 + 0.4; z < z1; z += 0.2) tries.push([abs(z - open) * 0.6, { ...base, x: x0 + deep, z, turn: 1 }]); for (let x = x0 + 0.4; x < x1; x += 0.2) tries.push([2 + abs(x) * 0.1, { ...base, x, z: z0 + deep, turn: 0 }]); }
      for (let z = z0 + 0.4; z < z1; z += 0.25) for (let x = x0 + 0.4; x < x1; x += 0.25) { const wall = min(x - x0, x1 - x, z - z0); tries.push([(K.back ? 6 : 0) + abs(z - open) * 0.7 + abs(x + 1.5) * 0.35 + (K.size[0] < 1 && !K.spots ? wall * 0.5 : 0), { ...base, x, z }]); } }
    tries.sort((a, b) => a[0] - b[0]); let checked = 0, spare = null;
    for (const [, o] of tries) { if (clash(L, o)) continue; if (K.wall || K.flat) { spare = o; break; } if (++checked > 90) break; const S2 = spots({ ...L, pieces: [...L.pieces, o] }); if (!S2.way) continue; if (S2.idle.length >= had + (K.spots?.length ? 1 : 0)) { spare = o; break; } spare ||= o; }
    return spare ? { plan: write(settled(L), L, spare), id, why: null } : { plan, why: 'room' };
  }
  /** A whole style. The owner's own furniture stays, unless `furniture` is true. */
  const restyled = (plan, key, furniture) => furniture ? { ...styled(key), big: plan.big } : { ...plan, style: key, ...Object.fromEntries(LOOK.map(k => [k, STYLES[key][k]])) };
  /** Has the owner changed the furniture that came with the style? */
  const arranged = plan => Object.keys(plan.moved).length > 0 || JSON.stringify(tidy(plan.things)) !== JSON.stringify(styled(plan.style).things);
  /**
   * Changes asked for in words, from these lists only: `{ style, furniture, big, wall, wallColor, …, add: [{ kind, color, art, count }],
   * remove: [kind], paint: [{ kind, color }], empty: true }`. Returns the new plan, and in `missing` what found no place.
   */
  function apply(plan, rows, ask) {
    let next = clean(plan); const missing = []; if (Object.hasOwn(STYLES, ask.style || '')) next = restyled(next, ask.style, ask.furniture ?? !arranged(next)); if (typeof ask.big === 'boolean') next = { ...next, big: ask.big }; if (ask.empty) next = { ...next, things: [] };
    for (const [k, list] of [['wall', WALLS], ['floor', FLOORS], ['view', VIEWS]]) if (Object.hasOwn(list, ask[k] || '')) next = { ...next, [k]: ask[k] }; for (const k of PAINTS) if (color(ask[k])) next = { ...next, [k]: color(ask[k]) };
    for (const kind of ask.remove || []) next = { ...next, things: next.things.filter(t => t.kind !== kind) }; for (const { kind, color: c } of ask.paint || []) if (color(c)) next = { ...next, things: next.things.map(t => t.kind === kind ? { ...t, color: color(c) } : t) };
    for (const { kind, count = 1, ...look } of ask.add || []) for (let i = 0; i < clamp(count, 1, 6); i++) { const got = add(next, rows, kind, { ...(color(look.color) ? { color: color(look.color) } : {}), ...(ARTS[look.art] ? { art: look.art } : {}) }); if (got.why) { missing.push(kind); break; } next = got.plan; }
    return { plan: next, missing };
  }

  // ---------- shapes ----------
  /** Collects shapes as `[kind, …numbers]`, in the order each app's own builder takes them, and what moves or glows as `live`. */
  class Parts {
    constructor() { this.list = []; this.moving = []; }
    box(w, h, d, c, x, y, z, r = 0.04, rx = 0, ry = 0, rz = 0) { this.list.push(['box', w, h, d, c, x, y, z, r, rx, ry, rz]); return this; }
    cyl(a, b, h, c, x, y, z, rx = 0, ry = 0, rz = 0, n = 24) { this.list.push(['cyl', a, b, h, c, x, y, z, rx, ry, rz, n]); return this; }
    ball(r, c, x, y, z, sx = 1, sy = sx, sz = sx) { this.list.push(['ball', r, c, x, y, z, sx, sy, sz]); return this; }
    egg(r, c, x, y, z, rx, ry, rz, sx, sy, sz) { this.list.push(['egg', r, c, x, y, z, rx, ry, rz, sx, sy, sz]); return this; }
    pill(r, h, c, x, y, z, rx = 0, ry = 0, rz = 0) { this.list.push(['pill', r, h, c, x, y, z, rx, ry, rz]); return this; }
    cone(r, h, c, x, y, z, rx = 0, ry = 0, rz = 0) { this.list.push(['cone', r, h, c, x, y, z, rx, ry, rz]); return this; }
    ring(r, t, c, x, y, z, rx = 0, ry = 0, rz = 0) { this.list.push(['ring', r, t, c, x, y, z, rx, ry, rz]); return this; }
    dome(r, c, x, y, z, sy = 0.75) { this.list.push(['dome', r, c, x, y, z, sy]); return this; }
    /** A three-cornered flag that hangs from (x, y). */
    flag(w, h, c, x, y, z) { this.list.push(['flag', w, h, c, x, y, z]); return this; }
    live(kind, o) { this.moving.push({ kind, ...o }); return this; }
  }
  function colours(plan, night) {
    const at = (c, kind) => { const v = paint(c); return night ? dusk(v, kind) : v; }, wood = at(plan.wood, 'wood'), cloth = at(plan.cloth, 'cloth'), wall = at(plan.wallColor, 'wall'), floorC = at(plan.floorColor, 'floor');
    return { night, wood, woodD: darker(wood, 0.84), cloth, metal: night ? '#2B333D' : '#4A5563', trim: night ? '#64717F' : '#FFFFFF', wall, wallD: darker(wall, night ? 0.88 : 0.955), floor: floorC, floorD: darker(floorC, 0.94), edge: darker(floorC, 0.82), accent: at(plan.accent, 'thing'), rug: night ? '#485E74' : '#D8E7F0', rugD: night ? '#3F5266' : '#C9DCE8', leaf: ['#5E9A56', '#79B268', '#4C8450'], paint: c => at(c, 'thing') };
  }
  const tintOf = (plan, C, o) => { const K = kindOf(o); return o.color ? C.paint(o.color) : ['cloth', 'wood', 'woodD', 'accent'].includes(K.tint) ? C[K.tint] : C.paint(K.tint || 'white'); };

  /** One stretch of wall, `w` wide and `h` high from its middle, seen from its +z side. `y` and `x` keep patterns in line across stretches. */
  function wallpaper(p, C, pattern, base, x, y, w, h, put) {
    const box = (bw, bh, bd, c, bx, by, bz, r = 0.01) => put(bw, bh, bd, c, bx, by, bz, r); box(w, h, 0.2, pattern === 'brick' ? mixed(base, C.night ? '#30343B' : '#E9DFD2', 0.55) : pattern === 'logs' ? darker(base, 0.7) : base, x, y, -0.1, 0.03); const l = x - w / 2, r = x + w / 2, b = y - h / 2, t = y + h / 2;
    if (pattern === 'half' && b < 1) { const top = min(t, 1.0); box(w, top - b, 0.03, mixed(base, C.floor, 0.42), x, (top + b) / 2, 0.005); if (t >= 1.0) box(w, 0.05, 0.05, C.trim, x, 1.0, 0.012); }
    if (pattern === 'slats') for (let a = ceil((l - 0.02) / 0.42) * 0.42; a < r - 0.02; a += 0.42) box(0.035, h, 0.03, darker(base, C.night ? 1.22 : 0.92), a, y, 0.006, 0.008);
    if (pattern === 'stripes') for (let a = floor(l / 0.5) * 0.5; a < r; a += 0.5) { const u = max(l, a), v = min(r, a + 0.25); if (v - u > 0.01) box(v - u, h, 0.012, C.night ? lighter(base, 0.07) : darker(base, 0.93), (u + v) / 2, y, 0.001, 0.002); }
    if (pattern === 'logs') for (let a = floor(b / 0.29) * 0.29; a < t - 0.01; a += 0.29) { const u = max(b, a), v = min(t, a + 0.29); if (v - u > 0.05) box(w, v - u - 0.008, 0.15, round(a / 0.29) % 2 ? base : darker(base, 0.94), x, (u + v) / 2, -0.055, 0.07); }
    if (pattern === 'brick') for (let row = floor(b / 0.17); row * 0.17 < t - 0.02; row++) { const u = max(b, row * 0.17 + 0.01), v = min(t, row * 0.17 + 0.16); if (v - u < 0.03) continue; for (let a = floor(l / 0.42) * 0.42 - (row & 1 ? 0.21 : 0); a < r; a += 0.42) { const c = max(l, a + 0.01), d = min(r, a + 0.41); if (d - c > 0.03) box(d - c, v - u, 0.03, darker(base, 0.9 + ((row * 7 + round(a * 10) * 3) % 5 + 5) % 5 * 0.035), (c + d) / 2, (u + v) / 2, 0.002, 0.008); } }
  }
  function shell(L, C) {
    const p = new Parts(), { plan, front } = L, { x0, x1, z0, z1 } = L.bounds, W = x1 - x0, D = z1 - z0, cz = (z0 + z1) / 2;
    p.box(W + 0.5, 0.34, D + 0.5, C.edge, 0, -0.19, cz, 0.12);
    if (plan.floor === 'planks') for (let i = 0, n = round(D * 1.95), w = D / n; i < n; i++) p.box(W, 0.04, w - 0.018, i % 2 ? C.floor : C.floorD, 0, 0, z0 + w * (i + 0.5), 0.005);
    else if (plan.floor === 'tiles') { const n = round(W), m = round(D), a = W / n, b = D / m; for (let i = 0; i < n; i++) for (let j = 0; j < m; j++) p.box(a - 0.02, 0.04, b - 0.02, (i + j) % 2 ? C.floor : mixed(C.floor, C.night ? '#8E98A6' : '#ffffff', C.night ? 0.16 : 0.42), x0 + a * (i + 0.5), 0, z0 + b * (j + 0.5), 0.005); }
    else if (plan.floor === 'stone') { for (let j = 0, z = z0; z < z1 - 0.01; j++) { const d = min(z1 - z, 0.95); for (let i = 0, x = x0 - (j % 2) * 0.55; x < x1 - 0.01; i++) { const w = [1.25, 0.95, 1.5][(i + j * 2) % 3], l = max(x0, x), r = min(x1, x + w); if (r - l > 0.05) p.box(r - l - 0.025, 0.04, d - 0.025, darker(C.floor, 0.93 + ((i * 5 + j * 3) % 4) * 0.03), (l + r) / 2, 0, z + d / 2, 0.012); x += w; } z += d; } }
    else { p.box(W, 0.04, D, C.floor, 0, 0, cz, 0.005); if (plan.floor === 'carpet') p.box(W - 0.5, 0.044, D - 0.5, lighter(C.floor, 0.05), 0, 0, cz, 0.005); else for (let i = 0; i < 190; i++) { const x = x0 + 0.2 + (i * 0.618034 % 1) * (W - 0.4), z = z0 + 0.2 + (i * 0.754878 % 1) * (D - 0.4); if (L.pieces.some(o => { const r = !o.wall && kindOf(o).size[0] > 0.6 && extent(o); return r && x > r[0] && x < r[1] && z > r[2] && z < r[3]; })) continue; for (const a of [-0.35, 0, 0.35]) p.cone(0.014, 0.1 + (i % 4) * 0.015, i % 2 ? darker(C.floor, 0.86) : lighter(C.floor, 0.14), x + a * 0.06, 0.06, z, 0, 0, -a); if (i % 12 === 0) p.ball(0.028, C.paint(['white', 'lemon', 'rose'][i / 12 % 3]), x + 0.07, 0.1, z, 1, 0.6, 1); } }
    const back = (x, y, w, h) => wallpaper(p, C, plan.wall, C.wall, x, y, w, h, (bw, bh, bd, c, bx, by, bz, r) => p.box(bw, bh, bd, c, bx, by, z0 + bz, r)); let at = x0 - 0.2;
    for (const [c, w] of WINDOWS) { back((at + c - w / 2) / 2, H / 2, c - w / 2 - at, H); at = c + w / 2; back(c, 0.5, w, 1.0); back(c, H - 0.2, w, 0.4);
      p.box(w + 0.16, 0.07, 0.34, C.trim, c, 1.02, z0 + 0.02, 0.02).box(w, 0.06, 0.1, C.trim, c, H - 0.42, z0 - 0.06, 0.02); for (let i = 0, n = round(w / 1.35); i <= n; i++) p.box(0.06, H - 1.4, 0.1, C.trim, c - w / 2 + w * i / n, (H + 0.6) / 2, z0 - 0.06, 0.02); }
    back((at + x1 + 0.2) / 2, H / 2, x1 + 0.2 - at, H); wallpaper(p, C, plan.wall, C.wallD, cz - 0.1, H / 2, D + 0.2, H, (bw, bh, bd, c, bx, by, bz, r) => p.box(bd, bh, bw, c, x0 + bz, by, bx, r));
    if (plan.wall !== 'logs') p.box(W, 0.13, 0.05, C.trim, 0, 0.08, z0 + 0.03, 0.01).box(0.05, 0.13, D, C.trim, x0 + 0.03, 0.08, cz, 0.01);
    p.box(3.0, 1.62, 0.1, C.metal, BOARD, 1.75, z0 + 0.06, 0.025);
    const table = L.pieces.find(o => o.id === 'table'); for (const [x, z] of [[-4.7, DESK_Z], [-0.8, DESK_Z], [table.x, table.z]]) { p.cyl(0.012, 0.012, 0.7, C.metal, x, 3.25, z).dome(0.34, C.accent, x, 2.72, z); p.live('lamp', { x, y: 2.7, z }); }
    return { parts: p.list, live: p.moving };
  }
  /** The shapes of one piece, standing at 0 and facing +z. */
  function piece(plan, o, night) { const C = colours(plan, night), p = new Parts(); kindOf(o).draw(p, { ...C, tint: tintOf(plan, C, o) }, o); return { parts: p.list, live: p.moving }; }
  function build(L, night) {
    const C = colours(L.plan, night), s = spots(L);
    return { night, front: L.front, bounds: L.bounds, board: { x: BOARD, y: 1.75, z: Z0 + 0.12, w: 2.88, h: 1.5 }, sky: { x: -0.9, y: 1.75, z: Z0 - 0.19, w: 9.4, h: 1.9 }, view: scene(L.plan.view, night), shell: shell(L, C),
      pieces: L.pieces.map(o => ({ id: o.id, kind: o.kind, x: o.x, y: o.wall ? o.y : 0, z: o.wall === 'back' ? Z0 : o.z, yaw: o.wall === 'left' ? QUARTER : (o.turn || 0) * QUARTER, scale: o.size || 1, wall: o.wall || null, ...piece(L.plan, o, night) })),
      desks: s.desks.map(d => { const o = d.desk, [a, b] = spun(0.47, 0.08, o.turn), [e, f] = spun(0, 0.132, o.turn); return { ...d, desk: undefined, item: [o.x + a, 0.71, o.z + b], lid: [o.x + e, 0.87, o.z + f], turn: o.turn * QUARTER }; }), seats: s.seats, waits: s.waits, idle: s.idle, chats: s.chats, mat: L.pieces.find(o => o.id === 'mat'), grid: s.G };
  }

  // ---------- walking ----------
  /** The way across a built room, from [x, z] to [x, z], around the furniture: A* over the grid, then the corners cut. */
  function paths(R) {
    const { w, h, x0, z0, shut, cell, mid } = R.grid, clear = (a, b) => { const n = ceil(hypot(b[0] - a[0], b[1] - a[1]) / 0.1); for (let k = 0; k <= n; k++) { const i = floor((a[0] + (b[0] - a[0]) * k / n - x0) / S), j = floor((a[1] + (b[1] - a[1]) * k / n - z0) / S); if (shut[j * w + i]) return false; } return true; };
    return (from, to) => {
      const a = cell(...from), b = cell(...to), cost = new Float32Array(w * h).fill(1e9), prev = new Int32Array(w * h).fill(-1), open = [a], bx = b % w, bz = floor(b / w), guess = k => hypot(k % w - bx, floor(k / w) - bz); if (a < 0 || b < 0) return []; cost[a] = 0;
      while (open.length) {
        let m = 0; for (let k = 1; k < open.length; k++) if (cost[open[k]] + guess(open[k]) < cost[open[m]] + guess(open[m])) m = k;
        const k = open.splice(m, 1)[0]; if (k === b) break; const i = k % w, j = floor(k / w);
        for (const [di, dj] of [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [1, -1], [-1, 1], [-1, -1]]) { const x = i + di, z = j + dj; if (x < 0 || z < 0 || x >= w || z >= h || shut[z * w + x] || (di && dj && (shut[j * w + x] || shut[z * w + i]))) continue;
          const n = z * w + x, c = cost[k] + hypot(di, dj); if (c < cost[n] - 1e-6) { cost[n] = c; prev[n] = k; if (!open.includes(n)) open.push(n); } }
      }
      const cells = []; for (let k = b; k !== -1; k = prev[k]) cells.unshift(mid(k)); const out = []; let i = 0; while (i < cells.length - 1) { let j = cells.length - 1; while (j > i + 1 && !clear(cells[i], cells[j])) j--; out.push(cells[j]); i = j; } return out;
    };
  }

  // ---------- pictures: the view from the window, and what hangs in frames ----------
  // Flat drawings as lists: ['fade', top, bottom], ['disc', colour, alpha, x, y, r], ['poly', colour, alpha, [x, y, …]], ['line', colour, width, [x, y, …]].
  const wave = (W, y, amps, H2) => { const at = [0, H2]; for (let x = 0; x <= W; x += 8) at.push(x, y - amps.reduce((s, [len, k]) => s + sin(x / len) * k, 0)); return [...at, W, H2]; };
  /** The view, 512 by 128. */
  function scene(kind, night) {
    const out = [], stars = (n, low) => { for (let i = 0; i < n; i++) out.push(['disc', '#ffffff', 0.3 + (i * 37 % 60) / 100, i * 149 % 512, i * 61 % low, 0.9]); }, clouds = () => { for (const [x, y, r] of [[80, 46, 1], [250, 32, 0.8], [410, 52, 1.1]]) for (const [a, b, q] of [[-20, 4, 11], [0, 0, 16], [20, 4, 12]]) out.push(['disc', '#ffffff', 0.85, x + a * r, y + b * r, q * r]); }, moon = () => out.push(['disc', '#F4EFD8', 1, 120, 34, 12]);
    if (kind === 'space') { out.push(['fade', '#070B1C', '#1B2347']); stars(150, 128); out.push(['disc', '#5E9BC4', 1, 150, 92, 46], ['disc', '#8FC4DE', 0.5, 138, 80, 26], ['poly', '#79B268', 0.9, [120, 70, 150, 62, 162, 78, 140, 92, 122, 88]], ['disc', '#D9896A', 1, 405, 40, 17], ['line', '#EBC7B4', 3, [376, 50, 405, 44, 434, 30]], ['disc', '#C9CCD2', 1, 318, 96, 7]); return out; }
    out.push(night ? ['fade', '#0F1B34', '#3B4C78'] : kind === 'snow' ? ['fade', '#B5CFE0', '#EDF3F6'] : ['fade', '#8FC7EA', '#DDF0F7']); if (night) { stars(70, 84); moon(); } else if (kind !== 'snow') clouds();
    if (kind === 'sea') { out.push(['poly', night ? '#1E3F63' : '#4FA3C4', 1, [0, 84, 512, 84, 512, 128, 0, 128]]); for (let i = 0; i < 16; i++) out.push(['line', night ? '#4B719A' : '#A9DCEB', 1.5, [i * 83 % 500, 90 + i % 5 * 7, i * 83 % 500 + 26, 90 + i % 5 * 7]]); out.push(['poly', '#F7F5F0', 1, [330, 44, 330, 80, 304, 80]], ['poly', '#E58A72', 1, [334, 50, 334, 80, 352, 80]], ['poly', '#7A5B40', 1, [300, 83, 358, 83, 350, 92, 308, 92]], ['poly', night ? '#5B6270' : '#EBDDB8', 1, wave(512, 121, [[40, 3]], 128)]); }
    else if (kind === 'city') { for (const [row, c, base] of [[0, night ? '#26324C' : '#B4C8D6', 0], [1, night ? '#1A2438' : '#8CA5B7', 7]]) for (let i = 0; i < 15; i++) { const x = i * 36 - 8 + row * 15, h = 34 + (i * 29 + base * 11) % 46 - row * 14, w = 30; out.push(['poly', c, 1, [x, 128, x, 128 - h, x + w, 128 - h, x + w, 128]]); for (let k = 0; k < h / 9 - 1; k++) for (let m = 0; m < 3; m++) if ((i * 7 + k * 5 + m * 3 + row) % 4 < (night ? 2 : 1)) { const a = x + 5 + m * 8, b = 128 - h + 5 + k * 9; out.push(['poly', night ? '#F6E3A6' : '#E3EDF2', night ? 0.9 : 0.6, [a, b, a + 4, b, a + 4, b + 5, a, b + 5]]); } } }
    else if (kind === 'forest') { out.push(['poly', night ? '#1D2C40' : '#A9CBB4', 1, wave(512, 92, [[60, 8], [23, 4]], 128)]); for (const [row, c, y] of [[0, night ? '#1B3034' : '#6E9E7B', 112], [1, night ? '#12221F' : '#4B7D5B', 128]]) for (let i = 0; i < 18; i++) { const x = i * 31 + row * 14 - 6, h = 42 + (i * 23 + row * 9) % 24; for (const [a, b] of [[1, 0], [0.72, 0.3], [0.45, 0.58]]) out.push(['poly', c, 1, [x - 13 * a, y - h * b, x, y - h * (b + 0.45), x + 13 * a, y - h * b]]); } }
    else if (kind === 'snow') { const peak = (x, y, w, c) => { out.push(['poly', c, 1, [x - w, 128, x, y, x + w, 128]], ['poly', night ? '#AEBBD0' : '#ffffff', 1, [x - w * 0.3, y + (128 - y) * 0.3, x, y, x + w * 0.3, y + (128 - y) * 0.3, x + w * 0.12, y + (128 - y) * 0.24, x, y + (128 - y) * 0.34, x - w * 0.14, y + (128 - y) * 0.22]]); }; for (const [x, y, w] of [[70, 40, 90], [230, 28, 110], [400, 36, 105], [500, 52, 70]]) peak(x, y, w, night ? '#3C4B69' : '#9DB3C6'); out.push(['poly', night ? '#8896AF' : '#F4F8FA', 1, wave(512, 108, [[44, 5], [17, 2]], 128)]); for (let i = 0; i < 46; i++) out.push(['disc', '#ffffff', 0.9, i * 97 % 512, i * 53 % 118, 1.3 + i % 3 * 0.5]); }
    else out.push(['poly', night ? '#24344C' : '#A8CDBB', 1, wave(512, 98, [[38, 9], [17, 4]], 128)]);
    return out;
  }
  /** A picture for a frame, 180 by 130, or the arcade's screen. */
  function art(kind) {
    if (kind === 'lake') return [['fade', '#F3C9A8', '#F7E8D2'], ['disc', '#E58A72', 1, 126, 52, 15], ['poly', '#6F8FA3', 1, [0, 76, 40, 42, 78, 72, 112, 50, 180, 78, 180, 130, 0, 130]], ['poly', '#7DB6C8', 1, [0, 78, 180, 78, 180, 130, 0, 130]], ['line', '#CFE8EE', 3, [24, 94, 74, 94]], ['line', '#CFE8EE', 3, [92, 106, 160, 106]]];
    if (kind === 'mountain') return [['fade', '#27405E', '#7FA6BE'], ['disc', '#F4EFD8', 1, 140, 30, 11], ['poly', '#4B6C86', 1, [0, 130, 62, 34, 124, 130]], ['poly', '#F7F5F0', 1, [44, 62, 62, 34, 80, 62, 70, 58, 62, 68, 54, 57]], ['poly', '#35546D', 1, [66, 130, 128, 58, 180, 118, 180, 130]], ['poly', '#3F6B52', 1, [0, 130, 0, 112, 60, 104, 120, 116, 180, 106, 180, 130]]];
    if (kind === 'shapes') return [['fade', '#F1E7D8', '#F1E7D8'], ['disc', '#CC7650', 1, 58, 56, 34], ['poly', '#2F9A93', 1, [82, 108, 128, 26, 168, 108]], ['disc', '#1E2731', 1, 128, 86, 13], ['line', '#1E2731', 5, [18, 112, 74, 88]]];
    if (kind === 'rainbow') return [['fade', '#CDE7F2', '#EAF5F2'], ...['#D8604F', '#E58A4F', '#F2E27A', '#74A552', '#3F7CAC'].map((c, i) => ['disc', c, 1, 90, 122, 88 - i * 11]), ['disc', '#DCEEF2', 1, 90, 122, 33], ['poly', '#8DBE7A', 1, [0, 112, 60, 104, 120, 104, 180, 112, 180, 130, 0, 130]]];
    if (kind === 'game') return [['fade', '#0D1830', '#14284A'], ['disc', '#F4EFD8', 1, 144, 26, 8], ['poly', '#2F9A93', 1, [0, 104, 180, 104, 180, 130, 0, 130]], ['poly', '#CC7650', 1, [104, 78, 132, 78, 132, 86, 104, 86]], ['poly', '#CC7650', 1, [30, 56, 62, 56, 62, 64, 30, 64]], ['disc', '#8FC1E3', 1, 82, 92, 10], ['poly', '#E58A72', 1, [90, 88, 106, 92, 90, 96]], ['disc', '#F2E58C', 1, 118, 66, 5], ['disc', '#F2E58C', 1, 46, 44, 5]];
    return [['fade', '#DCEBEA', '#F3EDE0'], ['disc', '#F2D9B8', 1, 128, 40, 22], ['poly', '#8FBFC9', 1, [0, 100, 180, 100, 180, 130, 0, 130]], ['line', '#3A4656', 3, [82, 82, 82, 116]], ['line', '#3A4656', 3, [92, 82, 92, 116]], ['poly', '#3F7CAC', 1, [54, 88, 64, 66, 92, 58, 106, 68, 100, 84, 80, 90]], ['line', '#3F7CAC', 9, [98, 70, 92, 50, 104, 38, 100, 28]], ['disc', '#3F7CAC', 1, 103, 27, 9], ['poly', '#D9743A', 1, [110, 22, 140, 29, 110, 32]], ['line', '#74A552', 3, [22, 116, 26, 70]], ['line', '#74A552', 3, [32, 116, 30, 80]]];
  }

  /** The floor or wall a piece takes up, as [from, to, from, to], and how a point on a wall becomes a place for it. */
  const footprint = o => kindOf(o).wall ? patch(o) : extent(o);

  return { DESKS_A_ROW: COLS.length, footprint, COLORS, KINDS, STYLES, WALLS, FLOORS, VIEWS, ARTS, SIZES, MOST, WHY, X0, Z0, H, own, paint, clean, brief, layout, build, piece, paths, clash, refuse, move, rotate, restyle, remove, add, apply, restyled, arranged, art };
})();
globalThis.HeronRoom = HeronRoom;
