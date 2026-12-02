// Окно расширения: подключён ли Prompter, видны ли субтитры и кто говорил последним.
// Состояние пишет фоновый скрипт; если оно не обновлялось 15 секунд, вкладки Meet уже нет.
const STALE_MS = 15000;

const setRow = (id, kind, text) => {
  const row = document.getElementById(id);
  row.className = kind;
  row.querySelector('.text').textContent = text;
};

const render = (state = {}) => {
  const fresh = Date.now() - (state.updatedAt || 0) < STALE_MS;
  const connected = fresh && state.connected;
  setRow(
    'app',
    connected ? 'ok' : 'warn',
    connected ? 'Prompter на этом Mac подключён.' : 'Prompter не отвечает. Запустите приложение, оно подключится само.',
  );
  const captions = fresh && state.captions;
  setRow(
    'captions',
    captions ? 'ok' : 'warn',
    captions ? 'Субтитры Meet видны, реплики уходят в Prompter.' : 'Субтитров не видно. Откройте созвон и включите CC.',
  );
  setRow('speaker', '', state.lastSpeaker ? `Последним говорил: ${state.lastSpeaker}` : 'Пока никто не говорил.');
};

chrome.storage.session.get('state').then(({ state }) => render(state));
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'session' && changes.state) render(changes.state.newValue);
});
