// fetch() wrapper: timeouts, retries with backoff, and readable errors.
const BROWSER_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class HttpError extends Error {
  constructor(message, status) {
    super(message);
    this.status = status;
  }
}

function looksLikeBotWall(status, body) {
  return (status === 403 || status === 503) && /just a moment|cf-chl|cloudflare|captcha/i.test(body);
}

/**
 * @param {string} url
 * @param {{headers?: object, retries?: number, timeoutMs?: number, as?: 'buffer'|'text'|'json'}} opts
 */
async function request(url, { headers = {}, retries = 3, timeoutMs = 30000, as = 'buffer' } = {}) {
  let lastErr;
  for (let attempt = 0; attempt <= retries; attempt++) {
    if (attempt > 0) await sleep(Math.min(1000 * 2 ** (attempt - 1), 8000));
    let res;
    try {
      res = await fetch(url, {
        headers: { 'User-Agent': BROWSER_UA, 'Accept-Language': 'en-US,en;q=0.9', ...headers },
        signal: AbortSignal.timeout(timeoutMs),
        redirect: 'follow',
      });
    } catch (e) {
      lastErr = new HttpError(`Network error for ${url}: ${e.cause?.code || e.message}`);
      continue;
    }
    if (res.status === 429 || res.status >= 500) {
      const body = await res.text().catch(() => '');
      if (looksLikeBotWall(res.status, body)) {
        throw new HttpError(`${new URL(url).host} is behind bot protection (Cloudflare/captcha); this tool can't get past it.`, res.status);
      }
      lastErr = new HttpError(`HTTP ${res.status} for ${url}`, res.status);
      const retryAfter = Number(res.headers.get('retry-after'));
      if (retryAfter > 0) await sleep(Math.min(retryAfter, 60) * 1000);
      continue;
    }
    if (!res.ok) {
      const body = await res.text().catch(() => '');
      if (looksLikeBotWall(res.status, body)) {
        throw new HttpError(`${new URL(url).host} is behind bot protection (Cloudflare/captcha); this tool can't get past it.`, res.status);
      }
      throw new HttpError(`HTTP ${res.status} for ${url}`, res.status);
    }
    if (as === 'text') return { body: await res.text(), url: res.url, contentType: res.headers.get('content-type') || '' };
    if (as === 'json') return res.json();
    return Buffer.from(await res.arrayBuffer());
  }
  throw lastErr;
}

/** Run fn over items with at most `limit` in flight; results keep input order. */
async function mapLimit(items, limit, fn) {
  const results = new Array(items.length);
  let next = 0;
  async function worker() {
    while (next < items.length) {
      const i = next++;
      results[i] = await fn(items[i], i);
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return results;
}

module.exports = { request, mapLimit, sleep, HttpError };
