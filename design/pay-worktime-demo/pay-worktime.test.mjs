import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const htmlPath = new URL('./index.html', import.meta.url);

function loadCore() {
  assert.ok(Number.isFinite(htmlPath.href.length), 'demo path is available');
  let html;
  try {
    html = readFileSync(htmlPath, 'utf8');
  } catch {
    assert.fail('design/pay-worktime-demo/index.html must exist');
  }
  const match = html.match(/<script id="pay-worktime-core">([\s\S]*?)<\/script>/);
  assert.ok(match, 'demo must contain the executable pay-worktime-core script');
  const context = {};
  vm.runInNewContext(match[1], context, { filename: 'pay-worktime-core' });
  assert.equal(typeof context.PayWorktime, 'object', 'core API must be exposed');
  return context.PayWorktime;
}

const defaults = {
  start: '08:30',
  breakStart: '11:00',
  breakEnd: '11:30',
  end: '17:00',
  lunch: true,
};

test('parses strict HH:mm times and rejects malformed or out-of-range input', () => {
  const { parseTime } = loadCore();
  assert.equal(parseTime('00:00'), 0);
  assert.equal(parseTime('08:30'), 510);
  assert.equal(parseTime('23:59'), 1439);
  for (const value of ['8:30', '24:00', '12:60', '11:0', '', null, ' 09:00']) {
    assert.equal(parseTime(value), null, `must reject ${JSON.stringify(value)}`);
  }
});

test('accepts an ordered same-day schedule', () => {
  const { validateSchedule } = loadCore();
  assert.deepEqual(JSON.parse(JSON.stringify(validateSchedule(defaults))), { ok: true, message: '' });
  assert.deepEqual(
    JSON.parse(JSON.stringify(validateSchedule({ start: '09:00', breakStart: '12:00', breakEnd: '13:00', end: '18:00', lunch: true }))),
    { ok: true, message: '' },
  );
});

test('rejects reversed work hours and lunch outside the workday', () => {
  const { validateSchedule } = loadCore();
  assert.equal(validateSchedule({ ...defaults, start: '18:00', end: '09:00' }).ok, false);
  assert.equal(validateSchedule({ ...defaults, breakStart: '08:00' }).ok, false);
  assert.equal(validateSchedule({ ...defaults, breakEnd: '18:00' }).ok, false);
  assert.equal(validateSchedule({ ...defaults, breakStart: '12:30', breakEnd: '12:00' }).ok, false);
});

test('rejects a lunch break that consumes the entire workday', () => {
  const { validateSchedule } = loadCore();
  const result = validateSchedule({ start: '09:00', breakStart: '09:00', breakEnd: '18:00', end: '18:00', lunch: true });
  assert.equal(result.ok, false);
  assert.match(result.message, /有效工时/);
});

test('ignores lunch boundaries when lunch is disabled', () => {
  const { validateSchedule, getMetrics } = loadCore();
  const schedule = { start: '09:00', breakStart: '', breakEnd: '', end: '18:00', lunch: false };
  assert.deepEqual(JSON.parse(JSON.stringify(validateSchedule(schedule))), { ok: true, message: '' });
  assert.equal(getMetrics(schedule).effectiveSeconds, 9 * 3600);
});

test('derives effective work time and rates from the configured schedule', () => {
  const { getMetrics } = loadCore();
  const standard = getMetrics(defaults);
  assert.equal(standard.effectiveSeconds, 28800);
  assert.equal(standard.dailyPay, 13045 / 21);
  assert.equal(standard.hourlyPay, (13045 / 21) / 8);
  assert.equal(standard.perSecond, (13045 / 21) / 28800);

  const longer = getMetrics({ start: '09:00', breakStart: '12:00', breakEnd: '13:00', end: '19:00', lunch: true });
  assert.equal(longer.effectiveSeconds, 9 * 3600);
  assert.equal(longer.hourlyPay, (13045 / 21) / 9);
});

test('accrues only inside work intervals and freezes during lunch', () => {
  const { getSnapshot } = loadCore();
  const morning = getSnapshot(defaults, '10:00');
  assert.equal(morning.phase, 'work');
  assert.equal(morning.elapsedSeconds, 5400);
  assert.equal(morning.perSecond, (13045 / 21) / 28800);

  const lunch = getSnapshot(defaults, '11:15');
  assert.equal(lunch.phase, 'lunch');
  assert.equal(lunch.elapsedSeconds, 9000);
  assert.equal(lunch.perSecond, 0);

  const afternoon = getSnapshot(defaults, '13:45');
  assert.equal(afternoon.phase, 'work');
  assert.equal(afternoon.elapsedSeconds, 17100);
  assert.equal(afternoon.todayEarned, ((13045 / 21) / 28800) * 17100);
});

test('handles before-work, exact boundaries, and after-work without extra accrual', () => {
  const { getSnapshot } = loadCore();
  assert.equal(getSnapshot(defaults, '08:00').phase, 'before');
  assert.equal(getSnapshot(defaults, '08:00').elapsedSeconds, 0);
  assert.equal(getSnapshot(defaults, '08:30').phase, 'work');
  assert.equal(getSnapshot(defaults, '11:00').phase, 'lunch');
  assert.equal(getSnapshot(defaults, '11:30').phase, 'work');
  assert.equal(getSnapshot(defaults, '17:00').phase, 'after');
  assert.equal(getSnapshot(defaults, '17:00').elapsedSeconds, 28800);
  assert.equal(getSnapshot(defaults, '23:59').elapsedSeconds, 28800);
  assert.equal(getSnapshot(defaults, '23:59').perSecond, 0);
});

test('builds a complete 24-hour timeline without lunch when disabled', () => {
  const { buildSegments } = loadCore();
  const withLunch = buildSegments(defaults);
  assert.deepEqual(JSON.parse(JSON.stringify(withLunch.map((segment) => [segment.kind, segment.start, segment.end]))), [
    ['before', 0, 510],
    ['work', 510, 660],
    ['lunch', 660, 690],
    ['work', 690, 1020],
    ['after', 1020, 1440],
  ]);

  const noLunch = buildSegments({ start: '09:00', breakStart: '', breakEnd: '', end: '18:00', lunch: false });
  assert.deepEqual(JSON.parse(JSON.stringify(noLunch.map((segment) => [segment.kind, segment.start, segment.end]))), [
    ['before', 0, 540],
    ['work', 540, 1080],
    ['after', 1080, 1440],
  ]);
});

test('formats clock, duration, and money for the preview', () => {
  const { formatClock, formatDuration, formatMoney } = loadCore();
  assert.equal(formatClock(510), '08:30');
  assert.equal(formatClock(0), '00:00');
  assert.equal(formatDuration(28800), '8 小时');
  assert.equal(formatDuration(15300), '4 小时 15 分');
  assert.equal(formatDuration(0), '0 分钟');
  assert.equal(formatMoney(13045), '¥13,045.00');
  assert.equal(formatMoney(0), '¥0.00');
});
