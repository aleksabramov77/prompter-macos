// Prompter: читает живые субтитры Google Meet и через фоновый скрипт передаёт их приложению на этом Mac.
// API для субтитров у Meet нет, поэтому опираемся на разметку страницы (проверена в 2026 году)
// и подстраховываемся структурой: у каждой реплики есть аватар, рядом с ним имя, остальное — текст.
(() => {
  const REGION_SELECTORS = [
    '.a4cQT',
    '[role="region"][aria-label="Captions"]',
    '[role="region"][aria-label="Субтитры"]',
  ];
  const LINE_SELECTOR = '.nMcdL';
  const TEXT_SELECTOR = '.ygicle';
  // Так Meet подписывает ваши собственные субтитры на разных языках интерфейса.
  const SELF_LABELS = new Set(['you', 'вы', 'ты', 'vous', 'du', 'tú', 'tu', 'voi', 'siz', 'sen']);
  const HEARTBEAT_MS = 5000;
  const REGION_CHECK_MS = 1000;
  const SCAN_DELAY_MS = 150;

  let region = null;
  let observer = null;
  let scanTimer = 0;
  let sequence = 0;
  let stopped = false;
  const ids = new WeakMap();
  const sentText = new Map();
  const liveLines = new Set();

  const post = (message) => {
    if (stopped) return;
    try {
      chrome.runtime.sendMessage(message).catch(() => {});
    } catch {
      // Расширение перезагрузили, а вкладка осталась старой: молчим до её перезагрузки.
      stop();
    }
  };

  const normalize = (text) => (text || '').replace(/\s+/g, ' ').trim();

  const findRegion = () => {
    for (const selector of REGION_SELECTORS) {
      const found = document.querySelector(selector);
      if (found) return found;
    }
    return null;
  };

  // Реплика: элемент с одним аватаром. Если класс реплики сменился, поднимаемся от аватара.
  const findLines = (root) => {
    const byClass = root.querySelectorAll(LINE_SELECTOR);
    if (byClass.length) return [...byClass];
    const lines = new Set();
    for (const avatar of root.querySelectorAll('img')) {
      let node = avatar;
      while (
        node.parentElement &&
        node.parentElement !== root &&
        node.parentElement.querySelectorAll('img').length === 1
      ) {
        node = node.parentElement;
      }
      lines.add(node);
    }
    return [...lines];
  };

  // Блок с аватаром и именем: прямой потомок реплики, внутри которого лежит аватар.
  const findSpeakerBlock = (line) => {
    const avatar = line.querySelector('img');
    if (!avatar) return null;
    let node = avatar;
    while (node.parentElement && node.parentElement !== line) node = node.parentElement;
    return node.parentElement === line ? node : null;
  };

  const readLine = (line) => {
    const block = findSpeakerBlock(line);
    if (!block) {
      return { speaker: '', text: normalize(line.querySelector(TEXT_SELECTOR)?.textContent || line.textContent) };
    }
    const name = block.textContent || '';
    const full = line.textContent || '';
    const text = full.startsWith(name) ? full.slice(name.length) : full.replace(name, '');
    return { speaker: normalize(name), text: normalize(text) };
  };

  const idOf = (line) => {
    let id = ids.get(line);
    if (!id) {
      sequence += 1;
      id = `c${sequence}`;
      ids.set(line, id);
    }
    return id;
  };

  const scan = () => {
    scanTimer = 0;
    if (!region) return;
    const seen = new Set();
    for (const line of findLines(region)) {
      const id = idOf(line);
      seen.add(id);
      const { speaker, text } = readLine(line);
      if (!text || sentText.get(id) === text) continue;
      sentText.set(id, text);
      liveLines.add(id);
      post({ type: 'caption', id, speaker, text, self: SELF_LABELS.has(speaker.toLowerCase()) });
    }
    for (const id of liveLines) {
      if (seen.has(id)) continue;
      liveLines.delete(id);
      sentText.delete(id);
      post({ type: 'captionEnd', id });
    }
  };

  const scheduleScan = () => {
    if (!scanTimer) scanTimer = setTimeout(scan, SCAN_DELAY_MS);
  };

  const detach = () => {
    observer?.disconnect();
    observer = null;
    region = null;
    for (const id of liveLines) post({ type: 'captionEnd', id });
    liveLines.clear();
    sentText.clear();
  };

  const attach = (found) => {
    detach();
    region = found;
    observer = new MutationObserver(scheduleScan);
    observer.observe(region, { childList: true, subtree: true, characterData: true });
    scheduleScan();
  };

  // Блок субтитров появляется и исчезает вместе с кнопкой CC, а при скрытой вкладке Meet его убирает.
  const checkRegion = () => {
    const found = findRegion();
    if (found && found !== region) attach(found);
    else if (!found && region) detach();
  };

  const heartbeat = () => post({ type: 'status', captions: Boolean(region) });

  const timers = [setInterval(checkRegion, REGION_CHECK_MS), setInterval(heartbeat, HEARTBEAT_MS)];

  function stop() {
    stopped = true;
    timers.forEach(clearInterval);
    clearTimeout(scanTimer);
    observer?.disconnect();
  }

  checkRegion();
  heartbeat();
})();
