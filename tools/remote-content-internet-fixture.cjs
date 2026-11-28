// Internet QA content, deliberately synthetic. Only the artwork catalogue is
// reused from the app. No real events, advice, people, locations or links.
const {projectFlutter, SURPRISE_DAYS} = require('./content.cjs');
const {baseline: accepted} = require('./content-test-fixtures.cjs');

const versions = {embedded: 1, baseline: 2, time: 3, move: 4};

function internetFixture(stage) {
  if (!Object.hasOwn(versions, stage)) throw new Error('Expected embedded, baseline, time, or move');
  const eventDay = stage === 'move' ? 16 : 14;
  const days = Array.from({length: 31}, (_, index) => {
    const day = index + 1;
    const suffix = String(day).padStart(2, '0');
    return {
      id: 'december-2026-' + suffix,
      date: '2026-12-' + suffix,
      advice: {
        title: 'Тестовый совет №' + day,
        text: 'Эта запись создана для проверки обновления календаря.',
        action: 'Отметьте, на какой дате отображается совет.',
        art: 'snow',
        theme: '',
        columns: 1,
      },
      event: day === eventDay ? {
        title: 'Тестовая встреча «Снежный шар»',
        shortTitle: 'Снежный шар',
        art: 'orb',
        theme: 'night',
        time: stage === 'time' || stage === 'move' ? '19:00' : '18:30',
        duration: 30,
        place: 'Вымышленная площадка',
        desc: 'Это вымышленное мероприятие для проверки доставки контента через интернет.',
        columns: 2,
        verification: 'requiresConfirmation',
      } : null,
      revealOnDate: SURPRISE_DAYS.includes(day),
    };
  });
  return projectFlutter({
    format: 'advent-content',
    schemaVersion: 1,
    contentVersion: versions[stage],
    campaignId: 'december-2026',
    year: 2026,
    month: 12,
    assets: accepted.assets,
    days,
  });
}

if (require.main === module) {
  process.stdout.write(JSON.stringify(internetFixture(process.argv[2]), null, 2) + '\n');
}

module.exports = {internetFixture};
