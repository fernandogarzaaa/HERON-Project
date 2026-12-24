// Draws the shared characters (characters.js) with three.js. `HeronFigures.make(look)` gives one to put in a scene.
globalThis.HeronFigures = (() => {
  'use strict';
  const T = HeronThree, H = HeronCharacters, REPEATS = /^(knit|weave|plates|scales)/, pictures = {}, loading = [], shapes = new Map(); let made = 0;
  function picture(name) {
    if (pictures[name]) return pictures[name]; const t = pictures[name] = new T.Texture(); t.anisotropy = 8; if (!/Normal|Alpha|weave/.test(name)) t.colorSpace = T.SRGBColorSpace; if (REPEATS.test(name)) t.wrapS = t.wrapT = T.RepeatWrapping;
    const im = new Image(); im.src = HeronPictures[name]; loading.push(im.decode().then(() => { t.image = im; t.needsUpdate = true; }, () => {})); return t;
  }
  const BEND = `uniform float uTurn, uNod, uTilt, uBreath, uLow, uHigh, uChest;
    mat3 heronTurn(float w) { float a = uTurn * w, b = uNod * w, c = uTilt * w; return mat3(cos(a), 0., -sin(a), 0., 1., 0., sin(a), 0., cos(a)) * mat3(1., 0., 0., 0., cos(b), sin(b), 0., -sin(b), cos(b)) * mat3(cos(c), sin(c), 0., -sin(c), cos(c), 0., 0., 0., 1.); }
    float heronWeight(float y) { return smoothstep(uLow, uHigh, y); }
    vec3 heronMove(vec3 p) { float w = heronWeight(p.y); p.xz *= 1. + uBreath * exp(-pow((p.y - uChest) * 4.2, 2.)); vec3 c = vec3(0., mix(uLow, uHigh, .35), 0.); return c + heronTurn(w) * (p - c) + vec3(0., uBreath * .35 * w, 0.); }
    vec4 heronAt(vec3 t) { vec4 p = vec4(t, 1.);
    #ifdef USE_INSTANCING
      p = instanceMatrix * p;
    #endif
      return p; }`;
  /** The neck bends in the graphics chip, so thousands of feathers move for free. */
  function bending(m, u) { m.onBeforeCompile = (s) => { Object.assign(s.uniforms, u);
    s.vertexShader = s.vertexShader.replace('#include <common>', '#include <common>\n' + BEND)
      .replace('#include <project_vertex>', 'vec4 heronP = vec4(heronMove(heronAt(transformed).xyz), 1.); vec4 mvPosition = modelViewMatrix * heronP; gl_Position = projectionMatrix * mvPosition;')
      .replace('#include <worldpos_vertex>', '#if defined(USE_ENVMAP) || defined(DISTANCE) || defined(USE_SHADOWMAP) || defined(USE_TRANSMISSION) || NUM_SPOT_LIGHT_COORDS > 0\n vec4 worldPosition = modelMatrix * heronP;\n#endif')
      .replace('#include <defaultnormal_vertex>', `vec3 transformedNormal = objectNormal;
      #ifdef USE_INSTANCING
        mat3 im = mat3(instanceMatrix); transformedNormal = im * (transformedNormal / vec3(dot(im[0], im[0]), dot(im[1], im[1]), dot(im[2], im[2])));
      #endif
        transformedNormal = normalMatrix * (heronTurn(heronWeight(heronAt(position).y)) * transformedNormal);`); }; m.customProgramCacheKey = () => 'heron-bend'; return m; }
  function material(name, env) {
    const d = H.MATERIALS[name]; if (d.lit === false) return new T.MeshBasicMaterial({ vertexColors: true });
    const o = { vertexColors: true, roughness: d.rough, metalness: d.metal || 0, side: d.twoSided ? T.DoubleSide : T.FrontSide }; if (d.map) o.map = picture(d.map); if (d.normal) { o.normalMap = picture(d.normal); o.normalScale = new T.Vector2(d.bump, d.bump); }
    if (d.alpha) Object.assign(o, { alphaMap: picture(d.alpha), alphaTest: .30, alphaToCoverage: true, blending: T.CustomBlending, blendSrc: T.OneFactor, blendDst: T.ZeroFactor, blendSrcAlpha: T.OneFactor, blendDstAlpha: T.OneFactor }); // Soft edges cover what is behind them, but leave the picture itself solid.
    if (d.opacity) Object.assign(o, { transparent: true, opacity: d.opacity, depthWrite: false }); if (env) o.envMap = env;
    if (!d.sheen && !d.coat) return new T.MeshStandardMaterial(o); if (d.sheen) Object.assign(o, { sheen: d.sheen, sheenRoughness: .45, sheenColor: new T.Color(name === 'coat' ? '#BFD4EA' : '#FFF6EA') }); if (d.coat) Object.assign(o, { clearcoat: d.coat, clearcoatRoughness: d.rough < .2 ? .03 : .4 }); return new T.MeshPhysicalMaterial(o);
  }
  function geometry(d) { const g = new T.BufferGeometry(); g.setAttribute('position', new T.BufferAttribute(d.positions, 3)); g.setAttribute('normal', new T.BufferAttribute(d.normals, 3)); g.setAttribute('uv', new T.BufferAttribute(d.uvs, 2)); g.setAttribute('color', new T.BufferAttribute(d.colors, 3)); g.setIndex(new T.BufferAttribute(d.indices, 1)); return g; }
  /** Shapes are kept, so a second one of the same look costs little. */
  function shape(look, light) { const key = JSON.stringify([look, light]); let m = shapes.get(key); if (!m) { m = H.build(look, { light }); m.uses = 0; m.geometry = m.meshes.map(geometry); m.leaf = Object.fromEntries(Object.entries(m.leaves).map(([k, g]) => [k, geometry(g)])); shapes.set(key, m); if (shapes.size > 24) shapes.delete(shapes.keys().next().value); } return m; }

  function make(look, { light = false, env = null, shadows = true } = {}) {
    const m = shape(look, light); m.uses++; made++; const root = new T.Group(), inner = new T.Group(), actor = H.actor(m), bones = {}, mats = {}, own = []; let gone = false; const u = { uTurn: { value: 0 }, uNod: { value: 0 }, uTilt: { value: 0 }, uBreath: { value: 0 }, uLow: { value: 0 }, uHigh: { value: 1 }, uChest: { value: 0 } }; root.add(inner); inner.scale.set(...m.stretch);
    const list = m.bones.map((b) => { const g = new T.Group(); g.position.set(...b.rest); (b.parent ? bones[b.parent] : inner).add(g); return bones[b.name] = g; });
    const mat = (name, bend) => { const k = name + bend; if (mats[k]) return mats[k]; let a = material(name, env); const d = H.MATERIALS[name], depth = new T.MeshDepthMaterial({ depthPacking: T.RGBADepthPacking, side: a.side, ...(d.alpha ? { alphaMap: picture(d.alpha), alphaTest: .42 } : {}) }); if (bend) { bending(a, u); bending(depth, u); } own.push(a, depth); return mats[k] = [a, depth]; };
    const place = (o, part) => { const [, depth] = mat(part.material, part.bone === 'body'); o.customDepthMaterial = depth; o.castShadow = shadows && !/glass|glow/.test(part.material); o.receiveShadow = shadows; o.frustumCulled = false; o.userData.kept = true; bones[part.bone].add(o); };
    m.meshes.forEach((part, i) => place(new T.Mesh(m.geometry[i], mat(part.material, part.bone === 'body')[0]), part));
    for (const part of m.tufts) { const o = new T.InstancedMesh(m.leaf[part.shape], mat(part.material, part.bone === 'body')[0], part.count), a = o.instanceMatrix.array, s = part.matrices; for (let i = 0; i < part.count; i++) { const j = i * 16, k = i * 12; for (let c = 0; c < 4; c++) { a[j + c * 4] = s[k + c * 3]; a[j + c * 4 + 1] = s[k + c * 3 + 1]; a[j + c * 4 + 2] = s[k + c * 3 + 2]; a[j + c * 4 + 3] = c === 3 ? 1 : 0; } } o.instanceColor = new T.InstancedBufferAttribute(part.colors, 3); own.push(o); place(o, part); }
    function frame(o) { const b = actor.frame(o), e = actor.bend; list.forEach((g, i) => { const k = i * 11; g.position.set(b[k], b[k + 1], b[k + 2]); g.quaternion.set(b[k + 3], b[k + 4], b[k + 5], b[k + 6]); g.scale.set(b[k + 7], b[k + 8], b[k + 9]); g.visible = b[k + 10] > .5; }); u.uTurn.value = e.turn; u.uNod.value = e.nod; u.uTilt.value = e.tilt; u.uBreath.value = e.breath; u.uLow.value = e.low; u.uHigh.value = e.high; u.uChest.value = e.chest; }
    frame({ still: true }); return { root, model: m, bones, actor, frame, react: actor.react, events: actor.events, top: m.top * m.stretch[1],
      /** The last one of a look also frees its shapes on the graphics chip, and the last one of all the pictures. */
      dispose() { for (const o of own.splice(0)) o.dispose(); if (gone) return; gone = true; if (!--m.uses) for (const g of [...m.geometry, ...Object.values(m.leaf)]) g.dispose(); if (!--made) for (const t of Object.values(pictures)) t.dispose(); } };
  }

  // ---------- the light every portrait is seen in ----------
  /** Three soft lamps in a pale room, for what shines in eyes and beaks. */
  function room(renderer) {
    const s = new T.Scene(), box = (w, h, c, k, x, y, z) => { const m = new T.Mesh(new T.PlaneGeometry(w, h), new T.MeshBasicMaterial({ color: new T.Color(c).multiplyScalar(k), side: T.DoubleSide })); m.position.set(x, y, z); m.lookAt(0, 1, 0); s.add(m); };
    const g = new T.SphereGeometry(12, 24, 16), p = g.attributes.position, c = []; for (let i = 0; i < p.count; i++) { const t = Math.min(1, Math.max(0, (p.getY(i) / 12 + .5) / 1.2)), k = t * t * (3 - 2 * t); c.push(.30 + .32 * k, .25 + .45 * k, .21 + .59 * k); } g.setAttribute('color', new T.Float32BufferAttribute(c, 3)); s.add(new T.Mesh(g, new T.MeshBasicMaterial({ vertexColors: true, side: T.BackSide })));
    box(4, 4, '#FFF1DC', 7, 4, 5, 5); box(2, 5, '#CFE2FF', 4, -6, 3, 1); box(5, 2, '#FFFFFF', 3, 0, 8, -2); const pm = new T.PMREMGenerator(renderer), e = pm.fromScene(s, .02).texture; pm.dispose(); return e;
  }
  /** A camera that fits a model: `kind` is portrait, call or full, seen `turn` to the side. */
  function aim(camera, model, kind, { scale = 1, turn = .35, near = 1 } = {}) { const f = H.framing(model, kind), far = Math.max(f.height, f.width / camera.aspect) * scale / 2 / Math.tan(camera.fov * Math.PI / 360) / near + .35 * scale, y = f.y * scale; camera.position.set(Math.sin(turn) * Math.cos(.09) * far, y + Math.sin(.09) * far, Math.cos(turn) * Math.cos(.09) * far); camera.lookAt(0, y, 0); camera.updateProjectionMatrix(); }
  /** The lamps for a portrait: a warm one in front and a cool one behind. */
  function lights(scene, env, shadow = 0) { const key = new T.DirectionalLight('#FFEBD0', 2.7), back = new T.DirectionalLight('#A9CCFF', 2.2); key.position.set(2.4, 4.2, 3.4); back.position.set(-2.6, 3, -3.4); if (shadow) { key.castShadow = true; key.shadow.mapSize.set(shadow, shadow); key.shadow.radius = 5; key.shadow.bias = -.0004; key.shadow.normalBias = .012; Object.assign(key.shadow.camera, { left: -1.5, right: 1.5, top: 2, bottom: -1.5, near: 1, far: 10 }); } scene.environment = env; scene.environmentIntensity = .62; scene.add(key, key.target, back); }
  for (const d of Object.values(H.MATERIALS)) for (const k of ['map', 'alpha', 'normal']) if (d[k]) picture(d[k]);
  return { make, room, aim, lights, ready: Promise.all(loading) };
})();
