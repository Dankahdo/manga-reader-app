// mangadot.net: series pages show only the newest and oldest chapters, and a
// "Show N more chapters" button fetches the rest from the site's own JSON API.
// We ask that API for the full list. Chapter pages are read by the generic
// source, which finds the page list in the page's embedded data.
const { request } = require('../http');
const generic = require('./generic');

const SERIES_RE = /^https?:\/\/(?:www\.)?mangadot\.net\/manga\/(\d+)/i;

function matches(url) {
  return SERIES_RE.test(url);
}

// Same rule as the site's own links: user uploads are a separate table, and
// /chapter/<id> without ?source=user is a 404 for them.
function chapterUrl(origin, c) {
  if (c.content_type === 'volume' || c.type === 'volume') return `${origin}/volume/${c.id}`;
  return c.source === 'user' ? `${origin}/chapter/${c.id}?source=user` : `${origin}/chapter/${c.id}`;
}

function chapterTitle(c) {
  const n = c.chapter_number;
  const label = n !== null && n !== undefined ? `Chapter ${n}` : `Chapter ${c.id}`;
  const t = (c.chapter_title || '').trim();
  if (!t) return label;
  return new RegExp(`\\b${String(n).replace('.', '\\.')}\\b`).test(t) ? t : `${label} - ${t}`;
}

async function inspect(url, { lang = 'en' } = {}) {
  const { origin } = new URL(url);
  const id = SERIES_RE.exec(url)[1];

  const [{ html }, { body }] = await Promise.all([
    generic.fetchHtml(url),
    request(`${origin}/api/manga/${id}/chapters/list`, { as: 'text', headers: { Accept: 'application/json', Referer: url } }),
  ]);
  const json = JSON.parse(body);
  let rows = Array.isArray(json) ? json : (json.rows || json.data || json.chapters || []);
  if (!Array.isArray(rows)) throw new Error('mangadot returned an unexpected chapter list');

  // Several languages: keep the one asked for, if the series has it.
  const languages = [...new Set(rows.map((c) => c.language).filter(Boolean))];
  let note;
  if (languages.length > 1) {
    if (languages.includes(lang)) rows = rows.filter((c) => c.language === lang);
    else note = `This series has no "${lang}" chapters; showing every language (${languages.join(', ')}).`;
  }

  const chapters = rows
    .map((c) => ({
      url: chapterUrl(origin, c),
      title: chapterTitle(c),
      number: typeof c.chapter_number === 'number' ? c.chapter_number : parseFloat(c.chapter_number) || null,
      pages: c.page_count || undefined,
      group: c.group_name || c.scanlator_name || null,
      source: 'generic',
    }))
    .sort((a, b) => (a.number ?? Infinity) - (b.number ?? Infinity));

  // Same chapter from several groups: list all, pre-select only the first.
  const count = new Map();
  for (const c of chapters) count.set(c.number, (count.get(c.number) || 0) + 1);
  const taken = new Set();
  for (const c of chapters) {
    if (count.get(c.number) > 1 && c.group) c.title += ` [${c.group}]`;
    c.dup = taken.has(c.number);
    taken.add(c.number);
    delete c.group;
  }

  return {
    source: 'mangadot',
    title: generic.seriesNameFromTitle(generic.pageTitle(html)),
    guess: 'series',
    chapters,
    altChapters: [],
    note: note || (chapters.length ? undefined : 'mangadot listed no chapters for this series.'),
  };
}

module.exports = { matches, inspect, chapterStub: generic.chapterStub };
