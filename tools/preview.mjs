// Local preview with no install step. Serve only the standalone demos.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';

const args = process.argv.slice(2);
const port = Number(args.includes('--port') ? args[args.indexOf('--port') + 1] : process.env.PORT || 4173);
const pages = new Set(['versions.html', 'members.html', 'journey.html', 'competitors.html', 'competitor-review.html', 'prototype.html']);
const server = createServer(async (req, res) => {
  const path = req.url.split('?')[0];
  const file = path.replace(/^\/(?:docs\/)?/, '');
  if (path === '/docs') {
    res.writeHead(302, { Location: './docs/' }).end();
    return;
  }
  const name = ['', 'index.html'].includes(file) ? 'versions.html' : file;
  if (!pages.has(name)) {
    res.writeHead(path === '/favicon.ico' ? 204 : 404).end();
    return;
  }
  try {
    const data = await readFile(new URL('../docs/' + name, import.meta.url));
    res.writeHead(200, {'Content-Type':'text/html; charset=utf-8', 'Cache-Control':'no-store'}).end(data);
  } catch {
    res.writeHead(500).end('Preview file unavailable');
  }
});
server.listen(port, '127.0.0.1', () => console.log('秧秧  http://127.0.0.1:' + server.address().port + '/'));
