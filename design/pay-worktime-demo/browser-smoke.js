async (page) => {
  const url = 'http://127.0.0.1:8765/design/pay-worktime-demo/index.html';
  const failures = [];
  const results = [];

  function check(condition, message) {
    if (!condition) throw new Error(message);
  }

  async function fresh() {
    await page.goto(url);
    await page.evaluate(() => localStorage.clear());
    await page.reload();
    await page.waitForSelector('#saveButton');
  }

  async function run(name, body) {
    try {
      await fresh();
      await body();
      results.push(`PASS ${name}`);
    } catch (error) {
      failures.push(`${name}: ${error.message}`);
      results.push(`FAIL ${name}`);
    }
  }

  await run('invalid draft keeps the last complete valid preview', async () => {
    await page.locator('#salary').fill('0');
    await page.locator('#endTime').fill('18:00');
    check(await page.locator('#metricHours').textContent() === '8小时', 'invalid salary must not partially apply a valid schedule');
    check(await page.locator('#saveButton').isDisabled(), 'save must be disabled for invalid salary');
  });

  await run('storage failure is contained and reported', async () => {
    const pageErrors = [];
    page.on('pageerror', (error) => pageErrors.push(error.message));
    await page.evaluate(() => {
      Storage.prototype.setItem = () => { throw new DOMException('blocked', 'SecurityError'); };
    });
    await page.locator('#saveButton').click();
    await page.waitForTimeout(50);
    check(pageErrors.length === 0, `storage failure escaped as page error: ${pageErrors.join('; ')}`);
    check((await page.locator('#toast').textContent()).includes('保存失败'), 'storage failure must be shown to the user');
  });

  await run('extreme legal rates do not overflow at 320px', async () => {
    await page.setViewportSize({ width: 320, height: 760 });
    await page.locator('#salary').fill('10000000');
    await page.locator('#lunchToggle').click();
    await page.locator('#startTime').fill('09:00');
    await page.locator('#endTime').fill('09:01');
    const layout = await page.evaluate(() => ({
      viewport: innerWidth,
      pageWidth: document.documentElement.scrollWidth,
      metrics: Array.from(document.querySelectorAll('.metric')).map((element) => ({
        client: element.clientWidth,
        scroll: element.scrollWidth,
      })),
    }));
    check(layout.pageWidth <= layout.viewport, `page overflows: ${JSON.stringify(layout)}`);
    check(layout.metrics.every((metric) => metric.scroll <= metric.client + 1), `metric overflows: ${JSON.stringify(layout.metrics)}`);
  });

  await run('work shortcut always lands in a real work interval', async () => {
    await page.locator('#breakStartTime').fill('09:00');
    await page.locator('#breakEndTime').fill('15:00');
    await page.locator('[data-phase="work"]').click();
    check(await page.locator('#phaseBadge').textContent() === '工作中', 'work shortcut landed outside a work interval');
  });

  await run('one-minute lunch shortcut lands inside lunch', async () => {
    await page.locator('#breakStartTime').fill('12:00');
    await page.locator('#breakEndTime').fill('12:01');
    await page.locator('[data-phase="lunch"]').click();
    check(await page.locator('#phaseBadge').textContent() === '午休', 'one-minute lunch shortcut landed outside lunch');
  });

  await run('disabled lunch fields do not retain invalid styling', async () => {
    await page.locator('#breakStartTime').fill('bad');
    await page.locator('#lunchToggle').click();
    const invalid = await page.locator('#breakStartTime').evaluate((element) => element.classList.contains('invalid'));
    check(!invalid, 'disabled lunch input must not be marked invalid');
  });

  await run('timeline final boundary is labeled 24:00', async () => {
    const title = await page.locator('.timeline-segment').last().getAttribute('title');
    check(title.endsWith('24:00'), `last timeline segment must end at 24:00, got ${title}`);
  });

  await run('custom settings persist and reset restores defaults', async () => {
    await page.locator('#salary').fill('15000');
    await page.locator('#startTime').fill('09:00');
    await page.locator('#breakStartTime').fill('12:00');
    await page.locator('#breakEndTime').fill('13:00');
    await page.locator('#endTime').fill('18:00');
    await page.locator('#saveButton').click();
    await page.reload();
    check(await page.locator('#salary').inputValue() === '15000.00', 'salary did not persist');
    check(await page.locator('#startTime').inputValue() === '09:00', 'start time did not persist');
    check(await page.locator('#breakStartTime').inputValue() === '12:00', 'lunch start did not persist');
    check(await page.locator('#endTime').inputValue() === '18:00', 'end time did not persist');
    await page.locator('#resetButton').click();
    await page.reload();
    check(await page.locator('#salary').inputValue() === '13045.00', 'reset salary did not persist');
    check(await page.locator('#startTime').inputValue() === '08:30', 'reset start did not persist');
    check(await page.locator('#endTime').inputValue() === '17:00', 'reset end did not persist');
  });

  await run('desktop and narrow layouts have no horizontal overflow', async () => {
    for (const width of [1440, 390, 320]) {
      await page.setViewportSize({ width, height: 900 });
      const sizes = await page.evaluate(() => ({ viewport: innerWidth, page: document.documentElement.scrollWidth }));
      check(sizes.page <= sizes.viewport, `overflow at ${width}px: ${JSON.stringify(sizes)}`);
    }
  });

  if (failures.length) throw new Error(`\n${failures.join('\n')}`);
  return results.join('\n');
}
