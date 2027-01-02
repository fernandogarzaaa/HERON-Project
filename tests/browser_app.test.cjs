// Run the browser's inline script with inert timers, a small DOM and only scripted API responses.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');

const html = readFileSync(join(__dirname, '../assets/index.html'), 'utf8');
const script = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const settle = () => new Promise(resolve => setImmediate(resolve));
const submit = { preventDefault() {} };

class Element {
  constructor(tag) {
    this.tag = tag;
    this.value = this.className = '';
    this.children = [];
    this.dataset = {};
    this.style = { setProperty() {} };
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      contains: name => names().includes(name),
      add: (...more) => { this.className = [...new Set([...names(), ...more])].join(' '); },
      remove: (...gone) => { this.className = names().filter(n => !gone.includes(n)).join(' '); },
      toggle: (name, on = !names().includes(name)) => { this.classList[on ? 'add' : 'remove'](name); return on; },
    };
  }
  setAttribute(key, value) { this[key] = value; }
  getAttribute(key) { return this[key]; }
  removeAttribute(key) { delete this[key]; }
  addEventListener(name, listener) { (this.listeners ??= {})[name] = listener; }
  dispatchEvent(event) { this['on' + event.type]?.(event); this.listeners?.[event.type]?.(event); }
  focus() { this.focused = true; }
  closest(tag) { for (let e = this; e; e = e.parent) if (e.tag === tag) return e; return null; }
  scrollIntoView() {}
  get lastChild() { return this.children.at(-1) ?? null; }
  insertBefore(node, before) {
    if (before == null) return this.append(node);
    const index = this.children.indexOf(before);
    assert.ok(index >= 0, 'Reference node must belong to this element');
    node.parent = this;
    this.children.splice(index, 0, node);
    return node;
  }
  get lastElementChild() { return this.children.at(-1); }
  prepend(child) { child.parent = this; this.children.unshift(child); }
  showModal() { this.open = true; }
  close() { this.open = false; this.onclose?.(); }
  after(node) {
    node.parent = this.parent;
    this.parent.children.splice(this.parent.children.indexOf(this) + 1, 0, node);
  }
  replaceWith(node) { this.after(node); this.remove(); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter(n => n !== this); }
  append(...nodes) {
    for (const n of nodes) {
      if (n instanceof Element) n.parent = this;
      this.children.push(n);
    }
  }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  set textContent(s) { this.replaceChildren(String(s)); }
  get textContent() { return this.children.map(n => n instanceof Element ? n.textContent : n).join(''); }
  get childElementCount() { return this.children.filter(n => n instanceof Element).length; }
  get options() { return this.querySelectorAll('option'); }
  querySelectorAll(s) {
    const all = this.children.filter(n => n instanceof Element);
    return all.filter(n => s === n.tag || (s === '[data-assistant]' && 'assistant' in n.dataset) || n.className.split(' ').some(c => '.' + c === s))
      .concat(...all.map(n => n.querySelectorAll(s)));
  }
  querySelector(s) { return s === '.surface' ? new Element('svg') : this.querySelectorAll(s)[0]; }
  button(text) {
    const button = this.querySelectorAll('button').find(n => n.textContent === text);
    assert.ok(button, 'Missing action ' + text);
    return button;
  }
}

function roomPanel() {
  class PanelElement extends Element {
    get childNodes() { return this.children; }
    toggleAttribute(name, flag) { if (flag) this.setAttribute(name, ''); else this.removeAttribute(name); }
    contains() { return false; }
  }
  const listeners = {};
  const document = {
    head: new PanelElement('head'), getElementById() { return null; },
    createElement: tag => new PanelElement(tag),
    addEventListener(name, fn) { listeners[name] = fn; },
    removeEventListener(name) { delete listeners[name]; },
  };
  const context = vm.createContext({ document, HeronOffice: {}, Option: PanelElement });
  for (const path of ['shared/HeronAvatar/Characters/room.js', 'assets/office/decorate.js']) {
    vm.runInContext(readFileSync(join(__dirname, '..', path), 'utf8'), context);
  }
  const host = new PanelElement('div'), bar = new PanelElement('div'), saves = [];
  const office = {
    plan: context.HeronRoom.clean(null), layout: { rows: 2, pieces: [] },
    setPlan(p) { this.plan = context.HeronRoom.clean(p); }, pick() {}, edit() {},
  };
  let reply;
  const editor = context.HeronOffice.decorator(host, bar, office, {
    describe: () => new Promise(resolve => { reply = resolve; }),
    onChange: p => saves.push([p.big, p.view]),
  });
  const form = host.querySelector('form'), words = form.querySelector('input');
  words.value = 'Look out to sea';
  const pending = form.onsubmit(submit);
  const finish = async () => { reply({ change: { view: 'sea' } }); await pending; };
  return { office, host, bar, editor, words, saves, finish, listeners };
}

test('an Office design reply cannot save changes after the panel closes', async () => {
  const room = roomPanel();
  room.editor.destroy();
  await room.finish();
  assert.deepEqual(room.saves, []);
});

test('a newer room edit keeps its layout and draft when a design reply arrives', async () => {
  const room = roomPanel(), initialView = room.office.plan.view;
  room.host.button('Big').onclick();
  await room.finish();
  assert.deepEqual(room.saves, [[true, initialView]]);
  assert.equal(room.words.value, 'Look out to sea');
  assert.equal(room.host.button('Change it').disabled, false);
});

test('a current design saves once and keeps text typed while waiting', async () => {
  const room = roomPanel();
  room.words.value = 'Add a lamp';
  await room.finish();
  assert.deepEqual(room.saves, [[false, 'sea']]);
  assert.equal(room.words.value, 'Add a lamp');
});

const openAdd = get => { get('a-list').querySelector('.add').onclick(); return get('sheet-in'); };
const starterTiles = sheet => sheet.querySelector('.tiles-a').querySelectorAll('button');
const who = (get, text) => get('w-who-box').querySelectorAll('button').find(b => b.textContent.startsWith(text)).onclick();

async function openApp(routes = {}, window = {}, setTimer = () => {}, Clock = Date, repeat = () => {}) {
  const controls = new Map();
  for (const [, tag, attrs, id] of html.matchAll(/<(\w+)([^>]*\bid="([^"]+)"[^>]*)>/g)) {
    controls.set(id, Object.assign(new Element(tag), { id, hidden: /\bhidden\b/.test(attrs), disabled: /\bdisabled\b/.test(attrs) }));
  }
  // The page writes each field inside its label.
  for (const n of controls.values()) if (n.tag === 'input' || n.tag === 'select') { const l = new Element('label'); l.className = 'field'; l.append(n); new Element('div').append(l); }
  const get = id => controls.get(id), views = [...controls.values()].filter(n => n.id.startsWith('v-'));
  get('u-bots').append(new Element('tbody'));
  const nav = new Element('nav'), main = new Element('main');
  const pageKeys = [];
  const document = {
    body: new Element('body'), createElement: tag => new Element(tag), createTextNode: String,
    addEventListener(name, listener) { if (name === 'keydown') pageKeys.push(listener); },
    createTreeWalker: () => ({ nextNode: () => false }),
    querySelector: s => s === 'nav' ? nav : s === 'main' ? main : s === '#c-cmd button' ? new Element('button')
      : s === '#u-bots tbody' ? get('u-bots').querySelector('tbody')
      : s === '.brand .av' ? { cloneNode: () => new Element('svg') } : get(s.slice(1)),
    querySelectorAll: s => s === '.view' ? views
      : s === '#u-bots input' ? get('u-bots').querySelectorAll('input')
      : s === '#u-prices input' ? get('u-prices').querySelectorAll('input')
      : s === '#s-mode input' ? get('s-mode').querySelectorAll('input')
      : [...controls.values()].flatMap(n => n.querySelectorAll(s)),
  };
  const calls = [], alerts = [];
  const defaults = {
    'GET /state': { name: 'Pip', mode: 'ask', onboarded: true, model_ready: true, usage: {} },
    'GET /sessions': [], 'GET /approvals': [], 'GET /suggestions': [], 'GET /copies': { copies: [] },
    'GET /settings': { mcp: [], daemon_mode: 'ask' }, 'GET /telegram': {}, 'GET /tools': [],
    'GET /agents': [{ id: 'heron', name: 'Pip' }], 'GET /accounts': { accounts: [], clis: [], presets: [] },
    'GET /teams': { teams: [] }, 'GET /opinions': { opinions: [] }, 'GET /schedules': [], 'GET /inbox': [],
  };
  const fetch = async (url, options) => {
    const key = (options.method || 'GET') + ' ' + url.slice('/api'.length);
    calls.push({ key, body: options.body && JSON.parse(options.body) });
    const route = routes[key] ?? defaults[key];
    const answer = typeof route === 'function' ? await route() : route;
    if (answer?.body?.getReader) return answer;
    const ok = answer !== undefined && !answer.error;
    return { ok, json: async () => answer ?? { error: key + ' unavailable' } };
  };
  class Observer { observe() {} }
  vm.runInNewContext(script, {
    Date: Clock, Event, FileReader: window.FileReader, HeronOffice: window.HeronOffice, HeronRoom: window.HeronRoom, structuredClone, document, fetch, URL, URLSearchParams, location: { search: '' }, window, innerHeight: 640, AbortController, TextDecoder, NodeFilter: { SHOW_TEXT: 4 },
    matchMedia: () => ({ matches: true }), Option: Element, MutationObserver: Observer, ResizeObserver: Observer,
    confirm: window.confirm ?? (() => true), alert: s => alerts.push(s), addEventListener() {}, requestAnimationFrame: window.requestAnimationFrame ?? (() => {}), setTimeout: setTimer,
    setInterval: repeat, clearTimeout() {}, clearInterval() {},
  });
  await settle();
  const show = async view => {
    nav.onclick({ target: { closest: () => ({ dataset: { view } }) } });
    await settle();
    assert.deepEqual(alerts, []);
  };
  const press = key => { const e = { key, preventDefault() { this.defaultPrevented = true; } }; pageKeys.forEach(listener => listener(e)); };
  return { get, show, press, requests: () => calls.map(c => c.key), sent: key => calls.filter(c => c.key === key).map(c => c.body) };
}

test('a new user can tour every goal and skip without saving settings, losing a draft or fetching any source', async () => {
  const { get, requests } = await openApp();
  get('input').value = 'Keep this draft';
  const before = requests();
  const dialog = get('feature-tour');
  get('intro-tour').onclick();
  assert.equal(dialog.open, true);
  assert.match(dialog.textContent, /Pip/);
  const goals = dialog.querySelectorAll('.tour-topic').map(b => b.textContent);
  assert.ok(goals.length >= 12);
  dialog.button('Start tour').onclick();
  for (const [index, title] of goals.entries()) {
    assert.equal(dialog.querySelector('h2').textContent, title);
    assert.ok(dialog.querySelector('h2').focused);
    assert.ok(dialog.textContent.includes('Step ' + (index + 1) + ' of ' + goals.length));
    assert.match(dialog.textContent, /Your choice/);
    assert.ok(dialog.querySelector('.tour-open'));
    if (index === 1) {
      dialog.button('Back').onclick();
      assert.equal(dialog.querySelector('h2').textContent, goals[0]);
      dialog.button('Next').onclick();
    }
    dialog.button(index === goals.length - 1 ? 'Done' : 'Next').onclick();
  }
  await settle();
  assert.equal(dialog.open, false);
  assert.equal(get('input').value, 'Keep this draft');
  assert.deepEqual(requests(), before);
});

test('tour links leave unread reminders alone until the reader asks to mark them', async () => {
  const { get, sent } = await openApp({
    'GET /habits': { open: [] },
    'GET /inbox': [{ title: 'Reminder', body: 'Check this first', ts: 15, read: false }],
    'POST /inbox/read': {},
  });
  get('tour-open').onclick();
  const dialog = get('feature-tour');
  dialog.button('Set a reminder').onclick();
  dialog.button('Open Reminders').onclick();
  await settle();
  assert.equal(sent('POST /inbox/read').length, 0);
  const read = get('inbox-list').button('Mark all messages as read');
  await read.onclick();
  assert.equal(sent('POST /inbox/read').length, 1);
});

test('tour links focus the available chat control during a scheduled run', async () => {
  const { get, show } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/B': { ...transcript('Scheduled'), origin: 'schedule' },
  });
  await get('sessions').button('Chat B').onclick();
  assert.equal(get('send').hidden, true);
  await show('settings');
  get('settings-tour').onclick();
  const dialog = get('feature-tour');
  dialog.button('Ask a question').onclick();
  get('ro-new').focused = false;
  dialog.button('Open Conversation').onclick();
  assert.equal(get('ro-new').focused, true);
  assert.equal(get('send').hidden, true);
});

test('the web tour can replay at a specific topic and open the real Plugins page only on request', async () => {
  const { get, sent } = await openApp({ 'GET /apps': { apps: [], vault: true }, 'GET /plugins': { installed: [], offered: [] } });
  get('tour-open').onclick();
  const dialog = get('feature-tour');
  dialog.button('Use work apps').onclick();
  dialog.button('All topics').onclick();
  dialog.button('Find a document').onclick();
  assert.match(dialog.textContent, /Your files/);
  assert.match(dialog.textContent, /passages/);
  assert.match(dialog.textContent, /Search across this Mac and connected accounts/);
  assert.match(dialog.textContent, /system profile/);
  assert.equal(sent('POST /library').length, 0);
  dialog.button('Skip tour').onclick();
  get('settings-tour').onclick();
  dialog.button('Use work apps').onclick();
  assert.equal(sent('GET /apps').length, 0);
  dialog.button('Open Plugins').onclick();
  await settle();
  assert.equal(dialog.open, false);
  assert.equal(get('v-plugins').hidden, false);
  assert.equal(sent('GET /apps').length, 1);
  assert.deepEqual(sent('POST /apps/connect'), []);
});

test('a tour explains the current mode without assuming an unavailable setting is off', async () => {
  for (const [state, expected] of [
    [{ mode: 'readonly' }, 'Read only'],
    [{ mode: 'auto', unrestricted: true }, 'Unrestricted'],
    [{}, 'Unknown'],
  ]) {
    const { get } = await openApp({ 'GET /state': { name: 'Marin', model_ready: true, onboarded: true, usage: {}, ...state } });
    get('tour-open').onclick();
    const dialog = get('feature-tour');
    assert.match(dialog.textContent, /Marin/);
    dialog.button('Decide when to ask').onclick();
    assert.equal(dialog.querySelector('.tour-current').textContent, 'Last known mode · ' + expected);
    dialog.button('Skip tour').onclick();
    assert.equal(dialog.textContent, '');
  }
});

test('tour keeps focus and reports permission changes, unreadable settings and recovery', async () => {
  const initial = { name: 'Finch', mode: 'auto', unrestricted: false, sandbox: 'seatbelt', model_ready: true, onboarded: true, usage: {} };
  const routes = { 'GET /state': initial };
  let refresh;
  const { get, requests } = await openApp(routes, {}, undefined, Date, (fn, ms) => { if (ms === 30000) refresh = fn; });
  const dialog = get('feature-tour');
  get('tour-open').onclick();
  dialog.button('Decide when to ask').onclick();
  const status = () => dialog.querySelector('.tour-current').textContent;
  const update = async state => { routes['GET /state'] = state; refresh(); await settle(); };
  const next = dialog.button('Next');
  next.focus();
  assert.match(status(), /Auto/);
  await update({ ...initial, unrestricted: true });
  assert.equal(status(), 'Last known mode · Unrestricted');
  assert.match(dialog.textContent, /without the sandbox/);
  assert.equal(dialog.button('Next'), next);
  await update({ error: 'offline' });
  assert.equal(status(), 'Last known mode · Unknown');
  next.onclick();
  dialog.button('Back').onclick();
  assert.equal(status(), 'Last known mode · Unknown');
  await update({ ...initial, os: 'windows', mode: 'ask', sandbox: 'none', name: 'Teal' });
  assert.equal(status(), 'Last known mode · Ask first');
  assert.match(dialog.textContent, /Teal/);
  assert.match(dialog.textContent, /no command sandbox/i);
  assert.doesNotMatch(dialog.textContent, /retain sandbox protections/);
  dialog.button('Back').onclick();
  dialog.button('Next').onclick();
  assert.equal(status(), 'Last known mode · Ask first');
  assert.ok(requests().every(x => x.startsWith('GET ')));
});

test('the tour points to the real memory controls and keeps unreported sandbox support unknown', async () => {
  const { get } = await openApp();
  get('tour-open').onclick();
  const dialog = get('feature-tour');
  dialog.button('Decide when to ask').onclick();
  assert.doesNotMatch(dialog.textContent, /retain sandbox protections/);
  assert.match(dialog.textContent, /check.*sandbox/i);
  dialog.button('All topics').onclick();
  dialog.button('Review memories').onclick();
  assert.match(dialog.textContent, /Learn about me from conversations/);
  assert.match(dialog.textContent, /[Ee]dit or forget.*Mac/);
});

async function openSpending(overrides = {}, usageOverrides = {}) {
  const spending = {
    today: 0, month: 0, day_limit: 10, month_limit: 50, today_unpriced_calls: 0, unpriced_calls: 0,
    bots: [], unpriced: [], own_prices: [], prices_read: '2026-12-24', ...overrides,
  };
  const usage = {
    budget: { today: { used: 2, limit: 10, left: 8 }, month: { used: 9, limit: 0 }, projected_month: 27, level: 'normal' },
    days: [], models: [], background_today: 0, background_limit: 500, main_model: 'reader', spending, ...usageOverrides,
  };
  const app = await openApp({ 'GET /usage': usage, 'POST /usage/spending': {}, 'POST /usage': {} });
  await app.show('usage');
  const tile = title => app.get('u-tiles').querySelectorAll('.tile').find(t => t.querySelector('h4').textContent === title);
  return { ...app, day: tile('Spent today'), month: tile('Spent this month'), tokens: tile('Today') };
}

test('spending keeps free, unpriced and partially priced calls distinct', async () => {
  const { get, day, month, tokens } = await openSpending({
    today_unpriced_calls: 1, month: 2.25, unpriced_calls: 2,
    bots: [
      { id: 'arbol', name: 'Árbol', month: 0, unpriced_calls: 1, limit: null },
      { id: 'tomi', name: '富', month: 0, unpriced_calls: 0, limit: 0 },
      { id: 'pip', name: 'Pip', month: 2.25, unpriced_calls: 1, limit: 3 },
    ],
  });
  assert.equal(day.querySelector('b').textContent, 'Cost unknown');
  assert.equal(month.querySelector('b').textContent, '$2.25 (partial)');
  assert.equal(day.querySelectorAll('.meter').length, 0);
  assert.equal(month.querySelectorAll('.meter').length, 0);
  assert.equal(tokens.querySelector('.meter').getAttribute('aria-valuenow'), 20);
  assert.match(get('u-money-note').textContent, /2 calls this month/);
  assert.deepEqual(get('u-bots').querySelectorAll('tr').map(row => row.querySelectorAll('td').slice(0, 2).map(c => c.textContent)),
    [['Árbol', 'Cost unknown'], ['富', '$0.00'], ['Pip', '$2.25 (partial)']]);
});

test('spending shows a real zero today when only earlier calls lack prices', async () => {
  const { day, month } = await openSpending({ unpriced_calls: 1 });
  assert.equal(day.querySelector('b').textContent, '$0.00');
  assert.equal(day.querySelector('.meter').getAttribute('aria-valuenow'), 0);
  assert.equal(month.querySelector('b').textContent, 'Cost unknown');
  assert.equal(month.querySelectorAll('.meter').length, 0);
});

test('spending on an older server preserves the subtotal without claiming full coverage', async () => {
  const { get, day, month } = await openSpending({
    today: 0.004, today_unpriced_calls: undefined, month: 3, unpriced_calls: 1,
    bots: [{ id: 'pip', name: 'Pip', month: 3, limit: null }],
  });
  assert.equal(day.querySelector('b').textContent, 'under $0.01 (priced only)');
  assert.equal(day.querySelectorAll('.meter').length, 0);
  assert.equal(month.querySelector('b').textContent, '$3.00 (partial)');
  assert.equal(get('u-bots').querySelector('.n').textContent, '$3.00 (priced only)');
});

test('spending never invents a positive cap or reports over 100 percent to assistive tools', async () => {
  const { day, month } = await openSpending({ day_limit: 0, month: 5.75, month_limit: 5 });
  assert.match(day.querySelector('small').textContent, /\$0\.00/);
  assert.equal(day.querySelectorAll('.meter').length, 0);
  assert.equal(month.querySelector('b').textContent, '$5.75');
  const meter = month.querySelector('.meter');
  assert.equal(meter.getAttribute('aria-valuenow'), 100);
  assert.equal(meter.querySelector('i').style.width, '100%');
});

test('spending saves exact bot and model keys, zero prices and cleared limits', async () => {
  const { get, sent } = await openSpending({
    bots: [{ id: 'río', name: 'Río', month: 0, unpriced_calls: 0, limit: 0 }],
    unpriced: ['例/小'], own_prices: [{ model: 'plan/à', input: 0, output: 0.5 }],
  });
  const fields = get('u-prices').querySelectorAll('input');
  assert.deepEqual(fields.map(f => f.value), ['', '', '0', '0.5']);
  get('u-usd-day').value = ' $ 1\u202f234,50 ';
  get('u-usd-month').value = ' ';
  fields[0].value = '0';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending'), []);
  assert.equal(get('u-money-err').hidden, false);
  fields[1].value = '0,125';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending'), [{
    day: 1234.5, month: null, prices: { '例/小': { input: 0, output: 0.125 } },
  }]);
  get('u-bots').querySelector('input').value = '2';
  get('u-prices').querySelectorAll('input')[2].value = '1';
  await get('u-money').onsubmit(submit);
  const next = sent('POST /usage/spending')[1];
  assert.deepEqual([next.bots, next.prices['plan/à']], [{ 'río': 2 }, { input: 1, output: 0.5 }]);
});

test('spending rejects invalid amounts instead of clearing a cap', async () => {
  const { get, sent } = await openSpending();
  for (const typed of ['1 2', '1\n234', '$', '9'.repeat(400)]) {
    get('u-usd-month').value = typed;
    await get('u-money').onsubmit(submit);
    assert.equal(sent('POST /usage/spending').length, 0, typed);
    assert.equal(get('u-money-err').hidden, false);
    assert.equal(get('u-usd-month').value, typed);
  }
});

test('token limits reject malformed or ambiguous values before saving any setting', async () => {
  const { get, sent } = await openSpending();
  for (const id of ['u-day', 'u-month', 'u-bg']) {
    for (const typed of ['abc', '١٠٠٠', '1.5k', '', '  ', '-5', '1,50', '1 20', '1,000_000', '9007199254740993']) {
      get(id).value = typed;
      await get('u-save').onclick();
      assert.equal(sent('POST /usage').length, 0, id + ' ' + typed);
      assert.equal(get('u-saved').hidden, true);
      assert.equal(get('u-limits-err').hidden, false);
      assert.equal(get(id).value, typed);
      assert.equal(get(id).focused, true);
    }
    get(id).value = '2000';
  }
});

test('token limits accept grouped integers and make unlimited an explicit zero', async () => {
  const { get, sent } = await openSpending({}, { background_limit: 0 });
  assert.equal(get('u-bg').value, '0');
  get('u-day').value = ' 1,500 ';
  get('u-month').value = '2_000_000';
  await get('u-save').onclick();
  get('u-day').value = '0';
  get('u-month').value = '1500';
  get('u-bg').value = '1\u202f000';
  await get('u-save').onclick();
  assert.deepEqual(sent('POST /usage').map(b => [b.daily_token_limit, b.monthly_token_limit, b.background_tokens_per_day]),
    [[1500, 2000000, 0], [0, 1500, 1000]]);
  assert.equal(get('u-saved').hidden, false);
  get('u-bg').value = '';
  await get('u-save').onclick();
  assert.equal(sent('POST /usage').length, 2);
  assert.equal(get('u-saved').hidden, true);
});

test('token limits leave routing alone when only the deep model is available', async () => {
  for (const fast_model of ['', 'reader']) {
    const { get, sent } = await openSpending({}, { fast_model, routing: true });
    assert.equal(get('u-route').disabled, true);
    get('u-day').value = '1500';
    await get('u-save').onclick();
    const [edit] = sent('POST /usage');
    assert.equal(edit.daily_token_limit, 1500);
    assert.equal(Object.hasOwn(edit, 'routing'), false);
  }
});

test('token limits save an explicit change to fast model routing', async () => {
  const { get, sent } = await openSpending({}, { fast_model: 'small', routing: true });
  assert.equal(get('u-route').disabled, false);
  get('u-route').checked = false;
  await get('u-save').onclick();
  assert.equal(sent('POST /usage')[0].routing, false);
});

test('a removed desk loses its keyboard controls when the team shrinks', async () => {
  const room = roomPanel();
  await room.finish();
  room.office.layout = { rows: 3, pieces: [{ id: 'desk8', kind: 'desk' }] };
  room.editor.choose('desk8');
  assert.equal(room.bar.querySelector('.o-piece').hidden, false);
  room.office.layout = { rows: 2, pieces: [] };
  room.editor.refresh();
  assert.equal(room.bar.querySelector('.o-piece').hidden, true);
  let intercepted = false;
  room.listeners.keydown({ key: 'ArrowRight', target: { tagName: 'BODY' }, preventDefault() { intercepted = true; } });
  assert.equal(intercepted, false);
  assert.deepEqual(room.saves, [[false, 'sea']]);
});

const planner = {
  id: 'planner', title: 'Planner', default_name: 'Pip', instructions: 'Prepare a plan.',
  personality: 'Calm', expertise: ['planning'], skills: ['planning/week'], look: { body: 'owl' },
  suggested_ceiling: 'ask', suggested_rules: [{ verdict: 'ask', pattern: 'mail:*' }], suggested_harness: 'codex',
};

// The scene code with a fake canvas and renderer. `figures`: the characters, `render`: what is drawn.
function officeStage(figures, render) {
  const handlers = {}, ctx2d = new Proxy({ measureText: text => ({ width: text.length * 10 }), createLinearGradient: () => ({ addColorStop() {} }) },
    { get: (target, name) => target[name] ?? (() => {}) });
  class StageElement extends Element {
    clientWidth = 800;
    clientHeight = 500;
    getContext() { return ctx2d; }
    setPointerCapture() {}
    getBoundingClientRect() { return { left: 0, top: 0, width: 800, height: 500 }; }
    addEventListener(key, fn) { handlers[key] = fn; }
    removeEventListener() {}
    toggleAttribute() {}
  }
  const hears = new Set(), calm = { matches: false, addEventListener: (_, fn) => hears.add(fn), removeEventListener: (_, fn) => hears.delete(fn) };
  const document = {
    head: new StageElement('head'), documentElement: new StageElement('html'),
    getElementById() { return null; }, createElement: tag => new StageElement(tag),
    addEventListener() {}, removeEventListener() {},
  };
  const context = vm.createContext({
    document, devicePixelRatio: 1, performance, cancelAnimationFrame() {},
    ResizeObserver: class { observe() {} disconnect() {} },
    matchMedia: query => query.includes('reduced-motion') ? calm : ({ matches: false, addEventListener() {}, removeEventListener() {} }),
    HeronFigures: { ready: Promise.resolve(), room() { return { dispose() {} }; }, ...figures(() => context.HeronThree) },
  });
  const load = path => vm.runInContext(readFileSync(join(__dirname, '..', path), 'utf8'), context);
  load('assets/office/three.min.js');
  load('shared/HeronAvatar/Characters/room.js');
  const T = context.HeronThree;
  class WebGLRenderer {
    domElement = new StageElement('canvas');
    shadowMap = {};
    setPixelRatio() {}
    setSize() {}
    render(scene) { render(scene); }
    dispose() {}
    forceContextLoss() {}
  }
  class Raycaster {
    ray = { origin: new T.Vector3(), direction: new T.Vector3(0, -1, 0) };
    setFromCamera(point) { this.ray.origin.set(point.x, 2, 0); }
    intersectObjects(objects) { return [{ object: objects.find(o => o.userData.piece === 'desk0') }]; }
  }
  context.HeronThree = { ...T, WebGLRenderer, Raycaster };
  load('assets/office/office.js');
  const reduceMotion = on => { calm.matches = on; hears.forEach(fn => fn()); };
  const preview = look => context.HeronOffice.preview(new StageElement('div'), look, { manual: true });
  return { handlers, hears, reduceMotion, preview, mount: options => context.HeronOffice.mount(new StageElement('div'), { manual: true, still: true, plan: { things: [] }, ...options }) };
}

test('cancelling an Office drag restores the drawn desk without saving a move', () => {
  let drawn, saved = 0;
  const { handlers, mount } = officeStage(() => ({}), scene => {
    scene.traverse(obj => { if (obj.userData.piece === 'desk0') drawn = obj.position.clone(); });
  });
  const office = mount();
  office.edit({ onPick() {}, onRefuse() {}, onChange() { saved++; } });
  function pointer(type, clientX) {
    handlers[type]({ type, pointerId: 1, clientX, clientY: 120 });
    office.frame(0);
    return drawn.toArray();
  }
  const original = pointer('pointerdown', 400);
  assert.notDeepEqual(pointer('pointermove', 500), original);
  assert.deepEqual(pointer('pointercancel', 500), original);
  assert.equal(saved, 0);
  office.destroy();
});

test('the office has made surfaces, shade on the ground and a view with depth', () => {
  let scene;
  const { handlers, mount } = officeStage(() => ({}), drawn => { scene = drawn; });
  const office = mount({ still: false });
  office.frame(0.1);
  const meshes = [];
  scene.traverse(obj => { if (obj.material) meshes.push(obj); });
  const made = new Set(meshes.flatMap(m => m.geometry.attributes.surf ? [...new Set(m.geometry.attributes.surf.array)] : []));
  for (const surface of [1, 2, 3, 4]) assert.ok(made.has(surface), `boards, wood, plaster and cloth: ${surface}`);
  assert.ok(meshes.some(m => m.position.y < -0.3 && m.material.transparent), 'a shadow under the floor slab');
  // The far layer of the view slides further than the near one when the room is turned.
  const view = meshes.filter(m => m.material.map && m.geometry.parameters?.width > 9 && m.geometry.parameters.height < 3);
  assert.equal(view.length, 3);
  const before = view.map(m => m.material.map.offset.x);
  handlers.pointerdown({ type: 'pointerdown', pointerId: 1, clientX: 400, clientY: 120 });
  handlers.pointermove({ type: 'pointermove', pointerId: 1, clientX: 300, clientY: 120 });
  for (let i = 0; i < 40; i++) office.frame(0.05);
  const moved = view.map((m, i) => Math.abs(m.material.map.offset.x - before[i]));
  assert.ok(moved[0] > moved[1] && moved[1] > moved[2] && moved[2] > 0, moved.join(' '));
  office.destroy();
});

test('the character on the turntable stops and starts with the reduced motion setting', () => {
  let figure;
  const calm = [];
  const { handlers, hears, reduceMotion, preview } = officeStage(three => ({
    aim() {}, lights(scene, env) { scene.environment = env; },
    make: () => ({ root: figure = new (three().Group)(), model: {}, dispose() {}, frame({ still }) { calm.push(still); } }),
  }), () => {});
  const table = preview({});
  const turn = () => { table.frame(0.1); return figure.parent.rotation.y; };
  const first = turn();
  assert.notEqual(turn(), first);
  reduceMotion(true);
  const resting = turn();
  assert.equal(turn(), resting);
  assert.equal(calm.at(-1), true);
  handlers.pointerdown({ pointerId: 1, clientX: 100 });
  handlers.pointermove({ pointerId: 1, clientX: 200 });
  handlers.pointerup({ pointerId: 1 });
  assert.notEqual(turn(), resting);
  reduceMotion(false);
  const again = turn();
  assert.notEqual(turn(), again);
  assert.equal(calm.at(-1), false);
  table.destroy();
  assert.equal(hears.size, 0);
});

test('a starter uses a free name, sends its id and cannot raise the desktop ceiling', async () => {
  const routes = {
    'GET /state': { name: 'Pip', mode: 'readonly', onboarded: true, model_ready: true, usage: {} },
    'GET /agents': [{ id: 'heron', name: 'Pip' }, { id: 'tea', name: 'Tea', call_names: ['pip 2'], identity: { title: 'Tester' } }],
    'GET /agent-starters': [planner], 'POST /agents': { id: 'pip-3', name: 'Pip 3' },
  };
  const { get, show, sent } = await openApp(routes);
  await show('agents');
  assert.equal(get('a-list').querySelector('.acard').querySelector('b').textContent, 'Pip');
  const add = openAdd(get);
  starterTiles(add)[0].onclick();
  assert.equal(add.querySelector('.drafted').querySelectorAll('input')[0].value, 'Pip 3');
  await add.querySelector('.drafted').onsubmit(submit);
  assert.deepEqual(sent('POST /agents'), [{
    name: 'Pip 3', starter: 'planner', mode_ceiling: 'readonly', look: { body: 'owl' },
    identity: { title: 'Planner', personality: 'Calm', expertise: ['planning'] },
    instructions: 'Prepare a plan.\n\nRecommended skills: planning/week',
  }]);
});

test('a failed template request leaves manual creation available and retry preserves a typed name', async () => {
  const routes = { 'GET /agent-starters': { error: 'Template list offline' }, 'POST /agents': { id: 'robin' } };
  const { get, show, sent } = await openApp(routes);
  await show('agents');
  const add = openAdd(get), name = () => add.querySelector('.drafted').querySelectorAll('input')[0];
  await settle();
  assert.match(add.textContent, /Template list offline/);
  add.button('Start empty').onclick();
  name().value = 'Robin';
  name().oninput();
  routes['GET /agent-starters'] = [planner];
  await add.button('Retry templates').onclick();
  assert.doesNotMatch(add.textContent, /Template list offline/);
  starterTiles(add)[0].onclick();
  assert.equal(name().value, 'Robin');
  add.button('Start empty').onclick();
  await add.querySelector('.drafted').onsubmit(submit);
  assert.deepEqual(sent('POST /agents'), [{ name: 'Robin' }]);
});

test('personality errors leave drafts intact and a successful save renames the assistant', async () => {
  const routes = { 'GET /persona': { error: 'Personality offline' } };
  const { get, show, sent } = await openApp(routes);
  await show('settings');
  const save = get('s-persona-save'), name = get('s-name'), text = get('s-persona');
  assert.ok(save.disabled && get('s-persona-reset').disabled);
  assert.match(get('s-persona-error').textContent, /Personality offline/);
  routes['GET /persona'] = { name: 'Pip', text: 'Short', is_default: false };
  await get('s-persona-retry').onclick();
  assert.equal(text.value, 'Short');
  name.value = ' Wren $& ';
  text.value = 'Direct';
  routes['POST /persona'] = { error: 'Name already in use' };
  await save.onclick();
  assert.match(get('s-persona-error').textContent, /Name already in use/);
  assert.equal(get('agent-name').textContent, 'Pip');
  assert.equal(text.value, 'Direct');
  routes['POST /persona'] = { name: 'Wren $&', text: 'Direct', is_default: false };
  await save.onclick();
  assert.deepEqual(sent('POST /persona').at(-1), { name: 'Wren $&', text: 'Direct' });
  assert.equal(get('agent-name').textContent, 'Wren $&');
  assert.ok(get('input').placeholder.includes('Wren $&'));
  assert.ok(get('s-persona-error').hidden);
  routes['DELETE /persona'] = { error: 'Reset failed' };
  await get('s-persona-reset').onclick();
  assert.match(get('s-persona-error').textContent, /Reset failed/);
  assert.equal(text.value, 'Direct');
});

test('Enter in the name field saves a 40-scalar name without submitting general settings', async () => {
  const name = '🦉'.repeat(40), original = { name: 'Pip', text: 'Brief', is_default: true };
  const { get, show, sent } = await openApp({ 'GET /persona': original, 'POST /persona': { ...original, name } });
  await show('settings');
  const field = get('s-name');
  field.value = name + 'x';
  await get('s-persona-save').onclick();
  assert.equal(sent('POST /persona').length, 0);
  field.value = name;
  let prevented = false;
  await field.onkeydown({ key: 'Enter', preventDefault() { prevented = true; } });
  assert.equal(prevented, true);
  assert.deepEqual(sent('POST /persona'), [{ name, text: 'Brief' }]);
  assert.equal(sent('POST /settings').length, 0);
});

test('a rename updates Today and attributes automatic runs without renaming saved titles', async () => {
  const persona = { name: 'Pip', text: 'Brief', is_default: false };
  const { get, show } = await openApp({
    'GET /persona': persona, 'POST /persona': { ...persona, name: 'Wren $&' },
    'GET /today': { events: [], due_tasks: [], heron_tasks: 2, unconfirmed: 1 },
    'GET /changes?limit=100': { changes: [] }, 'GET /audit': { entries: [] },
    'GET /sessions?include_scheduled=true': ['proactive', 'organism', 'schedule', 'automation', 'chat'].map(origin =>
      ({ id: origin, origin, messages: 1, title: 'Heron and Pip', updated_at: 100 })),
  });
  assert.match(get('thread').textContent, /Pip is handling 2 tasks/);
  await show('settings');
  get('s-name').value = 'Wren $&';
  await get('s-persona-save').onclick();
  await show('chat');
  assert.ok(get('thread').textContent.includes('Wren $& is handling 2 tasks'));
  assert.ok(get('thread').textContent.includes('Wren $& picked up 1 thing'));
  await show('activity');
  assert.ok(get('changes').textContent.includes('anything else Wren $& changes'));
  assert.ok(get('audit').textContent.includes('as Wren $& works'));
  const runs = get('runs').querySelectorAll('button');
  assert.deepEqual(runs.map(b => b.querySelector('span').textContent),
    ['Started by Wren $&', 'Started by Wren $&', 'Scheduled', 'Automation']);
  assert.ok(runs.every(b => b.querySelector('b').textContent === 'Heron and Pip'));
});

const reviewJob = (get, text) => get('j-file').onchange({ target: { files: [{ size: text.length, text: async () => text }] } });
const incomingJob = name => ({
  file: { heron: 'job', format: 1, job: { name, about: '', rules: '', steps: [
    { text: 'Check', how: 'you', asks: false },
    { text: 'Open [[project]]', how: 'browser', asks: true },
    { text: 'Send [[summary]]', how: 'connected', asks: true },
  ], inputs: [{ name: 'project', changes: false, value: '' }, { name: 'summary', changes: true, value: '' }] } },
  check: 'read-' + name, hidden: 0, addresses: [], comparisons: [],
});

test('shared job review distinguishes a renamed job from unavailable comparisons', async () => {
  const data = incomingJob('Monthly summary');
  const { get, sent } = await openApp({ 'POST /shared/read': data });
  const panel = get('j-panel');
  await reviewJob(get, 'renamed');
  assert.match(panel.textContent, /A renamed job can appear as new/);
  assert.match(panel.textContent, /External actions or approvals · Steps 2, 3/);
  assert.ok(panel.querySelectorAll('p').some(p => p.textContent === 'Remembered for future runs · project'));
  delete data.comparisons;
  await reviewJob(get, 'older core');
  assert.match(panel.textContent, /No comparison is available/);
  assert.doesNotMatch(panel.textContent, /No saved job matched/);
  assert.match(panel.textContent, /Remembered for future runs · project/);
  assert.deepEqual(sent('POST /shared/add'), []);
});

test('shared job review identifies each saved copy and shows removed checks and input changes before import', async () => {
  const data = incomingJob('Summary');
  const files = ['111111', '222222'].map(code => ({ key: 'file:' + code, at: 12, job: data.file.job }));
  data.comparisons = files.map(({ key, at }) => ({
    key, at, name: 'Summary', linked_bot: false, new_destinations: [], inserted_steps: [],
    removed_steps: [], changed_inputs: [], local_inputs: [],
  }));
  Object.assign(data.comparisons[0], {
    removed_steps: [{ number: 2, step: data.file.job.steps[0] }],
    new_destinations: ['files.example'], previous_rules: 'Verify the receipt',
    changed_inputs: [{ name: 'project', before: true, after: false }, { name: 'folder', before: false, after: null }],
    local_inputs: ['folder'],
  });
  data.file.job.steps[1].text = 'Open files.example for [[project]]';
  data.addresses = ['files.example'];
  const { get, sent, show } = await openApp({
    'GET /shared': { files, ready: [], shown: [] }, 'POST /shared/read': data,
    'POST /shared/add': { error: 'The installed copies changed. Open the file again.' },
  });
  await show('jobs');
  await reviewJob(get, 'updated file');
  const panel = get('j-panel');
  assert.match(panel.textContent, /2 possible matches by name/);
  for (const code of ['111111', '222222']) {
    const stamp = get('j-list').querySelectorAll('.st').find(label => label.textContent.endsWith(' · ' + code));
    assert.ok(stamp && stamp.textContent.startsWith('Added '));
    assert.ok(panel.textContent.includes(stamp.textContent));
  }
  assert.match(panel.textContent, /New destination · files\.example/);
  assert.match(panel.textContent, /Removed step or check 2 · Check/);
  assert.match(panel.textContent, /Rules removed or revised · Verify the receipt/);
  assert.match(panel.textContent, /Changed from “ask each time” to “remember locally”/);
  assert.match(panel.textContent, /Local values stay with the original/);
  assert.ok(panel.querySelectorAll('p').some(p => p.textContent === 'folder'));
  assert.deepEqual(sent('POST /shared/add'), []);
  await panel.button('Save inactive copy').onclick();
  assert.deepEqual(sent('POST /shared/add'), [{ text: 'updated file', check: 'read-Summary' }]);
  assert.match(panel.textContent, /Open the file again/);
});

test('a late shared job review cannot replace a newer selection or its import check', async () => {
  let finish;
  const routes = { 'POST /shared/read': () => new Promise(resolve => { finish = resolve; }),
    'POST /shared/add': { job: 'file:new' }, 'GET /shared': { files: [], ready: [], shown: [] } };
  const { get, sent } = await openApp(routes);
  const pending = reviewJob(get, 'old file');
  await settle();
  routes['POST /shared/read'] = incomingJob('Current');
  await reviewJob(get, 'current file');
  finish(incomingJob('Older'));
  await pending;
  const panel = get('j-panel');
  assert.match(panel.textContent, /Current/);
  assert.doesNotMatch(panel.textContent, /Older/);
  await panel.button('Add this job').onclick();
  assert.deepEqual(sent('POST /shared/add'), [{ text: 'current file', check: 'read-Current' }]);
});

test('a late shared job save leaves the next review open', async () => {
  let finish;
  const routes = { 'POST /shared/read': incomingJob('First'), 'GET /shared': { files: [], ready: [], shown: [] },
    'POST /shared/add': () => new Promise(resolve => { finish = resolve; }) };
  const { get, sent } = await openApp(routes);
  await reviewJob(get, 'first');
  const panel = get('j-panel');
  const pending = panel.button('Add this job').onclick();
  routes['POST /shared/read'] = incomingJob('Second');
  await reviewJob(get, 'second');
  finish({ job: 'file:one' });
  await pending;
  assert.match(panel.textContent, /Second/);
  assert.deepEqual(sent('POST /shared/add'), [{ text: 'first', check: 'read-First' }]);
});

test('an earlier shared job draft cannot replace the current import review', async () => {
  let finish;
  const draft = { file: incomingJob('Old draft').file, removed: [] };
  const routes = { 'GET /shared': { files: [], ready: [{ key: 'mine:old', job: draft.file.job }], shown: [] },
    'POST /shared/read': incomingJob('Current'), 'POST /shared/draft': () => new Promise(resolve => { finish = resolve; }) };
  const { get, show } = await openApp(routes);
  await show('jobs');
  const pending = get('j-list').button('Share').onclick();
  await settle();
  await reviewJob(get, 'current');
  finish(draft);
  await pending;
  assert.match(get('j-panel').textContent, /Current/);
  assert.doesNotMatch(get('j-panel').textContent, /Old draft/);
});

test('rechecking a shared job export leaves a newer import untouched', async () => {
  let finish;
  const draft = { file: incomingJob('First').file, removed: [] };
  const routes = { 'GET /shared': { files: [], ready: [{ key: 'mine:first', job: draft.file.job }], shown: [] },
    'POST /shared/read': incomingJob('Second'), 'POST /shared/draft': draft,
    'POST /shared/pack': () => new Promise(resolve => { finish = resolve; }) };
  const { get, sent, show } = await openApp(routes);
  await show('jobs');
  await get('j-list').button('Share').onclick();
  const panel = get('j-panel'), form = panel.querySelector('form');
  assert.ok(form);
  const pending = form.onsubmit({ preventDefault() {} });
  await settle();
  await reviewJob(get, 'second');
  finish({ ...draft, changed: true });
  await pending;
  assert.match(panel.textContent, /Second/);
  assert.equal(sent('POST /shared/pack').length, 1);
  await form.onsubmit({ preventDefault() {} });
  assert.equal(sent('POST /shared/pack').length, 1);
});

test('computer setup separates a system profile from file search', async () => {
  const info = { about: {}, computer: { connected: false }, documents: {}, calendar: {}, email: {} };
  const { get, show } = await openApp({ 'GET /sources': info, 'GET /awareness': { enabled: false } });
  await show('onboarding');
  assert.match(get('ob-sources').textContent, /Git name and email/);
  assert.ok(get('ob-sources').button('Save profile'));
  info.computer = { connected: true, indexed: 1 };
  await show('onboarding');
  assert.match(get('ob-sources').textContent, /saved a system profile/);
  assert.doesNotMatch(get('ob-sources').textContent, /knows its way around/);
});

test('Getting to know you opens the plugin catalog without connecting or starting sign-in', async () => {
  const tool = { id: 'manual', name: 'Manuals', category: 'Work', about: 'Find guides', sign_in: 'browser',
    url: 'https://manual.example/tools', state: 'not_added' };
  const { get, show, sent } = await openApp({
    'GET /sources': { about: {}, computer: {}, documents: {}, calendar: {}, email: {} },
    'GET /apps': { apps: [tool], vault: true },
    'GET /plugins': { installed: [], suggested: [], offered: [] },
  });
  await show('onboarding');
  assert.doesNotMatch(get('ob-sources').textContent, /settings file|restart/i);
  assert.equal(sent('GET /apps').length, 0);
  get('ob-sources').button('Browse apps').onclick();
  await settle();
  assert.equal(get('v-plugins').hidden, false);
  assert.equal(get('p-apps').button('Connect')['aria-label'], 'Connect Manuals');
  assert.equal(sent('GET /apps').length, 1);
  assert.equal(sent('GET /plugins').length, 1);
  assert.equal(sent('POST /apps/connect').length, 0);
  assert.equal(sent('POST /settings').length, 0);
  assert.equal(sent('POST /awareness').length, 0);
});

test('setup, learned jobs, awareness and price watches use the saved name without rewriting a page title', async () => {
  const persona = { name: 'Pip', text: 'Brief', is_default: false };
  const { get, show } = await openApp({
    'GET /persona': persona, 'POST /persona': { ...persona, name: 'Wren $&' },
    'GET /sources': { about: { saved: 1 }, computer: { connected: true }, documents: {}, calendar: {}, email: {} },
    'GET /shared': { files: [], ready: [], shown: [] },
    'GET /awareness': { enabled: true, reflect: true, proactive: 'suggest', budget_limit: 500, budget_used: 10,
      focus: [], insights: [], journal: [] },
    'GET /habits': { open: [] },
    'POST /page-watches/look': { title: 'Heron and Pip', prices: [] },
  });
  await show('onboarding');
  assert.match(get('ab-saved').textContent, /Pip remembers/);
  await show('settings');
  get('s-name').value = 'Wren $&';
  await get('s-persona-save').onclick();
  await show('onboarding');
  for (const id of ['ab-saved', 'ob-model-st', 'ob-sources']) {
    assert.ok(get(id).textContent.includes('Wren $&'), id);
  }
  await show('jobs');
  assert.ok(get('j-list').textContent.includes('Wren $&'));
  await show('awareness');
  for (const id of ['aw-pro-note', 'aw-now', 'aw-insights']) {
    assert.ok(get(id).textContent.includes('Wren $&'), id);
  }
  await show('reminders');
  assert.ok(get('pw-list').textContent.includes('Wren $&'));
  get('pw-url').value = 'https://example.invalid/birds';
  await get('pw-look').onclick();
  assert.ok(get('pw-seen').textContent.includes('Wren $& can read “Heron and Pip”'));
});

function awarenessReport(settings = {}, changes = {}) {
  const evidence = {
    as_of: 900, paused: false, background_owner: true, background_eligible: true,
    scan: { attempted_at: 780, result: 'partial', recorded: 3 },
    files: { count: 6, last_at: 700 }, chats: { count: 2, last_at: 680 },
    reflection_enabled: true, reflection_attempted_at: 810,
    pending_memories: { count: 1, last_at: 710 }, confirmed_memories: 4,
    ...changes,
  };
  return {
    enabled: true, reflect: true, workspace: 'Studio', proactive: 'off', legacy_work: false,
    sources: [], sessions_enabled: false, focus: [], journal: [], insights: [], evidence,
    ...settings,
  };
}

test('Awareness separates folder scans, retained activity, reflection attempts and confirmed memories', async () => {
  const { get, show, sent } = await openApp({ 'GET /awareness': awarenessReport() });
  await show('awareness');
  const report = get('aw-evidence').textContent;
  assert.match(report, /partial/i);
  assert.match(report, /3 new changes/);
  assert.match(report, /6 file changes/);
  assert.match(report, /2 chat activity records/);
  assert.match(report, /1 pending/);
  assert.match(report, /4 confirmed/);
  assert.match(report, /reflection attempt/i);
  assert.doesNotMatch(report, /Invalid Date|undefined|NaN/);
  assert.equal(get('aw-on').checked, true);
  assert.equal(sent('POST /awareness').length, 0);
  assert.equal(sent('POST /pause').length, 0);
});

test('Awareness off preserves the journal and explicit source choices without claiming a live watch', async () => {
  const { get, show, sent } = await openApp({
    'GET /awareness': awarenessReport({
      enabled: false, proactive: 'suggest', sources: ['calendar'], branch: 'stale-branch',
      focus: [['stale-project', 3]], journal: [{ path: 'retained.txt', ts: 700 }],
      cards_last_pass: { ts: 720, status: 'no_new_evidence' },
    }, { background_eligible: false }),
  });
  await show('awareness');
  assert.match(get('aw-ws').textContent, /off/i);
  assert.doesNotMatch(get('aw-ws').textContent + get('aw-now').textContent, /Watching|only knows|stale-project|stale-branch/);
  assert.match(get('aw-journal').textContent, /retained\.txt/);
  assert.match(get('aw-pro-note').textContent, /Calendar/);
  assert.match(get('aw-pro-note').textContent, /no new/i);
  assert.equal(get('aw-on').checked, false);
  assert.equal(get('aw-level-off').disabled, false);
  assert.equal(get('aw-level-suggest').checked, true);
  assert.equal(get('aw-level-takeover').disabled, true);
  assert.equal(sent('POST /awareness').length, 0);
});

test('Paused, waiting for a background owner and never checked are distinct on Awareness', async () => {
  let page = awarenessReport({}, { paused: true, background_eligible: false });
  const { get, show } = await openApp({ 'GET /awareness': () => page });
  await show('awareness');
  assert.equal(get('aw-pause').checked, true);
  assert.match(get('aw-ws').textContent, /paused/i);
  page = awarenessReport({}, {
    background_owner: false, background_eligible: false,
    scan: { result: 'never', attempted_at: null, recorded: null },
  });
  await get('aw-refresh').onclick();
  assert.match(get('aw-ws').textContent, /waiting/i);
  assert.match(get('aw-evidence').textContent, /no scan recorded/i);
  page = awarenessReport({}, { scan: { result: 'unknown', attempted_at: 750, recorded: null } });
  await get('aw-refresh').onclick();
  assert.match(get('aw-evidence').textContent, /outcome unknown/i);
  page = awarenessReport({}, { scan: { result: 'error', attempted_at: 840, recorded: null } });
  await get('aw-refresh').onclick();
  assert.match(get('aw-evidence').textContent, /failed/i);
  page = awarenessReport({}, { scan: { result: 'success', attempted_at: 860, recorded: 0 } });
  await get('aw-refresh').onclick();
  assert.match(get('aw-evidence').textContent, /0 new changes/);
});

test('A missing or inconsistent activity report never becomes a successful empty scan', async () => {
  for (const invalid of [
    { files: { count: 3, last_at: null } },
    { scan: { result: 'success', attempted_at: 400, recorded: null } },
    { pending_memories: { count: 0, last_at: 500 } },
    { confirmed_memories: -1 }, { as_of: 600 }, { background_eligible: false },
    { reflection_attempted_at: undefined }, { reflection_enabled: false },
  ]) {
    const { get, show } = await openApp({ 'GET /awareness': awarenessReport({}, invalid) });
    await show('awareness');
    assert.match(get('aw-evidence').textContent, /unavailable/i);
    assert.doesNotMatch(get('aw-evidence').textContent, /new changes|confirmed|pending/);
    assert.equal(get('aw-on').checked, true);
    assert.equal(get('aw-pause').indeterminate, true);
  }
});

test('A delayed Awareness result cannot restore activity after a later load or a failed change', async () => {
  let release;
  let calls = 0;
  const stale = new Promise(resolve => { release = resolve; });
  const { get, show, sent } = await openApp({
    'GET /awareness': () => ++calls === 1 ? stale : awarenessReport({ enabled: false }, { background_eligible: false }),
    'POST /awareness': { error: 'Could not save' },
  });
  await show('awareness');
  await show('awareness');
  release(awarenessReport({ journal: [{ path: 'out-of-date.txt', ts: 650 }] }));
  await settle();
  assert.equal(get('aw-on').checked, false);
  assert.doesNotMatch(get('aw-journal').textContent, /out-of-date/);
  const toggle = get('aw-on');
  toggle.checked = true;
  await toggle.onchange({ target: toggle });
  assert.deepEqual(sent('POST /awareness'), [{ enabled: true }]);
  assert.match(get('aw-failure').textContent, /refresh/i);
  assert.equal(toggle.indeterminate, true);
  assert.equal(toggle.disabled, true);
  assert.equal(get('aw-clear').disabled, true);
  assert.equal(get('aw-refresh').disabled, false);
});

test('Failed Awareness and offer reads do not present empty results or stale activity', async () => {
  let ok = true;
  const { get, show } = await openApp({
    'GET /awareness': () => ok ? awarenessReport({ journal: [{ path: 'old.txt', ts: 50 }] }) : { error: 'Unavailable' },
    'GET /suggestions': { error: 'Unavailable' },
  });
  await show('awareness');
  assert.match(get('aw-journal').textContent, /old\.txt/);
  assert.match(get('aw-offers').textContent, /unavailable/i);
  ok = false;
  await get('aw-refresh').onclick();
  assert.doesNotMatch(get('aw-journal').textContent, /old\.txt/);
  assert.equal(get('aw-on').indeterminate, true);
  assert.match(get('aw-failure').textContent, /refresh/i);
});

test('An edit after a concurrent change is rejected and must be reloaded', async () => {
  const original = awarenessReport({ proactive: 'suggest', sources: ['mail'], settings_revision: 'shown' });
  let page = original;
  const { get, show, sent } = await openApp({
    'GET /awareness': () => page,
    'POST /awareness': () => {
      page = awarenessReport({ proactive: 'off', sources: [], settings_revision: 'removed' });
      throw new Error('Settings changed');
    },
  });
  await show('awareness');
  const field = get('aw-source-tasks');
  field.checked = true;
  await field.onchange({ target: field });
  assert.equal(sent('POST /awareness')[0].expected_revision, 'shown');
  assert.match(get('aw-failure').textContent, /refresh/i);
  assert.equal(field.disabled, true);
  await get('aw-refresh').onclick();
  assert.equal(get('aw-source-mail').checked, false);
  assert.equal(field.checked, false);
  assert.equal(get('aw-level-off').checked, true);
  assert.equal(sent('POST /awareness').length, 1);
});

test('Starting suggestions requires chosen sources and removing the last choice stops them', async () => {
  let page = awarenessReport({ enabled: false }, { background_eligible: false });
  const { get, show, sent } = await openApp({
    'GET /awareness': () => page,
    'POST /awareness': () => {
      page = { ...page, ...sent('POST /awareness').at(-1) };
      return page;
    },
  });
  await show('awareness');
  assert.equal(get('aw-level-suggest').disabled, true);
  assert.equal(get('aw-source-sessions').disabled, true);
  const tasks = get('aw-source-tasks');
  tasks.checked = true;
  await tasks.onchange({ target: tasks });
  assert.equal(get('aw-level-suggest').disabled, false);
  const suggest = get('aw-level-suggest');
  suggest.checked = true;
  await suggest.onchange({ target: suggest });
  tasks.checked = false;
  await tasks.onchange({ target: tasks });
  assert.deepEqual(sent('POST /awareness'), [
    { proactive: 'off', sources: ['tasks'] },
    { proactive: 'suggest', sources: ['tasks'] },
    { proactive: 'off', sources: [] },
  ]);
  assert.equal(get('aw-level-off').checked, true);
  assert.equal(get('aw-on').checked, false);
  assert.equal(sent('POST /inherit').length, 0);
});

test('A dormant file automation setting never starts suggestions just by choosing a source', async () => {
  const before = awarenessReport({ enabled: false, proactive: 'takeover' }, { background_eligible: false });
  const { get, show, sent } = await openApp({
    'GET /awareness': before,
    'POST /awareness': { ...before, proactive: 'off', sources: ['tasks'] },
  });
  await show('awareness');
  const tasks = get('aw-source-tasks');
  tasks.checked = true;
  await tasks.onchange({ target: tasks });
  assert.deepEqual(sent('POST /awareness'), [{ sources: ['tasks'], proactive: 'off' }]);
  assert.equal(get('aw-level-off').checked, true);
  assert.equal(get('aw-source-tasks').checked, true);
});

test('Unavailable AI session discovery leaves an existing selection removable without starting a scan', async () => {
  const { get, show, sent } = await openApp({
    'GET /awareness': awarenessReport({ proactive: 'suggest', sources: ['sessions'], sessions_enabled: false }),
    'POST /awareness': awarenessReport(),
  });
  await show('awareness');
  const sessions = get('aw-source-sessions');
  assert.match(get('aw-pro-note').textContent, /sessions are unavailable/i);
  assert.equal(get('aw-level-suggest').disabled, true);
  assert.equal(sessions.checked, true);
  assert.equal(sessions.disabled, false);
  sessions.checked = false;
  await sessions.onchange({ target: sessions });
  assert.deepEqual(sent('POST /awareness'), [{ sources: [], proactive: 'off' }]);
  assert.equal(sessions.disabled, true);
  assert.equal(sent('POST /inherit').length, 0);
});

test('Another client changing the source selection requires reviewing the new selection', async () => {
  let page = awarenessReport({ sources: ['mail'] });
  const { get, show, sent } = await openApp({ 'GET /awareness': () => page });
  await show('awareness');
  page = awarenessReport({ sources: ['tasks'] });
  const suggest = get('aw-level-suggest');
  suggest.checked = true;
  await suggest.onchange({ target: suggest });
  assert.equal(sent('POST /awareness').length, 0);
  assert.equal(get('aw-source-tasks').checked, true);
  assert.equal(get('aw-source-mail').checked, false);
  assert.match(get('aw-failure').textContent, /changed/i);
});

test('Clearing Awareness verifies the deletion, then reads back activity without changing enabled sources', async () => {
  const empty = { count: 0, last_at: null };
  const { get, show, sent } = await openApp({
    'GET /awareness': () => sent('DELETE /awareness').length
      ? awarenessReport({}, { files: empty, chats: empty, pending_memories: empty, confirmed_memories: 0,
        scan: { result: 'never', attempted_at: null, recorded: null }, reflection_attempted_at: null })
      : awarenessReport({ journal: [{ path: 'old.txt', ts: 50 }] }),
    'DELETE /awareness': { removed: 8, memories_removed: 5 },
  });
  await show('awareness');
  await get('aw-clear').onclick();
  assert.equal(sent('DELETE /awareness').length, 1);
  assert.equal(sent('POST /awareness').length, 0);
  assert.equal(get('aw-on').checked, true);
  assert.doesNotMatch(get('aw-journal').textContent, /old\.txt/);
  assert.match(get('aw-evidence').textContent, /0 confirmed/);
  assert.match(get('aw-status').textContent, /8 activity records.*5 memories/);
});

test('Starting or resuming memory suggestions requires a clear choice about what goes to the model', async () => {
  for (const id of ['aw-reflect', 'aw-on', 'aw-pause']) {
    const reflect = id !== 'aw-reflect';
    const enabled = id !== 'aw-on';
    const paused = id === 'aw-pause';
    const questions = [];
    const { get, show, sent } = await openApp({
      'GET /awareness': awarenessReport({ reflect, enabled }, {
        paused, reflection_enabled: reflect, background_eligible: enabled && !paused,
      }),
    }, { confirm: question => { questions.push(question); return false; } });
    await show('awareness');
    const field = get(id);
    assert.equal(field.checked, paused);
    assert.equal(field.disabled, false);
    field.checked = !paused;
    await field.onchange({ target: field });
    assert.equal(questions.length, 1, id);
    for (const detail of [/file/i, /folder/i, /branch/i, /memories/i, /model/i, /paid/i]) assert.match(questions[0], detail);
    assert.equal(field.checked, paused);
    assert.equal(sent('POST /awareness').length, 0);
    assert.equal(sent('POST /pause').length, 0);
  }
});

test('Changing reflection protects against a concurrent choice and can always be turned off', async () => {
  let report = awarenessReport({ reflect: false, settings_revision: 'reviewed' }, { reflection_enabled: false });
  const questions = [];
  const { get, show, sent } = await openApp({
    'GET /awareness': () => report,
    'POST /awareness': () => {
      const reflect = !report.reflect;
      return report = awarenessReport({ reflect, settings_revision: reflect ? 'enabled' : 'disabled' }, { reflection_enabled: reflect });
    },
  }, { confirm: question => { questions.push(question); return true; } });
  await show('awareness');
  const field = get('aw-reflect');
  report = awarenessReport({ reflect: false, sources: ['calendar'], settings_revision: 'new' }, { reflection_enabled: false });
  field.checked = true;
  await field.onchange({ target: field });
  assert.equal(sent('POST /awareness').length, 0);
  assert.match(get('aw-failure').textContent, /settings changed/i);
  assert.equal(field.checked, false);
  field.checked = true;
  await field.onchange({ target: field });
  assert.equal(field.checked, true);
  field.checked = false;
  await field.onchange({ target: field });
  assert.deepEqual(sent('POST /awareness'), [
    { reflect: true, expected_revision: 'new' }, { reflect: false, expected_revision: 'enabled' },
  ]);
  assert.equal(field.checked, false);
  assert.equal(questions.length, 2);
});

test('An unknown reflection choice prevents turning on folder checks while still allowing a stop', async () => {
  for (const enabled of [false, true]) {
    const { get, show, sent } = await openApp({
      'GET /awareness': awarenessReport({ reflect: null, enabled }),
      'POST /awareness': awarenessReport({ enabled: false }, { background_eligible: false }),
    });
    await show('awareness');
    const field = get('aw-on');
    assert.equal(field.disabled, !enabled);
    if (enabled) {
      field.checked = false;
      await field.onchange({ target: field });
      assert.deepEqual(sent('POST /awareness'), [{ enabled: false }]);
    }
  }
});

test('Review Awareness during setup opens the choices without starting work', async () => {
  const { get, show, sent } = await openApp({
    'GET /sources': { about: {}, computer: {}, documents: {}, calendar: {}, email: {} },
    'GET /awareness': awarenessReport(),
  });
  await show('onboarding');
  get('ob-level').onclick();
  await settle();
  assert.equal(get('v-awareness').hidden, false);
  assert.equal(get('aw-level-off').checked, true);
  assert.equal(get('aw-level-suggest').disabled, true);
  assert.equal(sent('POST /awareness').length, 0);
  assert.equal(sent('POST /onboarded').length, 0);
});

test('Re-enabling folder checks cannot revive dormant automatic file changes', async () => {
  const before = awarenessReport({ enabled: false, proactive: 'takeover' }, { background_eligible: false });
  const { get, show, sent } = await openApp({
    'GET /awareness': before, 'POST /awareness': awarenessReport(),
  });
  await show('awareness');
  assert.equal(get('aw-level-takeover').disabled, true);
  const folder = get('aw-on');
  folder.checked = true;
  await folder.onchange({ target: folder });
  assert.deepEqual(sent('POST /awareness'), [{ enabled: true, proactive: 'off' }]);
  assert.equal(get('aw-level-off').checked, true);
});

test('Disabling working-folder Awareness preserves independent task suggestions', async () => {
  const suggestions = { proactive: 'suggest', sources: ['tasks'] };
  const { get, show, sent } = await openApp({
    'GET /awareness': awarenessReport(suggestions),
    'POST /awareness': awarenessReport({ ...suggestions, enabled: false }, { background_eligible: false }),
  });
  await show('awareness');
  const folder = get('aw-on');
  folder.checked = false;
  await folder.onchange({ target: folder });
  assert.deepEqual(sent('POST /awareness'), [{ enabled: false }]);
  assert.equal(get('aw-level-suggest').checked, true);
  assert.equal(get('aw-source-tasks').checked, true);
});

test('Resuming from Conversation requires one fresh choice about background memory sharing', async () => {
  let paused = true, accept = false;
  const questions = [];
  const { get, sent } = await openApp({
    'GET /state': () => ({ name: 'Pip', paused, mode: 'ask', onboarded: true, model_ready: true, usage: {} }),
    'GET /awareness': () => awarenessReport({ settings_revision: 'current' }, { paused, background_eligible: !paused }),
    'POST /pause': () => { paused = false; return { paused }; },
  }, { confirm: question => { questions.push(question); return accept; } });
  const button = get('thread').button('Resume');
  await button.onclick();
  assert.equal(questions.length, 1);
  for (const detail of [/file/i, /folder/i, /branch/i, /memories/i, /model/i, /paid/i]) assert.match(questions[0], detail);
  assert.deepEqual(sent('POST /pause'), []);
  assert.equal(button.disabled, false);
  accept = true;
  await button.onclick();
  assert.equal(questions.length, 2);
  assert.deepEqual(sent('POST /pause'), [{ paused: false, expected_revision: 'current' }]);
  assert.doesNotMatch(get('thread').textContent, /background work is paused/i);
});

test('Conversation keeps background work paused when the current sharing preference is unknown', async () => {
  for (const result of [{ error: 'offline' }, awarenessReport({ reflect: null }, { paused: true, background_eligible: false })]) {
    const { get, sent } = await openApp({
      'GET /state': { name: 'Pip', paused: true, mode: 'ask', onboarded: true, model_ready: true, usage: {} },
      'GET /awareness': result,
      'POST /pause': { paused: false },
    });
    const button = get('thread').button('Resume');
    await button.onclick();
    assert.deepEqual(sent('POST /pause'), []);
    assert.match(get('thread').querySelector('.paused').textContent, /could not|couldn’t|try again/i);
    assert.equal(button.disabled, false);
  }
});

test('Resuming from Awareness rechecks changes from another window and includes the reviewed revision', async () => {
  let paused = true, reflect = false;
  const questions = [];
  const { get, show, sent } = await openApp({
    'GET /state': () => ({ name: 'Pip', paused, mode: 'ask', onboarded: true, model_ready: true, usage: {} }),
    'GET /awareness': () => awarenessReport({ reflect, settings_revision: reflect ? 'new' : 'old' }, {
      paused, reflection_enabled: reflect, background_eligible: !paused,
    }),
    'POST /pause': () => { paused = false; return { paused }; },
  }, { confirm: question => { questions.push(question); return true; } });
  await show('awareness');
  const field = get('aw-pause');
  reflect = true;
  field.checked = false;
  await field.onchange({ target: field });
  assert.deepEqual(sent('POST /pause'), []);
  assert.equal(field.checked, true);
  assert.equal(get('aw-reflect').checked, true);
  assert.match(get('aw-failure').textContent, /settings changed/i);
  field.checked = false;
  await field.onchange({ target: field });
  assert.equal(questions.length, 1);
  assert.deepEqual(sent('POST /pause'), [{ paused: false, expected_revision: 'new' }]);
  assert.equal(field.checked, false);
});

test('Resuming without active sharing starts work without an irrelevant model prompt', async () => {
  for (const [enabled, reflect] of [[true, false], [false, true]]) {
    let paused = true;
    const questions = [];
    const { get, sent } = await openApp({
      'GET /state': () => ({ name: 'Pip', paused, mode: 'ask', onboarded: true, model_ready: true, usage: {} }),
      'GET /awareness': () => awarenessReport({ enabled, reflect }, {
        paused, reflection_enabled: reflect, background_eligible: enabled && !paused,
      }),
      'POST /pause': () => { paused = false; return { paused }; },
    }, { confirm: question => { questions.push(question); return false; } });
    await get('thread').button('Resume').onclick();
    assert.deepEqual(questions, []);
    assert.deepEqual(sent('POST /pause'), [{ paused: false }]);
  }
});

test('A paused service is confirmed by a fresh readback and does not look like a successful scan', async () => {
  let paused = false;
  const { get, show, sent } = await openApp({
    'GET /state': () => ({ name: 'Pip', paused, mode: 'ask', onboarded: true, model_ready: true, usage: {} }),
    'GET /awareness': () => awarenessReport({}, { paused, background_eligible: !paused }),
    'POST /pause': () => { paused = true; return { paused }; },
  });
  await show('awareness');
  const field = get('aw-pause');
  field.checked = true;
  await field.onchange({ target: field });
  assert.deepEqual(sent('POST /pause'), [{ paused: true }]);
  assert.equal(get('aw-pause').checked, true);
  assert.match(get('aw-ws').textContent, /paused/i);
  assert.match(get('aw-evidence').textContent, /partial/i);
  assert.equal(sent('POST /awareness').length, 0);
});

test('Ambiguous clear responses do not report deletion or continue showing private records', async () => {
  const { get, show } = await openApp({
    'GET /awareness': awarenessReport({ journal: [{ path: 'old.txt', ts: 50 }] }),
    'DELETE /awareness': { removed: 8 },
  });
  await show('awareness');
  await get('aw-clear').onclick();
  assert.doesNotMatch(get('aw-status').textContent, /Cleared/);
  assert.match(get('aw-failure').textContent, /confirm/i);
  assert.equal(get('aw-clear').disabled, true);
  assert.doesNotMatch(get('aw-journal').textContent, /old\.txt/);
});

test('returning to setup after a rename preserves feedback about the last save', async () => {
  const persona = { name: 'Pip', text: 'Brief', is_default: false };
  const { get, show } = await openApp({
    'GET /persona': persona, 'POST /persona': { ...persona, name: 'Wren' },
    'GET /sources': { about: { saved: 1 }, computer: {}, documents: {}, calendar: {}, email: {} },
    'GET /awareness': { proactive: 'off' },
    'POST /sources/about': { saved: ['work'] },
  });
  await show('onboarding');
  get('ab-work').value = 'I study birds.';
  await get('ob-about-form').onsubmit(submit);
  await settle();
  assert.equal(get('ab-saved').textContent, 'Saved to memory');
  await show('settings');
  get('s-name').value = 'Wren';
  await get('s-persona-save').onclick();
  await show('onboarding');
  assert.ok(get('ob-model-st').textContent.includes('Wren'));
  assert.equal(get('ab-saved').textContent, 'Saved to memory');
});

test('an office change refreshes the name while a reply is still running', async () => {
  const routes = {};
  const { get } = await openApp(routes);
  let finish;
  const event = new TextEncoder().encode([
    { type: 'session', id: 'one' },
    { type: 'waiting', waiting: [
      { id: 1, text: 'Ask Pip about Heron', when: 'now' }, { id: 2, text: 'Next', when: 'next' },
      { id: 3, text: 'Keep this', held: true },
    ] },
    { type: 'office_changed' },
  ].map(e => 'data: ' + JSON.stringify(e) + '\n\n').join(''));
  let pending = true;
  const read = () => {
    if (!pending) return new Promise(resolve => { finish = resolve; });
    pending = false;
    return { done: false, value: event };
  };
  routes['GET /state'] = { name: 'Wren', onboarded: true, model_ready: true, usage: {} };
  routes['POST /chat'] = { ok: true, body: { getReader: () => ({ read }) } };
  get('input').value = 'What is on my list?';
  get('send').onsubmit(submit);
  await settle();
  assert.equal(get('agent-name').textContent, 'Wren');
  assert.match(get('hint').textContent, /Wren/);
  assert.match(get('undo').title, /Wren changed/);
  assert.deepEqual(get('waits').querySelectorAll('small').map(n => n.textContent),
    ['Wren reads this at its next step', 'Wren answers this after its reply', 'Not sent: the reply it waited for ended early']);
  assert.equal(get('waits').querySelector('p').textContent, 'Ask Pip about Heron');
  assert.equal(get('go').textContent, 'Stop');
  finish({ done: true });
  await settle();
});

test('a late read cannot restore an older personality or discard a local edit', async () => {
  let finish;
  const routes = { 'GET /persona': () => new Promise(resolve => { finish = resolve; }) };
  const { get, show } = await openApp(routes);
  await show('settings');
  routes['GET /persona'] = { name: 'Finch', text: 'New', is_default: false };
  await show('settings');
  get('s-persona').value = 'My edit';
  finish({ name: 'Pip', text: 'Old', is_default: true });
  await settle();
  assert.equal(get('s-name').value, 'Finch');
  assert.equal(get('s-persona').value, 'My edit');
  routes['GET /persona'] = { error: 'Offline' };
  await show('settings');
  routes['GET /persona'] = { name: 'Finch', text: 'New', is_default: false };
  await get('s-persona-retry').onclick();
  assert.equal(get('s-persona').value, 'My edit');
  assert.ok(!get('s-persona-save').disabled);
  routes['GET /persona'] = { name: 'Finch', text: 'Edited elsewhere', is_default: false };
  await show('settings');
  assert.equal(get('s-persona').value, 'My edit');
  assert.ok(get('s-persona-save').disabled);
  assert.ok(!get('s-persona-retry').hidden);
  await get('s-persona-retry').onclick();
  assert.equal(get('s-persona').value, 'Edited elsewhere');
});

test('a failed settings load prevents accidental saves but leaves personality available', async () => {
  const routes = { 'GET /settings': { error: 'Settings offline' }, 'GET /persona': { name: 'Pip', text: 'Brief', is_default: true } };
  const { get, show, sent } = await openApp(routes);
  await show('settings');
  assert.match(get('s-err').textContent, /Settings offline/);
  assert.ok(get('s-save').disabled);
  await get('settings').onsubmit(submit);
  assert.equal(sent('POST /settings').length, 0);
  get('s-persona').value = 'Pending edits';
  routes['GET /settings'] = { mcp: [], daemon_mode: 'ask' };
  await get('s-retry').onclick();
  assert.ok(!get('s-save').disabled);
  assert.equal(get('s-persona').value, 'Pending edits');
});

const proposal = { id: 'h7', title: 'Three requests', prompt: 'Plan my week' };

test('a saved suggestion keeps an accurate receipt when its schedule is turned on', async () => {
  const saved = { id: 9, prompt: proposal.prompt, enabled: false, cron: '0 9 * * *', allow: '' };
  const routes = {
    'GET /habits': { open: [proposal] },
    'GET /schedules': [],
    'POST /habits/h7/confirm': { id: proposal.id, status: 'confirmed', schedule_id: 9 },
    'POST /schedules/9': { ok: true },
  };
  const { get, show, sent } = await openApp(routes);
  await show('reminders');
  routes['GET /habits'] = { open: [] };
  routes['GET /schedules'] = [saved];
  await get('inbox-list').button('Confirm').onclick();
  assert.match(get('habit-status').textContent, /saved/i);
  assert.deepEqual(sent('POST /schedules/9'), []);
  routes['GET /schedules'] = [{ ...saved, enabled: true }];
  await get('rem-list').button('Turn on').onclick();
  assert.deepEqual(sent('POST /schedules/9'), [{ enabled: true }]);
  assert.equal(sent('POST /habits/h7/confirm').length, 1);
  assert.match(get('rem-list').textContent, /Plan my week/);
  assert.doesNotMatch(get('rem-list').textContent, /Turn on/);
  assert.doesNotMatch(get('habit-status').textContent, /\boff\b/i);
});

test('a stale list cannot bring back a dismissed proposal', async () => {
  let finish;
  const routes = { 'GET /habits': { open: [proposal] }, 'POST /habits/h7/dismiss': { id: proposal.id, status: 'dismissed' } };
  const { get, show } = await openApp(routes);
  await show('reminders');
  routes['GET /habits'] = () => new Promise(resolve => { finish = resolve; });
  await show('reminders');
  routes['GET /habits'] = { open: [] };
  await get('inbox-list').button('Dismiss').onclick();
  finish({ open: [proposal] });
  await settle();
  assert.doesNotMatch(get('inbox-list').textContent, /Plan my week/);
});

test('unavailable habits show a retry alongside delivered messages', async () => {
  const routes = { 'GET /inbox': [{ title: 'Weekly report', body: 'Done', read: true }], 'GET /habits': { error: 'Offline' } };
  const { get, show } = await openApp(routes);
  await show('reminders');
  const inbox = get('inbox-list');
  assert.match(inbox.textContent, /Weekly report/);
  assert.match(inbox.textContent, /Offline/);
  routes['GET /habits'] = { open: [proposal] };
  await inbox.button('Try again').onclick();
  assert.match(inbox.textContent, /Plan my week/);
  assert.doesNotMatch(inbox.textContent, /Offline/);
});

for (const [action, status] of [['Confirm', 'confirmed'], ['Dismiss', 'dismissed']]) {
  test(action + ' shows the error, permits a retry and never repeats a successful write', async () => {
    let finish;
    const key = 'POST /habits/h7/' + action.toLowerCase();
    const routes = { 'GET /habits': { open: [proposal] }, [key]: () => new Promise(resolve => { finish = resolve; }) };
    const { get, show, sent } = await openApp(routes);
    await show('reminders');
    const inbox = get('inbox-list'), pending = inbox.button(action).onclick();
    assert.ok(inbox.button('Confirm').disabled && inbox.button('Dismiss').disabled);
    finish({ error: 'Try later' });
    await pending;
    assert.match(inbox.textContent, /Try later/);
    assert.ok(!inbox.button(action).disabled);
    routes[key] = { id: proposal.id, status, schedule_id: action === 'Confirm' ? 9 : null };
    routes['GET /habits'] = { error: 'Refresh failed' };
    await inbox.button(action).onclick();
    assert.match(inbox.textContent, /Refresh failed/);
    routes['GET /habits'] = { open: [] };
    await inbox.button('Try again').onclick();
    assert.equal(sent(key).length, 2);
    assert.equal(sent('POST /schedules/9').length, 0);
  });
}

test('a failed turn off keeps the warning and checking the mode does not repeat the change', async () => {
  const state = { name: 'Kestrel', mode: 'ask', onboarded: true, model_ready: true, usage: {},
    unrestricted: true, unrestricted_mode: { active: true, expires_at: 1999999999 } };
  const routes = { 'GET /state': state, 'POST /unrestricted': { error: 'No response' } };
  const { get, sent } = await openApp(routes);
  assert.equal(get('unrestricted').hidden, false);
  assert.match(get('unrestricted-until').textContent, /Scheduled to end/);
  await get('unrestricted-off').onclick();
  assert.equal(get('unrestricted').hidden, false);
  assert.equal(get('mode-problem').hidden, false);
  assert.match(get('mode-error').textContent, /No response/);
  routes['GET /state'] = {};
  await get('mode-refresh').onclick();
  assert.equal(get('unrestricted').hidden, false);
  assert.match(get('mode-error').textContent, /Check the connection/);
  routes['GET /state'] = { ...state, unrestricted: false, unrestricted_mode: { active: false, expired: true } };
  await get('mode-refresh').onclick();
  assert.equal(get('unrestricted').hidden, true);
  assert.equal(get('mode-problem').hidden, true);
  assert.equal(get('unrestricted-until').textContent, '');
  assert.deepEqual(sent('POST /unrestricted'), [{ on: false }]);
});

test('a previously supported server never shows a fabricated expiry time', async () => {
  const state = { name: 'Kestrel', mode: 'ask', onboarded: true, model_ready: true, usage: {}, unrestricted: true };
  const { get, sent } = await openApp({ 'GET /state': state, 'POST /mode': { error: 'Try later.' } });
  assert.equal(get('unrestricted-until').textContent, '');
  await get('modes').onclick({ target: { dataset: { mode: 'readonly' } } });
  assert.deepEqual(sent('POST /mode'), [{ mode: 'readonly' }]);
  assert.equal(get('unrestricted').hidden, false);
  assert.match(get('mode-error').textContent, /Try later/);
});

for (const { view, url, toggle, box, prefix, data } of [
  { view: 'followups', url: '/follow-ups', toggle: 'fu-mail', box: 'fu-theirs', prefix: 'fu',
    data: { mail: true, can_read_mail: true, wait_days: 3, open: [{ id: 'a', what: 'Confirm the date', who: 'Sam',
      side: 'theirs', at: 7, place: 'Call', quote: 'This week', draft: 'Which day?' }], closed: [] } },
  { view: 'bills', url: '/bills', toggle: 'bl-on', box: 'bl-subs', prefix: 'bl',
    data: { on: true, can_read_mail: true, days: 3, a_month: [], bills: [{ id: 'a', name: 'Lights',
      subscription: true, events: [], address: 'office', draft: 'Please cancel.' }] } },
]) {
  test(view + ' keeps the last confirmed switch if both the save and refresh fail', async () => {
    const routes = { ['GET ' + url]: data };
    const { show, get, sent } = await openApp(routes);
    await show(view);
    const checkbox = get(toggle);
    assert.equal(checkbox.checked, true);
    routes['POST ' + url] = { error: 'Did not save.' };
    routes['GET ' + url] = { error: 'Offline.' };
    checkbox.checked = false;
    await checkbox.onchange({target: checkbox});
    await settle();
    assert.equal(checkbox.checked, true);
    assert.match(get(prefix + '-err').textContent, /Did not save/);
    assert.match(get(prefix + '-err').textContent, /Offline/);
    assert.equal(checkbox.disabled, false);
    assert.equal(sent('POST ' + url).length, 1);
    routes['POST ' + url] = { ...data, mail: false, on: false };
    checkbox.checked = false;
    await checkbox.onchange({target: checkbox});
    assert.equal(checkbox.checked, false);
    assert.equal(get(prefix + '-err').textContent, '');
  });

  test(view + ' keeps a typed edit if another draft fails or finishes late', async () => {
    const write = 'POST ' + url + '/a/draft';
    const routes = { ['GET ' + url]: data, [write]: { error: 'Try again' } };
    const { show, get } = await openApp(routes);
    await show(view);
    const field = () => get(box).querySelectorAll('textarea')[0];
    const type = words => { field().value = words; field().oninput(); };
    const another = () => get(box).querySelectorAll('button').find(b => b.textContent === 'Write another').onclick();
    type('Keep this version');
    await another();
    assert.match(get(box).textContent, /Try again/);
    await show(view);
    assert.equal(field().value, 'Keep this version');

    let finish;
    routes[write] = () => new Promise(resolve => { finish = resolve; });
    const pending = another();
    await settle();
    type('Also change the date');
    finish({});
    await pending;
    assert.equal(field().value, 'Also change the date');

    routes[write] = {};
    routes['GET ' + url] = { error: 'Cannot refresh' };
    await another();
    routes['GET ' + url] = data;
    await show(view);
    assert.equal(field().value, 'Also change the date');
    await another();
    assert.equal(field().value, view === 'bills' ? 'Please cancel.' : 'Which day?');
  });
}
test('a statement is added with its password, and a month shows its payments', async () => {
  const empty = { on: false, can_read_mail: false, days: 3, a_month: [], bills: [], statements: { accounts: [], in_chat: false, problem: null } };
  const account = { id: 'a1', name: 'GCash', currency: 'PHP', from: '2026-05-01', to: '2026-05-27', unsure: 1, months: [{ month: '2026-05', money_in: 500000, money_out: 9900, rows: 2 }] };
  const routes = { 'GET /bills': empty, 'POST /statements': { error: 'That password doesn’t open this file.' },
    'GET /statements/a1/2026-05': { rows: [{ day: '2026-05-27', cents: -9900, balance: 1, what: 'Load <b>', sure: true }] } };
  class FileReader { readAsDataURL() { this.result = 'data:application/pdf;base64,JVBERg=='; this.onload(); } }
  const { show, get, sent } = await openApp(routes, { FileReader });
  await show('bills');
  await get('st-add').onclick();
  assert.match(get('st-err').textContent, /Choose a statement/);
  get('st-file').files = [{ name: 'history.pdf' }];
  get('st-password').value = 'delacruz0002';
  await get('st-add').onclick();
  assert.match(get('st-err').textContent, /doesn’t open/);
  assert.equal(get('st-password').value, 'delacruz0002');
  routes['POST /statements'] = { ...empty, statements: { accounts: [account], in_chat: false, problem: null }, added: { account: 'GCash', added: 2, known: 0, skipped: 0, adds_up: true } };
  await get('st-add').onclick();
  assert.deepEqual(sent('POST /statements').at(-1), { data: 'JVBERg==', file: 'history.pdf', password: 'delacruz0002', account: '' });
  assert.equal(get('st-password').value, '');
  assert.match(get('st-note').textContent, /Added 2 payments to GCash. The balances add up/);
  const month = get('st-accounts').querySelectorAll('details')[0];
  month.open = true;
  await month.ontoggle();
  assert.match(get('st-accounts').textContent, /5,000.00 in/);
  assert.match(get('st-accounts').textContent, /out .*99.00, Load <b>/);
});
test('locked statements from the mail are opened with a password that is sent once', async () => {
  const mail = { on: false, ready: true, looked_at: 0, note: '', waiting: [], left: [] };
  const page = (m, more) => ({ on: false, can_read_mail: true, days: 3, a_month: [], bills: [], statements: { accounts: [], in_chat: false, problem: null, mail: { ...mail, ...m } }, ...more });
  const waiting = [{ bank: 'GCash', files: 3, at: 1767200000 }], left = [{ id: 'f1', bank: 'BPI', at: 1767100000, why: 'Not a <b>statement.' }];
  const routes = { 'GET /apps': { apps: [], vault: true }, 'GET /plugins': { installed: [], offered: [], suggested: [] }, 'GET /bills': page({}), 'POST /bills': page({ on: true, waiting, left }), 'POST /statement-mail': { error: 'That password opens none of these files.' }, 'DELETE /statement-mail/f1': page({ on: true, waiting }) };
  const { show, get, sent } = await openApp(routes);
  await show('plugins');
  get('st-mail').checked = true;
  await get('st-mail').onchange({ target: get('st-mail') });
  assert.deepEqual(sent('POST /bills').at(-1), { statements_mail: true });
  assert.match(get('st-waiting').textContent, /GCash: 3 statements locked/);
  assert.match(get('st-left-list').textContent, /BPI, .*: Not a <b>statement\./);
  const form = () => get('st-waiting').querySelectorAll('form')[0], press = () => form().onsubmit({ preventDefault() {} });
  form().querySelector('input').value = 'delacruz0002';
  await press();
  assert.match(get('st-waiting').textContent, /opens none/);
  routes['POST /statement-mail'] = page({ on: true }, { opened: { files: 2, payments: 28, left: 0, wrong: 1, more: 0 } });
  await press();
  assert.deepEqual(sent('POST /statement-mail').at(-1), { bank: 'GCash', password: 'delacruz0002' });
  assert.match(get('st-mail-note').textContent, /Opened 2 statements from GCash and added 28 payments\. 1 file needs another password\./);
  assert.equal(get('st-waiting').textContent, '');
  routes['GET /bills'] = page({ on: true, waiting });
  await show('bills');
  assert.match(get('st-from').textContent, /3 statements need their password/);
  get('st-open').onclick();
  assert.equal(get('v-plugins').hidden, false);
});
const permission = setting => ({ name: 'shell', about: 'Run a command', setting, always_safe: false });

test('a rejected permission restores the last saved value and explains why', async () => {
  const routes = { 'GET /tools': [permission('ask')], 'POST /tools/shell': { error: 'Save failed' } };
  const { get, show, sent } = await openApp(routes);
  await show('settings');
  const panel = get('s-tools');
  const pick = panel.querySelector('select');
  pick.value = 'never';
  await pick.onchange();
  assert.equal(pick.value, 'ask');
  assert.match(panel.textContent, /Save failed/);
  assert.ok(!pick.disabled);
  routes['POST /tools/shell'] = permission('never');
  pick.value = 'never';
  await pick.onchange();
  assert.equal(pick.value, 'never');
  assert.doesNotMatch(panel.textContent, /Save failed/);
  assert.equal(sent('POST /tools/shell').length, 2);
});

test('a tool setting follows the confirmed choice and rejects a receipt for another tool', async () => {
  const routes = { 'GET /tools': [permission('allow')], 'POST /tools/shell': permission('ask') };
  const { get, show } = await openApp(routes);
  await show('settings');
  const panel = get('s-tools');
  const pick = panel.querySelector('select');
  pick.value = 'never';
  await pick.onchange();
  assert.equal(pick.value, 'ask');
  assert.match(panel.textContent, /differs/);
  routes['POST /tools/shell'] = { name: 'other', setting: 'never' };
  pick.value = 'never';
  await pick.onchange();
  assert.equal(pick.value, 'ask');
  assert.match(panel.textContent, /confirm/);
});

test('reopening Settings waits for a permission save and blocks duplicate changes', async () => {
  let finish;
  const routes = {
    'GET /tools': [permission('ask')],
    'POST /tools/shell': () => new Promise(resolve => { finish = resolve; }),
  };
  const { get, sent, show } = await openApp(routes);
  await show('settings');
  const panel = get('s-tools');
  const pick = panel.querySelector('select');
  pick.value = 'never';
  const pending = pick.onchange();
  assert.ok(pick.disabled);
  await pick.onchange();
  assert.equal(sent('POST /tools/shell').length, 1);
  await show('settings');
  assert.equal(sent('GET /tools').length, 1);
  routes['GET /tools'] = [permission('never')];
  finish(permission('never'));
  await pending;
  await settle();
  assert.equal(sent('GET /tools').length, 2);
  assert.equal(panel.querySelector('select').value, 'never');
});

test('retrying a failed tool list replaces old choices and ignores a late response', async () => {
  let late;
  const routes = { 'GET /tools': () => new Promise(resolve => { late = resolve; }) };
  const { get, show } = await openApp(routes);
  await show('settings');
  const panel = get('s-tools');
  routes['GET /tools'] = { error: 'Connection lost' };
  await show('settings');
  assert.match(panel.textContent, /Connection lost/);
  assert.equal(panel.querySelectorAll('select').length, 0);
  routes['GET /tools'] = [permission('never')];
  await panel.button('Retry tool settings').onclick();
  late([permission('allow')]);
  await settle();
  assert.equal(panel.querySelectorAll('select').length, 1);
  assert.equal(panel.querySelector('select').value, 'never');
  assert.doesNotMatch(panel.textContent, /Connection lost/);
});

const chatList = ['A', 'B'].map(id => ({ id, title: 'Chat ' + id, messages: 1, updated_at: 1 }));
const transcript = title => ({ title, messages: [{ role: 'user', content: title + ' question' }] });

for (const [kind, reopen] of [['team', false], ['failed', false], ['team', true], ['failed', true]]) {
  test('chat selection survives a late ' + kind + ' response' + (reopen ? ' after reopening' : ''), async () => {
    let finish;
    const pending = () => new Promise(resolve => { finish = resolve; });
    const routes = {
      'GET /sessions': chatList,
      'GET /sessions/A': kind === 'team' ? { ...transcript('Old'), team: true } : pending,
      'GET /teams/A': pending,
      'GET /sessions/B': transcript('Second'),
      'POST /chat': { error: 'Offline' },
    };
    const { get, sent } = await openApp(routes);
    const open = id => get('sessions').button('Chat ' + id).onclick();
    const first = open('A');
    await settle();
    assert.equal(typeof finish, 'function');
    await open('B');
    if (reopen) {
      routes['GET /sessions/A'] = { ...transcript('Latest'), team: true };
      routes['GET /teams/A'] = { seq: 2, members: [], tasks: [] };
      await open('A');
    }
    const expected = reopen ? 'Latest' : 'Second';
    assert.equal(get('title').textContent, expected);
    finish(kind === 'team' ? { seq: 1, members: [], tasks: [] } : { error: 'Unavailable' });
    await first;
    await settle();
    assert.equal(get('title').textContent, expected);
    assert.equal(get('thread').textContent, expected + ' question');
    get('input').value = 'Continue';
    get('send').onsubmit(submit);
    await settle();
    assert.equal(sent('POST /chat')[0].session_id, reopen ? 'A' : 'B');
  });
}

test('chat selection holds Send until the next history is loaded', async () => {
  let finish;
  const { get, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': transcript('First'),
    'GET /sessions/B': () => new Promise(resolve => { finish = resolve; }),
  });
  await get('sessions').button('Chat A').onclick();
  const next = get('sessions').button('Chat B').onclick();
  get('input').value = 'Follow up';
  get('send').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat'), []);
  finish(transcript('Second'));
  await next;
  assert.equal(get('input').value, 'Follow up');
  get('send').onsubmit(submit);
  await settle();
  assert.equal(sent('POST /chat')[0].session_id, 'B');
});

test('chat selection survives a late team stream refresh', async () => {
  let finish, requests = 0;
  const { get } = await openApp({
    'GET /sessions': chatList,
    'GET /sessions/A': { ...transcript('First'), team: true, busy: true },
    'GET /sessions/B': transcript('Second'),
    'GET /events': { ok: true },
    'GET /teams/A': () => ++requests === 1 ? { members: [], tasks: [], busy: true } : new Promise(resolve => { finish = resolve; }),
  });
  await get('sessions').button('Chat A').onclick();
  await settle();
  assert.equal(typeof finish, 'function');
  await get('sessions').button('Chat B').onclick();
  finish({ members: [], tasks: [], busy: false });
  await settle();
  assert.equal(get('thread').textContent, 'Second question');
  assert.equal(get('title').textContent, 'Second');
});

test('chat attachments stay with the composer that selected them', async () => {
  const reads = [];
  class FileReader {
    readAsDataURL() { reads.push(() => { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }); }
  }
  const { get, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': transcript('First'), 'GET /sessions/B': transcript('Second'),
  }, { FileReader });
  const choose = name => get('files').onchange({ target: { files: [{ name, type: 'text/plain', size: 1 }] } });
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  choose('old.txt');
  await open('B');
  await open('A');
  choose('older.txt');
  get('new').onclick();
  choose('here.txt');
  reads[2]();
  await settle();
  assert.match(get('shares').textContent, /here\.txt/);
  reads[0]();
  reads[1]();
  await settle();
  get('input').value = 'Only this file';
  get('send').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat')[0].attachments.map(item => item.name), ['here.txt']);
});

async function pendingChatSetup(mode) {
  let finish;
  const pending = () => new Promise(resolve => { finish = resolve; });
  const { get, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': transcript('Selected'),
    'GET /agents/heron/work': { harnesses: [{ id: 'local', name: 'Local' }] },
    'POST /sessions': pending, 'POST /copies': pending,
    'POST /sessions/setup/work': {}, 'POST /sessions/A/work': {}, 'POST /chat': { error: 'Offline' },
  });
  if (mode === 'copy') {
    const choice = get('thread').querySelector('.owncopy').querySelector('input');
    choice.checked = true;
    choice.onchange();
  } else {
    await get('work').onclick();
    const form = get('sheet-in').querySelector('form');
    form.querySelector('select').value = 'local';
    await form.onsubmit(submit);
  }
  get('input').value = 'Start in a fresh session';
  get('send').onsubmit(submit);
  assert.equal(typeof finish, 'function');
  return { get, sent, finish };
}

for (const mode of ['copy', 'work']) {
  const created = mode === 'copy' ? { session_id: 'setup', title: 'Fresh' } : { id: 'setup' };
  test('chat setup accepts one submit while creating a ' + mode + ' session', async () => {
    const { get, sent, finish } = await pendingChatSetup(mode);
    get('input').value = 'A separate question';
    get('send').onsubmit(submit);
    assert.equal(sent(mode === 'copy' ? 'POST /copies' : 'POST /sessions').length, 1);
    finish(created);
    await settle();
    assert.deepEqual(sent('POST /chat'), [{ session_id: 'setup', message: 'Start in a fresh session', attachments: [] }]);
    assert.equal(get('input').value, 'A separate question');
    assert.equal(get('go').disabled, false);
  });

  test('chat setup sends to the created ' + mode + ' session when still selected', async () => {
    const { sent, finish } = await pendingChatSetup(mode);
    finish(created);
    await settle();
    if (mode === 'work') assert.deepEqual(sent('POST /sessions/setup/work'), [{ harness: 'local', check: null }]);
    assert.deepEqual(sent('POST /chat'), [{ session_id: 'setup', message: 'Start in a fresh session', attachments: [] }]);
  });

  test('chat setup does not redirect a delayed ' + mode + ' to another conversation', async () => {
    const { get, sent, finish } = await pendingChatSetup(mode);
    await get('sessions').button('Chat A').onclick();
    get('input').value = 'Newer draft';
    finish(created);
    await settle();
    assert.deepEqual(sent('POST /sessions/A/work'), []);
    assert.deepEqual(sent('POST /chat'), []);
    assert.equal(get('title').textContent, 'Selected');
    assert.equal(get('input').value, 'Newer draft');
  });
}

test('chat setup ignores copy errors after a new conversation starts', async () => {
  const { get, finish } = await pendingChatSetup('copy');
  get('new').onclick();
  get('input').value = 'New request';
  finish({ error: 'Old copy failed' });
  await settle();
  assert.equal(get('input').value, 'New request');
  assert.doesNotMatch(get('hint').textContent, /Old copy failed/);
});

test('chat setup keeps a newer draft and lets me recover a failed request in this conversation', async () => {
  const { get, sent, finish } = await pendingChatSetup('work');
  get('input').value = 'Next draft';
  finish({ error: 'Setup refused' });
  await settle();
  assert.equal(get('input').value, 'Next draft');
  assert.match(get('hint').textContent, /Setup refused/);
  const restore = get('unsent').button('Restore draft');
  restore.onclick();
  assert.equal(get('input').value, 'Next draft');
  get('input').value = '';
  restore.onclick();
  assert.equal(get('input').value, 'Start in a fresh session');
  assert.equal(get('unsent').textContent, '');
  assert.equal(get('go').disabled, false);
  assert.deepEqual(sent('POST /chat'), []);
});

for (const team of [false, true]) {
  test('chat draft keeps newer attachments when a ' + (team ? 'team' : 'regular') + ' send fails', async () => {
    let finish;
    class FileReader {
      readAsDataURL() { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }
    }
    const { get, sent } = await openApp({
      'GET /sessions': chatList,
      'GET /sessions/A': { ...transcript('First'), team, busy: team },
      'GET /teams/A': { members: [], tasks: [], busy: true },
      'GET /events': () => new Promise(() => {}),
      'POST /chat': () => new Promise(resolve => { finish = resolve; }),
    }, { FileReader });
    const attach = async name => {
      get('files').onchange({ target: { files: [{ name, type: 'text/plain', size: 1 }] } });
      await settle();
    };
    await get('sessions').button('Chat A').onclick();
    get('input').value = 'First draft';
    await attach('first.txt');
    if (team) get('input').listeners.keydown({ ...submit, key: 'Enter' });
    else get('send').onsubmit(submit);
    assert.equal(typeof finish, 'function');
    get('input').value = 'Second draft';
    await attach('second.txt');
    finish({ error: 'Offline' });
    await settle();
    assert.equal(get('input').value, 'Second draft');
    assert.match(get('shares').textContent, /second\.txt/);
    assert.doesNotMatch(get('shares').textContent, /first\.txt/);
    get('shares').querySelector('button').onclick();
    get('input').value = '';
    get('unsent').button('Restore draft').onclick();
    assert.equal(get('input').value, 'First draft');
    assert.match(get('shares').textContent, /first\.txt/);
    assert.equal(sent('POST /chat').length, 1);
  });
}

for (const reopen of [false, true]) {
  test('chat actions ignore late Edit and Undo results after ' + (reopen ? 'reopening' : 'switching'), async () => {
    let takeBack, undo;
    const { get, sent } = await openApp({
      'GET /sessions': chatList,
      'GET /sessions/A': { ...transcript('First'), waiting: [{ id: 8, text: 'Old message', held: true }] },
      'GET /sessions/B': transcript('Second'),
      'DELETE /sessions/A/waiting/8': () => new Promise(resolve => { takeBack = resolve; }),
      'POST /undo': () => new Promise(resolve => { undo = resolve; }),
    });
    const open = id => get('sessions').button('Chat ' + id).onclick();
    await open('A');
    const edit = get('waits').button('Edit').onclick();
    const rollback = get('undo').onclick();
    await open('B');
    if (reopen) await open('A');
    get('input').value = 'Current draft';
    takeBack({ removed: { text: 'Old message' } });
    undo({ conflict: 'Older edit', checkpoint: 'c1' });
    await Promise.all([edit, rollback]);
    assert.equal(get('input').value, 'Current draft');
    assert.equal(get('thread').textContent, (reopen ? 'First' : 'Second') + ' question');
    assert.deepEqual(sent('POST /undo'), [{ session_id: 'A' }]);
    assert.deepEqual(sent('GET /sessions/B/waiting'), []);
  });
}

test('chat drafts keep failed messages in their own chat and require files to be reattached', async () => {
  class FileReader {
    readAsDataURL() { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }
  }
  const { get, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': transcript('First'), 'GET /sessions/B': transcript('Second'),
    'POST /chat': { error: 'Offline' },
  }, { FileReader });
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  get('input').value = 'For A only';
  get('files').onchange({ target: { files: [{ name: 'private.txt', type: 'text/plain', size: 1 }] } });
  await settle();
  get('send').onsubmit(submit);
  await settle();
  assert.equal(get('input').value, 'For A only');
  assert.match(get('shares').textContent, /private\.txt/);
  await open('B');
  assert.equal(get('input').value, '');
  assert.equal(get('unsent').textContent, '');
  assert.equal(get('shares').textContent, '');
  get('send').onsubmit(submit);
  assert.equal(sent('POST /chat').length, 1);
  get('input').value = 'For B only';
  get('new').onclick();
  assert.equal(get('input').value, '');
  get('input').value = 'Never assigned a session';
  await open('A');
  assert.equal(get('input').value, 'For A only');
  assert.equal(get('shares').textContent, '');
  assert.equal(get('reattach').hidden, false);
  assert.match(get('reattach').textContent, /reattach/i);
  get('send').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat')[1], { session_id: 'A', message: 'For A only', attachments: [] });
  await open('B');
  assert.equal(get('input').value, 'For B only');
  assert.equal(get('reattach').hidden, true);
  get('new').onclick();
  assert.equal(get('input').value, 'Never assigned a session');
});

test('chat drafts keep newer typing while opening and never expose earlier drafts in read-only chats', async () => {
  let finish;
  const routes = { 'GET /sessions': chatList, 'GET /sessions/A': transcript('First'), 'GET /sessions/B': transcript('Second') };
  const { get } = await openApp(routes);
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  get('input').value = 'Earlier in A';
  await open('B');
  routes['GET /sessions/A'] = () => new Promise(resolve => { finish = resolve; });
  const opening = open('A');
  get('input').value = 'Newer in A';
  finish(transcript('First'));
  await opening;
  assert.equal(get('input').value, 'Newer in A');
  assert.match(get('unsent').textContent, /Earlier in A/);
  routes['GET /sessions/B'] = { ...transcript('Scheduled'), origin: 'schedule' };
  await open('B');
  assert.equal(get('send').hidden, true);
  assert.equal(get('input').value, '');
  assert.equal(get('unsent').textContent, '');
  routes['GET /sessions/A'] = transcript('First');
  await open('A');
  assert.equal(get('input').value, 'Newer in A');
  get('input').value = '';
  get('unsent').button('Restore draft').onclick();
  assert.equal(get('input').value, 'Earlier in A');
  assert.equal(get('unsent').textContent, '');
});

test('a draft in a new conversation is kept until it is sent', async () => {
  const { get } = await openApp({ 'GET /sessions': chatList, 'GET /sessions/A': transcript('First') });
  get('input').value = 'Half a thought';
  get('new').onclick();
  assert.equal(get('input').value, 'Half a thought');
  await get('sessions').button('Chat A').onclick();
  assert.equal(get('input').value, '');
  get('input').value = 'For A';
  get('new').onclick();
  assert.equal(get('input').value, 'Half a thought');
  await get('sessions').button('Chat A').onclick();
  assert.equal(get('input').value, 'For A');
});

for (const when of ['before', 'during', 'after']) {
  test('chat drafts recover a removed waiting message when Edit finishes ' + when + ' reopening its chat', async () => {
    let finish, load;
    const routes = {
      'GET /sessions': chatList, 'GET /sessions/B': transcript('Second'),
      'GET /sessions/A': { ...transcript('First'), waiting: [{ id: 8, text: 'Queued for A', held: true }] },
      'DELETE /sessions/A/waiting/8': () => new Promise(resolve => { finish = resolve; }),
    };
    const { get, sent } = await openApp(routes);
    const open = id => get('sessions').button('Chat ' + id).onclick();
    await open('A');
    const previous = routes['GET /sessions/A'];
    const edit = get('waits').button('Edit').onclick();
    await open('B');
    get('input').value = 'For B';
    routes['GET /sessions/A'] = () => new Promise(resolve => { load = resolve; });
    const opening = when === 'before' ? null : open('A');
    if (when === 'after') { load(previous); await opening; }
    if (opening) get('input').value = 'Newer in A';
    finish({ removed: { text: 'Queued for A' } });
    await edit;
    if (!opening) {
      assert.equal(get('input').value, 'For B');
      assert.equal(get('unsent').textContent, '');
      routes['GET /sessions/A'] = transcript('First');
      await open('A');
    } else {
      if (when === 'during') { load(previous); await opening; }
      assert.equal(get('input').value, 'Newer in A');
      get('input').value = '';
      get('unsent').button('Restore draft').onclick();
    }
    assert.equal(get('waits').textContent, '');
    assert.equal(get('input').value, 'Queued for A');
    assert.equal(get('unsent').textContent, '');
    assert.equal(sent('DELETE /sessions/A/waiting/8').length, 1);
    assert.deepEqual(sent('POST /chat'), []);
  });
}

test('chat draft never mixes a rejected attachment with an incoming file', async () => {
  let finish, read;
  class FileReader {
    readAsDataURL() { read = () => { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }; }
  }
  const { get } = await openApp({ 'POST /chat': () => new Promise(resolve => { finish = resolve; }) }, { FileReader });
  const choose = name => get('files').onchange({ target: { files: [{ name, type: 'text/plain', size: 1 }] } });
  choose('earlier.txt');
  read();
  await settle();
  get('send').onsubmit(submit);
  choose('incoming.txt');
  finish({ error: 'Offline' });
  await settle();
  assert.match(get('shares').textContent, /^Reading 1 file/);
  read();
  await settle();
  assert.match(get('shares').textContent, /incoming\.txt/);
  assert.doesNotMatch(get('shares').textContent, /earlier\.txt/);
  assert.match(get('unsent').textContent, /earlier\.txt/);
  get('new').onclick();
  assert.match(get('unsent').textContent, /Reattach any files/);
});

test('chat actions ignore a late waiting list after reopening the same session', async () => {
  let finish;
  const routes = {
    'GET /sessions': chatList,
    'GET /sessions/A': { ...transcript('First'), waiting: [{ id: 8, text: 'Remove this', held: true }] },
    'GET /sessions/B': transcript('Second'),
    'GET /sessions/A/waiting': () => new Promise(resolve => { finish = resolve; }),
    'DELETE /sessions/A/waiting/8': {},
  };
  const { get } = await openApp(routes);
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  const remove = get('waits').button('Remove').onclick();
  await settle();
  assert.equal(typeof finish, 'function');
  await open('B');
  routes['GET /sessions/A'].waiting = [{ id: 9, text: 'New message', held: true }];
  await open('A');
  finish({ waiting: [] });
  await remove;
  assert.match(get('waits').textContent, /New message/);
});

test('chat actions restore the selected waiting message and keep Undo tied to its session', async () => {
  const { get, sent } = await openApp({
    'GET /sessions': chatList,
    'GET /sessions/A': { ...transcript('First'), waiting: [{ id: 8, text: 'Edit this', held: true }] },
    'GET /sessions/B': transcript('Second'),
    'GET /sessions/A/waiting': { waiting: [] },
    'DELETE /sessions/A/waiting/8': { removed: { text: 'Edit this' } },
    'POST /undo': { conflict: 'Newer changes', checkpoint: 'c1' },
  });
  await get('sessions').button('Chat A').onclick();
  await get('waits').button('Edit').onclick();
  assert.equal(get('input').value, 'Edit this');
  assert.equal(get('waits').textContent, '');
  await get('undo').onclick();
  const restore = get('thread').button('Restore anyway');
  await get('sessions').button('Chat B').onclick();
  restore.onclick();
  assert.deepEqual(sent('POST /undo'), [{ session_id: 'A' }]);
});

test('chat actions ignore a late rejected follow-up after the reply ends and I switch chats', async () => {
  let end, reject;
  const routes = {
    'GET /sessions': chatList, 'GET /sessions/A': transcript('First'), 'GET /sessions/B': transcript('Second'),
    'POST /chat': { ok: true, body: { getReader: () => ({ read: () => new Promise(resolve => { end = resolve; }) }) } },
  };
  const { get } = await openApp(routes);
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  get('input').value = 'Begin';
  get('send').onsubmit(submit);
  await settle();
  routes['POST /chat'] = () => new Promise(resolve => { reject = resolve; });
  get('input').value = 'Question for A';
  get('later').onclick();
  end({ done: true });
  await settle();
  await open('B');
  assert.equal(get('title').textContent, 'Second');
  get('input').value = 'Question for B';
  reject({ error: 'Late failure in A' });
  await settle();
  assert.equal(get('input').value, 'Question for B');
  assert.doesNotMatch(get('hint').textContent, /Late failure in A/);
  assert.equal(get('unsent').textContent, '');
  await open('A');
  assert.equal(get('input').value, 'Question for A');
  await open('B');
  assert.equal(get('input').value, 'Question for B');
});

test('chat drafts return late team failures to the original chat without reattaching files', async () => {
  let reject;
  class FileReader {
    readAsDataURL() { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }
  }
  const routes = {
    'GET /sessions': chatList, 'GET /sessions/B': transcript('Second'),
    'GET /sessions/A': { ...transcript('First'), team: true, busy: true },
    'GET /teams/A': { members: [], tasks: [], busy: true },
    'GET /events': () => new Promise(() => {}),
    'POST /chat': () => new Promise(resolve => { reject = resolve; }),
  };
  const { get, sent } = await openApp(routes, { FileReader });
  const open = id => get('sessions').button('Chat ' + id).onclick();
  await open('A');
  get('input').value = 'Team question';
  get('files').onchange({ target: { files: [{ name: 'team.txt', type: 'text/plain', size: 1 }] } });
  await settle();
  get('input').listeners.keydown({ ...submit, key: 'Enter' });
  assert.equal(typeof reject, 'function');
  await open('B');
  get('input').value = 'Draft for B';
  reject({ error: 'Team message refused' });
  await settle();
  assert.equal(get('input').value, 'Draft for B');
  assert.equal(get('shares').textContent, '');
  assert.equal(get('unsent').textContent, '');
  assert.doesNotMatch(get('hint').textContent, /Team message refused/);
  await open('A');
  assert.equal(get('input').value, 'Team question');
  assert.equal(get('shares').textContent, '');
  assert.equal(get('reattach').hidden, false);
  assert.equal(sent('POST /chat').length, 1);
});

test('opening a file citation checks the saved session and never flashes the cached quote', async () => {
  const source = { number: 1, mark: 7, name: 'terms.txt', place: 'line 1', quote: 'Old amount', path: 'private/terms.txt' };
  let answer;
  const routes = {
    'GET /sessions': [{ id: 'lease', title: 'Lease', messages: 1, updated_at: 1 }],
    'GET /sessions/lease': { title: 'Lease', messages: [{ role: 'assistant', content: 'Read [1].', sources: [source] }] },
    'POST /files/citation': () => new Promise(resolve => { answer = resolve; }),
  };
  const { get, sent } = await openApp(routes);
  await get('sessions').button('Lease').onclick();
  const open = get('thread').querySelector('.cited').querySelector('button');
  const box = get('sheet-in');
  open.onclick();
  assert.doesNotMatch(box.textContent, /Old amount|private/);
  assert.deepEqual(sent('POST /files/citation'), [{ session_id: 'lease', mark: 7 }]);
  answer({ status: 'moved', place: 'line 5', quote: 'Deposit 1800' });
  await settle();
  assert.match(box.textContent, /line 5/);
  assert.equal(box.querySelector('blockquote').textContent, 'Deposit 1800');
  open.onclick();
  answer({ status: 'unavailable', quote: 'Unsafe' });
  await settle();
  assert.doesNotMatch(box.textContent, /Unsafe|Old amount|Deposit 1800|private/);
  assert.match(box.textContent, /unavailable/i);
  open.onclick();
  get('sheet').close();
  answer({ status: 'current', quote: 'Late reply' });
  await settle();
  assert.doesNotMatch(box.textContent, /Late reply/);
});

async function appPicker(signIn, answer) {
  const pages = [], ticks = [];
  const tool = { id: 'manual', name: 'Manuals', category: 'Work', about: 'Find guides', sign_in: signIn,
    url: 'https://manual.example/tools', state: 'not_added' };
  const routes = { 'GET /apps': { apps: [tool], vault: true },
    'GET /plugins': { installed: [], suggested: [], offered: [] }, 'POST /apps/connect': answer };
  const view = await openApp(routes, {
    open() {
      const page = { location: '', close() { this.closed = true; } };
      pages.push(page);
      return page;
    },
  }, (fn, ms) => { if (ms === 1500) ticks.push(fn); });
  await view.show('plugins');
  const pick = () => {
    view.get('p-apps').button('Connect').onclick();
    return view.get('sheet-in');
  };
  const tick = async () => {
    await settle();
    assert.equal(ticks.length, 1);
    ticks.shift()();
    await settle();
  };
  return { ...view, routes, pages, tick, pick, tool };
}

test('finding an app matches words across its address and description without a public search', async () => {
  const { get, sent } = await appPicker('open', {});
  const query = get('p-q');
  query.value = 'GUIDES   manual.example work';
  query.oninput();
  assert.equal(get('p-apps').button('Connect')['aria-label'], 'Connect Manuals');
  query.value = 'work finance';
  query.oninput();
  assert.doesNotMatch(get('p-apps').textContent, /Manuals/);
  assert.equal(sent('GET /apps/directory?q=work%20finance').length, 0);
});

test('public documentation shows the exact service, keeps focus on Close and opens no tab', async () => {
  const { sent, pages, pick, tool } = await appPicker('open', { error: 'Service unavailable' });
  const box = pick();
  assert.ok(box.textContent.includes(tool.url));
  assert.equal(box.button('Close').focused, true);
  assert.ok(!box.button('Connect').focused);
  assert.equal(sent('POST /apps/connect').length, 0);
  await box.button('Connect').onclick();
  assert.deepEqual(sent('POST /apps/connect'), [{ id: tool.id, key: '', client_id: '' }]);
  assert.equal(pages.length, 0);
  assert.match(box.textContent, /Service unavailable/);
});

test('public documentation never prompts for credentials', async () => {
  for (const status of ['sign_in', 'needs_key', 'other_site']) {
    const { pages, pick } = await appPicker('open', { status, site: 'login.example', url: 'https://login.example', attempt: 'sample' });
    const box = pick();
    const pending = box.button('Connect').onclick();
    await settle();
    assert.match(box.textContent, /unexpected sign-in/);
    assert.equal(box.querySelector('input'), undefined);
    assert.equal(pages.length, 0);
    await pending;
  }
});

test('key entry requires a value and stays locked during the request without opening a tab', async () => {
  let reply;
  const { sent, pages, pick } = await appPicker('key', () => new Promise(resolve => { reply = resolve; }));
  const box = pick(), input = box.querySelector('input'), connect = box.button('Connect');
  assert.equal(input.type, 'password');
  assert.equal(connect.disabled, true);
  input.value = '   '; input.oninput();
  assert.equal(connect.disabled, true);
  input.value = ' fixture '; input.oninput();
  assert.equal(connect.disabled, false);
  const first = connect.onclick();
  input.oninput();
  assert.equal(connect.disabled, true);
  assert.deepEqual(sent('POST /apps/connect'), [{ id: 'manual', key: 'fixture', client_id: '' }]);
  assert.equal(pages.length, 0);
  reply({ error: 'Request failed' });
  await first;
  assert.equal(connect.disabled, false);
});

const signInReply = { status: 'sign_in', url: 'https://auth.example/allow', attempt: 'sample' };

test('a failed sign-in status check can resume the same attempt without registering twice', async () => {
  const { sent, routes, pages, tick, pick } = await appPicker('browser', signInReply);
  const box = pick();
  routes['GET /apps/sign-ins/sample'] = { error: 'Unavailable' };
  const first = box.button('Connect').onclick();
  await tick();
  assert.equal(pages[0].location, signInReply.url);
  assert.equal(pages[0].opener, null);
  await tick();
  await tick();
  assert.match(box.textContent, /check sign-in/i);
  await first;
  routes['GET /apps/sign-ins/sample'] = { status: 'expired', message: 'Sign-in ended.' };
  const second = box.button('Check again').onclick();
  await tick();
  await second;
  assert.match(box.textContent, /Sign-in ended/);
  assert.equal(sent('GET /apps/sign-ins/sample').length, 4);
  assert.equal(sent('POST /apps/connect').length, 1);
  assert.equal(pages.length, 1);
});

test('unexpected sign-in addresses and mismatched connection receipts never leave setup', async () => {
  const withUser = new URL(signInReply.url);
  withUser.username = 'staff';
  for (const answer of [
    { ...signInReply, url: 'http://outside.example/' },
    { ...signInReply, url: withUser.href },
    { ...signInReply, status: 'unknown' },
    { ...signInReply, attempt: '' },
    { status: 'connected', app: { id: 'other' } },
  ]) {
    const { pages, pick, sent } = await appPicker('browser', answer);
    const box = pick();
    const pending = box.button('Connect').onclick();
    await settle();
    assert.equal(pages[0].location, '');
    assert.equal(pages[0].closed, true);
    assert.equal(sent('GET /apps/other').length, 0);
    assert.match(box.textContent, /unexpected|could not verify/i);
    await pending;
  }
});

test('closing sign-in drops a late poll response for the previous app', async () => {
  const { get, sent, routes, tick, pick } = await appPicker('browser', signInReply);
  let reply;
  routes['GET /apps/sign-ins/sample'] = () => new Promise(resolve => { reply = resolve; });
  const first = pick().button('Connect').onclick();
  await tick();
  get('sheet').close();
  await settle();
  const again = pick();
  reply({ status: 'connected', id: 'manual' });
  await first;
  assert.match(again.textContent, /Connect Manuals/);
  assert.equal(sent('GET /apps/manual').length, 0);
});

test('the morning view keeps moved occurrences visible and distinguishes incomplete email', async () => {
  const today = { events: [], due_tasks: [], new_mail: 7,
    calendar_changes: ['Tuesday meeting moved to 15:00', 'Friday session cancelled'],
    mail_progress: ['Catching up with the Sales inbox'] };
  const { get } = await openApp({ 'GET /today': today });
  const page = get('thread');
  assert.match(page.textContent, /Tuesday meeting moved to 15:00/);
  assert.match(page.textContent, /Friday session cancelled/);
  assert.match(page.textContent, /Catching up with the Sales inbox/);
  assert.doesNotMatch(page.textContent, /7 new|7 recent|Nothing is waiting/);
  today.mail_progress = [];
  await page.button('Refresh today').onclick();
  assert.match(page.textContent, /7 recent email previews/);
  assert.doesNotMatch(page.textContent, /Catching up/);
});

test('a proposal decision refreshes the open memory search once and preserves the draft', async () => {
  let deliver;
  const read = () => new Promise(resolve => { deliver = resolve; });
  const routes = {
    'GET /events': { ok: true, body: { getReader: () => ({ read }) } },
    'GET /memories?q=studio': [{ id: 6, content: 'The studio opens early', confirmed: false, kind: 'fact', source: 'email', updated_at: 100 }],
  };
  const { get, show, sent } = await openApp(routes);
  get('mem-q').value = 'studio';
  await show('memory');
  assert.match(get('mem-list').textContent, /The studio opens early/);
  get('mem-new').value = 'Keep this draft';
  get('mem-kind').value = 'preference';
  routes['GET /memories?q=studio'] = [];
  assert.equal(typeof deliver, 'function');
  const event = { done: false, value: new TextEncoder().encode('data: {"type":"memory_changed","seq":7,"session_id":"","run_id":""}\n\n') };
  deliver(event);
  await settle();
  assert.doesNotMatch(get('mem-list').textContent, /The studio opens early/);
  assert.equal(get('mem-q').value, 'studio');
  assert.equal(get('mem-new').value, 'Keep this draft');
  assert.equal(get('mem-kind').value, 'preference');
  assert.equal(sent('GET /memories?q=studio').length, 2);
  assert.equal(sent('GET /events').length, 1);
  await show('chat');
  deliver(event);
  await settle();
  assert.equal(sent('GET /memories?q=studio').length, 2);
});

test('a rejected memory confirmation stays unconfirmed and explains why', async () => {
  const waiting = { id: 7, content: 'Office location', confirmed: false, kind: 'fact', source: 'email', updated_at: 100 };
  const app = await openApp({
    'GET /memories': [waiting],
    'POST /memories/7/confirm': { confirmed: false },
  });
  await app.show('memory');
  const list = app.get('mem-list');
  await list.button('Confirm').onclick();
  assert.match(list.textContent, /couldn’t confirm|refresh before confirming/i);
  assert.match(list.textContent, /not confirmed by you/);
  assert.deepEqual(app.sent('POST /memories/7/confirm'), [{ content: 'Office location' }]);
});

test('a rejected memory draft remains editable and can be saved on retry', async () => {
  const routes = { 'GET /memories': [], 'POST /memories': { error: 'Try again' } };
  const { get, show, sent } = await openApp(routes);
  await show('memory');
  get('mem-new').value = '  Prefer early calls  ';
  get('mem-kind').value = 'preference';
  await get('mem-add').onsubmit(submit);
  assert.equal(get('mem-new').value, '  Prefer early calls  ');
  assert.equal(get('mem-kind').value, 'preference');
  routes['POST /memories'] = { id: 3 };
  await get('mem-add').onsubmit(submit);
  assert.equal(get('mem-new').value, '');
  assert.deepEqual(sent('POST /memories'), [
    { content: 'Prefer early calls', kind: 'preference' },
    { content: 'Prefer early calls', kind: 'preference' },
  ]);
});

test('saving a memory draft once preserves newer text and the selected kind', async () => {
  let finish;
  const pending = new Promise(resolve => { finish = resolve; });
  const { get, show, sent } = await openApp({ 'GET /memories': [], 'POST /memories': () => pending });
  await show('memory');
  get('mem-new').value = 'Office location';
  get('mem-kind').value = 'fact';
  const first = get('mem-add').onsubmit(submit);
  const duplicate = get('mem-add').onsubmit(submit);
  get('mem-new').value = 'Prefer early calls';
  get('mem-kind').value = 'preference';
  finish({ id: 4 });
  await Promise.all([first, duplicate]);
  assert.deepEqual(sent('POST /memories'), [{ content: 'Office location', kind: 'fact' }]);
  assert.equal(get('mem-new').value, 'Prefer early calls');
  assert.equal(get('mem-kind').value, 'preference');
});

test('an expired correction in a memory response is hidden before it can be confirmed', async () => {
  const ended = { id: 6, content: 'Office location', confirmed: false, valid_until: 1, corrects: 'Old office',
    kind: 'fact', source: 'email', updated_at: 100 };
  const app = await openApp({ 'GET /memories': [ended] });
  await app.show('memory');
  const list = app.get('mem-list');
  assert.doesNotMatch(list.textContent, /Office location|Old office|Confirm/);
  assert.match(list.textContent, /Nothing remembered/);
});

test('the browser removes expiring corrections without another request', async () => {
  let deadline;
  let now = 1800000000000;
  class Clock extends Date { static now() { return now; } }
  const waiting = { id: 8, content: 'New office', corrects: 'Previous office', confirmed: false,
    valid_until: now / 1000 + 60, kind: 'fact', source: 'email', updated_at: 100 };
  const app = await openApp({ 'GET /memories': [waiting] }, {}, (callback, delay) => {
    if (delay === 60000) deadline = callback;
  }, Clock);
  await app.show('memory');
  const list = app.get('mem-list');
  assert.match(list.textContent, /New office/);
  const confirm = list.button('Confirm');
  assert.equal(typeof deadline, 'function');
  now += 60000;
  deadline();
  assert.doesNotMatch(list.textContent, /New office|Previous office/);
  await confirm.onclick();
  assert.equal(app.sent('POST /memories/8/confirm').length, 0);
  assert.equal(app.sent('GET /memories').length, 1);
});

test('memory and folder observations send removal to the Mac for impact review', async () => {
  const fact = { id: 16, content: 'Temporary location', confirmed: true, kind: 'fact', source: 'user',
    updated_at: 100, valid_until: 1900000000 };
  const { get, show, sent } = await openApp({
    'GET /memories': [fact],
    'GET /awareness': { enabled: true, reflect: true, proactive: 'suggest', budget_limit: 500, budget_used: 10,
      focus: [], insights: [fact], journal: [] },
  });
  for (const [view, list] of [['memory', 'mem-list'], ['awareness', 'aw-insights']]) {
    await show(view);
    if (view === 'memory') assert.match(get(list).textContent, /Valid through/);
    await get(list).button('Review on Mac').onclick();
    const box = get('sheet-in');
    assert.match(box.textContent, /Memory on your Mac/);
    assert.match(box.textContent, /Temporary location/);
    assert.equal(box.button('Close').focused, true);
    get('sheet').close();
    await settle();
  }
  assert.equal(sent('GET /memories/16/impact').length, 0);
  assert.equal(sent('DELETE /memories/16').length, 0);
});

async function openSavedService(detail, actions = {}) {
  const routes = {
    'GET /apps': () => ({ apps: [detail.app], vault: true }),
    'GET /plugins': { installed: [], offered: [], suggested: [] },
    'GET /apps/manual': () => detail, ...actions,
  };
  const view = await openApp(routes);
  await view.show('plugins');
  await view.get('p-mine').button('Open').onclick();
  await settle();
  return { ...view, box: view.get('sheet-in') };
}

function savedService() {
  return { app: { id: 'manual', name: 'Manuals', url: 'https://manual.example', state: 'connected', tool_count: 1,
    lookups: true, lookups_offered: true, lookup_count: 1 },
    tools: [{ name: 'search', title: 'Search', looks_only: true, setting: 'ask' }], operations: [] };
}

test('the directory flags pending and empty connections before users open the detail', async () => {
  for (const [changed, count, status] of [[true, 1, /Review/], [false, 0, /No supported tools/]]) {
    const item = savedService();
    Object.assign(item.app, { changed, tool_count: count, lookup_count: count });
    if (!count) item.tools = [];
    const { get, requests } = await openSavedService(item);
    assert.match(get('p-mine').textContent, status);
    assert.doesNotMatch(get('p-mine').textContent, /Connected/);
    assert.ok(!requests().some(call => call.startsWith('POST ')));
  }
});

test('automatic reads require a supported permitted lookup and leave the saved switch editable', async () => {
  for (const [supported, permitted] of [[0, 0], [1, 0], [1, undefined], [1, 1]]) {
    const item = savedService();
    Object.assign(item.app, { lookup_count: supported, permitted_lookup_count: permitted });
    if (!supported) item.tools = [{ name: 'save', title: 'Save', looks_only: false, setting: 'ask' }];
    if (supported && !permitted) item.tools[0].setting = 'never';
    const { get, box } = await openSavedService(item);
    const mine = get('p-mine').textContent;
    if (permitted === 1) assert.match(mine, /without asking/);
    else assert.doesNotMatch(mine, /without asking/);
    if (supported && permitted === 0) assert.match(mine, /Never/);
    if (supported && permitted === undefined) assert.match(mine, /Check/);
    assert.equal(box.querySelectorAll('input').filter(el => el.type === 'checkbox').length, supported ? 2 : 1);
    if (!permitted) assert.doesNotMatch(box.textContent, /Allowed|without asking/);
  }
});

test('a lookup preference saved after close refreshes the directory once it commits', async () => {
  const item = savedService();
  item.app.permitted_lookup_count = 1;
  let finish;
  const { get, box, sent } = await openSavedService(item, {
    'POST /apps/manual/settings': () => new Promise(resolve => {
      finish = () => { item.app.lookups = false; resolve(item.app); };
    }),
  });
  const toggle = box.querySelector('input');
  assert.equal(toggle.checked, true);
  toggle.checked = false;
  const saving = toggle.onchange();
  await settle();
  get('sheet').close();
  await settle();
  assert.match(get('p-mine').textContent, /without asking/);
  finish();
  await saving;
  await settle();
  assert.equal(get('sheet').open, false);
  assert.deepEqual(sent('POST /apps/manual/settings'), [{ lookups: false }]);
  assert.doesNotMatch(get('p-mine').textContent, /without asking/);
});

test('a tool set to Never updates the list even if its detail sheet was dismissed', async () => {
  const item = savedService();
  item.app.permitted_lookup_count = 1;
  let finish;
  const { get, box, sent } = await openSavedService(item, {
    'POST /apps/manual/tools': () => new Promise(resolve => {
      finish = () => { item.app.permitted_lookup_count = 0; resolve({ setting: 'never' }); };
    }),
  });
  const picker = box.querySelector('select');
  picker.value = 'never';
  const saving = picker.onchange();
  await settle();
  get('sheet').close();
  await settle();
  finish();
  await saving;
  await settle();
  assert.deepEqual(sent('POST /apps/manual/tools'), [{ tool: 'search', setting: 'never' }]);
  assert.equal(get('sheet').open, false);
  assert.match(get('p-mine').textContent, /Never/);
  assert.doesNotMatch(get('p-mine').textContent, /without asking/);
});

test('a changed tool set stays paused and a conflict displays the next offer without accepting it', async () => {
  const item = savedService();
  item.app.changed = true;
  item.pin = 'first';
  item.changes = ['Removed exports', 'Search requires a workspace'];
  const { box, sent } = await openSavedService(item, {
    'POST /apps/manual/accept': () => {
      item.pin = 'second'; item.changes = ['Added the locale field'];
      return { error: 'The tools changed again.' };
    },
  });
  assert.match(box.textContent, /Removed exports/);
  assert.match(box.textContent, /Search requires a workspace/);
  assert.match(box.textContent, /paused/);
  assert.doesNotMatch(box.textContent, /Allowed|every use asks/);
  assert.equal(box.button('Close').focused, true);
  assert.equal(sent('POST /apps/manual/accept').length, 0);
  await box.button('Accept these tools').onclick();
  await settle();
  assert.match(box.textContent, /Added the locale field/);
  assert.doesNotMatch(box.textContent, /Removed exports/);
  assert.match(box.textContent, /changed again/);
  assert.deepEqual(sent('POST /apps/manual/accept'), [{ pin: 'first' }]);
});

test('an inactive service cannot accept new tools or advertise automatic reads', async () => {
  for (const state of ['off', 'sign_in']) {
    const item = savedService();
    item.app.state = state;
    item.app.changed = true;
    item.pin = 'waiting';
    item.changes = ['Added a field'];
    const { get, box, sent } = await openSavedService(item);
    assert.doesNotMatch(get('p-mine').textContent, /without asking/);
    assert.doesNotMatch(box.textContent, /Allowed|without asking/);
    assert.equal(box.button('Accept these tools').disabled, true);
    assert.equal(sent('POST /apps/manual/accept').length, 0);
  }
});

test('progress uses the original lookup and cancellation waits for confirmation', async () => {
  const item = savedService();
  const lookup = { tool: 'search', state: 'working', id: 'oa', after_ms: 0 };
  item.operations = [lookup];
  let requests = 0;
  const { box, sent } = await openSavedService(item, {
    'POST /apps/manual/operations': () => {
      lookup.state = ++requests === 1 ? 'cancelling' : 'cancelled';
      return { ok: true };
    },
  });
  assert.equal(sent('POST /apps/manual/operations').length, 0);
  await box.button('Request cancellation').onclick();
  await settle();
  assert.match(box.textContent, /Waiting for confirmation/);
  assert.doesNotMatch(box.textContent, /Cancellation confirmed|Request cancellation/);
  await box.button('Check progress').onclick();
  await settle();
  assert.match(box.textContent, /Cancellation confirmed/);
  assert.deepEqual(sent('POST /apps/manual/operations'), [{ id: 'oa', action: 'cancel' }, { id: 'oa', action: 'poll' }]);
  assert.equal(sent('POST /apps/connect').length, 0);
});

test('unsupported cancellation leaves one progress button and never restarts a lookup', async () => {
  const item = savedService();
  item.operations = [{ tool: 'search', state: 'cancel_unavailable', id: 'original', after_ms: 0 }];
  const { box, sent } = await openSavedService(item, {
    'POST /apps/manual/operations': () => {
      item.operations[0].state = 'stopped';
      return { ok: true };
    },
  });
  assert.match(box.textContent, /doesn’t support cancellation/);
  assert.doesNotMatch(box.textContent, /Request cancellation|Cancellation confirmed/);
  await box.button('Check progress').onclick();
  await settle();
  assert.match(box.textContent, /Checks stopped/);
  assert.doesNotMatch(box.textContent, /Request cancellation|Check progress|Cancellation confirmed/);
  assert.deepEqual(sent('POST /apps/manual/operations'), [{ id: 'original', action: 'poll' }]);
  assert.equal(sent('POST /apps/connect').length, 0);
});

test('the browser never answers a report prompt or mistakes an unconfirmed cancellation for success', async () => {
  const item = savedService();
  item.operations = [{ tool: 'report', state: 'month', id: 'a' }, { tool: 'search', state: 'cancel_unknown', id: 'b', after_ms: 20000 }];
  const { box, sent } = await openSavedService(item);
  assert.match(box.textContent, /report month.*Mac/);
  assert.match(box.textContent, /Cancellation unconfirmed/);
  assert.equal(box.button('Check progress').disabled, true);
  assert.equal(box.querySelectorAll('input').filter(x => x.type !== 'checkbox').length, 0);
  assert.equal(sent('POST /apps/manual/operations').length, 0);
});

test('browser task saves once, keeps newer input and recovers from a rejected save', async () => {
  let finish;
  const routes = { 'GET /tasks': [], 'POST /tasks': () => new Promise(resolve => { finish = resolve; }) };
  const { get, sent } = await openApp(routes);
  const task = get('task-new'), add = () => get('task-add').onsubmit(submit);
  task.value = '   ';
  await add();
  assert.equal(sent('POST /tasks').length, 0);
  task.value = '  First task  ';
  const first = add(), duplicate = add();
  assert.deepEqual(sent('POST /tasks'), [{ title: 'First task' }]);
  assert.ok(get('task-save').disabled);
  task.value = 'Second task';
  finish({ id: 1 });
  await Promise.all([first, duplicate]);
  assert.equal(task.value, 'Second task');
  routes['POST /tasks'] = { error: 'Store unavailable' };
  await add();
  assert.equal(task.value, 'Second task');
  assert.match(get('task-err').textContent, /Store unavailable/);
  assert.ok(!get('task-err').hidden && !get('task-save').disabled);
  routes['POST /tasks'] = { id: 2 };
  routes['GET /tasks'] = [{ id: 2, title: task.value }];
  await add();
  assert.equal(sent('POST /tasks').length, 3);
  assert.equal(task.value, '');
  assert.ok(get('task-err').hidden);
  assert.match(get('task-list').textContent, /Second task/);
});

test('browser task refresh failure after a save never asks for a second write', async () => {
  const { get, sent } = await openApp({ 'POST /tasks': { id: 8 }, 'GET /tasks': { error: 'List unavailable' } });
  get('task-new').value = 'Call supplier';
  await get('task-add').onsubmit(submit);
  assert.equal(get('task-new').value, '');
  assert.match(get('task-err').textContent, /saved.*List unavailable/i);
  assert.ok(!get('task-err').hidden && !get('task-save').disabled);
  assert.equal(sent('POST /tasks').length, 1);
});

test('browser reminder saves once and keeps all new fields until a successful retry', async () => {
  let finish;
  const routes = { 'GET /habits': { open: [] }, 'POST /schedules': () => new Promise(resolve => { finish = resolve; }) };
  const { get, sent } = await openApp(routes);
  const schedule = () => get('rem-add').onsubmit(submit);
  const draft = () => ({ prompt: get('rem-what').value, when: get('rem-when').value, may: get('rem-may').value, quiet: get('rem-quiet').checked });
  get('rem-new').open = true;
  get('rem-what').value = 'Prepare report';
  get('rem-when').value = 'tomorrow 09:00';
  get('rem-may').value = 'read';
  get('rem-quiet').checked = false;
  const first = schedule(), duplicate = schedule();
  assert.deepEqual(sent('POST /schedules'), [draft()]);
  assert.ok(get('rem-save').disabled);
  get('rem-what').value = 'Summarize my notes';
  get('rem-when').value = 'daily 09:00';
  get('rem-may').value = 'write';
  get('rem-quiet').checked = true;
  const next = draft();
  routes['GET /schedules'] = [{ id: 1, prompt: 'Prepare report', enabled: true, next_run: 2000000000, allow: '' }];
  finish({ id: 1 });
  await Promise.all([first, duplicate]);
  assert.deepEqual(draft(), next);
  assert.ok(get('rem-new').open);
  routes['POST /schedules'] = { error: 'Unavailable' };
  await schedule();
  assert.deepEqual(draft(), next);
  assert.ok(!get('rem-err').hidden && !get('rem-save').disabled);
  assert.match(get('rem-err').textContent, /Unavailable/);
  routes['POST /schedules'] = { id: 2 };
  await schedule();
  assert.equal(sent('POST /schedules').length, 3);
  assert.deepEqual(sent('POST /schedules').at(-1), next);
  assert.deepEqual(draft(), { prompt: '', when: '', may: 'read', quiet: false });
  assert.ok(!get('rem-new').open && get('rem-err').hidden);
});

for (const [id, property, value] of [['rem-when', 'value', 'daily 16:00'], ['rem-may', 'value', 'commands'], ['rem-quiet', 'checked', true]]) {
  test('browser reminder respects a pending edit to ' + id + ' alone', async () => {
    let finish;
    const { get } = await openApp({ 'GET /habits': { open: [] }, 'POST /schedules': () => new Promise(resolve => { finish = resolve; }) });
    get('rem-what').value = 'Review';
    get('rem-when').value = 'tomorrow 08:00';
    get('rem-may').value = 'read';
    get('rem-quiet').checked = false;
    const pending = get('rem-add').onsubmit(submit);
    get(id)[property] = value;
    finish({ id: 5 });
    await pending;
    assert.equal(get(id)[property], value);
    assert.equal(get('rem-what').value, 'Review');
  });
}

test('browser lookup refreshes an answered report without replaying the prompt or polling its stale id', async () => {
  const item = savedService();
  item.operations = [{ tool: 'report', state: 'resuming', id: 'prompt', after_ms: 0 }];
  const { box, sent } = await openSavedService(item, {
    'POST /apps/manual/operations': () => {
      item.operations = [{ tool: 'report', state: 'completed', id: 'work', message: 'Ready' }];
      return { ok: true };
    },
  });
  assert.match(box.textContent, /resuming/i);
  assert.doesNotMatch(box.textContent, /Checks stopped|Choose the report month|Request cancellation|Check progress/);
  item.operations = [{ tool: 'report', state: 'working', id: 'work', after_ms: 0 }];
  await box.button('Refresh status').onclick();
  await settle();
  assert.deepEqual(sent('POST /apps/manual/operations'), []);
  assert.match(box.textContent, /In progress/);
  await box.button('Check progress').onclick();
  await settle();
  assert.deepEqual(sent('POST /apps/manual/operations'), [{ id: 'work', action: 'poll' }]);
  assert.match(box.textContent, /Completed.*Ready/);
});

const onceJob = { id: 8, prompt: 'Meeting follow-up', enabled: true, next_run: 2000000000, cron: '', trigger: null, allow: '' };

test('browser reminder shows a paused one-time job, leaves completed jobs hidden and resumes without changing permissions', async () => {
  const paused = { ...onceJob, enabled: false };
  const routes = {
    'GET /habits': { open: [] },
    'GET /schedules': [paused, { ...paused, id: 9, prompt: 'Already sent', next_run: null, last_run: 1900000000 }],
    'POST /schedules/8': { error: 'Cannot resume now' },
  };
  const { get, show, sent } = await openApp(routes);
  await show('reminders');
  const list = get('rem-list');
  assert.match(list.textContent, /Meeting follow-up.*Off.*Once/);
  assert.doesNotMatch(list.textContent, /Already sent/);
  await list.button('Turn on').onclick();
  assert.match(list.textContent, /Cannot resume now/);
  assert.ok(!list.button('Turn on').disabled);
  routes['POST /schedules/8'] = { ok: true, enabled: true };
  routes['GET /schedules'] = [onceJob];
  await list.button('Turn on').onclick();
  await settle();
  assert.deepEqual(sent('POST /schedules/8'), [{ enabled: true }, { enabled: true }]);
  assert.doesNotMatch(list.textContent, /Turn on|Cannot resume now/);
  assert.equal(sent('POST /schedules/8/run').length, 0);
  routes['DELETE /schedules/8'] = { ok: true };
  routes['GET /schedules'] = [];
  await list.button('Cancel').onclick();
  await settle();
  assert.equal(sent('DELETE /schedules/8').length, 1);
  assert.doesNotMatch(list.textContent, /Meeting follow-up/);
});

test('browser reminder Run now unlocks on rejection and a delayed successful retry refreshes once', async () => {
  let finish;
  const run = 'POST /schedules/8/run';
  const routes = { 'GET /habits': { open: [] }, 'GET /schedules': [onceJob], [run]: { error: 'Job no longer exists' } };
  const { get, show, sent } = await openApp(routes, {}, (fn, ms) => { if (ms === 1500) fn(); });
  await show('reminders');
  const list = get('rem-list'), button = list.button('Run now');
  await button.onclick();
  assert.match(list.textContent, /Job no longer exists/);
  assert.ok(!button.disabled);
  routes[run] = () => new Promise(resolve => { finish = resolve; });
  const retry = button.onclick(), duplicate = button.onclick();
  assert.ok(button.disabled);
  assert.equal(sent(run).length, 2);
  routes['GET /schedules'] = [{ ...onceJob, last_run: 1900000000 }];
  finish({ started: true });
  await Promise.all([retry, duplicate]);
  await settle();
  assert.match(list.textContent, /Last ran/);
  assert.doesNotMatch(list.textContent, /Running|Job no longer exists/);
  assert.ok(!list.button('Run now').disabled);
  assert.equal(sent(run).length, 2);
});

for (const timeout of [false, true]) {
  test('browser reminder distinguishes accepted runs from ' + (timeout ? 'a progress timeout' : 'failed progress checks'), async () => {
    const run = 'POST /schedules/8/run';
    const routes = { 'GET /habits': { open: [] }, 'GET /schedules': [onceJob], [run]: { started: true } };
    const { get, show, sent } = await openApp(routes, {}, (fn, ms) => { if (ms === 1500) fn(); });
    await show('reminders');
    const list = get('rem-list'), button = list.button('Run now');
    if (!timeout) routes['GET /schedules'] = { error: 'Offline' };
    await button.onclick();
    assert.ok(!button.disabled);
    assert.match(list.textContent, /may still be running/i);
    if (!timeout) assert.match(list.textContent, /Offline/);
    assert.equal(sent(run).length, 1);
  });
}

test('browser lookup retries a failed status refresh and ignores a late response after dismissal', async () => {
  const item = savedService();
  item.operations = [{ tool: 'report', state: 'resuming', id: 'prompt', after_ms: 0 }];
  let response = () => item, finish;
  const { box, get, sent } = await openSavedService(item, { 'GET /apps/manual': () => response() });
  response = () => ({ error: 'Service unavailable' });
  const refresh = box.button('Refresh status');
  await refresh.onclick();
  assert.match(box.textContent, /Service unavailable/);
  response = () => new Promise(resolve => { finish = resolve; });
  const pending = box.button('Try again').onclick();
  const count = sent('GET /apps/manual').length;
  await refresh.onclick();
  assert.equal(sent('GET /apps/manual').length, count);
  get('sheet').close();
  finish({ ...item, operations: [{ tool: 'report', state: 'working', id: 'work', after_ms: 0 }] });
  await pending;
  assert.ok(!get('sheet').open);
  assert.doesNotMatch(box.textContent, /Check progress/);
  assert.deepEqual(sent('POST /apps/manual/operations'), []);
});

for (const team of [false, true]) {
  test('model notices name the answering model in a ' + (team ? 'team' : 'regular') + ' chat', async () => {
    const events = [
      { type: 'session', id: 'A' },
      { type: 'model', name: 'quick', why: 'simple question' },
      { type: 'text', text: 'Read [f7].' },
      { type: 'model', name: 'remote-ollama', why: 'a backup provider answered' },
      { type: 'done', text: 'Read [1].', sources: [{ number: 1, mark: 7, name: 'terms.txt' }] },
    ];
    const data = new TextEncoder().encode(events.map(event => 'data: ' + JSON.stringify(event) + '\n\n').join(''));
    let pending = true;
    const read = async () => {
      if (!pending) return { done: true };
      pending = false;
      return { done: false, value: data };
    };
    const { get, sent } = await openApp({
      'GET /sessions': chatList,
      'GET /sessions/A': { ...transcript('First'), team },
      'GET /teams/A': { seq: 0, members: [], tasks: [] },
      'POST /chat': { ok: true, body: { getReader: () => ({ read }) } },
    });
    await get('sessions').button('Chat A').onclick();
    get('input').value = 'Continue';
    get('send').onsubmit(submit);
    await settle();
    assert.equal(sent('POST /chat').length, 1);
    assert.match(get('thread').textContent, /quick.*simple question.*remote-ollama.*backup provider/);
    assert.equal(get('thread').textContent.match(/remote-ollama/g).length, 1);
    assert.ok(get('thread').button('Copy'));
    assert.match(get('thread').querySelector('.cited').textContent, /terms\.txt/);
    assert.equal(get('thread').querySelectorAll('.second').length, team ? 0 : 1);
  });
}

test('memory opens even if the event connection stalls, then catches up when it connects', async () => {
  const timers = [];
  let open;
  const routes = {
    'GET /events': () => new Promise(resolve => { open = resolve; }),
    'GET /memories': [{ id: 5, kind: 'fact', content: 'First version', confirmed: true }],
  };
  const { get, show, sent } = await openApp(routes, {}, (fn, ms) => { timers.push({ fn, ms }); });
  await show('memory');
  for (const timer of timers.splice(0)) if (timer.ms <= 500) timer.fn();
  await settle();
  assert.match(get('mem-list').textContent, /First version/);
  assert.equal(sent('GET /memories').length, 1);
  routes['GET /memories'] = [{ id: 5, kind: 'fact', content: 'New version', confirmed: true }];
  open({ ok: true, body: { getReader: () => ({ read: () => new Promise(() => {}) }) } });
  await settle();
  assert.match(get('mem-list').textContent, /New version/);
  assert.equal(sent('GET /memories').length, 2);
  await show('chat');
});

test('Suggestion receipts keep a local session result beside the current model outcome', async () => {
  const mixed = {
    proactive: 'suggest', sources: ['sessions', 'calendar'], sessions_enabled: true, settings_revision: 'current',
    cards_last_pass: { ts: 810, status: 'held_subscription', settings_revision: 'current' },
    sessions_last_pass: { ts: 805, status: 'suggestions_created', settings_revision: 'current' },
  };
  let report = awarenessReport(mixed);
  const { get, show } = await openApp({ 'GET /awareness': () => report });
  await show('awareness');
  const note = () => get('aw-pro-note').textContent;
  assert.match(note(), /subscription access needed/i);
  assert.match(note(), /local session check.*suggestion created/i);
  report = awarenessReport({ ...mixed, settings_revision: 'different' });
  await get('aw-refresh').onclick();
  assert.doesNotMatch(note(), /subscription access needed|suggestion created/i);
  assert.match(note(), /no .*check recorded/i);
  report = awarenessReport({ ...mixed, sessions_enabled: false });
  await get('aw-refresh').onclick();
  assert.match(note(), /sessions are unavailable/i);
  assert.doesNotMatch(note(), /suggestion created/i);
});

test('Suggestion receipts show local check failures without model or billing prompts for sessions alone', async () => {
  const { get, show } = await openApp({ 'GET /awareness': awarenessReport({
    proactive: 'suggest', sources: ['sessions'], sessions_enabled: true, settings_revision: 'local', demo: true,
    cards_last_pass: { ts: 750, status: 'held_subscription', settings_revision: 'local' },
    sessions_last_pass: { ts: 760, status: 'session_error', settings_revision: 'local' },
    budget_used: 5, budget_limit: 100,
  }) });
  await show('awareness');
  const note = get('aw-pro-note').textContent;
  assert.match(note, /local session check.*failed/i);
  assert.doesNotMatch(note, /subscription|connect a model|cost money|token use|send selected details|no new/i);
});

test('the source card distinguishes ongoing and incomplete folder scans from unavailable counts', async () => {
  for (const [scan, indexed, expected] of [
    ['reading', 23, /23 files indexed, 2 left out.*Scan in progress.*Folders and files/],
    ['incomplete', 23, /23 files indexed, 2 left out.*Incomplete scan.*Folders and files/],
    ['unavailable', null, /File count unavailable.*Folders and files/],
  ]) {
    const documents = { connected: true, folders: ['/Papers'], indexed, left_out: 2, scan };
    const info = { about: {}, computer: {}, documents, calendar: {}, email: {} };
    const { get, show, requests } = await openApp({ 'GET /sources': info, 'GET /awareness': { enabled: false } });
    await show('onboarding');
    const card = get('ob-sources').textContent;
    assert.match(card, expected);
    assert.doesNotMatch(card, /null files|0 files/);
    assert.equal(requests().includes('POST /files/refresh'), false);
  }
});

test('removing a folder explains that separate Mac-wide search can still find its files', async () => {
  const info = { about: {}, computer: {}, documents: { connected: true, indexed: 1, folders: ['/Papers'] }, calendar: {}, email: {} };
  const prompts = [];
  const { get, show, requests } = await openApp({
    'GET /sources': info, 'GET /awareness': { enabled: false },
    'GET /files': { folders: [{ name: 'Papers', path: '/Papers', files: 1, found: true }], model_is_local: true },
  }, { confirm: text => { prompts.push(text); return false; } });
  await show('onboarding');
  const documents = get('ob-sources').children[1];
  documents.button('Disconnect and forget').onclick();
  await documents.button('Folders and files').onclick();
  get('sheet-in').button('Remove').onclick();
  assert.equal(prompts.length, 2);
  for (const text of prompts) assert.match(text, /Mac-wide search.*still find.*Connectors/);
  assert.equal(requests().includes('POST /files/folders/remove'), false);
  assert.equal(requests().includes('DELETE /sources/documents'), false);
});

test('folder progress and incomplete coverage stay visible until the folder is removed', async () => {
  const info = { about: {}, computer: {}, documents: { connected: true, indexed: 23, folders: ['/Papers'] }, calendar: {}, email: {} };
  const papers = { path: '/Papers', name: 'Papers', files: 23, found: true, left_out: 2 };
  const page = {
    folders: [papers], left_out: 2, left_out_files: [{ name: 'old.doc', why: 'Unsupported file' }], in_part_files: [{ name: 'long.md' }, { name: 'log.txt' }],
    model: 'local', model_is_local: true, reading: { done: 23, total: 0 },
  };
  let finish;
  const timers = [];
  const routes = {
    'GET /sources': info, 'GET /awareness': { enabled: false }, 'GET /files': page,
    'POST /files/refresh': { ...page, reading: null, folders: [{ ...papers, incomplete: true }] },
    'POST /files/folders/remove': { ...page, reading: null, folders: [], left_out: 0, left_out_files: [] },
  };
  const { get, show, sent } = await openApp(routes, {}, (fn, delay) => timers.push({ fn, delay }));
  await show('onboarding');
  await get('ob-sources').button('Folders and files').onclick();
  const sheet = get('sheet-in');
  assert.match(sheet.textContent, /Too long to read whole, so Heron knows only the first part: long\.md, log\.txt\./);
  assert.match(sheet.textContent, /Checked 23 files so far/);
  routes['GET /files'] = () => new Promise(resolve => { finish = resolve; });
  timers.filter(timer => timer.delay === 1000).at(-1).fn();
  await settle();
  assert.equal(typeof finish, 'function');
  await sheet.button('Look for changes').onclick();
  await settle();
  assert.match(sheet.textContent, /Incomplete scan.*23 files indexed, 2 left out/);
  assert.doesNotMatch(sheet.textContent, /23 files ready/);
  sheet.button('Remove').onclick();
  await settle();
  assert.deepEqual(sent('POST /files/folders/remove'), [{ path: '/Papers' }]);
  finish(page);
  await settle();
  assert.doesNotMatch(sheet.textContent, /Papers|old\.doc|23 files|Incomplete scan/);
});

test('meeting tour keeps OAuth apart from a mailbox and calendar link, even when both are configured', async () => {
  const info = { about: {}, computer: { connected: false }, documents: { connected: false },
    oauth: { google: true, microsoft: false },
    email: { connected: true, indexed: 81, imap_connected: false, imap_indexed: 0 },
    calendar: { connected: true, indexed: 52, ics_connected: false, ics_indexed: 0 } };
  const { get, show, requests } = await openApp({ 'GET /sources': info });
  get('tour-open').onclick();
  const tour = get('feature-tour');
  tour.button('Prepare for a meeting').onclick();
  tour.button('Open Getting to know you').onclick();
  await settle();
  const box = get('ob-sources');
  assert.match(box.textContent, /Google.*Connectors/);
  assert.doesNotMatch(box.textContent, /Disconnect and forget|Learn from it|81 recent messages|52 events/);
  assert.ok(box.button('Connect email'));
  assert.ok(box.button('Connect calendar'));
  Object.assign(info.email, { imap_connected: true, imap_indexed: 3 });
  Object.assign(info.calendar, { ics_connected: true, ics_indexed: 2 });
  await show('onboarding');
  assert.match(box.textContent, /3 recent messages/);
  assert.match(box.textContent, /2 events/);
  assert.doesNotMatch(box.textContent, /Disconnect and forget/);
  info.oauth.google = false;
  info.oauth_accounts_listed = false;
  await show('onboarding');
  assert.equal(box.querySelectorAll('button').filter(b => b.textContent === 'Disconnect and forget').length, 2);
  assert.deepEqual(requests().filter(key => /^(POST|DELETE) \/(sources|oauth)/.test(key)), []);
});

test('missing individual account flags withhold actions until the user retries', async () => {
  const info = { about: {}, computer: { connected: false }, documents: { connected: false },
    calendar: { connected: true }, email: { connected: false } };
  const { get, show } = await openApp({ 'GET /sources': info });
  await show('onboarding');
  const box = get('ob-sources');
  assert.match(box.textContent, /unavailable/i);
  assert.doesNotMatch(box.textContent, /Disconnect and forget|Learn from it|Connect calendar|Connect email/);
  info.calendar.ics_connected = false;
  info.email.imap_connected = false;
  await box.button('Retry').onclick();
  assert.ok(box.button('Connect email'));
  assert.ok(box.button('Connect calendar'));
});

test('an older source reply cannot restore actions after a failed refresh or a disconnect', async () => {
  const info = { about: {}, has_model: true, model: 'Fixture', oauth_accounts_listed: false, computer: { connected: false }, documents: { connected: false },
    calendar: { ics_connected: false }, email: { imap_connected: true, connected: true, imap_indexed: 9 } };
  let reply = info, finish;
  const { get, show } = await openApp({ 'GET /sources': () => reply });
  const box = get('ob-sources');
  await show('onboarding');
  assert.ok(box.button('Disconnect and forget'));
  assert.match(get('ob-model-st').textContent, /Fixture/);
  reply = new Promise(resolve => { finish = resolve; });
  await show('onboarding');
  reply = { error: 'Offline' };
  await show('onboarding');
  assert.doesNotMatch(box.textContent, /Disconnect and forget|Learn from all connected mail/);
  assert.doesNotMatch(get('ob-model-st').textContent, /Fixture/);
  reply = { ...info, email: { imap_connected: false, connected: false } };
  await box.button('Retry').onclick();
  finish(info);
  await settle();
  assert.ok(box.button('Connect email'));
  assert.doesNotMatch(box.textContent, /Disconnect and forget|Learn from all connected mail/);
});

test('plugin requirements and catalog search distinguish listed, inactive and usable services', async () => {
  for (const [state, changed, expected] of [
    ['not_added', false, 'Connect'], ['off', false, 'Switched off'], ['sign_in', false, 'Sign in again'],
    ['connected', true, 'Review'], ['connected', false, 'Connected'],
  ]) {
    const app = { ...savedService().app, state, changed, category: 'Work' };
    const plugin = { name: 'Briefing', skills: [], apps: [{ id: state === 'not_added' ? '' : app.id, url: app.url, name: app.name }], skipped: [] };
    const { get, show, sent } = await openApp({
      'GET /apps': { apps: [app], vault: true },
      'GET /plugins': { installed: [plugin], offered: [], suggested: [] },
    });
    await show('plugins');
    const catalog = get('p-apps');
    assert.doesNotMatch(catalog.textContent, /Every app in the list is connected/);
    get('p-q').value = 'Manuals';
    get('p-q').oninput();
    assert.doesNotMatch(catalog.textContent, /no app called/);
    get('p-mine').querySelectorAll('button').find(b => b['aria-label'] === 'Open Briefing').onclick();
    const box = get('sheet-in');
    if (state === 'not_added') assert.ok(box.button('Connect'));
    else assert.ok(box.textContent.includes(expected));
    if (expected !== 'Connected') assert.doesNotMatch(box.textContent, /Connected/);
    assert.equal(sent('POST /apps/connect').length, 0);
  }
});

test('a failed plugin refresh retires the connected badge until a current response arrives', async () => {
  const app = savedService().app;
  let reply = { apps: [app], vault: true }, finish;
  const { get, show } = await openApp({
    'GET /apps': () => reply, 'GET /plugins': { installed: [], offered: [], suggested: [] },
  });
  await show('plugins');
  const mine = get('p-mine');
  assert.match(mine.textContent, /Connected/);
  reply = new Promise(resolve => { finish = resolve; });
  await show('plugins');
  reply = { error: 'Offline' };
  await show('plugins');
  assert.doesNotMatch(mine.textContent, /Connected|without asking/);
  reply = { apps: [{ ...app, state: 'sign_in' }], vault: true };
  await mine.button('Retry').onclick();
  finish({ apps: [app], vault: true });
  await settle();
  assert.match(mine.textContent, /Sign in again/);
  assert.doesNotMatch(mine.textContent, /Connected|without asking/);
});

test('mail and calendar learning name the whole source group before any request', async () => {
  const info = { has_model: true, about: {}, computer: { connected: false }, documents: { connected: false },
    email: { connected: true, imap_connected: false }, calendar: { connected: true, ics_connected: true, ics_indexed: 1 },
    oauth: { microsoft: true }, mail_local: { connected: true }, calendar_local: { connected: true } };
  const { get, show, sent } = await openApp({ 'GET /sources': info, 'POST /sources/email/learn': { learned: [] } });
  await show('onboarding');
  const box = get('ob-sources');
  assert.match(box.textContent, /Mac Mail/);
  assert.match(box.textContent, /Mac Calendar/);
  assert.ok(box.button('Learn from all connected calendars'));
  assert.equal(sent('POST /sources/email/learn').length, 0);
  await box.button('Learn from all connected mail').onclick();
  assert.equal(sent('POST /sources/email/learn').length, 1);
  assert.equal(sent('POST /sources/calendar/learn').length, 0);
  assert.equal(sent('POST /sources/email').length, 0);
});

test('replaying Files and Awareness opens the selected view without changing access', async () => {
  const info = { about: {}, computer: { connected: true, indexed: 1 },
    documents: { connected: true, indexed: 0, scan: 'incomplete', folders: ['/Fixture'] },
    calendar: { ics_connected: false }, email: { imap_connected: false } };
  const { get, requests } = await openApp({ 'GET /sources': info, 'GET /awareness': awarenessReport() });
  const before = requests().length;
  for (const [entry, goal, label, view] of [
    ['settings-tour', 'Find a document', 'Getting to know you', 'onboarding'],
    ['intro-tour', 'Understand suggestions', 'Awareness', 'awareness'],
  ]) {
    get(entry).onclick();
    const dialog = get('feature-tour');
    dialog.button(goal).onclick();
    dialog.button('Open ' + label).onclick();
    await settle();
    assert.equal(dialog.open, false);
    assert.equal(get('v-' + view).hidden, false);
    assert.equal(get('v-' + view).focused, true);
  }
  assert.match(get('ob-sources').textContent, /0 files indexed.*Incomplete scan/);
  assert.match(get('aw-evidence').textContent, /partial/i);
  const opened = requests().slice(before);
  assert.ok(opened.includes('GET /sources'));
  assert.ok(opened.includes('GET /awareness'));
  assert.ok(opened.every(key => ['GET /sources', 'GET /awareness', 'GET /suggestions'].includes(key)));
});

test('signed out providers keep separate mailbox removal unavailable until the last account is removed', async () => {
  const info = { about: {}, has_model: true, computer: { connected: false }, documents: { connected: false },
    oauth: { google: false, microsoft: false }, oauth_accounts_listed: true,
    email: { imap_connected: true, imap_indexed: 2 }, calendar: { ics_connected: true, ics_indexed: 4 } };
  const { get, show, requests } = await openApp({ 'GET /sources': info });
  const box = get('ob-sources');
  await show('onboarding');
  assert.doesNotMatch(box.textContent, /Disconnect and forget|Google connected/);
  assert.match(box.textContent, /signed out.*Connectors/i);
  delete info.oauth_accounts_listed;
  await show('onboarding');
  assert.doesNotMatch(box.textContent, /Disconnect and forget/);
  info.oauth_accounts_listed = false;
  await box.button('Retry').onclick();
  assert.equal(box.querySelectorAll('button').filter(b => b.textContent === 'Disconnect and forget').length, 2);
  assert.deepEqual(requests().filter(key => /^(POST|DELETE) \/(sources|oauth)/.test(key)), []);
});

test('synced Mac data is visible without claiming an individual mailbox or calendar link', async () => {
  const info = { has_model: true, about: {}, computer: { connected: false }, documents: { connected: false },
    oauth: { google: false, microsoft: false }, oauth_accounts_listed: false,
    email: { imap_connected: false }, calendar: { ics_connected: false },
    mail_local: { connected: true, indexed: 13 }, calendar_local: { connected: true, indexed: 7 } };
  const { get, show, sent } = await openApp({ 'GET /sources': info, 'POST /sources/calendar/learn': { learned: [] } });
  await show('onboarding');
  const box = get('ob-sources');
  assert.match(box.textContent, /Mac Mail.{0,16}13 messages/);
  assert.match(box.textContent, /Mac Calendar.{0,16}7 events/);
  assert.ok(box.button('Connect email'));
  assert.ok(box.button('Connect calendar'));
  assert.doesNotMatch(box.textContent, /Disconnect and forget/);
  assert.equal(sent('POST /sources/calendar/learn').length, 0);
  await box.button('Learn from all connected calendars').onclick();
  assert.equal(sent('POST /sources/calendar/learn').length, 1);
  assert.equal(sent('POST /sources/email/learn').length, 0);
});

test('reopening the tour after a failed source load requests focus on return and after retry', async () => {
  const routes = { 'GET /sources': { error: 'Offline' } };
  const { get, requests } = await openApp(routes);
  const before = requests().length;
  const tour = get('feature-tour'), setup = get('v-onboarding'), sources = get('ob-sources');
  get('tour-open').onclick();
  tour.button('Find a document').onclick();
  tour.querySelector('.tour-open').onclick();
  await settle();
  assert.equal(setup.hidden, false);
  assert.equal(setup.focused, true);
  assert.ok(sources.querySelector('.fail'));

  setup.focused = false;
  get('intro-tour').onclick();
  tour.button('Prepare for a meeting').onclick();
  assert.equal(tour.querySelector('h2').focused, true);
  tour.querySelector('.tour-open').onclick();
  await settle();
  assert.equal(tour.open, false);
  assert.equal(setup.focused, true);
  assert.deepEqual(requests().slice(before), ['GET /sources']);

  routes['GET /sources'] = { about: {}, computer: { connected: false }, documents: { connected: false },
    calendar: { ics_connected: false }, email: { imap_connected: false } };
  const retry = sources.button('Retry');
  const targets = [setup, get('intro-tour'), get('ob-world'), sources];
  for (const node of targets) node.focused = false;
  retry.focus();
  await retry.onclick();
  assert.equal(setup.hidden, false);
  assert.ok(!sources.querySelector('.fail'));
  assert.ok(!sources.querySelectorAll('button').includes(retry));
  assert.ok(sources.querySelector('input'));
  assert.deepEqual(requests().slice(before), ['GET /sources', 'GET /sources']);
  const requestedFocus = node => node instanceof Element && !node.hidden && (node.focused || node.children.some(requestedFocus));
  assert.ok(targets.some(requestedFocus),
    'Retry was removed without requesting focus on a surviving setup control');
});

test('reopening the tour during a source load keeps the new topic in front until an explicit visit', async () => {
  let finish, popups = 0;
  const app = { id: 'manual', name: 'Manuals', category: 'Work', about: 'Find guides',
    sign_in: 'browser', url: 'https://manual.example/tools', state: 'not_added' };
  const { get, requests } = await openApp({
    'GET /sources': () => new Promise(resolve => { finish = resolve; }),
    'GET /apps': { apps: [app], vault: true },
    'GET /plugins': { installed: [], offered: [] },
  }, { open() { popups++; return null; } });
  const before = requests().length;
  const tour = get('feature-tour'), setup = get('v-onboarding'), plugins = get('v-plugins');
  get('tour-open').onclick();
  tour.button('Prepare for a meeting').onclick();
  assert.deepEqual(requests().slice(before), []);
  tour.querySelector('.tour-open').onclick();
  await settle();
  assert.equal(setup.hidden, false);
  assert.equal(setup.focused, true);
  setup.focused = false;
  get('intro-tour').onclick();
  tour.button('Use work apps').onclick();
  const title = tour.querySelector('h2').textContent;
  assert.equal(tour.querySelector('h2').focused, true);
  finish({ about: {}, has_model: true, model: 'Fixture', computer: { connected: false },
    documents: { connected: false }, calendar: { ics_connected: false }, email: { imap_connected: true, imap_indexed: 1 } });
  await settle();
  assert.equal(get('ob-sources').button('Learn from all connected mail').disabled, false);
  assert.equal(tour.open, true);
  assert.equal(tour.querySelector('h2').textContent, title);
  assert.equal(setup.focused, false);
  assert.equal(plugins.hidden, true);
  assert.deepEqual(requests().slice(before), ['GET /sources']);

  tour.querySelector('.tour-open').onclick();
  await settle();
  assert.equal(tour.open, false);
  assert.equal(tour.childElementCount, 0);
  assert.equal(plugins.hidden, false);
  assert.equal(plugins.focused, true);
  assert.ok(!get('sheet').open);
  get('p-apps').button('Connect').onclick();
  await settle();
  assert.equal(get('sheet').open, true);
  assert.equal(get('sheet-in').button('Close').focused, true);
  assert.equal(popups, 0);
  assert.deepEqual(requests().slice(before).sort(), ['GET /apps', 'GET /bills', 'GET /crypto', 'GET /plugins', 'GET /sources']);
});

test('Retry in Plugins keeps a keyboard destination after both failure and success', async () => {
  const routes = { 'GET /apps': { error: 'Offline' }, 'GET /plugins': { installed: [], offered: [] } };
  const { get, show } = await openApp(routes);
  await show('plugins');
  const page = get('v-plugins'), mine = get('p-mine');
  for (const apps of [{ error: 'Offline' }, { apps: [], vault: true }]) {
    const retry = mine.button('Retry');
    retry.focus();
    page.focused = false;
    routes['GET /apps'] = apps;
    await retry.onclick();
    assert.equal(page.focused, true);
    assert.ok(!mine.querySelectorAll('button').includes(retry));
  }
  assert.ok(!mine.querySelector('.fail'));
});

test('a delayed retry cannot focus a hidden page, interrupt the tour or override a newer retry', async () => {
  const snapshot = { about: {}, computer: { connected: false }, documents: { connected: false },
    calendar: { ics_connected: false }, email: { imap_connected: false } };
  for (const next of ['other', 'tour', 'newer']) {
    const routes = { 'GET /sources': { error: 'Offline' } };
    const { show, get } = await openApp(routes);
    await show('onboarding');
    const retry = get('ob-sources').button('Retry'), page = get('v-onboarding');
    let release;
    routes['GET /sources'] = () => new Promise(resolve => { release = resolve; });
    retry.focus();
    const pending = retry.onclick();
    await settle();
    if (next === 'other') await show('chat');
    if (next === 'tour') get('intro-tour').onclick();
    if (next === 'newer') {
      routes['GET /sources'] = { error: 'Offline again' };
      await retry.onclick();
    }
    page.focused = false;
    release(snapshot);
    await pending;
    assert.equal(page.focused, false);
    if (next === 'newer') assert.ok(get('ob-sources').querySelector('.fail'));
  }
});

const pick = (get, ...names) => get('files').onchange({ target: { files: names.map(name => ({ name, type: 'text/plain', size: 1 })) } });
function heldFiles() {
  const reads = [];
  class FileReader {
    readAsDataURL(file) {
      reads.push({ name: file.name, finish: () => { this.result = 'data:text/plain;base64,QQ=='; this.onload(); }, fail: () => this.onerror() });
    }
  }
  return { reads, FileReader };
}

test('a message waits until every selected file has been read', async () => {
  const { reads, FileReader } = heldFiles();
  const { get, sent } = await openApp({ 'POST /chat': { error: 'Offline' } }, { FileReader });
  pick(get, 'first.txt', 'second.txt');
  reads[0].finish();
  await settle();
  get('input').value = 'Use the attached revision';
  get('send').onsubmit(submit);
  await settle();
  assert.equal(sent('POST /chat').length, 0);
  assert.equal(get('input').value, 'Use the attached revision');
  assert.match(get('shares').textContent, /Reading 1 file/);
  reads[1].finish();
  await settle();
  get('send').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat').map(b => b.attachments.map(a => a.name)), [['first.txt', 'second.txt']]);
});

test('a file that cannot be read stays with the draft until it is retried or removed', async () => {
  const { reads, FileReader } = heldFiles();
  const { get, sent } = await openApp({ 'POST /chat': { error: 'Offline' } }, { FileReader });
  pick(get, 'broken.txt', 'fine.txt');
  reads[0].fail();
  await settle();
  reads[1].finish();
  await settle();
  get('input').value = 'Compare these';
  get('send').onsubmit(submit);
  await settle();
  assert.equal(sent('POST /chat').length, 0);
  assert.match(get('shares').textContent, /broken\.txt/);
  get('shares').button('Try again').onclick();
  await settle();
  reads[2].finish();
  await settle();
  get('send').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat')[0].attachments.map(a => a.name).sort(), ['broken.txt', 'fine.txt']);
});

test('removing a failed or stuck file lets the message go without it', async () => {
  const { reads, FileReader } = heldFiles();
  const { get, sent } = await openApp({ 'POST /chat': { error: 'Offline' } }, { FileReader });
  pick(get, 'broken.txt');
  reads[0].fail();
  await settle();
  get('shares').querySelectorAll('button').at(-1).onclick();
  pick(get, 'stuck.txt');
  await settle();
  get('shares').querySelectorAll('button').at(-1).onclick();
  get('input').value = 'Just the words';
  get('send').onsubmit(submit);
  await settle();
  reads[1].finish();
  await settle();
  assert.deepEqual(sent('POST /chat').map(b => [b.message, b.attachments.length]), [['Just the words', 0]]);
});

test('two selections made at once still share one limit on attachments', async () => {
  const { reads, FileReader } = heldFiles();
  const { get } = await openApp({}, { FileReader });
  const names = from => Array.from({ length: 4 }, (_, i) => from + i + '.txt');
  pick(get, ...names('a'));
  pick(get, ...names('b'));
  for (let i = 0; i < 8; i++) { reads.splice(0).forEach(r => r.finish()); await settle(); }
  assert.equal(get('shares').querySelectorAll('.ready').length, 6);
  assert.match(get('shares').textContent, /Not attached: b2\.txt, b3\.txt/);
});

test('neither Add nor a team message leaves a file behind that is still being read', async () => {
  const { reads, FileReader } = heldFiles();
  const { get, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': { ...transcript('First'), busy: true }, 'GET /approvals/live': [],
    'GET /events': { ok: true, body: { getReader: () => ({ read: () => new Promise(() => {}) }) } },
  }, { FileReader });
  await get('sessions').button('Chat A').onclick();
  await settle();
  assert.equal(get('go').textContent, 'Stop');
  pick(get, 'note.txt');
  get('input').value = 'Read this too';
  await get('add').onclick();
  await get('later').onclick();
  await settle();
  assert.equal(sent('POST /chat').length, 0);
  assert.equal(get('input').value, 'Read this too');
  reads[0].finish();
});

test('a file held over the composer never makes it a passing ring', () => {
  const rings = [...html.matchAll(/([^{}]+)\{[^{}]*animation:drop /g)].map(m => m[1].trim());
  assert.deepEqual(rings, ['.btn>.drop']);
  assert.doesNotMatch(script, /\$\('#composer'\)\.classList\.\w+\('drop'\)/);
});

const limits = { today: 0, month: 0, day_limit: 8, month_limit: 100, today_unpriced_calls: 0, unpriced_calls: 0, bots: [], unpriced: [], own_prices: [], prices_read: '2026-01-01' };
const usageWith = spending => ({
  budget: { today: { used: 0, limit: 500, left: 500 }, month: { used: 0, limit: 0, left: 0 }, projected_month: 0, level: 'normal' },
  spending: { ...limits, ...spending }, days: [], models: [], background_limit: 0, background_today: 0, fast_model: 'small', routing: true, main_model: 'large',
});

test('spending limits cannot be changed before the saved ones are known', async () => {
  let finish;
  const routes = { 'GET /usage': () => new Promise(resolve => { finish = resolve; }), 'POST /usage/spending': {} };
  const { get, show, sent } = await openApp(routes);
  await show('usage');
  assert.ok(get('u-usd-day').disabled && get('u-usd-month').disabled && get('u-money-save').disabled);
  get('u-usd-day').value = '6';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending'), []);
  finish(usageWith());
  await settle();
  assert.ok(!get('u-usd-day').disabled && !get('u-money-save').disabled);
  assert.equal(get('u-usd-month').value, '100');
});

test('spending saves only what was changed, and an emptied limit is removed', async () => {
  const routes = { 'GET /usage': usageWith({ bots: [{ id: 'pip', name: 'Pip', month: 0, unpriced_calls: 0, limit: 0 }], own_prices: [{ model: 'm', input: 1, output: 2 }] }), 'POST /usage/spending': {} };
  const { get, show, sent } = await openApp(routes);
  await show('usage');
  get('u-usd-day').value = '6';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending'), [{ day: 6 }]);
  get('u-usd-month').value = '';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending')[1], { month: null });
  get('u-prices').querySelectorAll('input')[1].value = '3';
  await get('u-money').onsubmit(submit);
  assert.deepEqual(sent('POST /usage/spending')[2], { prices: { m: { input: 1, output: 3 } } });
});

test('saving one part of Usage keeps unsaved changes in the other', async () => {
  const routes = { 'GET /usage': usageWith(), 'POST /usage/spending': {}, 'POST /usage': {} };
  const { get, show } = await openApp(routes);
  await show('usage');
  get('u-usd-day').value = '5';
  get('u-day').value = '900';
  routes['GET /usage'] = usageWith();
  routes['GET /usage'].budget.today.limit = 900;
  await get('u-save').onclick();
  assert.equal(get('u-usd-day').value, '5');
  get('u-fast').value = 'tiny';
  get('u-route').checked = false;
  routes['GET /usage'] = usageWith({ day_limit: 5 });
  await get('u-money').onsubmit(submit);
  assert.equal(get('u-fast').value, 'tiny');
  assert.equal(get('u-route').checked, false);
  assert.equal(get('u-usd-day').value, '5');
  // A page opened again after another client's change shows it where nothing was typed.
  routes['GET /usage'] = usageWith({ day_limit: 5, month_limit: 40 });
  await show('usage');
  assert.equal(get('u-usd-month').value, '40');
});

test('an amount typed while the last save is under way is kept', async () => {
  let finish;
  const routes = { 'GET /usage': usageWith(), 'POST /usage/spending': () => new Promise(resolve => { finish = resolve; }) };
  const { get, show, sent } = await openApp(routes);
  await show('usage');
  get('u-usd-day').value = '6';
  const saving = get('u-money').onsubmit(submit);
  await get('u-money').onsubmit(submit);
  assert.equal(sent('POST /usage/spending').length, 1);
  get('u-usd-day').value = '7';
  routes['GET /usage'] = usageWith({ day_limit: 6 });
  finish({});
  await saving;
  assert.equal(get('u-usd-day').value, '7');
});

test('a job keeps showing what it may do until a change to that is saved', async () => {
  const job = { ...onceJob, allow: 'write_file:*\nedit_file:*\nshell:*' };
  let finish;
  const routes = { 'GET /habits': { open: [] }, 'GET /schedules': [job], 'POST /schedules/8': () => new Promise(resolve => { finish = resolve; }) };
  const { get, show } = await openApp(routes);
  await show('reminders');
  const row = () => get('rem-list').querySelector('li'), may = () => row().querySelector('select');
  may().value = 'read';
  let pending = may().onchange();
  assert.ok(may().disabled);
  finish({ error: 'Offline' });
  await pending;
  assert.equal(may().value, 'commands');
  assert.ok(!may().disabled);
  assert.match(row().textContent, /May edit files and run commands/);
  assert.match(row().textContent, /not changed.*Offline/);
  may().value = 'read';
  pending = may().onchange();
  routes['GET /schedules'] = [{ ...job, allow: '' }];
  finish({ ok: true });
  await pending;
  assert.match(row().textContent, /Read only/);
  assert.match(row().textContent, /Saved/);
});

test('Escape closes a dialog without stopping the reply behind it', async () => {
  const { get, press, sent } = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': { ...transcript('First'), busy: true }, 'GET /approvals/live': [], 'POST /cancel': {},
    'GET /events': { ok: true, body: { getReader: () => ({ read: () => new Promise(() => {}) }) } },
  });
  await get('sessions').button('Chat A').onclick();
  await settle();
  get('sheet').open = true;
  press('Escape');
  await settle();
  assert.equal(sent('POST /cancel').length, 0);
  get('sheet').open = false;
  press('Escape');
  await settle();
  assert.equal(sent('POST /cancel').length, 1);
});

async function openAsked(routes = {}) {
  let next;
  const app = await openApp({
    'GET /sessions': chatList, 'GET /sessions/A': { ...transcript('First'), busy: true },
    'GET /approvals/live': [{ id: 'one', session_id: 'A', tool: 'shell', detail: 'first' }, { id: 'two', session_id: 'A', tool: 'shell', detail: 'second' }],
    'GET /events': { ok: true, body: { getReader: () => ({ read: () => new Promise(resolve => { next = resolve; }) }) } }, ...routes,
  });
  await app.get('sessions').button('Chat A').onclick();
  await settle();
  const event = async e => { next({ done: false, value: new TextEncoder().encode('data: ' + JSON.stringify({ session_id: 'A', ...e }) + '\n\n') }); await settle(); };
  return { ...app, event, asks: () => app.get('thread').querySelectorAll('.ask') };
}

test('a request answered or moved elsewhere leaves the conversation without touching the next one', async () => {
  const { asks, event, get } = await openAsked();
  assert.equal(asks().length, 2);
  await event({ type: 'approval_resolved', id: 'one', decision: 'deny' });
  assert.equal(asks().length, 1);
  assert.match(asks()[0].textContent, /second/);
  assert.match(get('thread').textContent, /answered/i);
  await event({ type: 'approval_parked', id: 'two', parked_id: 5 });
  assert.equal(asks().length, 0);
  assert.match(get('thread').textContent, /Waiting for you/);
});

test('an answer that did not arrive can be given again while the request still waits', async () => {
  const routes = { 'POST /approve': { error: 'Offline' } };
  const { asks, get } = await openAsked(routes);
  asks()[0].button('Allow once').onclick();
  await settle();
  assert.equal(asks().length, 2);
  assert.match(asks()[0].textContent, /Offline/);
  assert.ok(asks()[0].querySelectorAll('button').every(b => !b.disabled));
});

test('an answer to a request that is gone says so', async () => {
  let live = [{ id: 'one', session_id: 'A', tool: 'shell', detail: 'first' }];
  const { asks, get } = await openAsked({ 'GET /approvals/live': () => live, 'POST /approve': () => { live = []; return { error: 'That request is no longer waiting for an answer.' }; } });
  asks()[0].button('Allow once').onclick();
  await settle();
  assert.equal(asks().length, 0);
  assert.match(get('thread').textContent, /no longer waiting/);
});

test('Always allow says what it covers, and a serious one is given only after a second, later press', async t => {
  const ask = { session_id: 'A', tool: 'shell', detail: 'x', can_always: true, can_session: false };
  let now = 1e12; t.mock.method(Date, 'now', () => now);
  const { asks, sent } = await openAsked({
    'GET /approvals/live': [{ ...ask, id: 'plain', always_text: 'Commands that start with cargo.', always_serious: false }, { ...ask, id: 'pays', always_text: 'It can spend your money.', always_serious: true }],
    'POST /approve': {},
  });
  const [plain, pays] = asks();
  assert.match(plain.textContent, /Commands that start with cargo\./);
  plain.button('Always allow').onclick();
  await settle();
  assert.deepEqual(sent('POST /approve'), [{ id: 'plain', decision: 'always' }]);

  pays.button('Always allow…').onclick();
  assert.match(pays.textContent, /Always allow this\? It can spend your money\./);
  pays.button('Yes, always allow').onclick();
  await settle();
  assert.equal(sent('POST /approve').length, 1, 'a second click in the same moment gives nothing');
  pays.button('Go back').onclick();
  assert.doesNotMatch(pays.textContent, /spend your money/);
  pays.button('Always allow…').onclick();
  now += 1500;
  pays.button('Yes, always allow').onclick();
  await settle();
  assert.deepEqual(sent('POST /approve')[1], { id: 'pays', decision: 'always' });
});

test('a website is offered only where the core names one, and each choice needs its own confirmation', async t => {
  const ask = { session_id: 'A', tool: 'browser_click', detail: 'Buy', can_always: true, can_session: false, always_serious: true, always_text: 'It can spend your money.' };
  const here = { always_site: 'shop.example', always_site_text: 'Buying on shop.example. Any other site still asks.' };
  let now = 1e12; t.mock.method(Date, 'now', () => now);
  const { asks, sent } = await openAsked({
    'GET /approvals/live': [{ ...ask, ...here, id: 'near' }, { ...ask, ...here, id: 'wide' }, { ...ask, id: 'none', always_site: null, always_site_text: null }],
    'POST /approve': {},
  });
  const [near, wide, none] = asks();
  none.button('Always allow…').onclick();
  assert.deepEqual(none.querySelector('.sure').querySelectorAll('button').map(b => b.textContent), ['Go back', 'Yes, always allow']);

  near.button('Always allow…').onclick();
  assert.deepEqual(near.querySelector('.sure').querySelectorAll('button').map(b => b.textContent), ['Always allow on shop.example', 'Always allow on any site', 'Go back']);
  const [narrow, any] = near.querySelectorAll('.choice').map(c => c.textContent);
  assert.match(narrow, /Any other site still asks\./);
  assert.match(any, /spend your money/);
  assert.ok(near.querySelectorAll('button').every(b => !b.focused));
  near.button('Always allow on shop.example').onclick();
  await settle();
  assert.equal(sent('POST /approve').length, 0, 'a second click in the same moment gives nothing');
  now += 1500;
  near.button('Always allow on shop.example').onclick();
  await settle();
  assert.deepEqual(sent('POST /approve'), [{ id: 'near', decision: 'always_site' }]);

  wide.button('Always allow…').onclick();
  now += 1500;
  wide.button('Always allow on any site').onclick();
  await settle();
  assert.deepEqual(sent('POST /approve')[1], { id: 'wide', decision: 'always' });
});

test('a waiting step can be allowed on one website, and sends the card that was shown', async t => {
  let now = 1e12; t.mock.method(Date, 'now', () => now);
  const waiting = { id: 7, tool: 'browser_click', detail: 'Buy', origin: 'job', ts: 1, card: 'c7', always_text: 'It can spend your money.', always_site: 'shop.example', always_site_text: 'Buying on shop.example.' };
  const { get, sent } = await openApp({ 'GET /approvals': [waiting], 'POST /approvals/7': {} });
  const card = () => get('thread').querySelector('.wait');
  for (const [words, action] of [['Always allow on shop.example', 'always_site'], ['Always allow on any site', 'always']]) {
    card().button('Always allow…').onclick();
    now += 1500;
    card().button(words).onclick();
    await settle();
    assert.deepEqual(sent('POST /approvals/7').at(-1), { action, card: 'c7' });
  }
});

test('a waiting step allowed for good says so when the answer was not kept', async t => {
  let now = 1e12; t.mock.method(Date, 'now', () => now);
  const waiting = { id: 7, tool: 'shell', detail: 'make', origin: 'job', ts: 1, card: 'c7', always_text: 'Commands that start with make.' };
  const { get } = await openApp({ 'GET /approvals': [waiting], 'POST /approvals/7': { result: 'Done.', notice: 'Heron couldn’t save it.' } });
  const thread = get('thread');
  thread.querySelector('.wait').button('Always allow…').onclick();
  now += 1500;
  thread.querySelector('.wait').button('Yes, always allow').onclick();
  await settle();
  assert.match(thread.textContent, /Heron couldn’t save it\./);
});

test('what is always allowed is listed in Settings and can be taken back', async () => {
  let grants = [{ kind: 'tool', rule: 'shell:git *', text: 'Commands that start with git.', last_used: null }];
  const { get, show, sent } = await openApp({ 'GET /settings': { mcp: [], daemon_mode: 'ask' }, 'GET /grants': () => grants, 'DELETE /grants': () => { grants = []; return {}; } });
  await show('settings');
  await settle();
  assert.match(get('s-grants').textContent, /Commands that start with git\./);
  await get('s-grants').button('Take back').onclick();
  await settle();
  assert.deepEqual(sent('DELETE /grants'), [{ rule: 'shell:git *' }]);
  assert.match(get('s-grants').textContent, /Nothing yet/);
});

test('an allowed rule says when it was given and last used', async () => {
  const rule = (text, given, last_used) => ({ kind: 'tool', rule: text, text, given, last_used });
  const { get, show } = await openApp({ 'GET /grants': [rule('one', '2020-03-05T12:00:00Z', '2020-04-06T12:00:00Z'), rule('two', '2020-03-05T12:00:00Z', null), rule('three', null, null)] });
  await show('settings');
  await settle();
  const day = at => new Date(at).toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' });
  const given = `Allowed on ${day('2020-03-05T12:00:00Z')}`;
  assert.deepEqual(get('s-grants').querySelectorAll('small').map(n => n.textContent), [`${given} · Last used ${day('2020-04-06T12:00:00Z')}`, `${given} · Not used lately`, 'Not used lately']);
});

async function lookedAtPage(routes) {
  const app = await openApp({ 'GET /habits': { open: [] }, 'POST /page-watches/look': { title: 'Shop', prices: [] }, ...routes });
  app.get('pw-url').value = 'https://shop.example/a';
  app.get('pw-when').append(Object.assign(new Element('option'), { value: 'changes' }));
  await app.get('pw-look').onclick();
  app.get('pw-do').value = 'Tell me';
  return app;
}

test('a page watch is created once and a later edit stays in the form', async () => {
  let finish;
  const { get, sent } = await lookedAtPage({ 'POST /page-watches': () => new Promise(resolve => { finish = resolve; }) });
  get('pw-add').reset = () => { get('pw-url').value = get('pw-do').value = ''; };
  const first = get('pw-add').onsubmit(submit);
  await get('pw-add').onsubmit(submit);
  assert.equal(sent('POST /page-watches').length, 1);
  get('pw-do').value = 'Tell me the price';
  finish({ id: 3 });
  await first;
  assert.equal(get('pw-do').value, 'Tell me the price');
  finish = null;
  const again = get('pw-add').onsubmit(submit);
  assert.equal(sent('POST /page-watches').length, 2);
  finish({ error: 'Too many watches' });
  await again;
  assert.match(get('pw-err').textContent, /Too many/);
  assert.equal(get('pw-do').value, 'Tell me the price');
});

const watched = { id: 4, name: 'Shop', trigger: 'Shop', enabled: true, prompt: '', page: { url: 'https://shop.example', history: [], how_often: 'every hour', checked_at: 10 } };
for (const [what, routes, says] of [
  ['the request is refused', { 'POST /schedules/4/run': { error: 'Offline' } }, /Offline/],
  ['the result cannot be read', { 'POST /schedules/4/run': {} }, /may still be/],
]) {
  test('Check now can be used again when ' + what, async () => {
    const all = { 'GET /habits': { open: [] }, 'GET /schedules': [watched], ...routes };
    const { get, show } = await openApp(all, {}, run => run());
    await show('reminders');
    const check = get('pw-list').button('Check now');
    all['GET /schedules'] = { error: 'Gone' };
    await check.onclick();
    assert.ok(!check.disabled);
    assert.match(get('pw-list').textContent, says);
    assert.doesNotMatch(get('pw-list').textContent, /Looking…/);
  });
}

test('the log says what was allowed without claiming that it worked', async () => {
  const entry = decision => ({ ts: 1, tool: 'read_file', args: '{}', decision });
  const { get, show } = await openApp({
    'GET /audit': { intact: true, checked: 2, entries: [entry('allowed'), entry('denied-by-policy')] }, 'GET /changes?limit=100': { changes: [] }, 'GET /sessions?include_scheduled=true': [],
  });
  await show('activity');
  const told = get('audit').querySelectorAll('tr').slice(-2).map(r => r.querySelectorAll('td').at(-1).textContent);
  assert.deepEqual(told, ['Allowed', 'Blocked']);
  assert.match(script, /<th>Decision<\/th>/);
});

for (const [view, note, data] of [['followups', 'fu-note', { open: [], closed: [], mail: false, can_read_mail: false }], ['bills', 'bl-note', { bills: [], a_month: [], days: 3, on: false, can_read_mail: false }]]) {
  test(view + ' sends a Microsoft or Google user to a page that can connect them', async () => {
    const path = view === 'followups' ? 'follow-ups' : 'bills';
    const { get, show } = await openApp({ ['GET /' + path]: data });
    await show(view);
    assert.match(get(note).textContent, /Google or Microsoft.*Settings › Connectors on your Mac/);
    assert.match(get(note).textContent, /mailbox.*Getting to know you/);
  });
}

test('a second line for a call survives the delivery of the first', async () => {
  const call = { id: 'c1', agent_name: 'Pip', place: 'Zoom', shown_name: 'Pip', phase: 'listening', lines: [], started_at: 1 };
  let finish;
  const timers = [];
  const { get, show, sent } = await openApp({
    'GET /calls': { calls: [call], server: { address: 'x', has_key: true } }, 'GET /follow-ups': { open: [], closed: [] },
    'POST /calls/c1/say': () => new Promise(resolve => { finish = resolve; }),
  }, {}, run => timers.push(run));
  new Element('div').append(get('c-live'), get('c-past'));
  await show('calls');
  const form = get('c-live').querySelector('form'), line = form.querySelector('input'), go = form.button('Say it');
  line.value = 'Hello';
  const first = form.onsubmit(submit);
  line.value = 'One more thing';
  timers.splice(0).forEach(run => run());
  await settle();
  assert.ok(go.disabled);
  await form.onsubmit(submit);
  assert.equal(sent('POST /calls/c1/say').length, 1);
  finish({});
  await first;
  assert.equal(line.value, 'One more thing');
  assert.ok(!go.disabled);
});

test('a team starts once even when its members or goal change meanwhile', async () => {
  let finish;
  const accounts = ['a', 'b', 'c'].map(id => ({ id, name: id, model: 'm' }));
  const member = name => ({ name, strengths: ['planning', 'building', 'reviewing', 'researching'].map(skill => ({ skill, evidence: [] })) });
  const plan = { members: [member('a'), member('b')], roles: { lead: 0, builder: 0, reviewer: 1, researcher: 1 }, benchmarks_read: '2026' };
  const { get, show, sent } = await openApp({
    'GET /accounts': { accounts, clis: [], presets: [] }, 'POST /teams/plan': plan, 'POST /teams': () => new Promise(resolve => { finish = resolve; }),
  });
  await show('agents');
  who(get, 'Choose the team yourself');
  await settle();
  get('t-goal').value = 'Add a dark mode';
  const first = get('t-new').onsubmit(submit);
  const box = get('t-picks').querySelectorAll('input').at(-1);
  box.checked = false;
  box.onchange();
  await settle();
  assert.ok(get('t-go').disabled);
  get('t-goal').value = 'And another thing';
  await get('t-new').onsubmit(submit);
  assert.equal(sent('POST /teams').length, 1);
  finish({ error: 'Not now' });
  await first;
  assert.equal(get('t-goal').value, 'And another thing');
  assert.equal(get('t-go').disabled, false);
});

test('messages can be marked as read after a habit answer fails', async () => {
  const { get, show, sent } = await openApp({
    'GET /habits': { open: [proposal] }, 'GET /inbox': [{ id: 7, title: 'Reminder', body: 'Unread', ts: 1, read: false }],
    'POST /habits/h7/confirm': { error: 'Offline' }, 'POST /inbox/read': {},
  });
  await show('reminders');
  const list = get('inbox-list');
  await list.button('Confirm').onclick();
  await list.button('Mark all messages as read').onclick();
  assert.deepEqual(sent('POST /inbox/read'), [{ ids: [7] }], 'only what was shown');
});

test('the office keeps drawing when the chosen guest no longer has a desk', () => {
  let frames = 0;
  const office = officeStage(three => ({
    make() { const root = new (three().Group)(); return { root, model: root, dispose() {}, frame() {} }; },
  }), () => { frames++; }).mount();
  const agents = n => Array.from({ length: n }, (_, i) => ({ id: 'a' + i, name: 'A' + i, state: 'idle', look: {} }));
  const guest = { id: 'guest', name: 'Guest', state: 'idle', look: {} };
  office.update({ agents: [...agents(11), guest], board: null });
  office.select('guest');
  office.frame(0.1);
  office.update({ agents: [...agents(12), guest], board: null });
  office.frame(0.1);
  assert.equal(frames, 2);
  office.destroy();
});

async function openOffice(routes) {
  let changed, choose;
  const parts = () => ({ set() {}, destroy() {}, refresh() {} });
  const HeronOffice = {
    ready: Promise.resolve(), editor: parts, preview: parts, shuffle: () => ({ body: 'owl' }),
    mount: (host, { onPick }) => ((choose = onPick), { layout: { rows: 2 }, update() {}, select() {}, destroy() {}, cheer() {}, ready: () => false }),
    decorator: (host, bar, office, { onChange }) => { changed = onChange; return parts(); },
  };
  const app = await openApp(Object.assign(routes, {
    'GET /office/room': { plan: null }, 'GET /looks': { looks: {} },
    'GET /office': { agents: [{ id: 'pip', name: 'Pip', state: 'idle', saved: true, look: { body: 'fox' } }], board: null },
  }), { HeronOffice, HeronRoom: { clean: p => p, brief: p => p } });
  await app.show('office');
  await settle();
  return { ...app, choose, move: plan => changed(plan) };
}

test('an office that was not saved says so after Done and can be saved again', async () => {
  const routes = { 'POST /office/room': { error: 'Disk full' } };
  const { get, move, sent } = await openOffice(routes);
  get('o-edit').onclick();
  move({ chair: 1 });
  get('o-decorated').onclick();
  await settle();
  assert.match(get('o-saved').textContent, /not saved.*Disk full/);
  assert.match(html, /<div id="o-room">[^\n]*id="o-saved"/);
  get('o-edit').onclick();
  assert.match(get('o-saved').textContent, /not saved/);
  routes['POST /office/room'] = {};
  get('o-saved').button('Try again').onclick();
  await settle();
  assert.deepEqual(sent('POST /office/room'), [{ plan: { chair: 1 } }, { plan: { chair: 1 } }]);
  assert.equal(get('o-saved').textContent, '');
});

test('a look is called saved only once it is, and a refused one can be kept again or undone', async () => {
  const wanted = { body: 'owl' };
  const routes = { 'POST /looks/pip/describe': { look: wanted }, 'POST /looks/pip': { error: 'Disk full' } };
  const { get, sent, choose } = await openOffice(routes);
  choose('pip');
  get('o-words').value = 'An owl';
  await get('o-say').onsubmit(submit);
  assert.equal(get('o-keep').hidden, false);
  get('o-keep').onclick();
  assert.doesNotMatch(get('o-note2').textContent, /Saved/);
  await settle();
  assert.match(get('o-err').textContent, /not saved.*Disk full/);
  assert.equal(get('o-note2').textContent, '');
  assert.equal(get('o-keep').hidden || get('o-undo').hidden, false);
  routes['POST /looks/pip'] = { look: wanted };
  get('o-keep').onclick();
  await settle();
  assert.deepEqual(sent('POST /looks/pip'), [{ look: wanted }, { look: wanted }]);
  assert.equal(get('o-note2').textContent, 'Saved.');
  assert.equal(get('o-err').textContent, '');
  assert.equal(get('o-keep').hidden, true);
});

test('a key is asked for its models at once only when it names its provider, and choosing one keeps it', async () => {
  const preset = (id, key_starts) => ({ id, name: id, provider: 'http', base_url: `https://${id}.test/v1`, key_page: `https://${id}.test/keys`, key_starts });
  const { get, show, sent } = await openApp({
    'GET /accounts': { accounts: [], clis: [], presets: [preset('first', ['one-']), preset('second', ['two-']), preset('third', [])] },
    'POST /accounts/models': { models: ['big', 'small'] },
  });
  await show('agents');
  get('k-provider').value = 'first';
  const key = get('k-key'), model = get('k-model'), pick = get('k-model').closest('div').querySelectorAll('select')[0];
  const paste = async text => { key.value = text; key.oninput(); key.onchange(); await settle(); };
  await paste('unknown-1234567890');
  assert.equal(sent('POST /accounts/models').length, 0, 'nobody knows whose key this is');
  await paste('two-1234567890');
  assert.equal(get('k-provider').value, 'second');
  assert.deepEqual(sent('POST /accounts/models'), [{ provider: 'http', base_url: 'https://second.test/v1', key: 'two-1234567890' }]);
  pick.value = 'small'; pick.onchange();
  assert.equal(model.value, 'small');
  await paste('two-1234567899');
  assert.equal(model.value, 'small', 'a corrected key keeps the chosen model');
  get('k-provider').value = 'third'; get('k-provider').onchange();
  assert.equal(model.value, '', 'another provider has other models');
  await paste('unknown-1234567890');
  assert.equal(sent('POST /accounts/models').length, 2);
  pick.onkeydown({ key: 'Tab' }); await settle();
  assert.equal(sent('POST /accounts/models').length, 2, 'passing by with Tab asks nobody');
  pick.onpointerdown(); await settle();
  assert.equal(sent('POST /accounts/models').at(-1).base_url, 'https://third.test/v1', 'the owner asked');
});

test('the arrow keys in a list of models for a field with several names add only the one chosen', async () => {
  const { get, show } = await openApp({ 'POST /accounts/models': { models: ['big', 'small'] } });
  await show('settings');
  const field = get('s-fallback'), pick = field.closest('div').querySelectorAll('select')[0];
  field.value = 'mine';
  pick.onkeydown({ key: 'ArrowDown' }); await settle();
  for (const name of ['big', 'small']) { pick.onkeydown({ key: 'ArrowDown' }); pick.value = name; pick.onchange(); }
  assert.equal(field.value, 'mine');
  pick.onkeydown({ key: 'Enter', preventDefault() {} });
  assert.equal(field.value, 'mine, small');
  pick.onblur();
  assert.equal(field.value, 'mine, small');
  pick.onpointerdown(); pick.value = 'big'; pick.onchange();
  assert.equal(field.value, 'mine, small, big');
});

async function openModes(saved, window = {}) {
  const routes = { 'GET /settings': { mcp: [], daemon_mode: 'ask', mode: 'ask', workspace: '/home/pip/Heron', ...saved }, 'POST /settings': {} };
  const app = await openApp(routes, window);
  const radios = ['readonly', 'ask', 'auto', 'yolo'].map(value => Object.assign(new Element('input'), { value }));
  app.get('s-mode').append(...radios);
  await app.show('settings');
  const pick = value => radios.forEach(r => { r.checked = r.value === value; });
  return { ...app, radios, pick, saved: () => app.sent('POST /settings').at(-1) };
}

test('saving another setting leaves the permission mode and working folder alone', async () => {
  const { get, saved } = await openModes();
  get('s-fallback').value = 'spare';
  await get('settings').onsubmit(submit);
  assert.equal(saved().fallback_models, 'spare');
  assert.ok(!('mode' in saved()) && !('workspace' in saved()));
});

test('a mode and folder chosen in Settings are saved, and Don’t ask is confirmed first', async () => {
  const asked = [];
  let yes = false;
  const { get, pick, sent, saved } = await openModes({}, { confirm: text => { asked.push(text); return yes; } });
  pick('yolo');
  await get('settings').onsubmit(submit);
  assert.equal(asked.length, 1);
  assert.equal(sent('POST /settings').length, 0);
  assert.ok(!get('s-save').disabled);
  yes = true;
  await get('settings').onsubmit(submit);
  assert.equal(saved().mode, 'yolo');
  pick('readonly');
  get('s-ws').value = '/home/pip/Other';
  await get('settings').onsubmit(submit);
  assert.equal(asked.length, 2);
  assert.deepEqual([saved().mode, saved().workspace], ['readonly', '/home/pip/Other']);
});

test('follow-ups found in mail are forgotten only after a yes', async () => {
  let yes = false;
  const { get, show, sent } = await openApp({
    'GET /follow-ups': { open: [], closed: [], mail: true, can_read_mail: true, wait_days: 3 }, 'POST /follow-ups': { open: [], closed: [], mail: true, can_read_mail: true, wait_days: 3 },
  }, { confirm: () => yes });
  await show('followups');
  await get('fu-forget').onclick();
  assert.equal(sent('POST /follow-ups').length, 0);
  yes = true;
  await get('fu-forget').onclick();
  await settle();
  assert.equal(sent('POST /follow-ups').length, 1);
});

test('a failed request on a one-click control says so', async () => {
  const task = { id: 4, title: 'Buy tea', notes: '', status: 'open', owner: 'me' };
  const { get, show } = await openApp({
    'GET /tasks': [task], 'GET /sources': { about: {}, computer: {}, documents: {}, calendar: {}, email: {} },
    'POST /onboarded': { error: 'Offline' }, 'DELETE /telegram': { error: 'Offline' },
    'DELETE /tasks/4': { error: 'Offline' }, 'POST /tasks/4': { error: 'Offline' },
  });
  await show('tasks');
  const box = get('task-list').querySelector('input');
  box.checked = true;
  await box.onchange();
  assert.equal(get('task-err').textContent, 'Offline');
  assert.equal(box.checked, false);
  get('task-err').textContent = '';
  await get('task-list').button('Remove').onclick();
  assert.equal(get('task-err').textContent, 'Offline');
  await get('tg-remove').onclick();
  assert.equal(get('tg-status').textContent, 'Offline');
  await get('ob-finish').onclick();
  assert.equal(get('ob-finish-err').textContent, 'Offline');
  assert.equal(get('ob-finish-err').hidden, false);
});

test('a dismissal that did not arrive keeps the request and says so', async () => {
  const { get } = await openApp({
    'GET /approvals': [{ id: 'a1', tool: 'shell', origin: 'Tidy up', ts: 1, summary: 'ls', card: 'c' }], 'POST /approvals/a1': { error: 'Offline' },
  });
  await settle();
  const box = get('thread').querySelectorAll('.wait')[0];
  await box.button("Don't do it").onclick();
  assert.match(get('thread').textContent, /Offline/);
  assert.equal(get('thread').querySelectorAll('.wait').length, 1);
});

test('changed app tools are accepted under their full name, and a refusal is shown', async () => {
  const routes = { 'GET /settings': { mcp: ['my notes/work: 3 tools'], mcp_changed: ['my notes/work'], daemon_mode: 'ask' }, 'POST /mcp/my%20notes%2Fwork/accept': { error: 'Offline' } };
  const { get, show, sent } = await openApp(routes);
  await show('settings');
  await get('s-apps').button('Accept the changed tools').onclick();
  assert.equal(sent('POST /mcp/my%20notes%2Fwork/accept').length, 1);
  assert.match(get('s-apps').textContent, /Offline/);
});

test('Usage lists paid requests without a confirmed cost and hides the list when there are none', async () => {
  const routes = { 'GET /usage': usageWith(), 'GET /spend/unconfirmed': { requests: [{ id: 3, provider: 'api.openai.com', model: 'voice', estimate_usd: 0.03, at: 1000 }] } };
  const { get, show } = await openApp(routes);
  await show('usage');
  await settle();
  assert.equal(get('u-open').hidden, false);
  assert.match(get('u-open-list').textContent, /voice.*api\.openai\.com.*\$0\.03/);
  routes['GET /spend/unconfirmed'] = { requests: [] };
  await show('usage');
  await settle();
  assert.equal(get('u-open').hidden, true);
  routes['GET /spend/unconfirmed'] = { error: 'Offline' };
  await show('usage');
  await settle();
  assert.match(get('u-open-list').textContent, /Offline/);
});

test('a streaming reply is drawn once a frame and is whole at the end', async () => {
  const frames = [], encoder = new TextEncoder();
  let push;
  const lines = ['One ', 'two ', 'three'].map(text => `data: ${JSON.stringify({ type: 'text', text })}\n\n`);
  const reader = { read: () => new Promise(resolve => { push = text => resolve(text === null ? { done: true } : { done: false, value: encoder.encode(text) }); }) };
  const { get } = await openApp({ 'POST /chat': { ok: true, body: { getReader: () => reader } } }, { requestAnimationFrame: f => frames.push(f) });
  get('input').value = 'Count';
  get('send').onsubmit(submit);
  await settle();
  frames.length = 0;
  push(lines.join(''));
  await settle();
  const prose = get('thread').querySelectorAll('.prose')[0];
  assert.ok(prose, 'the reply is on the page');
  assert.equal(frames.length, 1);
  assert.equal(prose.innerHTML, undefined);
  frames.shift()();
  assert.match(prose.innerHTML, /One two three/);
  push('data: {"type":"text","text":" four"}\n\ndata: {"type":"done"}\n\n');
  await settle();
  assert.match(prose.innerHTML, /One two three four/);
});

// A character's movement, stepped at 60 frames a second: how high it is and which way its body faces.
function character() {
  const context = vm.createContext({});
  vm.runInContext(readFileSync(join(__dirname, '..', 'shared/HeronAvatar/Characters/characters.js'), 'utf8'), context);
  const script = context.HeronCharacters, model = script.build({}), at = model.bones.findIndex(bone => bone.name === 'root'), rest = model.bones[at].rest[1];
  const place = out => {
    const [x, y, z, w] = out.slice(at * 11 + 3, at * 11 + 7);
    return { height: out[at * 11 + 1] - rest, facing: Math.atan2(2 * (x * z + y * w), 1 - 2 * (x * x + y * y)) };
  };
  return { make: id => script.actor(model, id), place };
}

// The largest change between two frames. `pose(frame)` names the state, `reactions[frame]` what starts just before that frame.
function largestStep({ make, place }, frames, pose = () => 'stand', reactions = {}) {
  const actor = make();
  let last, height = 0, facing = 0;
  for (let i = 1; i <= frames; i++) {
    if (reactions[i]) actor.react(reactions[i], (i - 1) / 60);
    const now = place(actor.frame({ pose: pose(i), time: i / 60, dt: 1 / 60 }));
    if (last) {
      height = Math.max(height, Math.abs(now.height - last.height));
      facing = Math.max(facing, Math.abs(Math.atan2(Math.sin(now.facing - last.facing), Math.cos(now.facing - last.facing))));
    }
    last = now;
  }
  return { height, facing, end: last.height };
}

test('a reaction that cuts in on a hop does not drop the character or spin it round at once', () => {
  const figure = character(), normal = largestStep(figure, 300, undefined, { 30: 'party' });
  for (const reactions of [{ 30: 'tap', 54: 'tap' }, { 30: 'party', 110: 'tap' }, { 30: 'tap', 66: 'hello' }]) {
    const cut = largestStep(figure, 300, undefined, reactions);
    assert.ok(cut.height <= normal.height * 1.1, `height ${cut.height}`);
    assert.ok(cut.facing <= normal.facing * 1.1, `facing ${cut.facing}`);
  }
});

test('a cheer starts on the ground and lands, however long it lasts', () => {
  const figure = character();
  for (let length = 6; length <= 240; length += 9) {
    const cheer = largestStep(figure, length + 120, frame => frame >= 37 && frame < 37 + length ? 'cheer' : 'stand');
    assert.ok(cheer.height <= .03, `${length} frames: ${cheer.height}`);
    assert.ok(Math.abs(cheer.end) < .001, `${length} frames: left at ${cheer.end}`);
  }
});

test('two characters with the same look move apart once each is told whose it is', () => {
  const figure = character(), alike = (first, second) => {
    const a = figure.make(first), b = figure.make(second);
    let same = 0;
    for (let i = 1; i <= 600; i++) {
      const now = { time: i / 60, dt: 1 / 60 };
      if (a.frame(now).join() === b.frame(now).join()) same++;
    }
    return same;
  };
  assert.equal(alike(), 600);
  assert.equal(alike(undefined, ''), 600);
  assert.ok(alike('planner', 'reviewer') < 60);
});

const bolt = { id: 'bolt', name: 'Bolt', call_names: ['Bolt'], instructions: 'Make small changes.', mode_ceiling: 'ask', account: null, model: null, identity: { title: 'Writes code', personality: 'Direct', expertise: ['code'] }, look: { body: 'dragon' } };
const sage = { ...bolt, id: 'sage', name: 'Sage', call_names: ['Sage'], identity: { title: 'Checks work', personality: '', expertise: [] } };
const aiAccounts = (main = { account: 'g', name: 'Gemini', model: 'flash' }) => ({ clis: [], presets: [], main,
  accounts: [{ id: 'c', name: 'Claude', model: 'opus', provider_name: 'Claude Code' }, { id: 'g', name: 'Gemini', model: 'flash', provider_name: 'Google' }] });
const team = { kind: 'team', members: [{ agent: 'bolt' }, { agent: 'sage' }], names: ['Bolt', 'Sage'], roles: { lead: 0, builder: 0, reviewer: 1, researcher: 1 }, line: 'Bolt builds it, Sage checks it.' };
const teamPlan = { benchmarks_read: '2026', roles: { lead: 1, builder: 1, reviewer: 0, researcher: 0 },
  members: ['Bolt', 'Sage'].map(name => ({ name, strengths: ['planning', 'building', 'reviewing', 'researching'].map(skill => ({ skill, evidence: [] })) })) };
const agentRoutes = more => ({ 'GET /agents': [{ id: 'heron', name: 'Pip', look: { body: 'heron' } }, bolt, sage].map(a => ({ ...a })), 'GET /accounts': aiAccounts(), 'POST /teams/plan': teamPlan, ...more });
const profile = (get, at) => { get('a-list').querySelectorAll('.open')[at].onclick(); return get('sheet-in'); };
const type = (get, words) => { get('t-goal').value = words; get('t-goal').oninput(); };

test('the pick shows after typing pauses, drops a stale answer, and Change ticks the same team and roles', async () => {
  const timers = [], answers = [];
  const { get, show, sent } = await openApp(agentRoutes({ 'POST /agent-picks': () => new Promise(resolve => answers.push(resolve)) }), {}, f => { timers.push(f); });
  await show('agents');
  const pause = () => timers.splice(0).forEach(f => f());
  type(get, 'Add a dark'); pause();
  type(get, 'Add a dark mode');
  answers.shift()({ ...team, line: 'Old answer.' });
  await settle();
  assert.equal(get('w-pick').hidden, true);
  pause(); answers.shift()(team); await settle();
  assert.equal(get('w-pick').hidden, false);
  assert.match(get('w-pick').textContent, /Bolt builds it, Sage checks it\./);
  assert.deepEqual(sent('POST /agent-picks').map(b => b.goal), ['Add a dark', 'Add a dark mode']);
  get('w-pick').button('Change').onclick();
  await settle();
  assert.equal(get('w-team').hidden, false);
  const ticked = get('t-picks').querySelectorAll('label').filter(l => l.querySelector('input').checked);
  assert.deepEqual(ticked.map(l => l.querySelector('div').children[0]), ['Bolt', 'Sage']);
  assert.deepEqual(get('t-roles').querySelectorAll('select').map(s => s.value), ['0', '0', '1', '1']);
  assert.match(get('t-copy').textContent, /Work in its own copy of a project/);
  assert.equal(get('t-copy').querySelector('input').checked, false);
});

for (const [kind, answer, to, kept] of [
  ['the main agent', { kind: 'main', members: [], names: [], roles: null, line: 'Pip does it.' }, {}, 'Fix the sign-in'],
  ['one agent', { kind: 'agent', members: [{ agent: 'bolt' }], names: ['Bolt'], roles: null, line: 'Bolt does it.' }, { agent: 'bolt' }, '@Bolt Fix the sign-in'],
]) {
  test('Start gives ' + kind + ' the words once, asks for the pick if it has none, and keeps them on failure', async () => {
    const { get, show, sent } = await openApp(agentRoutes({ 'POST /agent-picks': answer, 'POST /chat': { error: 'Offline' } }));
    await show('agents');
    get('t-goal').value = 'Fix the sign-in';
    const first = get('t-new').onsubmit(submit);
    await get('t-new').onsubmit(submit);
    await first;
    await settle();
    assert.equal(sent('POST /agent-picks').length, 1);
    assert.deepEqual(sent('POST /chat'), [{ session_id: null, message: 'Fix the sign-in', ...to, attachments: [] }]);
    assert.equal(get('thread').querySelector('.you').textContent, 'Fix the sign-in');
    assert.equal(get('input').value, kept);
    assert.match(get('thread').textContent, /Offline/);
    assert.equal(sent('POST /teams').length, 0);
  });
}

test('Start sends a picked team its members and roles once', async () => {
  const routes = agentRoutes({ 'POST /agent-picks': team, 'POST /teams': { error: 'Not now' } });
  const { get, show, sent } = await openApp(routes);
  await show('agents');
  get('t-goal').value = 'Add a dark mode';
  await get('t-new').onsubmit(submit);
  assert.match(get('t-err').textContent, /Not now/);
  assert.equal(get('t-goal').value, 'Add a dark mode');
  assert.deepEqual(sent('POST /teams'), [{ goal: 'Add a dark mode', members: team.members, roles: team.roles }]);
  assert.equal(sent('POST /chat').length, 0);
});

test('Start keeps the words when no pick can be had, and a named agent needs none', async () => {
  const { get, show, sent } = await openApp(agentRoutes({ 'POST /chat': { error: 'Offline' } }));
  await show('agents');
  get('t-goal').value = 'Check it';
  await get('t-new').onsubmit(submit);
  assert.match(get('t-err').textContent, /Nothing was started/);
  assert.equal(get('t-goal').value, 'Check it');
  assert.equal(sent('POST /chat').length, 0);
  who(get, 'Sage');
  await get('t-new').onsubmit(submit);
  await settle();
  assert.deepEqual(sent('POST /chat').map(b => [b.agent, b.message]), [['sage', 'Check it']]);
  assert.equal(sent('POST /agent-picks').length, 1);
});

// The pickers save once a choice has stood for a moment.
async function profileApp(more) {
  const timers = [], routes = agentRoutes(more);
  const app = await openApp(routes, {}, f => { timers.push(f); });
  await app.show('agents');
  const pause = async () => { timers.splice(0).forEach(f => f()); await settle(); };
  const choose = async (select, value) => { select.value = value; select.onchange(); await pause(); };
  const open = at => { const sheet = profile(app.get, at), [provider, model] = sheet.querySelectorAll('select'); return { sheet, provider, model, name: sheet.querySelectorAll('input')[0] }; };
  return { ...app, routes, pause, choose, open };
}
const offers = select => select.options.map(o => o.textContent);

test('a profile saves an agent\'s provider and model, and shows the old one when that fails', async () => {
  const { get, routes, sent, choose, open } = await profileApp({ 'POST /agents/bolt': { error: 'Disk full' }, 'POST /accounts/c/check': { ready: true, models: ['opus', 'sonnet'] } });
  const { sheet, provider, model, name } = open(1);
  assert.deepEqual(offers(provider), ['Same as Pip', 'Claude', 'Gemini', 'Connect another…']);
  assert.deepEqual(offers(model), ['Same as Pip', 'Another model…']);
  await choose(provider, 'c');
  assert.equal(provider.value, '');
  assert.match(sheet.textContent, /Not saved\. Disk full/);
  routes['POST /agents/bolt'] = { ...bolt, account: 'c' };
  await choose(provider, 'c');
  assert.equal(provider.value, 'c');
  model.onpointerdown(); await settle();
  assert.deepEqual(offers(model), ['Its usual model', 'opus', 'sonnet', 'Another model…']);
  routes['POST /agents/bolt'] = { error: 'Disk full' };
  await choose(model, 'sonnet');
  assert.equal(model.value, '');
  await choose(model, '+');
  const typed = name.closest('label');
  assert.equal(typed.hidden, false);
  routes['POST /agents/bolt'] = { ...bolt, account: 'c', model: 'my-own' };
  name.value = ' my-own '; name.onkeydown({ key: 'Enter', preventDefault() {} }); name.onblur(); await settle();
  assert.equal(typed.hidden, true);
  assert.equal(model.value, 'my-own');
  assert.deepEqual(offers(model), ['Its usual model', 'my-own', 'opus', 'sonnet', 'Another model…']);
  assert.deepEqual(sent('POST /agents/bolt'), [{ account: 'c', model: '' }, { account: 'c', model: '' }, { account: 'c', model: 'sonnet' }, { account: 'c', model: 'my-own' }]);
  await choose(provider, '+');
  assert.equal(get('acc').open, true);
  assert.equal(provider.value, 'c');
});

test('arrowing through a closed picker saves only where it stops, on a pause or on leaving', async () => {
  const { sent, pause, open } = await profileApp({ 'POST /agents/bolt': { ...bolt, account: 'g' }, 'POST /accounts/models': { models: ['big', 'small'] } });
  const { provider, model } = open(1);
  model.onkeydown({ key: 'ArrowDown' }); await settle();
  for (const value of ['big', 'small']) { model.value = value; model.onchange(); }
  model.value = ''; model.onchange();
  await pause();
  assert.deepEqual(sent('POST /agents/bolt'), [], 'back where it was');
  for (const value of ['c', 'g']) { provider.value = value; provider.onchange(); }
  assert.deepEqual(sent('POST /agents/bolt'), []);
  provider.onblur(); await settle();
  await pause();
  assert.deepEqual(sent('POST /agents/bolt'), [{ account: 'g', model: '' }]);
});

test('the main agent\'s profile saves through its own route and rolls back a refusal', async () => {
  const { routes, sent, choose, open } = await profileApp({ 'POST /accounts/main': { error: 'That account is not ready.' }, 'POST /accounts/g/check': { ready: true, models: ['flash', 'pro'] } });
  const { sheet, provider, model } = open(0);
  assert.equal(provider.value, 'g');
  assert.equal(model.value, 'flash');
  await choose(provider, 'c');
  assert.equal(provider.value, 'g');
  assert.match(sheet.textContent, /Not saved\. That account is not ready\./);
  routes['POST /accounts/main'] = { account: 'g', name: 'Gemini', model: 'pro' };
  model.onpointerdown(); await settle();
  await choose(model, 'pro');
  assert.equal(model.value, 'pro');
  assert.deepEqual(sent('POST /accounts/main'), [{ account: 'c', model: '' }, { account: '', model: 'pro' }]);
});

test('a described change is shown first and saved only with Use it', async () => {
  const change = { instructions: 'Write a test for every change.' };
  const { get, show, sent } = await openApp(agentRoutes({ 'POST /agents/bolt/suggest': { change, note: '' }, 'POST /agents/bolt': { ...bolt, ...change } }));
  await show('agents');
  const sheet = profile(get, 1), words = sheet.querySelectorAll('textarea')[0], form = words.closest('form');
  words.value = 'Be stricter about tests';
  await form.onsubmit(submit);
  assert.match(sheet.querySelector('.change').textContent, /Now: Make small changes\.\nNew: Write a test/);
  sheet.button('No, thanks').onclick();
  assert.equal(sheet.querySelector('.change'), undefined);
  await form.onsubmit(submit);
  assert.deepEqual(sent('POST /agents/bolt'), []);
  await sheet.button('Use it').onclick();
  assert.deepEqual(sent('POST /agents/bolt'), [change]);
});

test('the team shown is the ticked one, and a missing score is said once', async () => {
  const planFor = members => ({ benchmarks_read: '2026', roles: { lead: 0, builder: 0, reviewer: members.length - 1, researcher: 0 },
    members: members.map(m => ({ name: m.agent || m.account, strengths: ['planning', 'building', 'reviewing', 'researching'].map(skill => ({ skill, evidence: [] })) })) });
  let app;
  app = await openApp(agentRoutes({ 'POST /teams/plan': () => planFor(app.sent('POST /teams/plan').at(-1).members) }));
  const { get } = app;
  await app.show('agents'); who(get, 'Choose the team yourself'); await settle();
  const ticked = get('t-picks').querySelectorAll('label').filter(l => l.querySelector('input').checked);
  const members = app.sent('POST /teams/plan').at(-1).members;
  assert.equal(members.length, ticked.length);
  const names = planFor(members).members.map(m => m.name);
  for (const select of get('t-roles').querySelectorAll('select')) assert.deepEqual(select.children.map(o => o.textContent), names);
  assert.equal(get('t-roles').textContent.split('No published score').length - 1, 1);
  assert.doesNotMatch(get('t-picks').textContent, /default model|Provider in Settings/);
});

test('a drafted agent is not added before its button', async () => {
  const draft = { name: 'Bramble', identity: { title: 'Watches bills', personality: 'Precise', expertise: ['bills'] }, look: { body: 'bear' }, instructions: 'Watch the bills.', mode_ceiling: 'ask', starter: 'finance', note: 'Check the title.' };
  const { get, show, sent } = await openApp(agentRoutes({ 'POST /agent-drafts': draft, 'POST /agents': { id: 'bramble' } }));
  await show('agents');
  const add = openAdd(get), words = add.querySelectorAll('textarea')[0];
  words.value = 'Someone for my bills';
  await words.closest('form').onsubmit(submit);
  assert.deepEqual(sent('POST /agent-drafts'), [{ words: 'Someone for my bills' }]);
  assert.match(add.textContent, /Check the title\./);
  assert.deepEqual(sent('POST /agents'), []);
  add.button('Add Bramble');
  await add.querySelector('.drafted').onsubmit(submit);
  const { note, ...body } = draft;
  assert.deepEqual(sent('POST /agents'), [body]);
});

test('an agent is archived by name, brought back, and deleted for good only on a yes', async () => {
  const asked = [], window = { confirm: text => { asked.push(text); return !/for good/.test(text) || window.sure; } };
  const away = { 'GET /archived-agents': { agents: [] } };
  const routes = agentRoutes({ 'GET /archived-agents': () => away['GET /archived-agents'], 'DELETE /agents/bolt': { archived: true },
    'POST /archived-agents/bolt/restore': bolt, 'DELETE /archived-agents/bolt': { deleted: true } });
  const { get, show, sent } = await openApp(routes, window);
  await show('agents');
  assert.equal(get('a-old').hidden, true);
  away['GET /archived-agents'] = { agents: [{ id: 'bolt', name: 'Bolt', title: 'Writes code' }] };
  get('a-list').querySelectorAll('.pop')[1].button('Archive').onclick();
  await settle();
  assert.match(asked[0], /Archive Bolt\? You can bring it back/);
  assert.equal(sent('DELETE /agents/bolt').length, 1);
  assert.equal(get('a-old').hidden, false);
  assert.equal(get('a-old-n').textContent, 'Archived agents (1)');
  await get('a-old-list').button('Bring back').onclick();
  assert.equal(sent('POST /archived-agents/bolt/restore').length, 1);
  await get('a-old-list').button('Delete for good').onclick();
  assert.match(asked.at(-1), /Delete Bolt for good/);
  assert.equal(sent('DELETE /archived-agents/bolt').length, 0);
  window.sure = true;
  await get('a-old-list').button('Delete for good').onclick();
  assert.equal(sent('DELETE /archived-agents/bolt').length, 1);
});

test('cards tell who waits or works, group work is one list, and accounts are one line', async () => {
  const { get, show } = await openApp(agentRoutes({
    'GET /office': { agents: [{ id: 'heron', state: 'idle' }, { id: 'bolt', state: 'working', session_id: 's1' }, { id: 'sage', state: 'waiting', session_id: 's2' }] },
    'GET /sessions?include_scheduled=true': [{ id: 's1', title: 'Sign-in page', updated_at: 5 }],
    'GET /teams': { teams: [{ session_id: 's1', title: 'Dark mode', status: 'done', members: [{ name: 'Bolt' }] }] },
    'GET /opinions': { opinions: [{ id: 'o1', at: 9, question: 'Move office?', voices: ['A', 'B'], stage: 'done', differ: 2 }] },
  }));
  await show('agents');
  const cards = get('a-list').querySelectorAll('.acard');
  // Who needs the owner comes first, then who works, then who is free.
  assert.match(cards[0].textContent, /Waiting for your yes.*Review/);
  assert.ok(cards[0].classList.contains('wait'));
  assert.match(cards[1].textContent, /Working on “Sign-in page”/);
  assert.match(cards[2].textContent, /PipYour main agentReady/);
  assert.deepEqual(get('g-list').querySelectorAll('b').map(b => b.textContent), ['Move office?', 'Dark mode']);
  assert.match(get('acc-line').textContent, /2 AI accounts connected\. No known problems\.Manage/);
});

const crypto_page = more => ({ accounts: [{ id: 'a', name: 'Binance', kind: 'Binance', wallet: false, standing: 'Not licensed in the Philippines.', can_trade: true, pretend: false, live: false, usd: '12.5', unknown_tokens: 0, at: 1, problem: '', holdings: [{ coin: 'BTC', amount: '0.1', usd: '12.50' }] }],
  platforms: [{ id: 'okx', name: 'OKX', trades: false, passphrase: true, standing: 'Not licensed.' }], chains: [{ id: 'solana', name: 'Solana' }], alerts: [], trades: [], practice: [{ coin: 'PHP', amount: '100000' }], practised: false, spent_today: '0.00',
  can_keep_keys: true, in_chat: false, tell_changes: false, stopped: false, per_trade: '20', per_day: '50', ...more });

test('a crypto trade shows its total and is placed only by the button under it, once', async () => {
  const routes = { 'GET /bills': { bills: [], a_month: [], days: 3, on: false, can_read_mail: false }, 'GET /crypto': crypto_page(), 'POST /crypto/trades': { id: 'p1', pretend: true, text: 'Practice trade. No real money moves.\nTotal: at most 500 PHP' }, 'POST /crypto/trades/p1/place': { text: 'Practice trade done.' } };
  const { get, show, sent } = await openApp(routes);
  await show('bills');
  assert.ok(get('cr-accounts').querySelector('input').disabled, 'real trades wait for a practice trade');
  get('cr-side').value = 'buy'; get('cr-coin').value = 'BTC'; get('cr-much').value = '1,500';
  await get('cr-trade').onsubmit(submit);
  assert.equal(sent('POST /crypto/trades')[0].money, '1500');
  assert.match(get('cr-card').textContent, /Total: at most 500 PHP/);
  assert.equal(sent('POST /crypto/trades/p1/place').length, 0);
  await get('cr-card').button('Make the practice trade').onclick();
  assert.equal(sent('POST /crypto/trades/p1/place').length, 1);
  assert.match(get('cr-card').textContent, /done/);
});

test('a crypto key leaves the page once it is connected and stays when it is refused', async () => {
  const routes = { 'GET /apps': { apps: [], vault: true }, 'GET /plugins': { installed: [], offered: [], suggested: [] }, 'DELETE /crypto/accounts/a': crypto_page({ accounts: [] }), 'GET /bills': { bills: [], a_month: [], days: 3, on: false, can_read_mail: false }, 'GET /crypto': crypto_page({ accounts: [] }), 'POST /crypto/accounts': { error: 'This key can move coins out of your account.' } };
  const { get, show, sent } = await openApp(routes);
  await show('bills');
  await get('cr-open').onclick();
  await settle();
  assert.ok(!get('v-plugins').hidden && get('cr-add').open);
  get('cr-where').value = 'okx'; get('cr-where').onchange();
  assert.ok(get('cr-by-address').hidden && !get('cr-pass-row').hidden);
  get('cr-key').value = 'k'; get('cr-secret').value = 's'; get('cr-pass').value = 'p';
  await get('cr-connect').onsubmit(submit);
  assert.match(get('cr-add-err').textContent, /move coins out/);
  assert.equal(get('cr-secret').value, 's');
  routes['POST /crypto/accounts'] = crypto_page();
  await get('cr-connect').onsubmit(submit);
  assert.equal(get('cr-secret').value, '');
  assert.deepEqual(sent('POST /crypto/accounts')[1], { exchange: { platform: 'okx', key: 'k', secret: 's', passphrase: 'p' } });
  await get('cr-mine').button('Remove').onclick();
  assert.equal(sent('DELETE /crypto/accounts/a').length, 1);
  assert.equal(get('cr-mine').hidden, true);
});
