// The panel for changing the office: styles, colours, furniture, and saying it in words.
//
// It works on a plan (room.js) and shows every change in the office straight away. The page decides what to do
// with the plan: `onChange(plan)` runs after each change, also after undo. Everything a drag does can be done
// with buttons too, so the room can be arranged from the keyboard.
(() => {
  'use strict';
  const R = globalThis.HeronRoom, NAMES = { slate: 'Blue', sky: 'Light blue', lagoon: 'Teal', reed: 'Green', rose: 'Pink', clay: 'Terracotta', cream: 'Cream', night: 'Dark blue', white: 'White', brick: 'Brick red', forest: 'Dark green', stone: 'Grey', oak: 'Oak', walnut: 'Walnut', charcoal: 'Charcoal', mint: 'Mint', blush: 'Blush', lemon: 'Pale yellow' };
  const CSS = `
.o-room,.o-room .page{display:grid;grid-template-columns:minmax(0,1fr);gap:18px;align-content:start}
.o-room .page[hidden],.o-room .chip[hidden]{display:none}
.o-room h3{margin:0 0 8px;font-size:15px;font-weight:600}
.o-room p{margin:0}
.o-room button,.o-room select,.o-room input[type=text]{font:inherit}
.o-room .chip{min-height:36px;padding:5px 12px;border:1px solid var(--line);border-radius:9px;background:var(--surface);color:var(--ink);cursor:pointer}
.o-room .chip:hover:not(:disabled){border-color:var(--slate)}
.o-room .chip:disabled{opacity:.45;cursor:default}
.o-room .chip[aria-pressed=true],.o-room [role=tab][aria-selected=true]{background:var(--slate);border-color:var(--slate);color:var(--slate-ink);font-weight:600}
.o-room :focus-visible,.o-piece :focus-visible{outline:2px solid var(--slate);outline-offset:2px}
.o-room .line{display:flex;flex-wrap:wrap;gap:6px;align-items:center}
.o-room .line+.line{margin-top:8px}
.o-room .say{display:grid;grid-template-columns:minmax(0,1fr);gap:6px}
.o-room .say label{font-weight:600}
.o-room .say .line{flex-wrap:nowrap}
.o-room .say input{flex:1;min-width:0;min-height:40px;padding:6px 12px;border:1px solid var(--line);border-radius:9px;background:var(--surface);color:var(--ink)}
.o-room .go{min-height:40px;background:var(--slate);border-color:var(--slate);color:var(--slate-ink);font-weight:600}
.o-room .told{min-height:1.45em;color:var(--muted);font-size:14px}
.o-room .tabs{display:flex;gap:6px}.o-room .tabs .chip{flex:1}
.o-room .cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(96px,1fr));gap:8px}
.o-room .card{display:grid;gap:4px;justify-items:center;padding:6px 4px 8px;border:1px solid var(--line);border-radius:12px;background:var(--surface);color:var(--ink);font-size:13.5px;line-height:1.25;cursor:pointer;text-align:center}
.o-room .card:hover{border-color:var(--slate)}
.o-room .card[aria-pressed=true]{box-shadow:0 0 0 2px var(--slate);border-color:var(--slate)}
.o-room .card img{width:100%;max-width:84px;aspect-ratio:1;object-fit:contain}
.o-room .card .mini{width:100%;height:52px;border-radius:7px;overflow:hidden;display:grid;grid-template-rows:3fr 2fr}
.o-room .mini i{display:flex;gap:5px;justify-content:center;align-items:end}.o-room .mini b{width:22px;height:13px;border-radius:4px 4px 0 0}
.o-dots{display:flex;flex-wrap:wrap;gap:7px}
.o-dot{position:relative;width:30px;height:30px;padding:0;border-radius:50%;border:1px solid rgba(128,128,128,.45);background:var(--c);cursor:pointer}
.o-dot[aria-pressed=true]{box-shadow:0 0 0 2px var(--surface),0 0 0 4px var(--slate)}
.o-dot.any{display:inline-block;background:conic-gradient(#c8473b,#f2e27a,#74a552,#2f9a93,#3f7cac,#b45ca0,#c8473b)}
.o-dot.any[data-on]{background:var(--c);box-shadow:0 0 0 2px var(--surface),0 0 0 4px var(--slate)}
.o-dot.any input{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;cursor:pointer}
.o-dot.any:focus-within{outline:2px solid var(--slate);outline-offset:4px}
.o-piece{display:grid;gap:10px;padding:12px 14px;border:1px solid var(--line);border-radius:14px;background:var(--surface);color:var(--ink);box-shadow:0 6px 24px rgba(0,0,0,.14)}
.o-piece[hidden]{display:none}
.o-piece .top{display:flex;justify-content:space-between;align-items:center;gap:10px}
.o-piece .line{display:flex;flex-wrap:wrap;gap:6px}
.o-piece .chip{font:inherit;min-height:36px;min-width:36px;padding:4px 11px;border:1px solid var(--line);border-radius:9px;background:var(--surface);color:var(--ink);cursor:pointer}
.o-piece .chip:hover{border-color:var(--slate)}
.o-piece .out{color:var(--danger)}
@media(pointer:coarse){.o-dot{width:36px;height:36px}.o-room .chip,.o-piece .chip{min-height:44px}.o-piece .chip{min-width:44px}}`;
  const el = (tag, cls = '', text = '') => { const e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; };
  const button = (cls, text, run, label) => { const b = el('button', cls, text); b.type = 'button'; if (label) b.setAttribute('aria-label', label); b.onclick = run; return b; };
  /** Round colour buttons, and one for any colour. `now()` is the colour in use. */
  function dots(list, what, now, set) {
    const box = el('div', 'o-dots'), all = list.map(c => { const b = button('o-dot', '', () => set(c), `${what}: ${NAMES[c] || c}`); b.title = NAMES[c] || c; b.style.setProperty('--c', R.paint(c)); b.dataset.c = c; box.append(b); return b; }), any = el('span', 'o-dot any'), pick = el('input'); pick.type = 'color'; pick.title = 'Any colour'; pick.setAttribute('aria-label', `${what}: any colour`); pick.onchange = () => set(pick.value); any.append(pick); box.append(any);
    return { box, sync() { const c = now() || ''; all.forEach(b => b.setAttribute('aria-pressed', b.dataset.c === c)); pick.value = R.paint(c, '#888888').toLowerCase(); any.style.setProperty('--c', R.paint(c)); any.toggleAttribute('data-on', c.startsWith('#')); } };
  }
  const SURFACES = [['wallColor', 'Walls', ['#f3eee5', 'white', 'cream', 'stone', 'sky', 'slate', 'mint', 'forest', 'blush', 'brick', 'lemon', 'night']], ['floorColor', 'Floor', ['oak', 'walnut', 'cream', 'stone', 'charcoal', 'sky', 'reed', 'brick']], ['wood', 'Wood', ['#e7cfac', 'oak', 'walnut', 'white', 'charcoal']], ['cloth', 'Fabric', ['#6e9cc0', 'slate', 'sky', 'lagoon', 'forest', 'rose', 'brick', 'cream', 'charcoal']], ['accent', 'Lamps and pots', ['clay', 'brick', 'rose', 'lagoon', 'forest', 'slate', 'white', 'night']]];
  const THINGS = ['cloth', 'slate', 'sky', 'lagoon', 'reed', 'rose', 'brick', 'clay', 'cream', 'white', 'charcoal'].slice(1);

  /**
   * Put the panel in `host` and the bar for the chosen piece in `bar`. `office` is what HeronOffice.mount returned, `rows()` its rows of desks.
   * `describe(words, plan)` returns (or promises) `{ change, note }` for HeronRoom.apply. Returns { destroy() }.
   */
  function decorator(host, bar, office, { onChange = () => {}, describe = null, tip = '', examples = '' } = {}) {
    if (!document.getElementById('o-room-css')) { const s = el('style'); s.id = 'o-room-css'; s.textContent = CSS; document.head.append(s); }
    const box = el('div', 'o-room'), syncs = [], back = [], ahead = [], told = el('p', 'told'), rows = () => office.layout.rows; told.setAttribute('role', 'status'); let picked = null, closed = false; host.append(box);
    const plan = () => office.plan, tell = text => { told.textContent = text; }, sync = () => syncs.forEach(f => f());
    /** Every change goes through here, so each one can be undone. */
    function change(next, note = '') { back.push(plan()); if (back.length > 60) back.shift(); ahead.length = 0; office.setPlan(next); onChange(plan()); tell(note); sync(); }
    const step = (from, to) => { if (!from.length) return; to.push(plan()); office.setPlan(from.pop()); onChange(plan()); tell(''); if (!office.layout.pieces.some(p => p.id === picked)) choose(null); sync(); };
    const set = more => change({ ...plan(), ...more });
    const did = got => { if (got.why) tell(R.WHY[got.why]); else change(got.plan); return !got.why; };

    const top = el('div', 'line'), undo = button('chip', 'Undo', () => step(back, ahead)), redo = button('chip', 'Redo', () => step(ahead, back)); top.append(undo, redo, button('chip', 'Start again', () => { choose(null); change(R.clean(null), 'Back to the first room. Undo brings yours back.'); })); syncs.push(() => { undo.disabled = !back.length; redo.disabled = !ahead.length; });
    if (describe) {
      const f = el('form', 'say'), l = el('label', '', 'Say what you want'), i = el('input'), line = el('div', 'line'), go = el('button', 'chip go', 'Change it'); i.type = 'text'; i.id = 'o-room-say'; i.placeholder = examples; i.maxLength = 400; i.autocomplete = 'off'; l.htmlFor = i.id; line.append(i, go); f.append(l, line, told);
      f.onsubmit = async e => {
        e.preventDefault();
        if (closed || go.disabled) return;
        const words = i.value.trim(), base = plan();
        if (!words) return i.focus();
        go.disabled = true;
        tell('Changing it…');
        try {
          const { change: ask, note = '' } = await describe(words, base);
          if (closed) return;
          if (plan() !== base) return tell('The room changed. Send your request again to use the new layout.');
          const got = ask && R.apply(base, rows(), ask), full = got?.missing.length ? ` No free place for: ${got.missing.map(k => R.KINDS[k].name.toLowerCase()).join(', ')}.` : ''; if (got && JSON.stringify(got.plan) !== JSON.stringify(plan())) { choose(null); change(got.plan, (note || 'Done.') + full); if (i.value.trim() === words) i.value = ''; } else tell((note || 'Nothing to change.') + full);
        } catch (err) {
          if (!closed && plan() === base) tell(String(err?.message || err));
        } finally {
          go.disabled = false;
        }
      };
      box.append(f);
    }
    box.append(top); if (!describe) box.append(told);

    // three pages: style, colours, furniture
    const tabs = el('div', 'tabs'), pages = {}; tabs.setAttribute('role', 'tablist'); box.append(tabs); const show = key => { for (const [k, [t, p]] of Object.entries(pages)) { t.setAttribute('aria-selected', k === key); t.tabIndex = k === key ? 0 : -1; p.hidden = k !== key; } if (key === 'things') pictures(); };
    const page = (key, name) => { const t = button('chip', name, () => show(key)), p = el('div'); t.id = 'o-room-t-' + key; p.id = 'o-room-p-' + key; t.setAttribute('role', 'tab'); t.setAttribute('aria-controls', p.id); p.setAttribute('role', 'tabpanel'); p.setAttribute('aria-labelledby', t.id); p.className = 'page'; tabs.append(t); box.append(p); pages[key] = [t, p]; return p; };
    tabs.onkeydown = e => { const d = { ArrowRight: 1, ArrowLeft: -1 }[e.key]; if (!d) return; const k = Object.keys(pages), at = k.findIndex(x => pages[x][0] === document.activeElement), next = k[(at + d + k.length) % k.length]; show(next); pages[next][0].focus(); };
    const part = (to, name, ...more) => { const s = el('section'); s.append(el('h3', '', name), ...more); to.append(s); return s; };
    const chips = (list, now, pick) => { const line = el('div', 'line'), all = Object.entries(list).map(([k, name]) => { const b = button('chip', name, () => pick(k)); line.append(b); return [k, b]; }); syncs.push(() => all.forEach(([k, b]) => b.setAttribute('aria-pressed', k === now()))); return line; };

    const style = page('style', 'Style'), cards = el('div', 'cards'), theirs = button('chip', 'Use its furniture too', () => { choose(null); change(R.restyled(plan(), plan().style, true)); });
    for (const [key, s] of Object.entries(R.STYLES)) { const b = button('card', '', () => { const mine = R.arranged(plan()); change(R.restyled(plan(), key, !mine), mine ? 'Your furniture stayed where it was.' : ''); }), m = el('span', 'mini'), wall = el('i'), floor = el('i'), seat = el('b'), pot = el('b'); wall.style.background = R.paint(s.wallColor); floor.style.background = R.paint(s.floorColor); seat.style.background = R.paint(s.cloth); pot.style.background = R.paint(s.accent); wall.append(seat, pot); m.append(wall, floor); b.append(m, el('span', '', s.name)); cards.append(b); syncs.push(() => b.setAttribute('aria-pressed', plan().style === key)); }
    part(style, 'Room style', cards); style.lastChild.append(el('div', 'line')); style.lastChild.lastChild.style.marginTop = '10px'; style.lastChild.lastChild.append(theirs); syncs.push(() => { theirs.hidden = !R.arranged(plan()); });
    part(style, 'Outside the window', chips(R.VIEWS, () => plan().view, view => set({ view }))); part(style, 'Room size', chips({ no: 'Regular', yes: 'Big' }, () => plan().big ? 'yes' : 'no', k => set({ big: k === 'yes' })));

    const paints = page('paints', 'Colours'); for (const [key, name, list] of SURFACES) { const d = dots(list, name, () => plan()[key], c => set({ [key]: c })), s = part(paints, name); if (key === 'wallColor') s.append(chips(R.WALLS, () => plan().wall, wall => set({ wall }))); if (key === 'floorColor') s.append(chips(R.FLOORS, () => plan().floor, floor => set({ floor }))); if (s.childNodes.length > 1) d.box.style.marginTop = '10px'; s.append(d.box); syncs.push(d.sync); }

    const things = page('things', 'Furniture'), found = el('select', 'chip'), shots = []; found.setAttribute('aria-label', 'Choose a piece in the office'); found.onchange = () => choose(found.value || null); part(things, 'In your office', found, el('p', 'told', tip));
    syncs.push(() => { const count = {}; found.replaceChildren(new Option('Choose a piece to change', ''), ...office.layout.pieces.map(p => { const n = count[p.kind] = (count[p.kind] || 0) + 1, many = office.layout.pieces.filter(q => q.kind === p.kind).length > 1; return new Option(R.KINDS[p.kind].name + (many ? ` ${n}` : ''), p.id); })); found.value = picked || ''; });
    for (const group of new Set(Object.values(R.KINDS).filter(k => !k.core).map(k => k.group))) { const grid = el('div', 'cards'); for (const [kind, K] of Object.entries(R.KINDS)) if (K.group === group) { const b = button('card', '', () => { const got = R.add(plan(), rows(), kind); if (did(got)) { choose(got.id); tell(`${K.name} added. Drag it where you want it.`); } }, `Add: ${K.name}`), pic = el('img'); pic.alt = ''; pic.width = pic.height = 84; b.append(pic, el('span', '', K.name)); grid.append(b); shots.push([kind, pic]); } part(things, 'Add: ' + group.toLowerCase(), grid); }
    let shot = ''; /** Pictures of the furniture in the room's own colours, a few at a time so the page stays quick. */
    function pictures() { const key = JSON.stringify([plan().wood, plan().cloth, plan().accent]); if (key === shot || things.hidden) return; shot = key; const todo = [...shots], now = plan(), more = () => { if (shot !== key || !box.isConnected) return; for (const [kind, pic] of todo.splice(0, 2)) pic.src = globalThis.HeronOffice.thing(kind, now); if (todo.length) requestAnimationFrame(more); }; more(); } syncs.push(pictures);

    // the chosen piece
    const piece = el('div', 'o-piece'); piece.hidden = true; piece.setAttribute('role', 'group'); bar.append(piece);
    function choose(id) { picked = id; office.pick(id); draw(); found.value = id || ''; }
    function nudge(dx, dz) { const o = office.layout.pieces.find(p => p.id === picked), to = !o.wall ? { x: o.x + dx, z: o.z + dz } : o.wall === 'back' ? { x: o.x + dx, y: o.y - dz } : { z: o.z - dx, y: o.y - dz }; did(R.move(plan(), rows(), picked, to)); }
    function draw() {
      const o = picked && office.layout.pieces.find(p => p.id === picked), focus = piece.contains(document.activeElement) ? document.activeElement.dataset.k : null; piece.hidden = !o; if (!o) { if (picked) office.pick(null); picked = null; piece.replaceChildren(); return; } const K = R.KINDS[o.kind], line = el('div', 'line'), topline = el('div', 'top'), t = plan().things.find(x => x.id === picked); piece.setAttribute('aria-label', K.name); topline.append(el('b', '', K.name), button('chip', 'Done', () => choose(null)));
      const act = (text, run, label, cls = '') => { const b = button('chip ' + cls, text, run, label); b.dataset.k = label || text; line.append(b); };
      if (!o.wall) act('Turn', () => did(R.rotate(plan(), rows(), picked))); if (K.sizes) act('Size', () => did(R.restyle(plan(), rows(), picked, { size: R.SIZES[(R.SIZES.indexOf(o.size || 1) + 1) % R.SIZES.length] }))); if (K.arts) act('Picture', () => { const a = Object.keys(R.ARTS); did(R.restyle(plan(), rows(), picked, { art: a[(a.indexOf(o.art || 'heron') + 1) % a.length] })); });
      act('←', () => nudge(-0.25, 0), 'Move left'); act('→', () => nudge(0.25, 0), 'Move right'); act('↑', () => nudge(0, -0.25), o.wall ? 'Move up' : 'Move back'); act('↓', () => nudge(0, 0.25), o.wall ? 'Move down' : 'Move forward');
      if (!K.core) act('Remove', () => { const id = picked; choose(null); did(R.remove(plan(), id)); tell(`${K.name} removed. Undo brings it back.`); }, '', 'out'); piece.replaceChildren(topline, line);
      if (t && K.tint) { const d = dots(THINGS, K.name, () => t.color || '', color => did(R.restyle(plan(), rows(), picked, { color }))); d.sync(); piece.append(d.box); } else if (K.core) piece.append(el('p', 'told', 'Agents need this one, so it can move but not leave.'));
      if (focus) [...piece.querySelectorAll('[data-k]')].find(b => b.dataset.k === focus)?.focus();
    }
    syncs.push(draw);
    const keys = e => { if (!picked || /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName)) return; const by = { ArrowLeft: [-0.25, 0], ArrowRight: [0.25, 0], ArrowUp: [0, -0.25], ArrowDown: [0, 0.25] }[e.key]; if (by && !e.target.closest?.('[role=tablist]')) { e.preventDefault(); nudge(...by); } else if (e.key === 'Escape') choose(null); else if (e.key === 'Delete' || e.key === 'Backspace') piece.querySelector('.out')?.click(); else if (e.key.toLowerCase() === 'r' && !e.metaKey && !e.ctrlKey) did(R.rotate(plan(), rows(), picked)); }; document.addEventListener('keydown', keys);
    let before = plan(); office.edit({ onPick: id => { picked = id; before = plan(); draw(); found.value = id || ''; tell(''); }, onChange: () => { const now = plan(); back.push(before); before = now; ahead.length = 0; onChange(now); tell(''); sync(); }, onRefuse: tell });
    show('style'); sync(); return { refresh: sync, choose, destroy() { closed = true; document.removeEventListener('keydown', keys); office.edit(null); box.remove(); piece.remove(); } };
  }
  globalThis.HeronOffice.decorator = decorator;
})();
