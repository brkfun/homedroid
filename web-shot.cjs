// Screenshots of the filex web UI served from the emulator, then the public address saved
// on filex's own panel (Admin > Settings > General > Public address).
// usage: FX_PW=... node web-shot.cjs <base-url> <out-dir> <address-to-save>
const puppeteer = require('puppeteer-core');

const [base, out, setUrl] = process.argv.slice(2);
const sleep = ms => new Promise(r => setTimeout(r, ms));
const text = async (page, sel) => page.$eval(sel, el => el.innerText.replace(/\s+/g, ' ').trim()).catch(() => '');

(async () => {
  const browser = await puppeteer.launch({
    executablePath: '/usr/bin/google-chrome',
    headless: true,
    args: ['--no-sandbox', '--lang=en-US'],
  });
  const page = await browser.newPage();
  await page.setViewport({width: 1280, height: 800});
  await page.goto(base + '/admin/', {waitUntil: 'networkidle2', timeout: 90000});
  await sleep(1500);
  await page.screenshot({path: out + '/20-filex-sign-in.png'});
  const pass = await page.$('input[type=password]');
  const user = await page.$('input[type=email], input[autocomplete=username], input[name=email], input[type=text]');
  if (!user || !pass) {
    console.log('no sign-in form found');
    await browser.close();
    return;
  }
  await user.type('admin');
  await pass.type(process.env.FX_PW || '');
  await pass.press('Enter');
  await sleep(8000);
  console.log('after sign-in: ' + page.url());
  const skip = await page.evaluateHandle(() => [...document.querySelectorAll('button')].find(b => b.innerText.trim() === 'Skip tour') || null);
  if (skip && (await skip.evaluate(el => !!el))) {
    await skip.click();
    await sleep(1500);
    console.log('closed the first-run tour');
  }
  await page.screenshot({path: out + '/21-filex-home.png'});
  await page.goto(base + '/admin/explore', {waitUntil: 'networkidle2', timeout: 60000}).catch(() => {});
  await sleep(4000);
  console.log('explorer: ' + page.url());
  await page.screenshot({path: out + '/22-filex-explorer.png'});

  await page.goto(base + '/admin/settings', {waitUntil: 'networkidle2', timeout: 60000}).catch(() => {});
  await sleep(4000);
  console.log('top of the settings page: ' + (await page.evaluate(() => document.body.innerText.replace(/\s+/g, ' ').trim().slice(0, 400))));
  await page.screenshot({path: out + '/23-filex-settings-top.png'});
  const card = await page.$('[data-testid=public-address]');
  if (!card) {
    console.log('public address card not found at ' + page.url());
    await page.screenshot({path: out + '/23-filex-settings.png'});
    await browser.close();
    return;
  }
  await card.evaluate(el => el.scrollIntoView({block: 'center'}));
  await sleep(1000);
  console.log('settings page: ' + page.url() + ' breadcrumb/title: ' + (await page.title()));
  console.log('public address card before saving: ' + (await text(page, '[data-testid=public-address]')));
  await page.screenshot({path: out + '/23-filex-public-address-unset.png'});
  await card.screenshot({path: out + '/23-filex-public-address-unset-card.png'});

  const input = await page.$('[data-testid=public-address-input] input, input[data-testid=public-address-input]');
  if (!input) {
    console.log('public address input not found');
    await browser.close();
    return;
  }
  await input.click({clickCount: 3});
  await input.type(setUrl);
  await page.click('[data-testid=public-address-save]');
  await sleep(3000);
  console.log('public address card after saving ' + setUrl + ': ' + (await text(page, '[data-testid=public-address]')));
  await card.evaluate(el => el.scrollIntoView({block: 'center'}));
  await sleep(500);
  await page.screenshot({path: out + '/24-filex-public-address-set.png'});
  await card.screenshot({path: out + '/24-filex-public-address-set-card.png'});
  await browser.close();
})().catch(e => {
  console.log('web-shot failed: ' + e.message);
  process.exit(0);
});
