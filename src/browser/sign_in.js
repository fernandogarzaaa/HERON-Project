// Runs in an isolated world of the page, so the page's own scripts cannot see or replace anything here.
// Every step looks at the live page again before it touches it. A password is only ever an argument;
// it is never returned, logged or put in an attribute.
async function heronSignIn(step, site, username, password) {
  const getter = (proto, name) => Object.getOwnPropertyDescriptor(proto, name).get;
  // A field named "action" or "elements" hides the form's own property, so the prototype is asked.
  const formAction = f => f.getAttribute('action') || '';
  const formElements = f => [...getter(HTMLFormElement.prototype, 'elements').call(f)];
  const setValue = (el, text) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, text);
    el.setAttribute('data-heron-filled', '1');
    el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText' }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  };
  const shown = el => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && el.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true });
  };
  const words = el => (el.tagName === 'INPUT' ? el.value : el.innerText || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.title || '');
  const REFUSED = /\b(sign ?up|regist|creat|join|delet|remov|clos|cancel|deactivat|reset|forgot|recover|chang|updat|transfer|send|buy|pay|purchase|checkout|subscrib|order|donat|authori[sz]e|allow|grant|confirm|verif|disabl|turn off|switch off|re-?auth)/i;
  const EXPECTED = /\b(sign ?in|log ?in|log ?on|next|continue|submit|enter)\b|^\s*(weiter|anmelden|einloggen|suivant|se connecter|connexion|siguiente|iniciar sesi|entrar|acceder|avanti|accedi|próxim|volgende|inloggen|logga in|nästa|次へ|ログイン|サインイン|登录|登入|下一步|다음|로그인)/i;
  // Words of a sign-in itself, which "Continue" and "Next" are not.
  const SIGNS_IN = /\b(sign[ -]?in|log[ -]?in|log[ -]?on)\b|anmelden|einloggen|se connecter|connexion|iniciar sesi|entrar|acceder|accedi|inloggen|logga in|ログイン|サインイン|登录|登入|로그인/i;
  // A site that asks for the password again before it does something for an account that is signed in.
  const CONFIRMS = /\b(confirm|verify|re-?enter|re-?type|enter again)\b[^.!?]{0,40}\b(password|passcode|identity|access|it['’]?s (really )?you)\b|\bpassword again\b|\bre-?authenticat|\bsudo\b/i;
  const ACTS = /\b(disable|turn off|switch off|recovery codes?|(delete|change|update) your)\b/i;
  const stop = why => ({ state: 'refused', why });
  const typedInto = el => el.tagName === 'INPUT' && ['text', 'email', 'tel', ''].includes((el.getAttribute('type') || '').toLowerCase());

  // What the page says it is for: its title and headings, and the words of the form itself.
  const headings = () => [document.title, ...[...document.querySelectorAll('h1, h2, h3, legend, [role=heading]')].filter(shown).map(el => el.innerText)].join('\n');
  const wording = (form, secret) => [...[...(secret.labels || [])].map(el => el.innerText), secret.placeholder, secret.getAttribute('aria-label') || '',
    form ? (form.getAttribute('aria-label') || '') + '\n' + form.innerText.slice(0, 2000) : ''].join('\n');
  // A way to sign out means that somebody is signed in, also when it is in a closed menu.
  const signedIn = () => {
    const OUT = /\b(sign|log)[ -]?out\b|\blog[ -]?off\b|abmelden|ausloggen|se déconnecter|déconnexion|cerrar sesi|uitloggen|ログアウト|サインアウト|退出登录|로그아웃/i;
    const leads = (el, name) => { try { return /(sign|log)[-_]?(out|off)\b/i.test(new URL(el.getAttribute(name), document.baseURI).pathname); } catch { return false; } };
    return [...document.querySelectorAll('a[href]')].some(el => leads(el, 'href') || (shown(el) && OUT.test(words(el))))
      || [...document.querySelectorAll('form[action]')].some(el => leads(el, 'action'))
      || [...document.querySelectorAll('button, [role=button], [role=menuitem]')].some(el => shown(el) && OUT.test(words(el)));
  };
  // The password page that follows the name in the same sign-in need not say again that it is one.
  const second = step === 'next' || step === 'second';

  // What this page is: a sign-in form, the first page of one, or neither.
  const inspect = () => {
    if (location.origin !== site || !site.startsWith('https://')) return stop('moved');
    if (window !== window.top || (location.ancestorOrigins && location.ancestorOrigins.length)) return stop('frame');
    const inputs = [...document.querySelectorAll('input')].filter(el => !el.disabled && shown(el));
    const secrets = inputs.filter(el => el.type === 'password');
    const auto = el => (el.getAttribute('autocomplete') || '').toLowerCase();
    if (secrets.length > 1 || secrets.some(el => auto(el).includes('new-password'))) return stop('not_sign_in');
    const secret = secrets[0] || null;
    let user = null;
    if (secret) {
      const form = secret.form;
      const near = form ? formElements(form) : [...document.querySelectorAll('input, select, textarea')].filter(el => !el.form);
      const fields = near.filter(el => el !== secret && ['INPUT', 'SELECT', 'TEXTAREA'].includes(el.tagName) && !el.disabled && shown(el))
        .filter(el => !(el.tagName === 'INPUT' && ['checkbox', 'hidden', 'submit', 'button', 'image', 'reset'].includes(el.type)));
      if (fields.length > 1 || (fields[0] && !typedInto(fields[0]))) return stop('not_sign_in');
      user = fields[0] || null;
      if (user && user.readOnly) {
        if (user.value.trim() && username && user.value.trim().toLowerCase() !== username.trim().toLowerCase()) return stop('other_account');
        user = null;
      }
    } else {
      const search = el => el.type === 'search' || el.closest('[role=search]') || /search/i.test(el.name + ' ' + el.id + ' ' + (el.getAttribute('role') || ''));
      const fields = inputs.filter(el => typedInto(el) && !el.readOnly && !search(el));
      if (fields.length === 0) return { state: 'none' };
      const named = el => /user|e-?mail|login|account|identifier|phone/i.test(auto(el) + ' ' + el.name + ' ' + el.id + ' ' + el.type);
      if (fields.length > 1 || !named(fields[0])) return stop('not_sign_in');
      user = fields[0];
    }
    if ([user, secret].some(el => el && auto(el).split(/\s+/).some(t => t.startsWith('cc-') || t === 'one-time-code'))) return stop('not_sign_in');
    const form = (secret || user).form;
    if (secret) {
      const says = headings() + '\n' + wording(form, secret);
      if (CONFIRMS.test(says) || ACTS.test(headings()) || signedIn()) return stop('confirms');
      const presses = [...document.querySelectorAll('button, input[type=submit]')].filter(el => el.form === form && shown(el)).map(words).join('\n');
      if (!user && !second && !SIGNS_IN.test(says + '\n' + presses) && !/(sign|log)[-_]?(in|on)\b/i.test(location.pathname)) return stop('confirms');
    }
    let button = null;
    if (form) {
      const presses = [...document.querySelectorAll('button, input')].filter(el => el.form === form && (el.type === 'submit' || el.type === 'image'));
      for (const el of [form, ...presses]) {
        const to = el === form ? formAction(form) : el.hasAttribute('formaction') ? el.getAttribute('formaction') : '';
        let address;
        try { address = to.trim() ? new URL(to, document.baseURI) : new URL(location.href); } catch { return stop('elsewhere'); }
        if (address.origin !== site) return stop('elsewhere');
        // Anything but exactly "post" means "get" to the browser, also an empty one.
        const how = el.getAttribute(el === form ? 'method' : 'formmethod');
        if (how !== null && how.toLowerCase() !== 'post') return stop('in_address');
      }
      const visible = presses.filter(shown);
      const expected = visible.filter(el => EXPECTED.test(words(el)) && !REFUSED.test(words(el)));
      if (visible.length === 1) {
        if (REFUSED.test(words(visible[0]))) return stop('not_sign_in');
        // A page with only a name field may be a newsletter: there the button has to say what it does.
        button = secret || expected.length ? visible[0] : null;
      } else if (expected.length === 1) {
        button = expected[0];
      }
    }
    return { state: secret ? 'password' : 'username', user, secret, form, button };
  };
  const same = (a, b) => a.state === b.state && a.user === b.user && a.secret === b.secret && a.form === b.form;

  const page = inspect();
  if (step === 'look' || step === 'next' || page.state === 'refused' || page.state === 'none') return { state: page.state, why: page.why || '', has_user: !!page.user };
  if (page.state !== (step === 'second' ? 'password' : step)) return stop('changed');
  if (page.user && username) setValue(page.user, username);
  // Typing can make a page change its form, so all of it is looked at again before the password.
  let now = inspect();
  if (now.state === 'refused') return stop(now.why);
  if (!same(page, now)) return stop('changed');
  if (page.secret) {
    setValue(page.secret, password);
    now = inspect();
    if (now.state === 'refused' || !same(page, now)) { setValue(page.secret, ''); return stop(now.why || 'changed'); }
  }
  const kept = () => (!page.user || !username || page.user.value === username) && (!page.secret || page.secret.value === password);
  if (!kept()) { if (page.secret) setValue(page.secret, ''); return stop('ignored'); }
  // A form that names no method would put its fields in the address if the page's script did not take over.
  const sendInBody = () => { if (now.form && !now.form.hasAttribute('method')) now.form.setAttribute('method', 'post'); };
  sendInBody();
  // Some pages switch the button on a moment after the last field is filled in.
  for (let i = 0; i < 20 && now.button && now.button.disabled; i++) {
    await new Promise(done => setTimeout(done, 100));
    now = inspect();
    if (now.state === 'refused' || !same(page, now) || !kept()) { if (page.secret) setValue(page.secret, ''); return stop(now.why || 'changed'); }
  }
  if (!now.button || now.button.disabled) return { state: 'filled', why: '' };
  sendInBody();
  HTMLElement.prototype.click.call(now.button);
  return { state: 'pressed', why: '' };
}
