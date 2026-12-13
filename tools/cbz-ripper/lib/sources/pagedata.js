// Structured data that modern sites embed in their HTML for their own scripts.
// The visible page is often drawn from it, so it can hold things the HTML
// doesn't show yet, such as a reader's full page list.
//
// Formats read:
//   - React Router / Remix "turbo-stream" (streamController.enqueue("…"))
//   - Next.js pages router (<script id="__NEXT_DATA__">)
//   - any <script type="application/json">

// turbo-stream packs a value tree into one flat array: objects are {"_<key index>": <value index>},
// arrays are lists of indexes, negative numbers are constants, ["D", …] style arrays are typed values.
const TURBO_CONSTANTS = { '-1': undefined, '-2': NaN, '-3': -Infinity, '-4': -0, '-5': null, '-6': Infinity, '-7': undefined };

function decodeTurboStream(values) {
  const memo = new Map();
  const hydrate = (i) => {
    if (typeof i !== 'number') return undefined;
    if (i < 0) return TURBO_CONSTANTS[i];
    if (memo.has(i)) return memo.get(i);
    const v = values[i];
    if (v === null || typeof v !== 'object') {
      memo.set(i, v);
      return v;
    }
    if (Array.isArray(v)) {
      if (typeof v[0] === 'string' && /^[A-Z]$/.test(v[0])) { // typed value: Date, RegExp, Promise…
        const typed = v[0] === 'D' ? new Date(v[1]).toISOString() : undefined;
        memo.set(i, typed);
        return typed;
      }
      const out = [];
      memo.set(i, out);
      for (const x of v) out.push(hydrate(x));
      return out;
    }
    const out = {};
    memo.set(i, out);
    for (const [k, x] of Object.entries(v)) {
      const key = values[Number(k.slice(1))];
      if (typeof key === 'string') out[key] = hydrate(x);
    }
    return out;
  };
  return hydrate(0);
}

function collectData(html) {
  const roots = [];
  const tryParse = (text) => {
    try { return JSON.parse(text); } catch { return undefined; }
  };

  let payload = '';
  const enqueue = /streamController\.enqueue\(("(?:[^"\\]|\\.)*")\)/g;
  let m;
  while ((m = enqueue.exec(html))) payload += tryParse(m[1]) ?? '';
  const first = payload.split('\n').find(Boolean);
  const values = first && tryParse(first);
  if (Array.isArray(values)) {
    try { roots.push(decodeTurboStream(values)); } catch { /* not turbo-stream after all */ }
  }

  const json = /<script\b[^>]*\btype=["']application\/json["'][^>]*>([\s\S]*?)<\/script>/gi;
  while ((m = json.exec(html))) {
    const v = tryParse(m[1]);
    if (v && typeof v === 'object') roots.push(v);
  }
  return roots;
}

// Walk every object and array in the data, once each.
function walk(roots, visit) {
  const seen = new Set();
  const go = (o) => {
    if (!o || typeof o !== 'object' || seen.has(o)) return;
    seen.add(o);
    visit(o);
    for (const v of Object.values(o)) go(v);
  };
  roots.forEach(go);
}

const IMAGE_PATH = /\.(?:jpe?g|png|webp|avif|gif)(?:\?.*)?$/i;
const imageOf = (x) => {
  if (typeof x === 'string') return IMAGE_PATH.test(x) ? x : null;
  if (x && typeof x === 'object') {
    for (const k of ['url', 'src', 'image', 'img', 'file', 'path', 'link']) {
      if (typeof x[k] === 'string' && IMAGE_PATH.test(x[k])) return x[k];
    }
  }
  return null;
};

// The longest array in the data whose items are all image paths (strings or {url}),
// in the data's own order. That is a reader's page list.
function findImageList(roots) {
  let best = [];
  walk(roots, (o) => {
    if (!Array.isArray(o) || o.length < 3 || o.length <= best.length) return;
    const urls = o.map(imageOf);
    if (urls.every(Boolean) && new Set(urls).size === urls.length) best = urls;
  });
  return best;
}

module.exports = { collectData, decodeTurboStream, findImageList, walk };
