// Download jobs: fetch each chapter's pages and write them into CBZ files.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { request, mapLimit, sleep } = require('./http');
const { sniffImage } = require('./sniff');
const { ZipWriter } = require('./zip');
const generic = require('./sources/generic');
const mangadex = require('./sources/mangadex');

const PAGE_CONCURRENCY = 4;
const MIN_PAGE_SIDE = 300; // px; smaller images on generic sites are icons/ads, not pages

const jobs = new Map();

class Cancelled extends Error {}

const sourceFor = (chapter) => (chapter.source === 'mangadex' ? mangadex : generic);

function sanitize(name, max = 120) {
  let s = String(name || '')
    .replace(/[<>:"/\\|?*\x00-\x1f]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .replace(/[. ]+$/, '');
  if (/^(con|prn|aux|nul|com\d|lpt\d)$/i.test(s)) s = `_${s}`;
  if (s.length > max) {
    s = s.slice(0, max);
    const lastSpace = s.lastIndexOf(' ');
    if (lastSpace > max * 0.6) s = s.slice(0, lastSpace); // don't cut mid-word
    s = s.replace(/[\s.,;:!-]+$/, '');
  }
  return s.trim();
}

const pad = (n, w) => String(n).padStart(w, '0');

// Short, sortable names ("Series - c0012.5.cbz") keep paths under Windows' 260-char limit;
// the full chapter title goes into ComicInfo.xml inside the archive.
function chapterFileName(series, ch) {
  const short = sanitize(series, 60);
  if (typeof ch.number !== 'number' || Number.isNaN(ch.number)) return `${short} - ${sanitize(ch.title, 80)}.cbz`;
  const [int, frac] = String(ch.number).split('.');
  return `${short} - c${pad(int, 4)}${frac ? `.${frac}` : ''}.cbz`;
}

const xmlEscape = (s) => String(s).replace(/[<>&"']/g, (c) => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;', '"': '&quot;', "'": '&apos;' })[c]);

function comicInfo({ series, title, number, pageCount, url, rtl }) {
  const tags = [
    `<Series>${xmlEscape(series)}</Series>`,
    title ? `<Title>${xmlEscape(title)}</Title>` : '',
    number !== null && number !== undefined ? `<Number>${number}</Number>` : '',
    `<PageCount>${pageCount}</PageCount>`,
    url ? `<Web>${xmlEscape(url)}</Web>` : '',
    `<Manga>${rtl ? 'YesAndRightToLeft' : 'Yes'}</Manga>`,
  ].filter(Boolean);
  return `<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\n  ${tags.join('\n  ')}\n</ComicInfo>\n`;
}

function createJob(downloadsDir, params) {
  const job = {
    id: crypto.randomUUID(),
    history: [],
    listeners: new Set(),
    cancelled: false,
    finished: false,
    emit(event) {
      this.history.push(event);
      for (const l of this.listeners) l(event);
    },
    log(msg) { this.emit({ type: 'log', msg }); },
    check() { if (this.cancelled) throw new Cancelled('Cancelled'); },
  };
  jobs.set(job.id, job);
  run(job, downloadsDir, params).finally(() => {
    job.finished = true;
    setTimeout(() => jobs.delete(job.id), 60 * 60 * 1000);
  });
  return job;
}

// Generic sites mix icons, emotes and ads in with the pages. Drop images that are
// small, except a short image as wide as the chapter's usual page width: on webtoons
// that is a strip of the comic (e.g. 700x248), not an icon.
function dropNonPages(images) {
  const widths = new Map();
  for (const im of images) {
    if (im.width !== null && im.width >= MIN_PAGE_SIDE && im.height >= MIN_PAGE_SIDE) {
      widths.set(im.width, (widths.get(im.width) || 0) + 1);
    }
  }
  const pageWidth = [...widths.entries()].sort((a, b) => b[1] - a[1])[0]?.[0];
  return images.filter((im) => {
    if (im.width === null) return true; // unknown size: keep
    if (im.width >= MIN_PAGE_SIDE && im.height >= MIN_PAGE_SIDE) return true;
    return pageWidth !== undefined && Math.abs(im.width - pageWidth) <= pageWidth * 0.02 && im.height >= 16;
  });
}

async function downloadPages(job, chapter, onPage) {
  const { urls, headers, filterSmall } = await sourceFor(chapter).resolvePages(chapter);
  if (!urls.length) throw new Error('no page images found on the chapter page');
  let done = 0;
  const missing = []; // 1-based page numbers the site links to but doesn't have
  const results = await mapLimit(urls, PAGE_CONCURRENCY, async (url, n) => {
    job.check();
    let data;
    try {
      data = await request(url, { headers });
    } catch (e) {
      // 404/410 is permanent: the site links a page it doesn't have (a broken upload).
      // Leave that page out rather than losing the whole chapter. Anything else
      // (timeouts, server errors, bot walls) might work on a retry, so fail the chapter.
      if (e.status === 404 || e.status === 410) {
        missing.push(n + 1);
        onPage(++done, urls.length);
        return null;
      }
      throw new Error(`page ${url} failed: ${e.message}`);
    }
    onPage(++done, urls.length);
    const info = sniffImage(data);
    if (!info) return null; // HTML error page or unsupported format
    return { data, ext: info.ext, width: info.width, height: info.height };
  });
  const pages = (filterSmall ? dropNonPages(results.filter(Boolean)) : results.filter(Boolean))
    .map(({ data, ext }) => ({ data, ext }));
  if (missing.length === urls.length) throw new Error(`all ${urls.length} page images are missing on the site (HTTP 404)`);
  if (!pages.length) throw new Error('none of the images found looked like manga pages');
  missing.sort((a, b) => a - b);
  const dropped = urls.length - pages.length - missing.length;
  if (dropped) job.log(`   skipped ${dropped} non-page image(s) (icons, ads, broken)`);
  return { pages, missing };
}

async function run(job, downloadsDir, { seriesTitle, chapters, mode, rtl = true, source = null }) {
  const series = sanitize(seriesTitle, 80) || 'Untitled';
  const outDir = path.join(downloadsDir, series);
  fs.mkdirSync(outDir, { recursive: true });
  // The reader app reads this to check the series for new chapters.
  if (source) {
    try {
      fs.writeFileSync(path.join(outDir, '.source.json'), JSON.stringify({ ...source, rtl }, null, 2));
    } catch (e) {
      job.log(`couldn't save the series link: ${e.message}`);
    }
  }
  const relative = (p) => path.relative(downloadsDir, p).split(path.sep).join('/');
  const total = chapters.length;
  const failed = [];
  const incomplete = []; // saved, but the site was missing some pages
  let ok = 0;

  let single = null;
  let singlePath = null;
  let singlePages = 0;
  if (mode === 'single') {
    singlePath = path.join(outDir, `${sanitize(series, 60)}.cbz`);
    single = new ZipWriter(`${singlePath}.part`);
  }

  try {
    for (const [i, ch] of chapters.entries()) {
      job.check();
      job.emit({ type: 'chapter', index: i, total, title: ch.title });

      let target = null;
      if (mode !== 'single') {
        target = path.join(outDir, chapterFileName(series, ch));
        if (fs.existsSync(target)) {
          job.log(`↷ ${ch.title}: already downloaded, skipping`);
          job.emit({ type: 'file', path: relative(target), name: path.basename(target), size: fs.statSync(target).size });
          ok++;
          continue;
        }
      }

      try {
        const { pages, missing } = await downloadPages(job, ch, (done, of) => job.emit({ type: 'pages', done, of }));
        if (mode === 'single') {
          // One folder per chapter ("0001 - Vol. 1 Ch. 1/001.jpg"): readers split the
          // file back into chapters, and the folder name keeps the chapter title.
          const folder = `${pad(i + 1, 4)} - ${sanitize(ch.title, 80) || 'Chapter'}`;
          const width = Math.max(3, String(pages.length).length);
          pages.forEach((p, n) => single.add(`${folder}/${pad(n + 1, width)}.${p.ext}`, p.data));
          singlePages += pages.length;
        } else {
          const zip = new ZipWriter(`${target}.part`);
          try {
            const width = Math.max(3, String(pages.length).length);
            pages.forEach((p, n) => zip.add(`${pad(n + 1, width)}.${p.ext}`, p.data));
            zip.add('ComicInfo.xml', comicInfo({ series: seriesTitle, title: ch.title, number: ch.number, pageCount: pages.length, url: ch.url, rtl }));
            zip.close();
          } catch (e) {
            zip.abort();
            throw e;
          }
          fs.renameSync(`${target}.part`, target);
          job.emit({ type: 'file', path: relative(target), name: path.basename(target), size: fs.statSync(target).size });
        }
        if (missing.length) {
          const which = `page${missing.length > 1 ? 's' : ''} ${missing.join(', ')}`;
          job.log(`⚠ ${ch.title} (${pages.length} pages): saved without ${which}, the site links ${missing.length > 1 ? 'them' : 'it'} but returns 404`);
          incomplete.push({ index: i, title: ch.title, reason: `saved without ${which} (not on the site)` });
        } else {
          job.log(`✓ ${ch.title} (${pages.length} pages)`);
        }
        ok++;
      } catch (e) {
        if (e instanceof Cancelled) throw e;
        // index = position in the list the client sent, so the UI can re-select it.
        failed.push({ index: i, title: ch.title, reason: e.message });
        job.log(`✗ ${ch.title}: ${e.message}`);
      }
      if (i < total - 1) await sleep(400); // be polite between chapters
    }

    if (single) {
      if (!singlePages) throw new Error('no pages downloaded, nothing to write');
      single.add('ComicInfo.xml', comicInfo({ series: seriesTitle, title: seriesTitle, pageCount: singlePages, rtl }));
      single.close();
      fs.rmSync(singlePath, { force: true });
      fs.renameSync(`${singlePath}.part`, singlePath);
      job.emit({ type: 'file', path: relative(singlePath), name: path.basename(singlePath), size: fs.statSync(singlePath).size });
    }
    job.emit({ type: 'done', ok, failed, incomplete, folder: outDir });
  } catch (e) {
    single?.abort();
    job.emit({ type: 'error', msg: e instanceof Cancelled ? 'Cancelled.' : e.message });
  }
}

module.exports = { createJob, jobs, sanitize, _internal: { dropNonPages } };
