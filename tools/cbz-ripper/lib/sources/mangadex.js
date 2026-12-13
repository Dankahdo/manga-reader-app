// MangaDex via its official public API (https://api.mangadex.org/docs/).
// MangaDex asks API clients to send an honest User-Agent and stay under ~5 req/s;
// the at-home image endpoint is limited to 40 req/min.
const { request, sleep } = require('../http');

const API = 'https://api.mangadex.org';
const HEADERS = { 'User-Agent': 'cbz-ripper/0.1 (personal local tool)' };
const TITLE_RE = /mangadex\.org\/title\/([0-9a-f-]{36})/i;
const CHAPTER_RE = /mangadex\.org\/chapter\/([0-9a-f-]{36})/i;

const matches = (url) => TITLE_RE.test(url) || CHAPTER_RE.test(url);

let lastCall = 0;
async function api(path) {
  const wait = lastCall + 250 - Date.now();
  if (wait > 0) await sleep(wait);
  lastCall = Date.now();
  const json = await request(API + path, { as: 'json', headers: HEADERS });
  if (json.result === 'error') throw new Error(`MangaDex: ${json.errors?.map((e) => e.detail).join('; ')}`);
  return json;
}

function pickTitle(attrs) {
  return attrs.title.en || attrs.altTitles?.find((t) => t.en)?.en || Object.values(attrs.title)[0] || 'Untitled';
}

function chapterLabel(a) {
  const parts = [];
  if (a.volume) parts.push(`Vol. ${a.volume}`);
  parts.push(a.chapter ? `Ch. ${a.chapter}` : 'Oneshot');
  let label = parts.join(' ');
  if (a.title) label += ` - ${a.title}`;
  return label;
}

async function seriesChapters(mangaId, lang) {
  const chapters = [];
  for (let offset = 0; ; ) {
    const q = new URLSearchParams({ limit: '500', offset: String(offset), 'order[volume]': 'asc', 'order[chapter]': 'asc' });
    q.append('translatedLanguage[]', lang);
    for (const r of ['safe', 'suggestive', 'erotica', 'pornographic']) q.append('contentRating[]', r);
    q.append('includes[]', 'scanlation_group');
    const feed = await api(`/manga/${mangaId}/feed?${q}`);
    for (const c of feed.data) {
      const a = c.attributes;
      if (a.externalUrl || a.pages === 0) continue; // hosted elsewhere (official sites); nothing to download here
      const group = c.relationships.find((r) => r.type === 'scanlation_group')?.attributes?.name;
      chapters.push({
        source: 'mangadex',
        id: c.id,
        url: `https://mangadex.org/chapter/${c.id}`,
        title: chapterLabel(a),
        number: a.chapter !== null ? parseFloat(a.chapter) : null,
        volume: a.volume,
        group,
        pages: a.pages,
      });
    }
    offset += feed.data.length;
    if (!feed.data.length || offset >= feed.total) break;
  }
  // Several groups may translate the same chapter: keep them all, but only pre-select the first.
  const seen = new Map();
  for (const c of chapters) {
    const key = `${c.volume ?? ''}|${c.number ?? c.id}`;
    seen.set(key, (seen.get(key) || 0) + 1);
  }
  const firstTaken = new Set();
  for (const c of chapters) {
    const key = `${c.volume ?? ''}|${c.number ?? c.id}`;
    if (seen.get(key) > 1 && c.group) c.title += ` [${c.group}]`;
    c.dup = firstTaken.has(key);
    firstTaken.add(key);
  }
  return chapters;
}

async function inspect(url, { lang = 'en' } = {}) {
  const chapterMatch = CHAPTER_RE.exec(url);
  if (chapterMatch) {
    const ch = await chapterStub(url);
    return { source: 'mangadex', title: ch.seriesTitle, guess: 'chapter', chapters: [ch], altChapters: [] };
  }
  const mangaId = TITLE_RE.exec(url)[1];
  const manga = await api(`/manga/${mangaId}`);
  const attrs = manga.data.attributes;
  const chapters = await seriesChapters(mangaId, lang);
  return {
    source: 'mangadex',
    title: pickTitle(attrs),
    guess: 'series',
    chapters,
    altChapters: [],
    languages: attrs.availableTranslatedLanguages || [],
    lang,
    note: chapters.length ? undefined : `No downloadable chapters in "${lang}". Try another language from the list.`,
  };
}

async function chapterStub(url) {
  const id = CHAPTER_RE.exec(url)[1];
  const res = await api(`/chapter/${id}?includes[]=manga`);
  const a = res.data.attributes;
  const manga = res.data.relationships.find((r) => r.type === 'manga');
  return {
    source: 'mangadex',
    id,
    url,
    title: chapterLabel(a),
    number: a.chapter !== null ? parseFloat(a.chapter) : null,
    seriesTitle: manga?.attributes ? pickTitle(manga.attributes) : 'Untitled',
  };
}

async function resolvePages(chapter) {
  const res = await api(`/at-home/server/${chapter.id}`);
  const { baseUrl, chapter: c } = res;
  return {
    urls: c.data.map((f) => `${baseUrl}/data/${c.hash}/${f}`),
    headers: HEADERS,
    filterSmall: false,
  };
}

module.exports = { matches, inspect, chapterStub, resolvePages };
