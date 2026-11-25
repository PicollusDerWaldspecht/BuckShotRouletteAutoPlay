'use strict';
// Explainer page of the AutoPlay bot (tools/explain). Data: one game from
// tools/explain/explainer.gd (EXPLAIN.load) or, live, one decision at a time
// (EXPLAIN.index / EXPLAIN.add). Field names: see tree_export.gd and
// explainer.gd. Everything a viewer reads is plain German without jargon; the
// planner's own numbers sit in "Details für Technik-Interessierte".

const ITEMS = {
  'handsaw': ['Säge', 'die Säge', 'Der nächste Schuss macht doppelten Schaden.'],
  'magnifying glass': ['Lupe', 'die Lupe', 'Zeigt die nächste Patrone. Der Bot kennt sie ohnehin.'],
  'beer': ['Bier', 'das Bier', 'Wirft die nächste Patrone aus, ohne zu schießen.'],
  'cigarettes': ['Zigaretten', 'die Zigaretten', 'Heilen ein Leben.'],
  'handcuffs': ['Handschellen', 'die Handschellen', 'Der Gegner setzt einen Zug aus.'],
  'expired medicine': ['Medizin', 'die Medizin', 'Abgelaufen: zur Hälfte +2 Leben, zur Hälfte −1 Leben.'],
  'burner phone': ['Telefon', 'das Telefon', 'Verrät eine spätere Patrone. Der Bot kennt sie ohnehin.'],
  'adrenaline': ['Adrenalin', 'das Adrenalin', 'Stiehlt dem Gegner ein Item und benutzt es sofort.'],
  'inverter': ['Inverter', 'den Inverter', 'Macht aus der nächsten Patrone das Gegenteil.'],
};
const itemName = x => (ITEMS[x] || [x])[0];
const itemAkk = x => (ITEMS[x] || [x, x])[1];
const itemHelp = x => (ITEMS[x] || [x, x, ''])[2];
const esc = s => String(s).replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[c]);
const cap = s => s ? s.charAt(0).toUpperCase() + s.slice(1) : s;
const quote = s => '„' + s + '“';

// --- numbers ----------------------------------------------------------------------

const Fmt = {
  num(x, d) { return x.toLocaleString('de-DE', {minimumFractionDigits: d, maximumFractionDigits: d}); },
  signed(x, d) { return (x > 0 ? '+' : x < 0 ? '−' : '±') + Fmt.num(Math.abs(x), d); },
  // Loss risk as "1 von N" (2 significant digits).
  risk(q) {
    if (!(q > 0)) return 'Sieg sicher';
    if (q < 1e-6) return 'praktisch nie';
    const n = 1 / q;
    let r;
    if (n < 10) r = Math.max(1, Math.round(n));
    else { const e = Math.pow(10, Math.floor(Math.log10(n)) - 1); r = Math.round(n / e) * e; }
    return '1 von ' + r.toLocaleString('de-DE');
  },
  // A win chance with a risk never reads as 100 %: more decimals (up to 3),
  // else "> 99,999 %".
  win(q, digits = 0) {
    if (!(q > 0)) return '100 %';
    for (let d = digits; d <= 3; d++) {
      if ((1 - q) * 100 < 100 - 0.5 * Math.pow(10, -d)) return Fmt.num((1 - q) * 100, d) + ' %';
    }
    return '> ' + Fmt.num(99.999, 3) + ' %';
  },
  // Fewest decimals (0-3) that tell the win chances apart and show none with
  // a risk as 100 %; at least 2 below a 1 % risk and 1 below 10 %.
  digits(qs) {
    const vals = qs.filter(q => q > 0);
    let min = 0;
    for (const q of vals) min = Math.max(min, q < 0.01 ? 2 : q < 0.1 ? 1 : 0);
    const distinct = new Set(vals.map(q => q.toPrecision(3))).size;
    for (let d = min; d <= 3; d++) {
      const shown = vals.map(q => ((1 - q) * 100).toFixed(d));
      if (new Set(shown).size >= distinct && !shown.some(s => Number(s) >= 100)) return d;
    }
    return 3;
  },
  time(t) { const s = Math.max(0, Math.round(t)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); },
  secs(t) { const a = Math.abs(t); return Fmt.num(a, a < 10 ? 1 : 0) + ' s'; },
  pct(p) { return Fmt.num(p * 100, p >= 0.095 || p === 0 ? 0 : 1) + ' %'; },
};

// --- words ------------------------------------------------------------------------

const Text = {
  action(a) {
    if (a.type === 'shoot') return a.target === 'self' ? 'Auf sich schießen' : 'Auf den Dealer schießen';
    if (a.type === 'steal') return 'Adrenalin: ' + itemName(a.name) + ' stehlen';
    return ({'handsaw': 'Säge benutzen', 'magnifying glass': 'Lupe benutzen', 'beer': 'Bier trinken', 'cigarettes': 'Zigarette rauchen',
      'handcuffs': 'Handschellen anlegen', 'expired medicine': 'Medizin nehmen', 'burner phone': 'Telefon benutzen',
      'inverter': 'Inverter benutzen', 'adrenaline': 'Adrenalin nehmen'})[a.name] || a.name;
  },
  // The move in big letters; shots name the shell (the bot knows it).
  headline(a, chamber) {
    if (a.type !== 'shoot') return Text.action(a);
    return (chamber === 'live' ? 'Scharfe' : 'Leere') + ' Patrone auf ' + (a.target === 'self' ? 'sich selbst' : 'den Dealer');
  },
  who(w) { return w === 'bot' ? 'Bot' : 'Dealer'; },
  // The dealer's "coin": 50/50 in the normal game; in Double or Nothing the
  // majority of the shells left decides (a real coin only on a tie).
  coin(ev, ctx) {
    return ctx.don ? 'schätzt nach den übrigen Patronen' : 'weiß nicht, was kommt, wirft eine Münze';
  },
  shot(ev) {
    const at = ev.target === 'self' ? 'auf sich' : (ev.who === 'bot' ? 'auf den Dealer' : 'auf den Bot');
    if (ev.shell === 'blank') return 'schießt ' + at + ': leer.' + (ev.again ? ' Darf gleich noch mal.' : '');
    const times = ev.count > 1 ? (ev.count === 2 ? 'zweimal ' : ev.count + '-mal ') : '';
    let s = 'schießt ' + times + 'scharf ' + at + (ev.dmg === 2 ? ' (mit Säge: doppelter Schaden)' : '') + ': '
      + Text.who(ev.victim) + ' ' + ev.hp[0] + ' → ' + ev.hp[1] + ' Leben.';
    if (ev.hp[1] === 0) s += ev.victim === 'dealer' ? ' Der Dealer ist tot.' : ' Der Bot ist tot.';
    return s;
  },
  item(ev) {
    const other = ev.who === 'bot' ? 'dem Dealer' : 'dem Bot';
    let s;
    switch (ev.item) {
      case 'handsaw': s = 'sägt den Lauf ab: Der nächste Schuss macht doppelten Schaden.'; break;
      case 'handcuffs': s = 'legt ' + other + ' Handschellen an.'; break;
      case 'beer': s = 'trinkt Bier und wirft die nächste Patrone aus (' + (ev.shell === 'live' ? 'scharf' : 'leer') + ').'; break;
      // No heal at 1 HP means the wire is cut (full HP is never 1).
      case 'cigarettes': s = ev.hp && ev.hp[0] === ev.hp[1] ? (ev.hp[0] === 1 ? 'raucht eine Zigarette, sie heilt aber nicht: Der Draht ist durch.' : 'raucht eine Zigarette, die Leben sind aber schon voll.')
        : 'raucht eine Zigarette: ' + ev.hp[0] + ' → ' + ev.hp[1] + ' Leben.'; break;
      case 'expired medicine': s = 'nimmt die Medizin: ' + (ev.delta > 0 ? 'Glück' : 'Pech') + ', ' + ev.hp[0] + ' → ' + ev.hp[1] + ' Leben.'; break;
      case 'magnifying glass': s = ev.who === 'bot' ? 'benutzt die Lupe. Sie zeigt nichts Neues, macht aber einen Platz frei.' : 'schaut mit der Lupe in den Lauf.'; break;
      case 'burner phone': s = 'benutzt das Telefon. Es verrät nichts Neues, macht aber einen Platz frei.'; break;
      case 'inverter': s = 'dreht mit dem Inverter die nächste Patrone um: jetzt ' + (ev.flip && ev.flip[1] === 'live' ? 'scharf.' : 'leer.'); break;
      default: s = 'benutzt ' + itemAkk(ev.item) + '.';
    }
    return ev.kind === 'steal' ? 'nimmt Adrenalin und stiehlt ' + other + ' ' + itemAkk(ev.item) + '. ' + cap(s) : s;
  },
  event(ev, ctx) {
    switch (ev.kind) {
      case 'shot': return Text.shot(ev);
      case 'item': case 'steal': return Text.item(ev);
      case 'coin':
        if (ev.what === 'saw') return (ctx.don ? 'schätzt nach den übrigen Patronen' : 'wirft eine Münze') + ' und ' + (ev.result === 'saw' ? 'sägt den Lauf ab.' : 'sägt nicht.');
        return Text.coin(ev, ctx) + ' und schießt ' + (ev.result === 'self' ? 'auf sich.' : 'auf den Bot.');
      case 'phone': {
        const idx = [...new Set(ev.indexes || [ev.index])].sort((a, b) => a - b);
        const what = idx.map(i => i + '.');
        const list = what.length > 1 ? what.slice(0, -1).join(', ') + ' oder ' + what[what.length - 1] : what[0];
        return (ev.steal ? 'nimmt Adrenalin, stiehlt das Telefon und erfährt' : 'benutzt das Telefon und erfährt') + ', was die ' + list + ' Patrone ist'
          + (idx.length > 1 ? ' (alle Fälle laufen gleich weiter).' : '.');
      }
      case 'skip': return (ev.who === 'bot' ? 'Der Bot' : 'Der Dealer') + ' setzt wegen der Handschellen aus.';
      case 'wire': return 'Der Draht ' + (ev.who === 'bot' ? 'des Bots' : 'des Dealers') + ' ist durch: Er bleibt auf 1 Leben und kann sich nicht mehr heilen.';
      case 'round_end': return 'Der Lauf ist leer, die Runde endet.';
    }
    return '';
  },
  score(hp, kind) {
    if (kind === 'dealer_dead') return 'mit dem Tod des Dealers';
    if (kind === 'dead') return 'mit dem Tod des Bots';
    return hp[0] + ' : ' + hp[1] + (kind === 'certain' ? ' (sicherer Sieg)' : '');
  },
  end(nd, ctx) {
    const hp = nd.st.hp;
    switch (nd.kind) {
      case 'dealer_dead': return 'Der Dealer ist tot: Durchgang gewonnen.';
      case 'dead': return ctx.don ? 'Der Bot ist tot: alles verloren.' : 'Der Bot ist tot: Der Durchgang beginnt von vorn.';
      case 'certain': return 'Rundenende ' + hp[0] + ' : ' + hp[1] + '. Der Dealer hat nur noch ' + hp[1] + ' Leben: Der Bot gewinnt sicher in der nächsten Runde.';
      case 'estimate': return 'Ab hier grob geschätzt · Siegchance ' + Fmt.win(nd.q, ctx.digits);
    }
    return 'Rundenende ' + hp[0] + ' : ' + hp[1] + ' · Siegchance ' + Fmt.win(nd.q, ctx.digits);
  },
  // One sentence of "Der Unterschied": played move A against move B. ctx: {don,
  // adr: the dealer holds adrenaline}.
  diff(it, A, B, ctx = {}) {
    const X = quote(it.line === 'b' ? B : A);
    const who = it.who === 'bot' ? 'der Bot' : 'der Dealer';
    switch (it.c) {
      case 'death':
        if (!(it.a > 0)) return 'Mit ' + quote(A) + ' kann der Bot in dieser Runde nicht sterben, mit ' + quote(B) + ' in ' + Fmt.pct(it.b) + ' der Fälle.';
        if (!(it.b > 0)) return 'Mit ' + quote(A) + ' stirbt der Bot in dieser Runde in ' + Fmt.pct(it.a) + ' der Fälle, mit ' + quote(B) + ' nie.';
        return 'Risiko, in dieser Runde zu sterben: ' + Fmt.pct(it.a) + ' mit ' + quote(A) + ', ' + Fmt.pct(it.b) + ' mit ' + quote(B) + '.';
      case 'dealer_dead': return 'Der Dealer stirbt noch in dieser Runde: in ' + Fmt.pct(it.a) + ' der Fälle mit ' + quote(A) + ', in ' + Fmt.pct(it.b) + ' mit ' + quote(B) + '.';
      case 'certain': return 'Sicherer Sieg in der nächsten Runde: in ' + Fmt.pct(it.a) + ' der Fälle mit ' + quote(A) + ', in ' + Fmt.pct(it.b) + ' mit ' + quote(B) + '.';
      case 'decided': return 'Der Durchgang ist schon in dieser Runde entschieden (der Dealer stirbt, oder der Bot gewinnt sicher in der nächsten): in '
        + Fmt.pct(it.a) + ' der Fälle mit ' + quote(A) + ', in ' + Fmt.pct(it.b) + ' mit ' + quote(B) + '.';
      case 'end': return 'Im häufigsten Fall endet die Runde ' + Text.score(it.a, it.ka) + ' statt ' + Text.score(it.b, it.kb)
        + (it.pa < 0.995 || it.pb < 0.995 ? ' (in ' + Fmt.pct(it.pa) + ' und ' + Fmt.pct(it.pb) + ' der Fälle).' : '.');
      case 'dealer_heals': return 'Bei ' + X + ' heilt sich der Dealer mit ' + (it.item === 'cigarettes' ? 'einer Zigarette' : 'der Medizin')
        + (it.hp ? ' (' + it.hp[0] + ' → ' + it.hp[1] + ' Leben)' : '') + '.';
      case 'dealer_saw': return 'Bei ' + X + ' sägt der Dealer den Lauf ab: doppelter Schaden.';
      case 'dealer_cuffs': return 'Bei ' + X + ' legt der Dealer dem Bot Handschellen an.';
      case 'dealer_steals': return 'Bei ' + X + ' stiehlt der Dealer mit Adrenalin ' + itemAkk(it.item) + '.';
      case 'bot_cuffs': return 'Bei ' + X + ' legt der Bot dem Dealer Handschellen an: Der Dealer setzt einen Zug aus.';
      case 'bot_saw': return 'Bei ' + X + ' sägt der Bot den Lauf ab: doppelter Schaden.';
      case 'beer': return 'Bei ' + X + ' wirft ' + who + ' mit Bier eine Patrone aus.';
      case 'inverter': return 'Bei ' + X + ' dreht ' + who + ' mit dem Inverter eine Patrone um.';
      case 'coin': return ctx.don ? 'Bei ' + X + ' schätzt der Dealer nach den übrigen Patronen, ' + (it.what === 'saw' ? 'ob er den Lauf absägt.' : 'auf wen er schießt.')
        : 'Bei ' + X + ' entscheidet eine Münze des Dealers.';
      // What using it up does, not why: the bot knows the shells anyway.
      case 'discard': return 'Bei ' + X + ' benutzt der Bot ' + itemAkk(it.item) + '. Neues erfährt er dadurch nicht, danach ist das Item nur weg'
        + (ctx.adr ? ' (Platz für neue Items, und der Dealer kann es nicht mehr stehlen).' : ' (Platz für neue Items).');
      case 'bot_steals': return 'Bei ' + X + ' nimmt der Bot dem Dealer mit Adrenalin ' + itemAkk(it.item) + ' weg.';
      case 'medicine': return 'Bei ' + X + ' nimmt ' + who + ' die Medizin.';
      case 'time': return quote(A) + ' ist im Schnitt ' + Fmt.secs(it.dt) + ' ' + (it.dt < 0 ? 'schneller' : 'langsamer') + '.';
    }
    return '';
  },
  // A term of the round end curve. a / b: the round end leaves compared.
  term(key, stage, a, b) {
    const cnt = (st, side, item) => st ? st.items[side].filter(x => item === undefined || x === item).length : 0;
    const vs = (x, y) => b ? ' (' + x + ' statt ' + y + ')' : ' (' + x + ')';
    if (key === 'base') return 'Grundwert';
    if (key === 'hp') return 'Leben des Bots' + vs(a.st.hp[0], b ? b.st.hp[0] : 0);
    if (key === 'dealer_hp') return 'Leben des Dealers' + vs(a.st.hp[1], b ? b.st.hp[1] : 0);
    if (key === 'beer') return 'Biere des Bots' + vs(cnt(a.st, 0, 'beer'), cnt(b && b.st, 0, 'beer'));
    if (key === 'own:items' || key === 'dealer:items') {
      const s = key === 'own:items' ? 0 : 1;
      const which = s === 0 ? 'Items des Bots' : 'Items des Dealers';
      if (!b) return which + ' (' + cnt(a.st, s) + ')';
      const words = itemDiff(a.st.items[s], b.st.items[s]);
      return which + (words ? ' (' + words + ')' : vs(cnt(a.st, s), cnt(b.st, s)));
    }
    if (key === 'own:handout') return 'Nächste Item-Ausgabe für den Bot';
    if (key === 'dealer:handout') return 'Nächste Item-Ausgabe für den Dealer';
    const [side, item] = key.split(':');
    const s = side === 'own' ? 0 : 1;
    return itemName(item) + (s === 0 ? ' des Bots' : ' des Dealers') + vs(cnt(a.st, s, item), cnt(b && b.st, s, item));
  },
  badge(code) {
    return ({safe_faster: 'Sieg sicher, nur schneller', near_equal: 'fast gleich gut', estimated: 'geschätzt', mismatch: 'anders als im Spiel'})[code] || code;
  },
};

// The sentences of "Der Unterschied" (played move a against move b): at most
// three; how the round ends first, a time difference of 10 s or more before
// the events, no event that only restates the move itself.
const OUTCOME_CODES = ['death', 'decided', 'dealer_dead', 'certain', 'end'];
const EVENT_ORDER = ['dealer_heals', 'dealer_saw', 'dealer_steals', 'dealer_cuffs', 'bot_cuffs', 'bot_saw', 'medicine', 'beer', 'inverter', 'coin', 'bot_steals', 'discard'];
function pickDiffs(items, a, b) {
  // "Dealer dies now" and "certain win next round" both mean: decided in this
  // round. Said once, as their sum (nothing if the sums are equal).
  const dd = items.find(it => it.c === 'dealer_dead');
  const ce = items.find(it => it.c === 'certain');
  if (dd && ce) {
    const both = {c: 'decided', a: dd.a + ce.a, b: dd.b + ce.b};
    items = items.filter(it => it !== dd && it !== ce);
    if (Math.abs(both.a - both.b) >= 0.01) items = [both, ...items];
  }
  const own = it => it.who === 'bot' && it.item && ((it.line === 'a' && a.name === it.item) || (it.line === 'b' && b.name === it.item));
  const time = items.filter(it => it.c === 'time');
  const rank = it => { const r = EVENT_ORDER.indexOf(it.c); return r < 0 ? EVENT_ORDER.length : r; };
  return [
    ...items.filter(it => OUTCOME_CODES.includes(it.c)),
    ...time.filter(it => Math.abs(it.dt) >= 10),
    ...items.filter(it => !OUTCOME_CODES.includes(it.c) && it.c !== 'time' && !own(it)).sort((x, y) => rank(x) - rank(y)),
    ...time.filter(it => Math.abs(it.dt) < 10),
  ].slice(0, 3);
}

// What two item lists do not share, in words: "Lupe statt Zigaretten".
function itemDiff(a, b) {
  const rest = (x, y) => { const r = x.slice(); y.forEach(i => { const k = r.indexOf(i); if (k >= 0) r.splice(k, 1); }); return r; };
  const names = xs => xs.map(itemName).join(' und ');
  const plus = rest(a, b), minus = rest(b, a);
  if (plus.length && minus.length) return names(plus) + ' statt ' + names(minus);
  if (plus.length) return 'dazu ' + names(plus);
  if (minus.length) return 'ohne ' + names(minus);
  return '';
}

// --- events into steps ------------------------------------------------------------------

const TONE_RANK = {neutral: 0, bot: 0, good: 1, warn: 2, bad: 3};
function toneOf(ev) {
  if (ev.kind === 'shot' && ev.shell === 'live') return ev.victim === 'bot' ? 'bad' : 'good';
  if ((ev.kind === 'item' || ev.kind === 'steal') && (ev.item === 'cigarettes' || ev.item === 'expired medicine') && ev.hp && ev.hp[1] > ev.hp[0])
    return ev.who === 'dealer' ? 'warn' : 'good';
  return 'neutral';
}

// One step per run of events of the same side; a coin and the shot it decides
// read as one phrase; repeated live shots at the same side are counted.
function toSteps(evs, ctx) {
  const out = [];
  for (let i = 0; i < evs.length; i++) {
    let ev = evs[i];
    if (ev.kind === 'round_end') continue;
    if (ev.kind === 'skip' || ev.kind === 'wire') { out.push({who: '', tone: 'neutral', parts: [{text: Text.event(ev, ctx)}]}); continue; }
    let text;
    const nx = evs[i + 1];
    if (ev.kind === 'coin' && ev.what === 'target' && nx && nx.kind === 'shot' && nx.who === 'dealer') {
      text = Text.coin(ev, ctx) + ' und ' + Text.shot(nx); ev = nx; i++;
    } else if (ev.kind === 'coin' && ev.what === 'saw' && ev.result === 'saw' && nx && (nx.kind === 'item' || nx.kind === 'steal') && nx.item === 'handsaw') {
      text = (ctx.don ? 'schätzt nach den übrigen Patronen' : 'wirft eine Münze') + ' und sägt den Lauf ab: Der nächste Schuss macht doppelten Schaden.'; i++;
    } else {
      text = Text.event(ev, ctx);
    }
    const tone = toneOf(ev);
    const last = out[out.length - 1];
    if (last && last.who === ev.who) {
      const lp = last.parts[last.parts.length - 1];
      if (lp.ev && lp.ev.kind === 'shot' && ev.kind === 'shot' && lp.ev.shell === 'live' && ev.shell === 'live' && lp.ev.victim === ev.victim
          && lp.ev.target === ev.target && lp.ev.dmg === ev.dmg && lp.ev.hp[1] === ev.hp[0] && !lp.coin) {
        const merged = Object.assign({}, ev, {hp: [lp.ev.hp[0], ev.hp[1]], count: (lp.ev.count || 1) + 1});
        lp.ev = merged;
        lp.text = Text.shot(merged);
      } else {
        last.parts.push({text, ev, coin: ev !== evs[i] || undefined});
      }
      if (TONE_RANK[tone] > TONE_RANK[last.tone]) last.tone = tone;
    } else {
      out.push({who: ev.who, tone, parts: [{text, ev}]});
    }
  }
  return out;
}

function stepText(s) {
  const parts = s.parts.map((p, i) => i === 0 ? p.text : cap(p.text));
  if (!s.who) return cap(parts.join(' '));
  return (s.who === 'bot' ? 'Der Bot ' : 'Der Dealer ') + parts.join(' ');
}

function stepHTML(s, real) {
  const cls = s.who === 'bot' && s.tone === 'neutral' ? 'bot' : s.tone;
  return '<div class="st ' + cls + (real ? ' real' : '') + '">' + esc(stepText(s)) + (real ? '<span class="real-tag">So kam es</span>' : '') + '</div>';
}

// --- lines (column "Warum?") ------------------------------------------------------------

const stripIdx = e => { const c = Object.assign({}, e); delete c.index; delete c.indexes; return JSON.stringify(c); };
const phoneIdx = e => [...new Set(e.indexes || [e.index])].sort((a, b) => a - b);

// Outcomes of an action node grouped by "same" (they go on the same way).
function outGroups(nd) {
  const groups = [];
  nd.out.forEach((o, i) => {
    if (o.rare) return;
    if (o.same >= 0) {
      const g = groups.find(g => g.members.some(m => m.i === o.same));
      if (g) { g.members.push({o, i}); g.p += o.p; return; }
    }
    groups.push({members: [{o, i}], p: o.p});
  });
  groups.sort((a, b) => b.p - a.p);
  return groups;
}

// The events of a merged group; the n-th phone use lists the shells it
// revealed in any of the members.
function mergedEvents(g) {
  const evs = g.members[0].o.ev.map(e => Object.assign({}, e));
  if (g.members.length > 1) {
    let n = 0;
    for (const e of evs) {
      if (e.kind !== 'phone') continue;
      const seen = [];
      for (const m of g.members) {
        const ph = m.o.ev.filter(x => x.kind === 'phone')[n];
        if (ph) seen.push(ph.index);
      }
      e.indexes = [...new Set(seen)].sort((a, b) => a - b);
      n++;
    }
  }
  return evs;
}

function lineHTML(d, id, ctx, depth, realOut) {
  let html = '';
  for (let guard = 0; guard < 80 && id !== undefined && id !== null; guard++) {
    const nd = d.n[id];
    if (!nd) break;
    if (nd.k === 'end') { html += '<p class="endl">' + esc(Text.end(nd, ctx)) + '</p>'; break; }
    if (nd.k === 'dec') { id = nd.best; continue; }
    const groups = outGroups(nd);
    const rare = nd.out.find(o => o.rare);
    if (groups.length === 1 && !rare) {
      html += toSteps(mergedEvents(groups[0]), ctx).map(s => stepHTML(s, false)).join('');
      id = groups[0].members[0].o.c;
      realOut = -1;
      continue;
    }
    html += forkHTML(d, nd, groups, rare, ctx, depth, realOut);
    break;
  }
  return html;
}

// What a fork turns on: L = the events all branches share (told once before
// it), a heading, and a label per branch when the branches differ only in the
// shell the dealer's phone revealed (that shows only in its index).
function forkInfo(lists, ctx) {
  let L = 0;
  while (lists.every(l => l.length > L) && lists.every(l => stripIdx(l[L]) === stripIdx(lists[0][L]))) L++;
  // The shared events; a phone use in them that revealed different shells in
  // different branches lists all of them.
  const prefix = lists[0].slice(0, L).map((e, p) => e.kind !== 'phone' ? e
    : Object.assign({}, e, {indexes: [...new Set(lists.flatMap(l => phoneIdx(l[p])))].sort((a, b) => a - b)}));
  const k = prefix.findIndex((e, p) => e.kind === 'phone' && lists.some(l => JSON.stringify(phoneIdx(l[p])) !== JSON.stringify(phoneIdx(lists[0][p]))));
  if (k >= 0) {
    return {L, prefix, head: 'Zufall: welche Patrone das Telefon des Dealers verrät.',
      labels: lists.map(l => 'Telefon verrät die ' + phoneIdx(l[k]).map(i => i + '.').join(' oder ') + ' Patrone')};
  }
  const first = lists[0][L] || {};
  const head = first.kind === 'coin' ? (ctx.don ? 'Zufall: Gleich viele scharfe wie leere, der Dealer wirft eine Münze.' : 'Zufall: Der Dealer wirft eine Münze.')
    : first.kind === 'phone' ? 'Zufall: welche Patrone das Telefon des Dealers verrät.'
    : first.item === 'expired medicine' ? 'Zufall: Die Medizin hilft oder schadet.' : 'Zufall: Es kann verschieden weitergehen.';
  return {L, prefix, head, labels: lists.map(() => '')};
}

function forkHTML(d, nd, groups, rare, ctx, depth, realOut) {
  const lists = groups.map(mergedEvents);
  const f = forkInfo(lists, ctx);
  let html = toSteps(f.prefix, ctx).map(s => stepHTML(s, false)).join('');
  html += '<div class="fork"><div class="forkh">' + esc(f.head) + '</div>';
  groups.slice(0, 3).forEach((g, gi) => {
    const real = g.members.some(m => m.i === realOut);
    html += '<div class="br' + (real ? ' real' : '') + '"><span class="pct">' + Fmt.pct(g.p) + (f.labels[gi] ? ' · ' + esc(f.labels[gi]) : '') + '</span>'
      + (real ? '<span class="real-tag">So kam es</span>' : '');
    html += toSteps(lists[gi].slice(f.L), ctx).map(s => stepHTML(s, false)).join('');
    if (depth < 6) html += lineHTML(d, g.members[0].o.c, ctx, depth + 1, -1);
    html += '</div>';
  });
  const restP = groups.slice(3).reduce((a, g) => a + g.p, 0) + (rare ? rare.p : 0);
  if (restP > 1e-9) {
    const realRest = realOut >= 0 && ((rare && nd.out[realOut] === rare) || groups.slice(3).some(g => g.members.some(m => m.i === realOut)));
    html += '<div class="br' + (realRest ? ' real' : '') + '"><span class="pct">' + Fmt.pct(restP) + '</span> andere Fälle'
      + (restP >= 0.5 ? ' (hier nicht einzeln gezeigt)' : ', jeder für sich selten')
      + (realRest ? '<span class="real-tag">So kam es</span>' : '') + '</div>';
  }
  return html + '</div>';
}

const OUTS = [['dealer_dead', 'Dealer tot'], ['certain', 'sicherer Sieg in der nächsten Runde'], ['round_end', 'Rundenende'], ['estimate', 'geschätzt'], ['dead', 'Bot tot']];
function outBarHTML(out) {
  const shown = OUTS.filter(([k]) => out[k] > 0.0005);
  return '<div class="outbar" role="img" aria-label="Ausgang der Runde">' + shown.map(([k, label]) =>
    '<span class="o-' + k + '" style="width:' + (out[k] * 100) + '%" title="' + esc(label + ': ' + Fmt.pct(out[k])) + '"></span>').join('') + '</div>'
    + '<div class="legend">' + shown.map(([k, label]) => '<span><i class="o-' + k + '"></i>' + esc(label) + ' ' + Fmt.pct(out[k]) + '</span>').join('') + '</div>';
}

// --- page state -------------------------------------------------------------------------

const S = {game: null, i: 0, cmp: null, follow: true, live: null};

function select(i, byUser) {
  const n = S.game ? S.game.decisions.length : 0;
  if (!n) return;
  S.i = Math.max(0, Math.min(n - 1, i));
  S.cmp = null;
  if (byUser) S.follow = S.i === n - 1;
  render();
}

// Header and timeline only (live: new decisions while an older one is shown).
function renderTop() {
  const g = S.game;
  document.getElementById('top').innerHTML = headerHTML(g);
  if (g && g.decisions.length) document.getElementById('tl').innerHTML = timelineHTML(g);
}

function render() {
  const g = S.game;
  document.getElementById('top').innerHTML = headerHTML(g);
  if (!g || !g.decisions.length) {
    document.getElementById('tl').innerHTML = '';
    document.getElementById('dec').innerHTML = '<p class="muted">' + (window.EXPLAIN_LIVE ? 'Warte auf die erste Entscheidung des Bots …' : 'Keine Entscheidungen in diesem Log.') + '</p>';
    return;
  }
  document.getElementById('tl').innerHTML = timelineHTML(g);
  document.getElementById('dec').innerHTML = decisionHTML(g, g.decisions[S.i]);
  // "#d=<i>&open": everything unfolded (for screenshots and printing).
  if (/&open$/.test(location.hash)) document.querySelectorAll('#dec details').forEach(x => { x.open = true; });
  const h = 'd=' + S.i;
  if (location.hash.replace(/&open$/, '') !== '#' + h && location.hash !== '#selftest') history.replaceState(null, '', '#' + h);
}

// --- header and timeline ----------------------------------------------------------------

const LIVE_TEXT = {running: 'folgt dem Spiel live', resting: 'das Spiel ruht', waiting: 'wartet auf ein neues Spiel', missing: 'keine Live-Daten'};
function headerHTML(g) {
  const m = (g && g.meta) || {};
  const mode = m.mode === 'don' ? 'Double or Nothing' : 'Normales Spiel';
  const live = S.live ? '<span class="livepill' + (S.live.status === 'running' ? '' : ' off') + '"><i></i>' + esc(LIVE_TEXT[S.live.status] || S.live.status) + '</span>' : '';
  const missing = S.live && S.live.status === 'missing' ? '<div class="redbox">Die Seite findet keine Live-Daten. Läuft <b>tools\\explain.ps1 -Live</b>? Die Seite muss die Datei live\\index.html in dessen Ausgabe-Ordner sein.</div>' : '';
  return '<div class="meta"><span>' + esc([m.file || '', mode, m.played_by ? 'gespielt von ' + m.played_by : '', m.explained_by ? 'erklärt mit ' + m.explained_by : ''].filter(Boolean).join(' · ')) + '</span>' + live + '</div>' + missing
    + '<h1>Warum spielt der Bot so?</h1>'
    + '<div class="card goal"><p>Der Bot will den Durchgang gewinnen, ohne zu sterben. Er kennt die Reihenfolge der Patronen und weiß, wie der Dealer entscheidet, nur dessen Münzwürfe nicht. Sind zwei Wege gleich sicher, nimmt er den schnelleren.</p>'
    + '<details><summary>Spielregeln in 30 Sekunden</summary><p>Bot und Dealer schießen abwechselnd mit einer Schrotflinte. Im Lauf stecken scharfe und leere Patronen in zufälliger Reihenfolge. Wer dran ist, schießt auf sich oder auf den anderen. Eine scharfe Patrone kostet ein Leben, mit der Säge zwei. Wer mit einer leeren auf sich selbst schießt, ist gleich noch mal dran. Ist der Lauf leer, beginnt eine neue Runde mit neuen Patronen und neuen Items. Wer keine Leben mehr hat, verliert. Ein Spiel hat drei Durchgänge; im letzten, dem Finale, wird bei 2 Leben der Draht durchgeschnitten: Wer dann noch lebt, hat nur noch 1 Leben und kann sich nicht mehr heilen.</p>'
    + '<p>Items: Handschellen lassen den Gegner einen Zug aussetzen, Bier wirft eine Patrone aus, Zigaretten heilen, die Säge verdoppelt den Schaden, die Lupe zeigt die nächste Patrone. In Double or Nothing kommen Adrenalin (ein Item des Gegners stehlen), Telefon, Inverter (Patrone umdrehen) und abgelaufene Medizin dazu.</p></details>'
    + '<details><summary>Wie rechnet der Bot?</summary><p>Er spielt jede mögliche Fortsetzung der Runde im Kopf durch, bis sie endet, und rechnet bei jedem Münzwurf des Dealers mit beiden Seiten. Wie gut ein Rundenende für den Rest des Durchgangs ist, schätzt er aus Tausenden simulierten Spielen: Leben, Items und die nächste Ausgabe ergeben Punkte, und je mehr Punkte, desto sicherer der Sieg. Bei sehr vollen Tischen kann er nicht alles durchrechnen; solche Entscheidungen sind als „geschätzt“ markiert.</p></details></div>';
}

function timelineHTML(g) {
  const ds = g.decisions;
  const groups = [];
  ds.forEach((d, i) => {
    const key = (d.don ? 'Z' + d.cycle + ' ' : '') + 'D' + (d.b + 1) + ' R' + (d.r + 1);
    if (!groups.length || groups[groups.length - 1].key !== key) groups.push({key, items: []});
    groups[groups.length - 1].items.push(i);
  });
  const mk = i => {
    const d = ds[i];
    const cls = ['mk', i === S.i ? 'cur' : '', d.badges.includes('mismatch') ? 'diff' : d.badges.includes('estimated') ? 'est' : d.badges.includes('near_equal') ? 'knapp' : ''].join(' ');
    const a = d.alts[d.played >= 0 ? d.played : d.best];
    return '<button class="' + cls + '" data-i="' + i + '" title="' + esc((i + 1) + ': ' + (a ? Text.action(a.a) : '')) + '" aria-label="Entscheidung ' + (i + 1) + '"></button>';
  };
  const follow = S.live && !S.follow ? ' <button class="tbtn" data-go="last">zur neuesten</button>' : '';
  return '<div class="tlbar"><button data-go="prev" aria-label="vorige">←</button><span>Entscheidung ' + (S.i + 1) + ' von ' + ds.length + '</span>'
    + '<button data-go="next" aria-label="nächste">→</button>' + follow + '<span class="grow"></span>'
    + '<span class="faint">' + (ds.some(d => d.don) ? 'Z = Zyklus, ' : '') + 'D = Durchgang, R = Runde · grau: knapp · gelb: geschätzt · rot: anders als im Spiel</span></div>'
    + '<div class="tlrows">' + groups.map(gr => '<div class="tlg"><span class="tll">' + esc(gr.key) + '</span><span class="mks">' + gr.items.map(mk).join('') + '</span></div>').join('') + '</div>';
}

// --- one decision -------------------------------------------------------------------------

function hearts(n, max) {
  return '<span class="hearts" aria-label="' + n + ' von ' + max + ' Leben">' + '♥'.repeat(Math.max(0, n)) + '<span class="e">' + '♥'.repeat(Math.max(0, max - n)) + '</span></span>';
}

function chips(items) {
  const counts = {};
  items.forEach(x => { counts[x] = (counts[x] || 0) + 1; });
  const names = Object.keys(counts);
  if (!names.length) return '<span class="faint">keine Items</span>';
  return names.map(x => '<span class="chip" title="' + esc(itemHelp(x)) + '">' + esc(itemName(x)) + (counts[x] > 1 ? ' ×' + counts[x] : '') + '</span>').join('');
}

function tableHTML(d) {
  const t = d.table;
  const shells = t.shells.map((s, i) => '<span class="sh ' + (s === 'live' ? 'live' : 'blank') + (i === 0 ? ' next' : '') + '"'
    + (t.known && t.known[i] ? ' title="Der Dealer kennt diese Patrone (Telefon)"' : '') + '>' + (s === 'live' ? 'scharf' : 'leer')
    + (t.known && t.known[i] ? '<span class="k">D</span>' : '') + '</span>').join('');
  const flags = [];
  if (t.sawed) flags.push('Säge angesetzt: Der nächste Schuss macht doppelten Schaden');
  if (t.cuffs[1]) flags.push('Der Dealer trägt Handschellen');
  if (t.cuffs[0]) flags.push('Der Bot trägt Handschellen');
  if (t.wire[0]) flags.push('Draht des Bots durch');
  if (t.wire[1]) flags.push('Draht des Dealers durch');
  if (t.next > 0) flags.push('Nächste Runde: ' + t.next + ' neue Items je Seite');
  return '<div class="card"><h2>Patronen in der Flinte, in dieser Reihenfolge. Der Bot kennt sie, ein Mensch nicht.</h2>'
    + '<div class="shells">' + shells + '<span class="faint">die linke kommt als Nächstes</span></div>'
    + '<div class="cols"><div><h2>Bot · ' + hearts(t.hp[0], t.hp[2]) + ' ' + t.hp[0] + ' von ' + t.hp[2] + ' Leben</h2>' + chips(t.items[0]) + '</div>'
    + '<div><h2>Dealer · ' + hearts(t.hp[1], t.hp[2]) + ' ' + t.hp[1] + ' von ' + t.hp[2] + ' Leben</h2>' + chips(t.items[1]) + '</div></div>'
    + (flags.length ? '<div>' + flags.map(f => '<span class="flag">' + esc(f) + '</span>').join('') + '</div>' : '') + '</div>';
}

function riskSentence(q) {
  if (!(q > 0)) return 'Damit gewinnt der Bot den Durchgang sicher.';
  if (q < 1e-6) return 'So verliert der Bot diesen Durchgang praktisch nie.';
  return 'So verliert der Bot diesen Durchgang nur in ' + Fmt.risk(q) + ' Fällen.';
}

function losesPhrase(q) {
  if (!(q > 0)) return 'gewinnt der Bot sicher';
  if (q < 1e-6) return 'verliert der Bot praktisch nie';
  return 'verliert der Bot ' + Fmt.risk(q) + ' Durchgängen';
}

// The line under the move: its risk (and why a shot that looks thrown away is
// not); "safe and faster" only against the move that badge was given for.
function subText(d, pi, ci) {
  const A = d.alts[pi];
  const chamber = d.table.shells[0];
  if (d.badges.includes('safe_faster') && ci >= 0 && ci === d.cmp) {
    return 'Der Sieg ist auf beiden Wegen so gut wie sicher, dieser ist ' + Fmt.secs(d.alts[ci].t - A.t) + ' schneller.';
  }
  const sub = riskSentence(A.q);
  if (A.a.type === 'shoot' && ((A.a.target === 'dealer' && chamber === 'blank') || (A.a.target === 'self' && chamber === 'live'))) {
    return 'Sieht verschenkt aus, ist hier aber ' + (d.badges.includes('mismatch') ? 'gespielt worden.' : 'der beste Zug.') + ' ' + sub;
  }
  return sub;
}

function decisionHTML(g, d) {
  const ctx = {don: d.don, digits: Fmt.digits(d.alts.map(a => a.q)), adr: d.table.items[1].includes('adrenaline')};
  const pi = d.played >= 0 ? d.played : d.best;
  const A = d.alts[pi];
  const ci = S.cmp !== null && S.cmp !== pi ? S.cmp : d.cmp;
  const B = ci >= 0 ? d.alts[ci] : null;
  const chamber = d.table.shells[0];
  const mismatch = d.badges.includes('mismatch');
  const sub = subText(d, pi, ci);
  const badges = d.badges.map(b => '<span class="badge' + (b === 'estimated' ? ' est' : b === 'mismatch' ? ' diff' : '') + '">' + esc(Text.badge(b)) + '</span>').join('')
    + (d.luck === 'good' ? '<span class="badge luck">Glück gehabt</span>' : d.luck === 'bad' ? '<span class="badge pech">Pech gehabt</span>' : '');
  let notes = '';
  if (mismatch) {
    const best = d.alts[d.best];
    notes += (window.EXPLAIN_LIVE ? '<div class="redbox">' : '<div class="warnbox">')
      + esc(g.meta.played_by ? 'Gespielt hat die Bot-Version ' + g.meta.played_by + '. Die heutige Version' + (g.meta.explained_by ? ' (' + g.meta.explained_by + ')' : '') + ' hält ' + quote(Text.action(best.a)) + ' für besser.'
        : 'Gespielt wurde dieser Zug, die heutige Version hält ' + quote(Text.action(best.a)) + ' für besser: eine andere Bot-Version oder ein Fehler.') + '</div>';
  }
  if (d.badges.includes('estimated')) notes += '<div class="warnbox">Geschätzt: Der Tisch war so voll, dass der Bot nicht alles durchrechnen konnte. Ab dort rechnet er, als würde er nur noch schießen. Die echte Chance ist mindestens so gut wie angezeigt.</div>';
  if (!A.searched) notes += '<div class="warnbox">Diesen Zug rechnet die heutige Version gar nicht erst durch; er ist hier eigens bewertet.</div>';
  return tableHTML(d)
    + '<div class="card pick"><h2>' + (mismatch ? 'Im Spiel gespielt' : 'Der Bot entscheidet') + '</h2><p class="big">' + esc(Text.headline(A.a, chamber)) + '</p>'
    + '<p class="muted">' + esc(sub) + '</p>' + badges + notes + '</div>'
    + altsHTML(d, pi, ci, ctx) + whyHTML(d, pi, ci, A, B, ctx) + curveHTML(d, A, B, ctx) + treeHTML(d, ctx) + techHTML(g, d, A, B);
}

function altsHTML(d, pi, ci, ctx) {
  const order = d.alts.map((a, i) => i).sort((x, y) => d.alts[y].v - d.alts[x].v);
  const maxq = Math.max(...d.alts.map(a => a.q), 1e-12);
  const rows = order.map(i => {
    const a = d.alts[i];
    const tags = [];
    if (i === pi) tags.push(d.badges.includes('mismatch') ? 'gespielt' : 'gewählt');
    if (i === d.best && i !== pi) tags.push('heute besser');
    if (i !== pi && Math.abs(a.v - d.alts[pi].v) < 0.5) tags.push('fast gleich');
    if (a.est) tags.push('geschätzt');
    if (!a.searched) tags.push('eigens bewertet');
    const w = a.q > 0 ? Math.max(1.5, a.q / maxq * 100) : 3;
    return '<div class="alt' + (i === pi ? ' played' : '') + (i === ci ? ' cmp' : '') + '" data-alt="' + i + '" title="Zum Vergleich anklicken">'
      + '<span>' + esc(Text.action(a.a)) + (tags.length ? '<span class="tag">' + esc(tags.join(', ')) + '</span>' : '') + '</span>'
      + '<span class="c2"><div class="bar' + (a.q > 0 ? '' : ' zero') + '" style="width:' + w + '%"></div></span>'
      + '<span>' + esc(Fmt.risk(a.q)) + '</span><span class="c4">' + esc(Fmt.win(a.q, ctx.digits)) + '</span><span>' + Fmt.time(a.t) + '</span></div>';
  }).join('');
  return '<div class="card"><h2>Was wäre, wenn: alle Züge im Vergleich (anklicken zum Vergleichen)</h2>'
    + '<div class="alt head"><span>Zug</span><span class="c2"></span><span>Verlustrisiko</span><span class="c4">Siegchance</span><span>Zeit</span></div>' + rows
    + '<p class="faint" style="margin-top:8px">Verlustrisiko und Siegchance: für diesen Durchgang. Zeit: erwartete Spielzeit bis zu seinem Ende.</p></div>';
}

function whyHTML(d, pi, ci, A, B, ctx) {
  const mismatch = d.badges.includes('mismatch');
  const rz = d.realized;
  const realOut = rz && rz.o >= 0 ? rz.o : -1;
  // The outcome bars only say something when a round can end otherwise than
  // with a plain round end.
  const bars = [A, B].some(x => x && x.out.round_end < 0.99);
  const col = (alt, title, tag, real) => '<div><p class="lhead">' + esc(title) + (tag ? ' <span class="tag">' + esc(tag) + '</span>' : '') + '</p>'
    + lineHTML(d, alt.line, ctx, 0, real) + (bars ? outBarHTML(alt.out) : '') + '</div>';
  const nameA = Text.action(A.a);
  let html = '<div class="card"><h2>Warum? So geht die Runde jeweils weiter (Stand: Leben Bot : Dealer)</h2>';
  html += B ? '<div class="cols">' + col(A, nameA, mismatch ? 'im Spiel gespielt' : 'gewählt', realOut) + col(B, Text.action(B.a), mismatch && ci === d.best ? 'heute besser' : '', -1) + '</div>'
    : col(A, nameA, 'gewählt', realOut);
  if (B) {
    const items = pickDiffs(d.diff[String(ci)] || [], A.a, B.a).map(it => Text.diff(it, nameA, Text.action(B.a), ctx)).filter(Boolean);
    if (items.length) html += '<div class="why"><p><b>Der Unterschied:</b></p>' + items.map(s => '<p>' + esc(s) + '</p>').join('') + '</div>';
  }
  if (rz && rz.kind !== 'same_round' && realOut < 0) {
    html += '<p class="faint" style="margin-top:8px">So kam es: ' + esc(rz.kind === 'dealer_dead' ? 'Der Dealer starb, der Durchgang war gewonnen.' : rz.kind === 'player_dead' ? 'Der Bot starb.' : 'Die Runde endete.') + '</p>';
  }
  return html + '</div>';
}

function curveHTML(d, A, B, ctx) {
  const ea = A.curve_end >= 0 ? d.n[A.curve_end] : null;
  const eb = B && B.curve_end >= 0 ? d.n[B.curve_end] : null;
  const pa = ea ? reach(d, A.line, A.curve_end) : 0;
  const pb = eb ? reach(d, B.line, B.curve_end) : 0;
  let html = '<div class="card"><h2>';
  if (!ea && !eb) {
    const e = d.n[A.end];
    return html + 'Wie der Bot das Ende der Runde bewertet</h2><p>' + esc(e ? Text.end(e, ctx) : '') + ' Dafür braucht er keine Schätzung.</p></div>';
  }
  const label = (e, p) => Text.score(e.st.hp, e.kind) + (p < 0.995 ? ' (' + Fmt.pct(p) + ')' : '');
  if (ea && eb) {
    html += 'Wie der Bot die Rundenenden bewertet: ' + esc(label(ea, pa)) + ' gegenüber ' + esc(label(eb, pb)) + ' (das häufigste jedes Zugs)</h2>';
    const ta = Object.fromEntries(ea.terms.terms), tb = Object.fromEntries(eb.terms.terms);
    const keys = [...new Set([...Object.keys(ta), ...Object.keys(tb)])];
    let rows = keys.map(k => ({k, v: (ta[k] || 0) - (tb[k] || 0)})).filter(r => Math.abs(r.v) >= 0.005).sort((x, y) => Math.abs(y.v) - Math.abs(x.v));
    const sum = rows.reduce((a, r) => a + r.v, 0);
    if (rows.length > 5) { const rest = rows.slice(5).reduce((a, r) => a + r.v, 0); rows = rows.slice(0, 5); if (Math.abs(rest) >= 0.005) rows.push({k: '', v: rest}); }
    html += barsHTML(rows.map(r => [r.k ? Text.term(r.k, ea.terms.stage, ea, eb) : 'Sonstiges', r.v]));
    const rest = Math.abs(ea.terms.rest - eb.terms.rest) >= 1 ? ' Der Rest des Durchgangs dauert von dort im Schnitt ' + Fmt.time(ea.terms.rest) + ' statt ' + Fmt.time(eb.terms.rest) + ' Minuten.' : '';
    html += '<p class="sum">Zusammen ' + esc(Fmt.num(Math.abs(sum), 1)) + ' Punkte ' + (sum >= 0 ? 'besser' : 'schlechter') + '. Von ' + esc(Text.score(ea.st.hp, ea.kind)) + ' aus ' + esc(losesPhrase(ea.q))
      + ', von ' + esc(Text.score(eb.st.hp, eb.kind)) + ' aus ' + esc(losesPhrase(eb.q)) + '.' + esc(rest) + '</p>';
  } else {
    const e = ea || eb;
    const alt = ea ? A : B;
    html += 'Wie der Bot das Rundenende ' + esc(label(e, ea ? pa : pb)) + ' von ' + esc(quote(Text.action(alt.a))) + ' bewertet</h2>';
    const rows = e.terms.terms.filter(t => Math.abs(t[1]) >= 0.005);
    html += barsHTML(rows.map(t => [Text.term(t[0], e.terms.stage, e, null), t[1]]));
    html += '<p class="sum">Zusammen ' + esc(Fmt.num(e.terms.z, 1)) + ' Punkte: Von hier aus ' + esc(losesPhrase(e.q)) + '. Der Rest des Durchgangs dauert von dort im Schnitt '
      + Fmt.time(e.terms.rest) + ' Minuten.</p>';
  }
  return html + '<p class="faint">Punkte: Je mehr, desto sicherer gewinnt der Bot den Durchgang; jeder Punkt mehr macht das Verlustrisiko fast dreimal kleiner.</p></div>';
}

function barsHTML(rows) {
  const max = Math.max(...rows.map(r => Math.abs(r[1])), 0.01);
  return rows.map(([label, v]) => '<div class="dv"><span>' + esc(label) + '</span><span class="dvb"><span class="' + (v >= 0 ? 'pos' : 'neg') + '" style="width:'
    + (Math.abs(v) / max * 48) + '%"></span></span><span>' + esc(Fmt.signed(v, 1)) + '</span></div>').join('');
}

// Probability to reach `target` from action node `id` along the shown moves.
function reach(d, id, target) {
  const nd = d.n[id];
  if (!nd) return 0;
  if (id === target) return 1;
  if (nd.k === 'end') return 0;
  if (nd.k === 'dec') return reach(d, nd.best, target);
  return nd.out.reduce((a, o) => a + (o.rare ? 0 : o.p * reach(d, o.c, target)), 0);
}

// --- all possibilities (tree) ------------------------------------------------------------

function treeHTML(d, ctx) {
  const order = d.alts.map((a, i) => i).sort((x, y) => d.alts[y].v - d.alts[x].v);
  const pi = d.played >= 0 ? d.played : d.best;
  return '<details class="card tree"><summary><b>Alle Möglichkeiten</b> <span class="faint">als Baum zum Auf- und Zuklappen</span></summary>'
    + order.map(i => {
      const a = d.alts[i];
      return '<details' + (i === pi ? ' open' : '') + '><summary><span class="who bot">Bot</span>' + esc(Text.action(a.a)) + (i === pi ? ' <b>(' + (d.badges.includes('mismatch') ? 'gespielt' : 'gewählt') + ')</b>' : '')
        + ' · ' + esc(Fmt.risk(a.q)) + ' · ' + Fmt.time(a.t) + '</summary>' + treeNode(d, a.line, ctx, 0) + '</details>';
    }).join('') + '</details>';
}

function treeRows(evs, ctx) {
  return toSteps(evs, ctx).map(s => '<div class="tr"><span class="who ' + (s.who || 'zufall') + '">' + (s.who ? Text.who(s.who) : '·') + '</span>' + esc(stepText(s)) + '</div>').join('');
}

function treeNode(d, id, ctx, depth) {
  const nd = d.n[id];
  if (!nd || depth > 40) return '';
  if (nd.k === 'end') return '<div class="tr end"><span class="who ende">Ende</span>' + esc(Text.end(nd, ctx)) + '</div>';
  if (nd.k === 'dec') {
    // The moves the bot passes up here come first, then the one it plays.
    let h = '';
    if (nd.others.length) {
      h += '<details><summary class="faint">Hier wählt der Bot erneut; ' + nd.others.length + (nd.others.length === 1 ? ' anderer Zug wäre' : ' andere Züge wären') + ' schlechter</summary>'
        + nd.others.map(o => '<div class="tr"><span class="who bot">Bot</span>' + esc(Text.action(o.a)) + ' · ' + esc(Fmt.risk(o.q)) + ' · ' + Fmt.time(o.t) + (o.est ? ' · geschätzt' : '') + '</div>').join('') + '</details>';
    }
    return h + treeNode(d, nd.best, ctx, depth + 1);
  }
  const groups = outGroups(nd);
  const rare = nd.out.find(o => o.rare);
  if (groups.length === 1 && !rare) return treeRows(mergedEvents(groups[0]), ctx) + treeNode(d, groups[0].members[0].o.c, ctx, depth + 1);
  return groups.map(g => {
    const evs = mergedEvents(g);
    const s = toSteps(evs, ctx);
    return '<details' + (g.p >= 0.3 ? ' open' : '') + '><summary><span class="who zufall">' + Fmt.pct(g.p) + '</span>' + esc(s.length ? stepText(s[s.length - 1]) : '') + '</summary>'
      + treeRows(evs, ctx) + treeNode(d, g.members[0].o.c, ctx, depth + 1) + '</details>';
  }).join('') + (rare ? '<div class="tr"><span class="who zufall">' + Fmt.pct(rare.p) + '</span>andere, seltenere Fälle · ' + esc(Fmt.risk(rare.q)) + '</div>' : '');
}

// --- technical details ----------------------------------------------------------------------

function techHTML(g, d, A, B) {
  const pts = d.goal;
  const rows = d.alts.map(a => '<tr><td>' + esc(Text.action(a.a)) + '</td><td>' + a.v.toFixed(2) + '</td><td>' + (a.q > 0 ? a.q.toExponential(2) : '0') + '</td><td>'
    + (a.t).toFixed(1) + '</td><td>' + (a.est ? 'ja' : '') + '</td><td>' + (a.searched ? '' : 'nein') + '</td></tr>').join('');
  const facts = [
    ['Wert eines Zugs', 'V = D + (' + pts.win + ' − D) · P − ' + pts.w + ' · T mit D = ' + pts.d + ' (Tod), P = Siegchance des Durchgangs, T = Sekunden bis zu seinem Ende'],
    ['Suche', d.nodes + ' Knoten, ' + d.ms + ' ms' + (d.approx ? ', Budget-Schnitt' : '') + (d.fallback ? ', Ersatzsuche: ' + d.fallback : '')],
    ['Log', d.logged.a + ' ' + d.logged.v + ' (' + d.logged.n + ' Knoten' + (d.logged.x ? ', geschätzt' : '') + ')'],
    ['Abgleich', d.match === 'exact' ? 'exakt gleich (Zug, Wert, Knoten)' : d.match === 'action' ? 'gleicher Zug, andere Werte (ältere Version)' : 'anderer Zug'],
    ['So kam es', d.realized ? JSON.stringify(d.realized) + (d.luck ? ', ' + d.luck : '') : '–'],
    ['Zeitpunkt im Log', (d.t / 1000).toFixed(1) + ' s'],
  ];
  const raw = [A, B].filter(Boolean).map(a => a.curve_end >= 0 ? Text.action(a.a) + ': ' + JSON.stringify(d.n[a.curve_end].terms) : '').filter(Boolean).join('\n');
  return '<details class="card tech"><summary><b>Details für Technik-Interessierte</b></summary>'
    + '<table><tr><th>Zug</th><th>Wertpunkte</th><th>Verlustrisiko q</th><th>T (s)</th><th>geschätzt</th><th>durchsucht</th></tr>' + rows + '</table>'
    + '<table>' + facts.map(f => '<tr><td>' + esc(f[0]) + '</td><td>' + esc(f[1]) + '</td></tr>').join('') + '</table>'
    + (raw ? '<pre>' + esc(raw) + '</pre>' : '') + '</details>';
}

// --- events and data ---------------------------------------------------------------------

document.addEventListener('click', e => {
  const mk = e.target.closest('[data-i]');
  if (mk) { select(Number(mk.dataset.i), true); return; }
  const go = e.target.closest('[data-go]');
  if (go) {
    const n = S.game ? S.game.decisions.length : 0;
    if (go.dataset.go === 'prev') select(S.i - 1, true);
    else if (go.dataset.go === 'next') select(S.i + 1, true);
    else { S.follow = true; select(n - 1, false); }
    return;
  }
  const alt = e.target.closest('[data-alt]');
  if (alt && S.game) {
    const d = S.game.decisions[S.i];
    const i = Number(alt.dataset.alt);
    if (i !== (d.played >= 0 ? d.played : d.best)) { S.cmp = i; render(); }
  }
});
document.addEventListener('keydown', e => {
  if (e.target.closest && e.target.closest('input, textarea')) return;
  if (e.key === 'ArrowLeft') select(S.i - 1, true);
  if (e.key === 'ArrowRight') select(S.i + 1, true);
});
window.addEventListener('hashchange', () => {
  const m = /^#d=(\d+)(&open)?$/.exec(location.hash);
  if (m && Number(m[1]) !== S.i) select(Number(m[1]), true);
});

// Live (tools/explain.ps1 -Live): index.js lists the decisions of the newest
// game with a revision each; d_<i>.js carry them (rewritten with a new
// revision when the next decision shows what happened). Plain <script> tags,
// so the page works from file:// without a server.
const LIVE = {n: 0, fails: 0, game: '', got: [], req: [], stash: {}};

function liveScript(src, onerror) {
  const s = document.createElement('script');
  s.src = src;
  s.onload = () => s.remove();
  s.onerror = () => { s.remove(); if (onerror) onerror(); };
  document.body.appendChild(s);
}

function livePoll() {
  liveScript('index.js?n=' + (++LIVE.n), () => {
    LIVE.fails++;
    if (LIVE.fails === 10) { S.live.status = 'missing'; renderTop(); }
  });
}

window.EXPLAIN = {
  load(game) {
    S.game = game;
    const m = /^#d=(\d+)(&open)?$/.exec(location.hash);
    S.i = m ? Math.min(Number(m[1]), Math.max(0, game.decisions.length - 1)) : 0;
    render();
  },
  index(info) {
    LIVE.fails = 0;
    if (info.game !== LIVE.game) {
      Object.assign(LIVE, {game: info.game, got: [], req: [], stash: {}});
      S.game = {meta: info.meta || {}, decisions: []};
      Object.assign(S, {i: 0, cmp: null, follow: true});
      S.live.status = info.status;
      render();
    }
    const top = S.live.status !== info.status;
    S.game.meta = info.meta || S.game.meta;
    S.live.status = info.status;
    for (let i = 0; i < info.n; i++) {
      const r = info.rev[i] || 1;
      if (LIVE.got[i] !== r && LIVE.req[i] !== r) {
        LIVE.req[i] = r;
        liveScript(info.game + '/d_' + i + '.js?r=' + r, () => { LIVE.req[i] = 0; });
      }
    }
    if (top) renderTop();
  },
  add(dec) {
    const ds = S.game.decisions;
    LIVE.got[dec.i] = LIVE.req[dec.i] || 1;
    let shownChanged = dec.i === S.i && dec.i < ds.length;
    if (dec.i < ds.length) ds[dec.i] = dec;
    else LIVE.stash[dec.i] = dec;
    let grew = false;
    while (LIVE.stash[ds.length] !== undefined) {
      ds.push(LIVE.stash[ds.length]);
      delete LIVE.stash[ds.length - 1];
      grew = true;
    }
    if (grew && S.follow) { S.i = ds.length - 1; S.cmp = null; shownChanged = true; }
    if (shownChanged || ds.length === 1) render();
    else if (grew) renderTop();
  },
  // Number of decisions loaded (for tests).
  count() { return S.game ? S.game.decisions.length : 0; },
};

if (window.EXPLAIN_LIVE) {
  S.game = {meta: {}, decisions: []};
  S.live = {status: 'waiting'};
  render();
  livePoll();
  setInterval(livePoll, 1000);
}

// --- self test (#selftest): number and text formats ---------------------------------------

function selftest() {
  const checks = [
    ['risk 3.53e-4', () => Fmt.risk(3.53e-4) === '1 von 2.800'],
    ['risk 1.65e-3', () => Fmt.risk(1.65e-3) === '1 von 610'],
    ['risk 0', () => Fmt.risk(0) === 'Sieg sicher'],
    ['risk -1e-12', () => Fmt.risk(-1e-12) === 'Sieg sicher'],
    ['risk 5e-8', () => Fmt.risk(5e-8) === 'praktisch nie'],
    ['win 3.53e-4', () => Fmt.win(3.53e-4, 3) === '99,965 %'],
    ['digits', () => Fmt.digits([3.53e-4, 3.65e-4, 1.57e-3]) === 3],
    ['time 150.8', () => Fmt.time(150.8) === '2:31'],
    ['diff dealer_heals', () => {
      const s = Text.diff({c: 'dealer_heals', line: 'b', item: 'cigarettes', hp: [3, 4]}, 'Leere auf den Dealer', 'Auf sich schießen');
      return s.includes('Zigarette') && s.includes('3 → 4');
    }],
    ['diff certain', () => Text.diff({c: 'certain', a: 1, b: 0.5}, 'Auf sich schießen', 'Auf den Dealer schießen').includes('50 %')],
    ['pick diffs', () => pickDiffs([
      {c: 'end', a: [6, 4], b: [6, 5], ka: 'round_end', kb: 'round_end', pa: 1, pb: 1},
      {c: 'bot_cuffs', line: 'a', item: 'handcuffs', who: 'bot'},
      {c: 'dealer_heals', line: 'b', item: 'cigarettes', hp: [4, 5], who: 'dealer'},
      {c: 'time', dt: -69.7}], {type: 'item', name: 'handcuffs'}, {type: 'shoot', target: 'dealer'}).map(x => x.c).join() === 'end,time,dealer_heals'],
    ['pick diffs order', () => pickDiffs([
      {c: 'discard', line: 'b', item: 'magnifying glass', who: 'bot'},
      {c: 'dealer_heals', line: 'b', item: 'cigarettes', hp: [3, 4], who: 'dealer'}], {type: 'shoot', target: 'dealer'}, {type: 'shoot', target: 'self'})
      .map(x => x.c).join() === 'dealer_heals,discard'],
    ['pick diffs decided', () => {
      const p = pickDiffs([{c: 'dealer_dead', a: 1, b: 0.22}, {c: 'certain', a: 0, b: 0.31}, {c: 'time', dt: -70}],
        {type: 'item', name: 'handsaw'}, {type: 'shoot', target: 'dealer'});
      return p[0].c === 'decided' && Math.abs(p[0].b - 0.53) < 1e-9 && Text.diff(p[0], 'A', 'B').includes('53 %') && p.length === 2;
    }],
    ['fork on the phone', () => {
      const shot = {who: 'bot', kind: 'shot', target: 'other', shell: 'live', dmg: 2, victim: 'dealer', hp: [3, 1], again: false};
      const f = forkInfo([[shot, {who: 'dealer', kind: 'phone', index: 5}], [shot, {who: 'dealer', kind: 'phone', index: 4}]], {don: true});
      return f.head.includes('Telefon') && f.labels[0].includes('5.') && f.labels[1].includes('4.');
    }],
    ['phone indexes once each', () => {
      const s = Text.event({who: 'dealer', kind: 'phone', indexes: [5, 4, 5, 3]}, {});
      return s.includes('3., 4. oder 5.') && !s.includes('5. oder 5.');
    }],
    ['merged phones per use', () => {
      const ev = (a, b) => [{who: 'dealer', kind: 'phone', index: a}, {who: 'dealer', kind: 'phone', index: b}];
      const m = mergedEvents({members: [{o: {ev: ev(5, 4)}, i: 0}, {o: {ev: ev(3, 4)}, i: 1}], p: 1});
      return JSON.stringify(m[0].indexes) === '[3,5]' && JSON.stringify(m[1].indexes) === '[4]';
    }],
    ['safe_faster only for its own comparison', () => {
      const d = {badges: ['safe_faster'], cmp: 1, table: {shells: ['live']}, alts: [
        {a: {type: 'shoot', target: 'dealer'}, q: 0, t: 30}, {a: {type: 'item', name: 'magnifying glass'}, q: 0, t: 40},
        {a: {type: 'shoot', target: 'self'}, q: 0.4, t: 20}]};
      return subText(d, 0, 1).includes('so gut wie sicher') && subText(d, 0, 1).includes('schneller')
        && !subText(d, 0, 2).includes('so gut wie sicher');
    }],
    ['diff coin in DoN', () => {
      const it = {c: 'coin', line: 'a', what: 'target', result: 'player', who: 'dealer'};
      const don = Text.diff(it, 'A', 'B', {don: true});
      return don.includes('übrigen Patronen') && !don.includes('Münze') && Text.diff(it, 'A', 'B', {don: false}).includes('Münze');
    }],
    ['magnifier: no purpose claimed, a steal is a steal', () => {
      const s = Text.diff({c: 'discard', line: 'a', item: 'magnifying glass', who: 'bot'}, 'A', 'B', {adr: true});
      return !s.includes('nächste Ausgabe') && s.includes('stehlen')
        && Text.diff({c: 'bot_steals', line: 'a', item: 'magnifying glass', who: 'bot'}, 'A', 'B', {}).includes('weg');
    }],
    ['cigarette with the wire cut', () => {
      const cut = Text.item({who: 'dealer', kind: 'item', item: 'cigarettes', hp: [1, 1]});
      return cut.includes('Draht') && !cut.includes('voll') && Text.item({who: 'dealer', kind: 'item', item: 'cigarettes', hp: [4, 4]}).includes('voll');
    }],
    ['win never reads 100 % with a risk', () => Fmt.win(8.48e-6, 2) === '99,999 %' && Fmt.win(4.41e-5, 2) === '99,996 %'
      && Fmt.win(1e-7, 2) === '> 99,999 %' && Fmt.win(0, 2) === '100 %' && Fmt.digits([8.48e-6, 3e-3]) === 3],
    ['term items', () => Text.term('own:items', 'don',
      {st: {hp: [3, 3], items: [['magnifying glass', 'expired medicine', 'magnifying glass'], []]}},
      {st: {hp: [2, 4], items: [['cigarettes', 'expired medicine', 'magnifying glass'], []]}}).includes('Lupe statt Zigaretten')],
  ];
  const failed = [];
  for (const [name, fn] of checks) {
    let ok = false;
    try { ok = fn(); } catch (e) { ok = false; }
    if (!ok) failed.push(name);
  }
  document.title = failed.length ? 'SELFTEST FAIL ' + failed.join(' | ') : 'SELFTEST PASS ' + checks.length;
}

if (location.hash === '#selftest') window.addEventListener('load', selftest);
