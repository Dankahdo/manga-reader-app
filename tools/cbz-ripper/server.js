// CBZ Ripper: local web UI that turns public manga links into CBZ files.
// Run: node server.js   then open http://localhost:4317
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const generic = require('./lib/sources/generic');
const mangadex = require('./lib/sources/mangadex');
const mangadot = require('./lib/sources/mangadot');
const { createJob, jobs } = require('./lib/jobs');

const PORT = Number(process.env.PORT) || 4317;
const DOWNLOADS = path.resolve(process.env.CBZ_OUT || path.join(__dirname, 'downloads'));
const PUBLIC = path.join(__dirname, 'public');
fs.mkdirSync(DOWNLOADS, { recursive: true });

function sendJson(res, status, body) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(body));
}

function readJson(req, limit = 2 * 1024 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) {
        reject(new Error('Request too large'));
        req.destroy();
      } else chunks.push(c);
    });
    req.on('end', () => {
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}')); } catch { reject(new Error('Invalid JSON')); }
    });
    req.on('error', reject);
  });
}

function parseUrls(text) {
  return String(text || '')
    .split(/\s+/)
    .map((s) => s.trim())
    .filter(Boolean)
    .map((s) => {
      try {
        const u = new URL(s);
        if (u.protocol !== 'http:' && u.protocol !== 'https:') throw new Error();
        return u.href;
      } catch {
        throw new Error(`Not a valid http(s) link: ${s}`);
      }
    });
}

// The series link a download came from ({ url, lang }), saved next to the CBZs so the
// reader app can ask for new chapters later. Anything else is dropped.
function sourceOf(source) {
  if (!source || typeof source.url !== 'string') return null;
  try {
    const u = new URL(source.url);
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
    return { url: u.href, lang: typeof source.lang === 'string' && source.lang ? source.lang.slice(0, 16) : 'en' };
  } catch {
    return null;
  }
}

const adapters = [mangadex, mangadot];
const adapterFor = (url) => adapters.find((a) => a.matches(url)) || generic;

async function inspect({ urls: text, lang }) {
  const urls = parseUrls(text);
  if (!urls.length) throw new Error('Paste at least one link.');
  if (urls.length === 1) return adapterFor(urls[0]).inspect(urls[0], { lang });

  // Several links: treat each one as a chapter, in the order given.
  const chapters = [];
  for (const u of urls) chapters.push(await adapterFor(u).chapterStub(u));
  let title = chapters.find((c) => c.seriesTitle)?.seriesTitle;
  if (!title) {
    try {
      const { html } = await generic.fetchHtml(urls[0]);
      title = generic.seriesNameFromTitle(generic.pageTitle(html));
    } catch {
      title = new URL(urls[0]).hostname;
    }
  }
  return { source: 'list', title, guess: 'list', chapters, altChapters: [] };
}

function serveStatic(res, file, extraHeaders = {}) {
  const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.cbz': 'application/vnd.comicbook+zip' };
  fs.stat(file, (err, st) => {
    if (err || !st.isFile()) return sendJson(res, 404, { error: 'Not found' });
    res.writeHead(200, { 'Content-Type': types[path.extname(file)] || 'application/octet-stream', 'Content-Length': st.size, ...extraHeaders });
    fs.createReadStream(file).pipe(res);
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  try {
    if (req.method === 'GET' && url.pathname === '/') return serveStatic(res, path.join(PUBLIC, 'index.html'));

    if (req.method === 'POST' && url.pathname === '/api/inspect') {
      return sendJson(res, 200, await inspect(await readJson(req)));
    }

    if (req.method === 'POST' && url.pathname === '/api/download') {
      const body = await readJson(req);
      if (!Array.isArray(body.chapters) || !body.chapters.length) throw new Error('Select at least one chapter.');
      const job = createJob(DOWNLOADS, {
        seriesTitle: String(body.seriesTitle || 'Untitled'),
        chapters: body.chapters,
        mode: body.mode === 'single' ? 'single' : 'per-chapter',
        rtl: body.rtl !== false,
        source: sourceOf(body.source),
      });
      return sendJson(res, 200, { jobId: job.id });
    }

    const evMatch = /^\/api\/jobs\/([\w-]+)\/(events|cancel)$/.exec(url.pathname);
    if (evMatch) {
      const job = jobs.get(evMatch[1]);
      if (!job) return sendJson(res, 404, { error: 'Unknown job' });
      if (evMatch[2] === 'cancel' && req.method === 'POST') {
        job.cancelled = true;
        return sendJson(res, 200, { ok: true });
      }
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' });
      const send = (e) => res.write(`data: ${JSON.stringify(e)}\n\n`);
      job.history.forEach(send);
      if (job.finished) return res.end();
      job.listeners.add(send);
      req.on('close', () => job.listeners.delete(send));
      return;
    }

    if (req.method === 'GET' && url.pathname.startsWith('/files/')) {
      const rel = decodeURIComponent(url.pathname.slice('/files/'.length));
      const file = path.resolve(DOWNLOADS, rel);
      if (!file.startsWith(DOWNLOADS + path.sep)) return sendJson(res, 403, { error: 'Forbidden' });
      return serveStatic(res, file, { 'Content-Disposition': `attachment; filename*=UTF-8''${encodeURIComponent(path.basename(file))}` });
    }

    sendJson(res, 404, { error: 'Not found' });
  } catch (e) {
    sendJson(res, 400, { error: e.message });
  }
});

// Bind to localhost only: this server fetches arbitrary URLs and must not be reachable from the network.
server.listen(PORT, '127.0.0.1', () => {
  console.log(`CBZ Ripper running at http://localhost:${PORT}`);
  console.log(`Saving CBZ files to ${DOWNLOADS}`);
});
