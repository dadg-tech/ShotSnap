(() => {
  const THEMES = {
    clean:    { label: 'Clean',    timing: '23.0 ms PNG', img: 'assets/theme-clean.png' },
    graphite: { label: 'Graphite', timing: '37.4 ms PNG', img: 'assets/theme-graphite.jpg' },
    ocean:    { label: 'Ocean',    timing: '38.2 ms PNG', img: 'assets/theme-ocean.jpg' },
    sunset:   { label: 'Sunset',   timing: '38.0 ms PNG', img: 'assets/theme-sunset.jpg' },
    aurora:   { label: 'Aurora',   timing: '38.4 ms PNG', img: 'assets/theme-aurora.jpg' },
    light:    { label: 'Light',    timing: '36.8 ms PNG', img: 'assets/theme-light.jpg' },
  };

  const RATIOS = ['auto', '1:1', '4:5', '16:9'];

  const PIG_LINES = {
    en: [
      '> snapped in 38 ms',
      '> oink to clipboard',
      '> feed clutter stripped',
      '> 0 deps, clear conscience',
      '> P3zhnow approved',
    ],
    ru: [
      '> снимок за 38 мс',
      '> хрюк в буфер обмена',
      '> мусор ленты вырезан',
      '> 0 зависимостей, совесть чиста',
      '> одобрено P3zhnow',
    ],
  };

  const I18N = {
    en: {
      'nav.studio': 'Studio',
      'nav.usage': 'Usage',
      'nav.install': 'Install',
      'hero.subtitle': '1.8 MB native Swift 6 screenshot styler for macOS, in the spirit of P3zhnow. Press ⌘⇧2, strip feed clutter automatically, and paste a clean PNG in 38 ms.',
      'hero.ctaInstall': 'Install on Mac',
      'hero.ctaStudio': 'Live Studio',
      'studio.title': 'Live Studio',
      'studio.lead': 'Edit the shotsnap:// launch URL or click themes below to preview how Smart Post Cleaner strips noise and frames a capture.',
      'studio.copyUrl': 'Copy URL',
      'studio.themeLabel': 'Theme',
      'studio.ratioLabel': 'Aspect ratio',
      'studio.cleanerLabel': 'Smart Post Cleaner',
      'usage.title': 'How to Use',
      'usage.lead': 'Lives quietly in your menu bar while macOS native ⌘⇧4 stays untouched. Drag loosely, let Vision clean the noise, paste straight into chat.',
      'pipe.s1Title': 'Press ⌘⇧2',
      'pipe.s1Body': 'Opens the non-activating capture overlay with optional camera shutter sound.',
      'pipe.s2Title': 'Drag or Space',
      'pipe.s2Body': 'Drag loosely around any post or hit Space to snap a full window. Esc cancels.',
      'pipe.s3Title': 'Auto-Clean',
      'pipe.s3Body': 'Drops sidebars, “Show new posts” banners, uniform margins, and counter rows.',
      'pipe.s4Title': 'Paste PNG',
      'pipe.s4Body': 'CoreGraphics rounds corners, renders shadow & theme, and copies to clipboard.',
      'usage.controlsTitle': 'Everyday Controls',
      'usage.colAction': 'Action',
      'usage.colResult': 'Result',
      'usage.r1': 'Start styled capture. Rebind to ⌥⇧4, ⌃⇧4, ⌘⇧4 override, or custom shortcut.',
      'usage.r2': 'Toggle window-snap mode or cancel without saving.',
      'usage.r3': 'Open the latest styled PNG directly in Preview.app.',
      'usage.r4': 'Drop the encoded PNG into Telegram, Slack, Mail, or a browser tab.',
      'usage.r5': 'Pause 5s auto-dismiss, switch any of the 6 themes live, or toggle Clean/Raw.',
      'usage.r6': 'Copy EN/RU text, float capture on top, annotate/pixelate, or reveal in Finder.',
      'usage.cap1': '> Drag loosely across the post, clutter included.',
      'usage.cap2': '> Vision + divider detection strip junk before framing.',
      'features.title': "What's Inside",
      'feat.f1Title': 'Smart Post Cleaner',
      'feat.f1Body': 'On-device Vision warms up lazily while you drag. Detects vertical dividers, strips top banners, trims uniform margins, and drops Likes/Reposts bars in light & dark mode.',
      'feat.f2Title': 'Six Live Themes',
      'feat.f2Body': 'Switch Clean transparent shadow, Graphite, Ocean, Sunset, Aurora, and Minimal Light live from the Dark Aqua pill. Frame Auto, 1:1, 4:5, or 16:9 as PNG or JPEG.',
      'feat.f3Title': 'OCR, Pin & Quick Edit',
      'feat.f3Body': 'Copy English and Russian text asynchronously, float screenshots above windows as translucent pins, or redact with pixelation, arrows, rects, crop, and undo/redo.',
      'feat.f4Title': 'Pure Swift 6 Pipeline',
      'feat.f4Body': "One-shot ScreenCaptureKit capture excludes ShotSnap's own overlay, CoreGraphics composites in one sRGB buffer, and ImageIO writes PNG with zero third-party deps.",
      'stats.title': 'Measured Footprint',
      'stats.m1': 'App bundle (300 KB bin)',
      'stats.m2': 'Idle memory footprint',
      'stats.m3': 'External dylibs',
      'stats.m4': '1600×1000 Ocean PNG p50',
      'stats.colMetric': 'Metric (Apple M4 Pro · macOS 27.3 · Swift 6.4.4)',
      'stats.colResult': 'Result',
      'install.title': 'Install on macOS',
      'install.lead': 'Requires macOS 14.0+ on Apple Silicon. Install via DADG Labs Homebrew tap or compile from source with Swift 6.',
      'install.sourceTitle': 'Build from Source',
      'install.brewNote': 'Release builds are ad-hoc signed, so xattr -cr clears Gatekeeper quarantine on first launch.',
      'install.sourceNote': 'build.sh auto-signs with your Apple Development identity when available so TCC permissions survive rebuilds.',
      'setup.p1Title': 'Permissions',
      'setup.p1Body': 'Click the camera.viewfinder menu-bar icon to grant Screen Recording and Accessibility. Polling stops once active.',
      'setup.p2Title': 'Launch at Login',
      'setup.p2Body': 'Toggle Launch at Login in the menu bar, or run a LaunchAgent pointing at /Applications/ShotSnap.app/Contents/MacOS/ShotSnap.',
      'setup.p3Title': 'URL Automation',
      'setup.p3Body': 'Trigger from Raycast, Shortcuts, or shell scripts via open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1".',
      'footer.tagline': 'DADG Labs × ShotSnap — building what we like, shipping anyway. Featuring P3zhnow.',
    },
    ru: {
      'nav.studio': 'Студия',
      'nav.usage': 'Как юзать',
      'nav.install': 'Установка',
      'hero.subtitle': 'Нативный стилизатор скриншотов на Swift 6 для macOS весом 1.8 МБ, в духе P3zhnow. Жми ⌘⇧2, вырезай мусор ленты автоматически и вставляй чистый PNG за 38 мс.',
      'hero.ctaInstall': 'Установить на Mac',
      'hero.ctaStudio': 'Живая студия',
      'studio.title': 'Живая студия',
      'studio.lead': 'Редактируй URL shotsnap:// или переключай темы ниже, чтобы увидеть, как Smart Post Cleaner чистит и оформляет скриншот.',
      'studio.copyUrl': 'Копировать URL',
      'studio.themeLabel': 'Тема',
      'studio.ratioLabel': 'Пропорции',
      'studio.cleanerLabel': 'Умная очистка постов',
      'usage.title': 'Как пользоваться',
      'usage.lead': 'Тихо живёт в строке меню и не трогает стандартный ⌘⇧4. Выделяй с запасом — Vision сам уберёт лишнее и положит PNG в буфер.',
      'pipe.s1Title': 'Жми ⌘⇧2',
      'pipe.s1Body': 'Открывает неактивирующий оверлей выделения со звуком затвора.',
      'pipe.s2Title': 'Выдели или Space',
      'pipe.s2Body': 'Обведи пост с запасом или нажми Space для захвата окна целиком. Esc отменяет.',
      'pipe.s3Title': 'Vision-чистка',
      'pipe.s3Body': 'Убирает сайдбары, баннеры «Новые посты», пустые поля и строку лайков.',
      'pipe.s4Title': 'Вставляй PNG',
      'pipe.s4Body': 'CoreGraphics скругляет углы, рисует тень с фоном и копирует PNG за 23–38 мс.',
      'usage.controlsTitle': 'Основные действия',
      'usage.colAction': 'Действие',
      'usage.colResult': 'Результат',
      'usage.r1': 'Запуск захвата. Можно переназначить на ⌥⇧4, ⌃⇧4, ⌘⇧4 или свой хоткей.',
      'usage.r2': 'Переключить захват окна или отменить без сохранения.',
      'usage.r3': 'Открыть последний оформленный PNG сразу в Preview.app.',
      'usage.r4': 'Перетащить готовый PNG прямо в Telegram, Slack, Mail или браузер.',
      'usage.r5': 'Поставить на паузу 5-сек скрытие, сменить тему или переключить Clean/Raw.',
      'usage.r6': 'Скопировать текст EN/RU (OCR), закрепить поверх окон, замазать или открыть в Finder.',
      'usage.cap1': '> Обведи пост с запасом — вместе с мусором по краям.',
      'usage.cap2': '> Vision и поиск разделителей вырезают лишнее до рендера.',
      'features.title': 'Что внутри',
      'feat.f1Title': 'Smart Post Cleaner',
      'feat.f1Body': 'Локальный Vision прогревается лениво во время выделения. Находит вертикальные разделители, срезает верхние баннеры, поля и строку лайков в светлой и тёмной теме.',
      'feat.f2Title': 'Шесть живых тем',
      'feat.f2Body': 'Clean с прозрачной тенью, Graphite, Ocean, Sunset, Aurora и Minimal Light переключаются на лету. Форматы Auto, 1:1, 4:5, 16:9 в PNG или JPEG.',
      'feat.f3Title': 'OCR, Pin и редактор',
      'feat.f3Body': 'Асинхронное распознавание EN/RU текста, плавающие пины поверх окон и быстрый редактор на CoreGraphics: пикселизация, стрелки, рамки, кроп, undo/redo.',
      'feat.f4Title': 'Чистый Swift 6',
      'feat.f4Body': 'Разовый ScreenCaptureKit-снимок исключает оверлей ShotSnap, CoreGraphics собирает кадр в одном sRGB-буфере, ImageIO кодирует PNG без сторонних библиотек.',
      'stats.title': 'Замеры',
      'stats.m1': 'Бандл (бинарник 300 КБ)',
      'stats.m2': 'Память в простое',
      'stats.m3': 'Внешних зависимостей',
      'stats.m4': '1600×1000 Ocean PNG p50',
      'stats.colMetric': 'Метрика (Apple M4 Pro · macOS 27.3 · Swift 6.4.4)',
      'stats.colResult': 'Результат',
      'install.title': 'Установка на macOS',
      'install.lead': 'Нужна macOS 14.0+ на Apple Silicon. Ставь через Homebrew tap DADG Labs или собирай из исходников на Swift 6.',
      'install.sourceTitle': 'Сборка из исходников',
      'install.brewNote': 'Релиз подписан ad-hoc, поэтому xattr -cr снимает карантин Gatekeeper при первом запуске.',
      'install.sourceNote': 'build.sh сам подписывает приложение вашим Apple Development сертификатом, чтобы права TCC сохранялись.',
      'setup.p1Title': 'Права доступа',
      'setup.p1Body': 'Нажми на иконку camera.viewfinder в меню и выдай Screen Recording и Accessibility.',
      'setup.p2Title': 'Автозапуск',
      'setup.p2Body': 'Включи Launch at Login в меню или через LaunchAgent на /Applications/ShotSnap.app/Contents/MacOS/ShotSnap.',
      'setup.p3Title': 'URL-автоматизация',
      'setup.p3Body': 'Запускай из Raycast, Shortcuts или терминала: open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1".',
      'footer.tagline': 'DADG Labs × ShotSnap — делаем то, что нравится, и выкатываем в прод. В духе P3zhnow.',
    },
  };

  let locale = 'en';
  let state = { theme: 'ocean', ratio: '16:9', clean: true };

  // Language switch
  const langButtons = document.querySelectorAll('.lang-switch-btn[data-lang]');
  function setLocale(next) {
    locale = I18N[next] ? next : 'en';
    document.documentElement.lang = locale;
    langButtons.forEach((btn) => {
      const active = btn.dataset.lang === locale;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    });
    const dict = I18N[locale];
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.getAttribute('data-i18n');
      if (dict[key]) el.textContent = dict[key];
    });
    updateCleanButton();
  }

  langButtons.forEach((btn) => {
    btn.addEventListener('click', () => setLocale(btn.dataset.lang));
  });

  // DADG Pixel Pig click-to-snap
  const piggyBtn = document.getElementById('piggy-snap');
  const pigStatus = document.getElementById('pig-status');
  if (piggyBtn && pigStatus) {
    let lineIdx = 0;
    let snapTimer;
    piggyBtn.addEventListener('click', () => {
      piggyBtn.classList.remove('is-snapping');
      void piggyBtn.offsetWidth;
      piggyBtn.classList.add('is-snapping');
      const lines = PIG_LINES[locale] || PIG_LINES.en;
      pigStatus.textContent = lines[lineIdx % lines.length];
      lineIdx += 1;
      window.clearTimeout(snapTimer);
      snapTimer = window.setTimeout(() => {
        piggyBtn.classList.remove('is-snapping');
      }, 320);
    });
  }

  // Live Studio URL composer
  const uriInput = document.getElementById('uri-input');
  const stage = document.getElementById('preview-stage');
  const backdrop = document.getElementById('stage-backdrop');
  const shotCard = document.getElementById('shot-card');
  const pillStatus = document.getElementById('pill-status');
  const pillTiming = document.getElementById('pill-timing');
  const cleanToggle = document.getElementById('clean-toggle');
  const copyUriBtn = document.getElementById('copy-uri-btn');
  const uriFeedback = document.getElementById('uri-feedback');
  const swatches = document.querySelectorAll('.swatch[data-theme]');
  const ratioBtns = document.querySelectorAll('.seg-btn[data-ratio]');

  function buildUri() {
    return `shotsnap://capture?theme=${state.theme}&ratio=${state.ratio}&clean=${state.clean ? 1 : 0}`;
  }

  function updateCleanButton() {
    if (!cleanToggle) return;
    cleanToggle.setAttribute('aria-pressed', String(state.clean));
    if (locale === 'ru') {
      cleanToggle.textContent = state.clean ? 'Умная очистка: ВКЛ' : 'Умная очистка: ВЫКЛ';
    } else {
      cleanToggle.textContent = state.clean ? 'Smart clean: ON' : 'Smart clean: OFF';
    }
  }

  function renderStudio(syncInput) {
    const t = THEMES[state.theme] || THEMES.ocean;
    if (backdrop) backdrop.src = t.img;
    if (stage) {
      stage.classList.remove('ratio-auto', 'ratio-1-1', 'ratio-4-5', 'ratio-16-9');
      stage.classList.add(`ratio-${state.ratio.replace(':', '-')}`);
    }
    if (shotCard) shotCard.dataset.clean = String(state.clean);
    if (pillStatus) {
      pillStatus.textContent = `${t.label} · ${state.ratio} · ${state.clean ? 'Clean' : 'Raw'}`;
    }
    if (pillTiming) pillTiming.textContent = t.timing;

    swatches.forEach((btn) => {
      const active = btn.dataset.theme === state.theme;
      btn.setAttribute('aria-checked', String(active));
      btn.setAttribute('aria-pressed', String(active));
    });

    ratioBtns.forEach((btn) => {
      const active = btn.dataset.ratio === state.ratio;
      btn.setAttribute('aria-checked', String(active));
      btn.setAttribute('aria-pressed', String(active));
    });

    updateCleanButton();
    if (syncInput && uriInput) uriInput.value = buildUri();
  }

  function parseUri(raw) {
    try {
      const qIndex = raw.indexOf('?');
      if (qIndex === -1) return;
      const params = new URLSearchParams(raw.slice(qIndex + 1));
      const theme = (params.get('theme') || '').toLowerCase();
      const ratio = (params.get('ratio') || '').toLowerCase();
      const clean = params.get('clean');
      if (THEMES[theme]) state.theme = theme;
      if (RATIOS.includes(ratio)) state.ratio = ratio;
      if (clean === '0' || clean === 'false') state.clean = false;
      if (clean === '1' || clean === 'true') state.clean = true;
    } catch {
      // Ignore malformed edits while typing
    }
  }

  if (uriInput) {
    uriInput.addEventListener('input', () => {
      parseUri(uriInput.value);
      renderStudio(false);
    });
  }

  swatches.forEach((btn) => {
    btn.addEventListener('click', () => {
      state.theme = btn.dataset.theme;
      renderStudio(true);
    });
  });

  ratioBtns.forEach((btn) => {
    btn.addEventListener('click', () => {
      state.ratio = btn.dataset.ratio;
      renderStudio(true);
    });
  });

  if (cleanToggle) {
    cleanToggle.addEventListener('click', () => {
      state.clean = !state.clean;
      renderStudio(true);
    });
  }

  document.querySelectorAll('.preset-btn[data-uri]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const uri = btn.dataset.uri;
      if (!uri) return;
      parseUri(uri);
      renderStudio(true);
    });
  });

  async function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      try {
        await navigator.clipboard.writeText(text);
        return true;
      } catch {
        // Fallback below
      }
    }
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand('copy');
    document.body.removeChild(ta);
    return ok;
  }

  if (copyUriBtn && uriInput && uriFeedback) {
    let feedbackTimer;
    copyUriBtn.addEventListener('click', async () => {
      await copyText(uriInput.value);
      uriFeedback.textContent = locale === 'ru' ? '> URL скопирован в буфер' : '> URL copied to clipboard';
      window.clearTimeout(feedbackTimer);
      feedbackTimer = window.setTimeout(() => {
        uriFeedback.textContent = '';
      }, 2200);
    });
  }

  document.querySelectorAll('.copy-cmd-btn[data-copy-target]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const target = document.getElementById(btn.dataset.copyTarget);
      if (!target) return;
      const original = btn.textContent;
      await copyText(target.textContent.trim());
      btn.textContent = locale === 'ru' ? 'Скопировано' : 'Copied';
      window.setTimeout(() => {
        btn.textContent = original;
      }, 1600);
    });
  });

  renderStudio(true);
})();
