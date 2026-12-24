// Rebuilds shared/HeronAvatar/Characters/pictures.json: the feathers, fur, wool, scales and irises
// of the 3D characters, drawn by character-pictures.html. Needs Playwright with Chromium.
// Usage: node scripts/build-character-pictures.cjs scripts/character-pictures.html shared/HeronAvatar/Characters/pictures.json
const { chromium } = require('playwright'), { writeFileSync } = require('fs'), path = require('path');
(async () => { const browser = await chromium.launch(), page = await browser.newPage(); await page.goto('file://' + path.resolve(process.argv[2])); const made = await page.evaluate(() => window.pictures); await browser.close(); writeFileSync(process.argv[3], JSON.stringify(made, null, 1) + '\n'); console.log(Object.entries(made).map(([k, v]) => `${k} ${v.length}`).join(', ')); })();
