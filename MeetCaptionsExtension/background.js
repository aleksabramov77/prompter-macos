// Prompter: держит соединение с приложением на этом Mac и пересылает ему субтитры из вкладок Meet.
// Пульс вкладки Meet приходит раз в 5 секунд и будит этот фоновый скрипт, поэтому переподключение
// отдельным таймером не нужно.
const APP_URL = 'ws://127.0.0.1:48723/meet';
const QUEUE_MAX_AGE_MS = 4000;
const RECONNECT_GAP_MS = 3000;

let socket = null;
let queue = [];
let lastAttemptAt = 0;
const state = { connected: false, captions: false, lastSpeaker: '', updatedAt: 0 };

// Состояние для окна расширения. Время обновляем не чаще раза в 2 секунды,
// чтобы не писать в хранилище на каждый субтитр.
const saveState = (patch) => {
  const changed = Object.entries(patch).some(([key, value]) => state[key] !== value);
  Object.assign(state, patch);
  const now = Date.now();
  if (!changed && now - state.updatedAt < 2000) return;
  state.updatedAt = now;
  chrome.storage.session.set({ state }).catch(() => {});
};

// Старые субтитры не досылаем: после долгого обрыва они только запутают расшифровку.
const flush = () => {
  const now = Date.now();
  queue = queue.filter((item) => now - item.at <= QUEUE_MAX_AGE_MS);
  while (queue.length && socket?.readyState === WebSocket.OPEN) {
    socket.send(queue.shift().data);
  }
};

const connect = () => {
  if (socket && (socket.readyState === WebSocket.CONNECTING || socket.readyState === WebSocket.OPEN)) return;
  const now = Date.now();
  if (now - lastAttemptAt < RECONNECT_GAP_MS) return;
  lastAttemptAt = now;
  try {
    socket = new WebSocket(APP_URL);
  } catch {
    socket = null;
    saveState({ connected: false });
    return;
  }
  socket.onopen = () => {
    saveState({ connected: true });
    flush();
  };
  socket.onclose = () => {
    socket = null;
    saveState({ connected: false });
  };
};

const send = (message) => {
  const data = JSON.stringify(message);
  if (socket?.readyState === WebSocket.OPEN) {
    socket.send(data);
    return;
  }
  // Пульс не копим: следующий придёт через 5 секунд.
  if (message.type !== 'status') {
    queue.push({ at: Date.now(), data });
    if (queue.length > 100) queue.shift();
  }
  connect();
};

chrome.runtime.onMessage.addListener((message, sender) => {
  if (!sender.tab || typeof message?.type !== 'string') return;
  if (message.type === 'status') saveState({ captions: Boolean(message.captions) });
  if (message.type === 'caption') saveState({ captions: true, lastSpeaker: message.speaker || '' });
  send(message);
});
