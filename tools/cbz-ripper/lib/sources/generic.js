// Generic HTML source: works on sites that put chapter links and page <img>
// tags in the served HTML. Sites that build pages with JavaScript, or that sit
// behind bot protection, won't work here and need a dedicated adapter.
const { request } = require('../http');
const pagedata = require('./pagedata');

const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", '#39': "'", nbsp: ' ' };

function decodeEntities(s) {
  return s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e) => {
    if (e[0] === '#') {
      const n = e[1].toLowerCase() === 'x' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return Number.isFinite(n) ? String.fromCodePoint(n) : m;
    }
    return ENTITIES[e.toLowerCase()] ?? m;
  });
}

function parseAttrs(tag) {
  const attrs = {};
  const re = /([^\s=<>"'/]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g;
  let m;
  while ((m = re.exec(tag))) attrs[m[1].toLowerCase()] = decodeEntities(m[2] ?? m[3] ?? m[4] ?? '');
  return attrs;
}

// Site header/nav/footer hold logos and "latest chapter" links, not this series' content.
const stripChrome = (html) => html.replace(/<(header|footer|nav)\b[\s\S]*?<\/\1>/gi, '');

const stripTags = (html) => decodeEntities(html.replace(/<[^>]*>/g, ' ')).replace(/\s+/g, ' ').trim();

function absolutize(href, base) {
  try {
    const u = new URL(href, base);
    return u.protocol === 'http:' || u.protocol === 'https:' ? u.href : null;
  } catch {
    return null;
  }
}

// ---------- titles ----------

function pageTitle(html) {
  const og = /<meta[^>]+property=["']og:title["'][^>]*>/i.exec(html);
  if (og) {
    const c = parseAttrs(og[0]).content;
    if (c) return c.trim();
  }
  const t = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
  return t ? stripTags(t[1]) : '';
}

/** "Read Foo Chapter 12 Online - SiteName" -> "Foo" */
function seriesNameFromTitle(title) {
  let s = title;
  s = s.replace(/\s+[|–—-]\s+[^|–—-]+$/, ''); // trailing " - SiteName"
  s = s.replace(/^read\s+/i, '').replace(/\s+(online|for free|manga|raw)(\s+(online|free))*\s*$/i, '');
  s = s.replace(/[\s,:|–—-]*(vol(ume)?\.?\s*\d+\s*)?(chapter|chap|ch\.?|episode|ep\.?)\s*[\d.]+.*$/i, '');
  return s.trim() || title.trim();
}

// ---------- chapters ----------

const CHAPTER_HINT = /chap(ter)?|\bch\.?\s*\d|episode|\bep\.?\s*\d/i;

function chapterNumber(text, url) {
  const fromText = /(?:chapter|chap|ch\.?|episode|ep\.?)\s*(\d+(?:\.\d+)?)/i.exec(text || '');
  if (fromText) return parseFloat(fromText[1]);
  let path = url;
  try { path = new URL(url).pathname; } catch {}
  const fromUrl = /(?:chapter|chap|ch|episode|ep)[-_/.]?(\d+(?:[.-]\d+)?)(?![\d])/i.exec(path);
  if (fromUrl) return parseFloat(fromUrl[1].replace('-', '.'));
  return null;
}

function isChapterUrl(url) {
  try {
    const p = new URL(url).pathname;
    return /(chapter|chap|ch|episode|ep)[-_/.]?\d/i.test(p) || /\/(read|viewer)\//i.test(p);
  } catch {
    return false;
  }
}

function extractChapterLinks(html, baseUrl) {
  const base = new URL(baseUrl);
  const rootHost = (h) => h.split('.').slice(-2).join('.');
  const seen = new Map();
  const re = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  const body = stripChrome(html);
  let m;
  while ((m = re.exec(body))) {
    const attrs = parseAttrs(m[1]);
    if (!attrs.href) continue;
    const url = absolutize(attrs.href, baseUrl);
    if (!url) continue;
    const u = new URL(url);
    u.hash = '';
    if (rootHost(u.hostname) !== rootHost(base.hostname)) continue;
    if (u.href === base.href) continue;
    const text = stripTags(m[2]) || attrs.title || '';
    if (!CHAPTER_HINT.test(u.pathname) && !CHAPTER_HINT.test(text)) continue;
    const prev = seen.get(u.href);
    if (!prev || text.length > prev.title.length) {
      seen.set(u.href, { url: u.href, title: text.slice(0, 120) || u.pathname.split('/').filter(Boolean).pop() });
    }
  }
  let list = [...seen.values()].map((c) => ({ ...c, number: chapterNumber(c.title, c.url), source: 'generic' }));
  // Drop non-chapter noise ("Latest chapters" widgets etc.) when most links are numbered.
  const numbered = list.filter((c) => c.number !== null);
  if (numbered.length >= list.length * 0.6 && numbered.length > 0) {
    list = numbered.sort((a, b) => a.number - b.number);
  } else {
    list.reverse(); // series pages usually list newest first
  }
  return list;
}

// Many modern sites draw only the newest chapters as links and keep the full list
// in a data blob the page's script uses (a "Show all" button just renders it). Find
// chapter objects in that data ({slug:"chapter-12", number:12, title:"…"}, plain or
// JSON-escaped) and turn them into URLs, using the visible links to learn the URL
// pattern. Only data that matches at least one visible link is trusted, so stray
// slugs from "popular" widgets can't invent URLs.
const SLUG_RE = /\\?["']?slug\\?["']?\s*:\s*\\?["']([^"'\\\s]+)\\?["']/g;
const field = (obj, name, valueRe) => {
  const m = new RegExp(`\\\\?["']?\\b${name}\\\\?["']?\\s*:\\s*${valueRe}`).exec(obj);
  return m ? m[1] : null;
};

function extractEmbeddedChapters(html, links) {
  const parentOf = new Map(); // slug -> parent URL ("…/series/x/") from visible links
  for (const l of links) {
    const u = new URL(l.url);
    const parts = u.pathname.split('/');
    const slug = parts.pop() || parts.pop();
    if (slug) parentOf.set(slug, `${u.origin}${parts.join('/')}/`);
  }
  if (!parentOf.size) return null;

  const found = [];
  let m;
  SLUG_RE.lastIndex = 0;
  while ((m = SLUG_RE.exec(html))) {
    const slug = m[1];
    if (!/\d/.test(slug) || !CHAPTER_HINT.test(slug)) continue;
    // The object around the slug: back to its "{", forward to its first "}".
    const start = html.lastIndexOf('{', m.index);
    const end = html.indexOf('}', m.index);
    if (start < 0 || end < 0 || m.index - start > 800 || end - m.index > 3000) continue;
    const obj = html.slice(start, end);
    const title = field(obj, 'title', `\\\\?"((?:[^"\\\\]|\\\\.)*?)\\\\?"`);
    found.push({
      slug,
      number: parseFloat(field(obj, 'number', '"?([\\d.]+)') ?? '') || chapterNumber('', slug),
      title: title ? decodeEntities(title.replace(/\\u([\da-f]{4})/gi, (_, h) => String.fromCharCode(parseInt(h, 16)))).trim() : '',
      locked: /^(!0|true)$/.test(field(obj, 'isLocked', '(!0|!1|true|false)') ?? ''),
      group: field(obj, '(?:manga\\w*|series\\w*|comic\\w*|post)Id', '"?(\\w+)'),
    });
  }
  // Keep only the group (series id) that the visible links belong to.
  const groups = new Set(found.filter((c) => parentOf.has(c.slug)).map((c) => c.group));
  if (!groups.size) return null;
  const parent = parentOf.get(found.find((c) => parentOf.has(c.slug)).slug);
  const bySlug = new Map();
  for (const c of found) if (groups.has(c.group) && !bySlug.has(c.slug)) bySlug.set(c.slug, c);
  const all = [...bySlug.values()];
  if (all.length <= links.length) return null; // nothing new to add

  const chapters = all.filter((c) => !c.locked).map((c) => {
    const label = c.number !== null && !Number.isNaN(c.number) ? `Chapter ${c.number}` : c.slug;
    return {
      url: parent + c.slug,
      title: c.title && !c.title.includes(String(c.number)) ? `${label} - ${c.title}` : (c.title || label),
      number: c.number ?? null,
      source: 'generic',
    };
  });
  chapters.sort((a, b) => (a.number ?? Infinity) - (b.number ?? Infinity));
  return { chapters, locked: all.length - chapters.length };
}

// ---------- images ----------

const IMG_ATTRS = ['data-src', 'data-lazy-src', 'data-original', 'data-url', 'data-full', 'data-srcset', 'data-lazy-srcset', 'src', 'srcset'];
const JUNK = /(logo|icon|avatar|favicon|banner|emoji|sprite|spinner|loading|placeholder|\bads?\b|advert)/i;

function lastSrcsetUrl(srcset) {
  const parts = srcset.split(/,\s+/).map((p) => p.trim().split(/\s+/)[0]).filter(Boolean);
  return parts[parts.length - 1];
}

function keepImageUrl(url) {
  try {
    const p = new URL(url).pathname;
    return !/\.(svg|ico)$/i.test(p) && !JUNK.test(p);
  } catch {
    return false;
  }
}

function extractImageUrls(html, baseUrl) {
  const out = [];
  const seen = new Set();
  const push = (raw) => {
    const url = absolutize(raw, baseUrl);
    if (url && !seen.has(url) && keepImageUrl(url)) {
      seen.add(url);
      out.push(url);
    }
  };
  const body = stripChrome(html);
  const re = /<img\b[^>]*>/gi;
  let m;
  while ((m = re.exec(body))) {
    const attrs = parseAttrs(m[0]);
    for (const a of IMG_ATTRS) {
      let v = attrs[a]?.trim();
      if (!v || v.startsWith('data:')) continue;
      if (a.endsWith('srcset')) v = lastSrcsetUrl(v);
      push(v);
      break;
    }
  }
  // Sites built with React Router etc. draw the reader from embedded data, so the
  // HTML may hold only the first page. A longer, ordered list in the data wins.
  const fromData = pagedata.findImageList(pagedata.collectData(html))
    .map((u) => absolutize(u, baseUrl))
    .filter((u) => u && keepImageUrl(u));
  if (fromData.length > out.length) return [...new Set(fromData)];
  // Fallback: many readers keep the page list in a JS array instead of <img> tags.
  if (out.length < 3) {
    const raw = html.replace(/\\\//g, '/');
    const urlRe = /https?:\/\/[^"'\s<>()]+?\.(?:jpe?g|png|webp|avif)(?:\?[^"'\s<>()]*)?/gi;
    while ((m = urlRe.exec(raw))) push(m[0]);
  }
  return out;
}

// ---------- adapter API ----------

async function fetchHtml(url) {
  const { body, url: finalUrl } = await request(url, { as: 'text', headers: { Accept: 'text/html,application/xhtml+xml' } });
  return { html: body, finalUrl };
}

async function inspect(url) {
  const { html, finalUrl } = await fetchHtml(url);
  const title = pageTitle(html);
  const self = { url: finalUrl, title: title || finalUrl, number: chapterNumber(title, finalUrl), source: 'generic' };
  let links = extractChapterLinks(html, finalUrl);
  const embedded = isChapterUrl(finalUrl) ? null : extractEmbeddedChapters(html, links);
  let embeddedNote = null;
  if (embedded) {
    embeddedNote = `This page shows ${links.length} chapter links; the full list of ${embedded.chapters.length} was read from the page’s data (its “Show all” list).`;
    if (embedded.locked) embeddedNote += ` ${embedded.locked} locked chapter${embedded.locked > 1 ? 's were' : ' was'} left out.`;
    links = embedded.chapters;
  }
  const imageCount = extractImageUrls(html, finalUrl).length;
  const guess = isChapterUrl(finalUrl) || (links.length < 2 && imageCount >= 3) ? 'chapter' : 'series';
  const result = { source: 'generic', title: seriesNameFromTitle(title), guess, imageCount };
  if (guess === 'chapter') {
    result.chapters = [self];
    result.altChapters = links;
  } else if (links.length) {
    result.chapters = links;
    result.altChapters = [self];
    if (embeddedNote) result.note = embeddedNote;
  } else {
    result.chapters = [self];
    result.altChapters = [];
    result.note = 'No chapter links were found in this page’s HTML (the site may load them with JavaScript). Paste chapter URLs one per line instead.';
  }
  return result;
}

async function chapterStub(url) {
  return { url, title: `Chapter ${chapterNumber('', url) ?? url.split('/').filter(Boolean).pop()}`, number: chapterNumber('', url), source: 'generic' };
}

async function resolvePages(chapter) {
  const { html, finalUrl } = await fetchHtml(chapter.url);
  return {
    urls: extractImageUrls(html, finalUrl),
    headers: { Referer: finalUrl, Accept: 'image/avif,image/webp,image/*,*/*;q=0.8' },
    filterSmall: true,
  };
}

module.exports = {
  inspect, chapterStub, resolvePages, seriesNameFromTitle, pageTitle, fetchHtml,
  _internal: { extractChapterLinks, extractEmbeddedChapters,extractImageUrls, isChapterUrl, chapterNumber },
};
