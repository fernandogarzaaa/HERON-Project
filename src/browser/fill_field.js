// Runs in an isolated world of the page. With no `admitted`, says what the field is. With it, types
// `text` only if the page, the field and its form are still exactly what was admitted, in the same step.
function heronFillField(id, admitted, text) {
  const el = document.querySelector('[data-heron-id="' + id + '"]');
  if (!el) return 'gone';
  const tag = el.tagName.toLowerCase();
  const kind = el.type === 'password' ? 'password field' : ((tag === 'input' && !['submit', 'button', 'reset', 'image', 'checkbox', 'radio', 'hidden', 'file'].includes(el.type)) || tag === 'textarea' || el.isContentEditable) ? 'field' : tag;
  const doc = el.ownerDocument;
  const form = el.form || null;
  // Where the form, or any button that sends it, would send. The first one on another site is reported.
  let action = '';
  // Whether the form, or any button that sends it, asks for its fields in the address.
  let inAddress = false;
  if (form) {
    const presses = [...document.querySelectorAll('button, input')].filter(b => b.form === form && ['submit', 'image'].includes(b.type));
    inAddress = [form.getAttribute('method'), ...presses.map(b => b.getAttribute('formmethod'))]
      .some(how => how && how.trim() && how.trim().toLowerCase() !== 'post');
    const senders = [...document.querySelectorAll('button[formaction], input[formaction]')].filter(b => b.form === form).map(b => b.getAttribute('formaction'));
    for (const raw of [form.getAttribute('action') || '', ...senders]) {
      if (!raw.trim()) continue;
      let to;
      try { to = new URL(raw, document.baseURI); } catch { action = raw; break; }
      if (!action) action = to.href;
      if (to.origin !== location.origin) { action = to.href; break; }
    }
  }
  const passwords = [...document.querySelectorAll('input[type=password]')].filter(p => {
    const r = p.getBoundingClientRect();
    return !p.disabled && r.width > 0 && r.height > 0 && p.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true });
  }).length;
  const live = JSON.stringify({
    page: location.href, frame: doc.location ? doc.location.href : '', top: window === window.top && doc === document,
    ancestors: location.ancestorOrigins ? location.ancestorOrigins.length : 0, kind, auto: el.getAttribute('autocomplete') || '', form_action: action,
    in_address: inAddress, passwords,
  });
  if (admitted === null) return live;
  if (live !== admitted) return 'moved';
  el.setAttribute('data-heron-filled', '1');
  // A form that names no method would put a password in the address if the page's script did not take over.
  if (form && !form.hasAttribute('method') && (el.type === 'password' || /current-password/i.test(el.getAttribute('autocomplete') || ''))) form.setAttribute('method', 'post');
  el.scrollIntoView({ block: 'center' });
  el.focus();
  if (tag === 'input' || tag === 'textarea') {
    const proto = tag === 'input' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, text);
  } else {
    return 'unfocused';
  }
  el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText' }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
  return el.value === text ? 'typed' : 'ignored';
}
