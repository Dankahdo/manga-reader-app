# CBZ Ripper

Step 1 of the manga reader project. This local web tool turns a public series or chapter link into `.cbz` files for the reader app.

## Run

```
cd tools/cbz-ripper
node server.js
```

On Windows you can double-click `start.cmd` instead, which also opens the page in your browser.

Open http://localhost:4317. You need Node 22.2 or newer. There are no dependencies to install.

- `PORT=5000 node server.js` changes the port.
- `CBZ_OUT=D:/Manga node server.js` saves to another folder. The default is `tools/cbz-ripper/downloads/`.

## Use

1. Paste a series link and click **Find chapters**. You can also paste one chapter link, or several chapter links one per line.
2. Check the series name, pick chapters (shift-click selects a range), and choose an output:
   - **One CBZ per chapter**: `Series/Series - c0012.cbz`. Chapters already on disk are skipped, so you can re-run to resume or to pick up new chapters.
   - **One CBZ for everything selected**: `Series/Series.cbz`, with one folder per chapter inside (`0001 - Vol. 1 Ch. 1/001.jpg`). The reader app splits it back into chapters with their titles.
3. The files appear as download links, and they are also saved in the output folder.
4. If some chapters fail, a list shows each one with the reason. **Select failed chapters** ticks exactly those chapters, so pressing **Download** again retries only them.
   - A page the site links to but doesn't have (HTTP 404) doesn't fail the chapter: the chapter is saved without it, and the end of the run lists it under "saved with pages missing on the website".

When you download from one series link, the tool saves that link in `Series/.source.json`. The reader app uses it for **Check for new chapters** (the ⋮ menu on a series): the app asks this server for the series' chapters and downloads the numbered ones you don't have. For that, keep the server running, and start it with `CBZ_OUT` set to the app's library folder if they differ. For a series downloaded before this file existed, the app asks for the link once and saves it.

Each CBZ includes a `ComicInfo.xml` with the series, chapter title, number, page count and reading direction (`Manga=YesAndRightToLeft`). The reader app can use this file later.

## Supported links

| Source | How it works |
|---|---|
| `mangadex.org/title/…` and `mangadex.org/chapter/…` | Uses the official public API. Has a language picker. When several groups translated the same chapter, only the first is pre-selected. Chapters hosted off-site (official publishers) are listed by MangaDex but can't be downloaded, so they're hidden. |
| `mangadot.net/manga/…` | Series pages show only the newest and oldest chapters behind a "Show N more chapters" button. The tool asks the site's own chapter-list API for all of them. Uses the language box when a series has several languages. |
| Any other site | Generic HTML scraping. It finds chapter links (`chapter`/`ch.`/`episode` in the link or its text) on a series page, plus any longer chapter list the page keeps in its embedded data (what a "Show all" button reveals), and page images (`<img>` tags including lazy-load attributes, the page list in the site's embedded data for React Router and Next.js sites, or image URLs in inline scripts) on a chapter page. Images under 300 px and logos/icons are dropped, except short images as wide as the chapter's pages (webtoon strips). |

The generic mode **won't** work on sites that:
- Load chapter lists or pages from their server with JavaScript after the page loads (for example a "Show more" button that fetches the rest). For these, paste the chapter links directly, one per line, or add an adapter.
- Sit behind Cloudflare or captcha bot checks. The tool reports this clearly instead of failing silently.
- Scramble or tile page images.

Sites like these need a dedicated adapter in `lib/sources/`. Copy the shape of `mangadex.js` (`matches`, `inspect`, `chapterStub`, `resolvePages`), or of `mangadot.js` when only the chapter list needs special handling, and add it to `adapters` in `server.js`.

## Layout

```
server.js               HTTP server (binds to 127.0.0.1 only), API + static files
public/index.html       the whole front end (vanilla JS, no build step)
lib/jobs.js             download jobs: fetch pages, write CBZs, progress events
lib/zip.js              streaming ZIP writer (stored entries: JPEG/PNG don't compress further)
lib/sniff.js            image type and size detection from file bytes
lib/http.js             fetch with retries, backoff, bot-wall detection
lib/sources/            one adapter per site (generic, mangadex)
```

## Limits

- One combined CBZ is capped at 4 GB and 65,535 pages (the tool doesn't implement ZIP64). Use per-chapter mode for very long series.
- Downloads are polite on purpose: 4 pages at a time, with a pause between chapters, and MangaDex API calls are rate limited.
- Only download content you have the right to: public-domain or freely licensed works, or titles that publishers or scanlators share openly.
