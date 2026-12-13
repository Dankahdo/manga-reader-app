// Minimal streaming ZIP writer (STORE method, no compression).
// Manga pages are already-compressed JPEG/PNG/WebP, so deflating them gains
// ~nothing and costs CPU; every CBZ reader supports stored entries.
const fs = require('node:fs');
const zlib = require('node:zlib');

const MAX_U32 = 0xffffffff;

function dosDateTime(d = new Date()) {
  const time = (d.getHours() << 11) | (d.getMinutes() << 5) | Math.floor(d.getSeconds() / 2);
  const date = ((d.getFullYear() - 1980) << 9) | ((d.getMonth() + 1) << 5) | d.getDate();
  return { time, date };
}

class ZipWriter {
  constructor(filePath) {
    this.filePath = filePath;
    this.fd = fs.openSync(filePath, 'w');
    this.offset = 0;
    this.entries = [];
    this.names = new Set();
  }

  _write(buf) {
    fs.writeSync(this.fd, buf);
    this.offset += buf.length;
  }

  add(name, data) {
    if (typeof data === 'string') data = Buffer.from(data, 'utf8');
    if (this.names.has(name)) throw new Error(`Duplicate zip entry: ${name}`);
    if (this.entries.length >= 0xffff) throw new Error('Too many pages for one CBZ; use one CBZ per chapter.');
    const nameBuf = Buffer.from(name, 'utf8');
    if (this.offset + 30 + nameBuf.length + data.length > MAX_U32 - 16 * 1024 * 1024) {
      throw new Error('CBZ would exceed 4 GB; use one CBZ per chapter.');
    }
    const crc = zlib.crc32(data) >>> 0;
    const { time, date } = dosDateTime();
    const h = Buffer.alloc(30);
    h.writeUInt32LE(0x04034b50, 0); // local file header signature
    h.writeUInt16LE(20, 4); // version needed
    h.writeUInt16LE(0x0800, 6); // flag: UTF-8 names
    h.writeUInt16LE(0, 8); // method: store
    h.writeUInt16LE(time, 10);
    h.writeUInt16LE(date, 12);
    h.writeUInt32LE(crc, 14);
    h.writeUInt32LE(data.length, 18);
    h.writeUInt32LE(data.length, 22);
    h.writeUInt16LE(nameBuf.length, 26);
    h.writeUInt16LE(0, 28);
    const headerOffset = this.offset;
    this._write(h);
    this._write(nameBuf);
    this._write(data);
    this.names.add(name);
    this.entries.push({ nameBuf, crc, size: data.length, time, date, headerOffset });
  }

  close() {
    const cdStart = this.offset;
    for (const e of this.entries) {
      const c = Buffer.alloc(46);
      c.writeUInt32LE(0x02014b50, 0); // central directory signature
      c.writeUInt16LE(20, 4); // version made by
      c.writeUInt16LE(20, 6); // version needed
      c.writeUInt16LE(0x0800, 8);
      c.writeUInt16LE(0, 10);
      c.writeUInt16LE(e.time, 12);
      c.writeUInt16LE(e.date, 14);
      c.writeUInt32LE(e.crc, 16);
      c.writeUInt32LE(e.size, 20);
      c.writeUInt32LE(e.size, 24);
      c.writeUInt16LE(e.nameBuf.length, 28);
      c.writeUInt32LE(e.headerOffset, 42);
      this._write(c);
      this._write(e.nameBuf);
    }
    const end = Buffer.alloc(22);
    end.writeUInt32LE(0x06054b50, 0); // end of central directory
    end.writeUInt16LE(this.entries.length, 8);
    end.writeUInt16LE(this.entries.length, 10);
    end.writeUInt32LE(this.offset - cdStart, 12);
    end.writeUInt32LE(cdStart, 16);
    this._write(end);
    fs.closeSync(this.fd);
    this.fd = null;
  }

  abort() {
    if (this.fd !== null) {
      try { fs.closeSync(this.fd); } catch {}
      this.fd = null;
    }
    try { fs.unlinkSync(this.filePath); } catch {}
  }
}

module.exports = { ZipWriter };
