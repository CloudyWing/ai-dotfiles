/*
 * Demo 外框行為。
 * 僅使用原生 DOM API，不引入任何框架、CDN 資源、fetch 或 XHR。
 * 資料來源為 demo-data.js 掛載的 window.DemoData 與 demo-text.js 掛載的 window.DemoText，確保 file:// 協定下可直接雙擊開啟。
 * 畫面用途、待確認業務問題與畫面解說讀 DemoText，該位置沒有資料時讀 DemoData 的原欄位。
 * file:// 下外框讀不到 iframe 的文件，本檔是唯一以 window.postMessage 與畫面收發訊息的外框程式。
 * 外框送 { source: 'demo-shell', type: 'shell:state' | 'view:show' }；
 * 畫面端送 { source: 'demo-annotate-agent', type: 'screen:ready' | 'screen:state' | 'marks:rects' | 'marks:pointer' |
 * 'annotate:pick' | 'annotate:cancel' }，每則帶該次載入的 docId。
 */
(function () {
  'use strict';

  var data = window.DemoData || { title: 'UI Demo', screens: [] };
  var textSource = window.DemoText && typeof window.DemoText === 'object' && window.DemoText.screens &&
    typeof window.DemoText.screens === 'object' ? window.DemoText : null;

  var SHELL_SOURCE = 'demo-shell';
  var AGENT_SOURCE = 'demo-annotate-agent';
  var READY_TIMEOUT_MS = 1000;
  var NOTICE_MS = 4000;
  var MISSING_MS = 1000;
  var MARK_SIZE = 24;
  var MARK_STEP = 26;
  var MIN_HEIGHT = 320;
  var MAX_HEIGHT = 2000;
  var KEY_STEP = 10;
  var KEY_STEP_LARGE = 50;
  var SIZE_TIP_MS = 1200;
  var TEXT_FILE = 'demo-text.js';
  // 與 shell.css 的窄視窗斷點一致
  var NARROW_QUERY = '(max-width: 1023px)';

  // 目前位置。screenIndex 對應 data.screens，viewId 與 dialogId 沒有子頁或彈窗時為空字串。
  var position = { screenIndex: -1, viewId: '', dialogId: '' };
  // 畫面端回報的位置是否登記在 DemoData
  var registered = false;
  // 等待畫面端到達的目標
  var pending = null;
  var currentDocId = null;
  var staleDocId = null;
  var loadedFile = null;
  var currentSrc = '';
  var loadCount = 0;
  var readySinceLoad = false;
  var legacyTimer = null;
  var restoring = false;
  var noticeTimer = null;
  var inspectOn = false;
  var contextKey = '';
  var navEntries = [];
  var annotationOn = false;
  // 標註面板交付的標記，整批取代
  var markers = [];
  // 畫面回報的元素位置與「找不到元素」狀態，以追蹤鍵索引
  var rects = {};
  var missingTimers = {};
  var missingKeys = {};
  // 清單與編號的對照：清單列以 hoverKey、focusKey 指定標記；pointer 為指標在畫面內的位置，pointedKey 為指到的編號
  var hoverKey = '';
  var focusKey = '';
  var pointer = null;
  var pointedKey = '';
  var annotationLines = {};
  var annotationPlace = '';
  // 目前畫出的編號與位置；linkNodes 為框線與浮出文字，指到的編號改變時只更新這兩者與編號的放大狀態
  var placed = [];
  var linkNodes = [];
  var scale = 1;
  // width 為 null 時填滿可用寬度，height 為 null 時填滿可用高度
  var preview = { width: null, height: null };
  // 實際套用中的畫面寬高
  var frameSize = { width: 0, height: 0 };
  var framePlace = '';
  var widthRange = null;
  var deviceButtons = [];
  var drag = null;
  var sizeTip = null;
  var sizeTipTimer = null;
  // 窄視窗的寬度下拉選單與其「自訂大小」項目，拖拉調整後不屬任何裝置時顯示
  var deviceSelect = null;
  var customOption = null;
  var navOpen = false;
  // 說明文字：savedText 為目前視為已儲存的內容，fileText 與 downloadedText 用於判斷磁碟上的檔案是否被別人改過
  var savedText = textSource ? clone(textSource) : null;
  var fileText = textSource ? JSON.stringify(textSource) : '';
  var downloadedText = '';
  var editing = false;
  var saving = false;
  // 各位置編輯中的內容，以位置路徑為鍵；換畫面時保留
  var drafts = {};
  var editorKey = '';
  var fileHandle = null;
  var textUi = {};
  // 連接的 Demo 資料夾只保留在記憶體，重新整理後須重新連接
  var folderHandle = null;
  var folderBroken = false;
  var folderUi = null;
  // 右側面板：目前分頁、是否收合，以及各分頁的捲動位置
  var TAB_NAMES = ['info', 'notes'];
  var activeTab = 'info';
  var panelCollapsed = false;
  var tabScroll = { info: 0, notes: 0 };

  // 外框版本由入口檔 body 的 data-edition 決定：client 為客戶版，dev 為開發版。
  // 缺少或未知值時以客戶版渲染，並於畫面清單下方提示。
  var editionAttr = document.body.getAttribute('data-edition');
  var editionKnown = editionAttr === 'client' || editionAttr === 'dev';
  var edition = editionKnown ? editionAttr : 'client';

  var el = {
    title: document.getElementById('shellTitle'),
    screenList: document.getElementById('screenList'),
    frame: document.getElementById('screenFrame'),
    frameWrap: document.getElementById('frameWrap'),
    overlay: document.getElementById('annotationOverlay'),
    summary: document.getElementById('screenSummary'),
    layerRows: document.getElementById('layerRows'),
    businessList: document.getElementById('businessList'),
    designPendingRows: document.getElementById('designPendingRows'),
    substituteRows: document.getElementById('substituteRows'),
    patternRows: document.getElementById('patternRows'),
    techCheckList: document.getElementById('techCheckList'),
    viewportGroup: document.getElementById('viewportGroup'),
    annotationSection: document.getElementById('annotationSection'),
    annotationList: document.getElementById('annotationList'),
    annotationHeading: document.querySelector('#annotationSection .shell-panel-heading'),
    annotationToggle: document.getElementById('annotationToggle'),
    panel: document.getElementById('infoPanel'),
    panelToggle: document.getElementById('panelToggle'),
    resetDemo: document.getElementById('resetDemo'),
    nav: document.getElementById('screenNav'),
    navToggle: document.getElementById('navToggle'),
    navBackdrop: document.getElementById('navBackdrop'),
    restoreNotice: document.getElementById('restoreNotice'),
    stage: document.getElementById('frameWrap').parentNode,
    tabs: { info: document.getElementById('tabInfo'), notes: document.getElementById('tabNotes') },
    tabPanels: { info: document.getElementById('panelInfo'), notes: document.getElementById('panelNotes') },
    unregisteredNotice: null,
    legacyNotice: null
  };

  function hasText(value) {
    return typeof value === 'string' && value.trim().length > 0;
  }

  function toArray(value) {
    return Array.isArray(value) ? value : [];
  }

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  function isObject(value) {
    return !!value && typeof value === 'object' && !Array.isArray(value);
  }

  function hasOwn(owner, key) {
    return Object.prototype.hasOwnProperty.call(owner, key);
  }

  function isValidFile(file) {
    return hasText(file) && file.indexOf('#') < 0;
  }

  function isSelectableScreen(screen) {
    return !!screen && typeof screen === 'object' && hasText(screen.name) && isValidFile(screen.file);
  }

  function hasViews(screen) {
    return !!screen && Array.isArray(screen.views) && screen.views.length > 0;
  }

  function missingViewFields(screen, view, index) {
    var missing = [];

    if (!view || !hasText(view.id)) {
      missing.push('識別字（view.id）');
    } else {
      for (var i = 0; i < index; i++) {
        if (screen.views[i] && screen.views[i].id === view.id) {
          missing.push('識別字重複（view.id）');
          break;
        }
      }
    }

    if (!view || !hasText(view.name)) {
      missing.push('名稱（view.name）');
    }

    if (view && view.file !== undefined && !isValidFile(view.file)) {
      missing.push('檔案（view.file 不得空白或含 #）');
    }

    return missing;
  }

  function validViews(screen) {
    return toArray(screen.views).filter(function (view, index) {
      return missingViewFields(screen, view, index).length === 0;
    });
  }

  function findView(screen, viewId) {
    var views = validViews(screen);

    for (var i = 0; i < views.length; i++) {
      if (views[i].id === viewId) {
        return views[i];
      }
    }

    return null;
  }

  function findDialog(screen, dialogId) {
    var dialogs = toArray(screen && screen.dialogs);

    for (var i = 0; i < dialogs.length; i++) {
      if (dialogs[i] && dialogs[i].id === dialogId) {
        return dialogs[i];
      }
    }

    return null;
  }

  function findScreenIndex(screenId) {
    for (var i = 0; i < data.screens.length; i++) {
      if (isSelectableScreen(data.screens[i]) && data.screens[i].id === screenId) {
        return i;
      }
    }

    return -1;
  }

  // 回傳登記在 DemoData 的位置；對不到時回傳 null。
  function lookup(screenId, viewId) {
    var index = findScreenIndex(screenId);

    if (index < 0) {
      return null;
    }

    var screen = data.screens[index];

    if (!hasViews(screen)) {
      return viewId ? null : { screenIndex: index, viewId: '', file: screen.file };
    }

    var view = findView(screen, viewId);

    return view ? { screenIndex: index, viewId: view.id, file: view.file || screen.file } : null;
  }

  function currentScreen() {
    var screen = data.screens[position.screenIndex];
    return isSelectableScreen(screen) ? screen : null;
  }

  // 目前顯示說明的資料：有子頁的畫面取子頁，其餘取畫面本身。
  function currentPage() {
    var screen = currentScreen();

    if (!screen) {
      return null;
    }

    return hasViews(screen) ? findView(screen, position.viewId) : screen;
  }

  function screenLabel(screen, index) {
    var label = '第 ' + (index + 1) + ' 筆畫面';

    if (screen && hasText(screen.name)) {
      return label + '「' + screen.name + '」';
    }

    if (screen && screen.id !== undefined && screen.id !== null && String(screen.id).length > 0) {
      return label + '（ID：' + String(screen.id) + '）';
    }

    return label;
  }

  function missingScreenFields(screen) {
    var missing = [];

    if (!screen || !hasText(screen.name)) {
      missing.push('名稱（screen.name）');
    }

    if (!screen || !isValidFile(screen.file)) {
      missing.push('檔案（screen.file）');
    }

    return missing;
  }

  function clear(node) {
    while (node.firstChild) {
      node.removeChild(node.firstChild);
    }
  }

  // 1. 畫面清單：功能與子頁兩層，子頁固定展開
  function addInvalidItem(list, text) {
    var item = document.createElement('li');
    item.className = 'shell-nav-item shell-nav-item-invalid';
    item.textContent = text;
    list.appendChild(item);
  }

  function addNavButton(list, text, screenIndex, viewId) {
    var item = document.createElement('li');
    item.className = 'shell-nav-item';
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'shell-nav-button';
    button.textContent = text;
    button.addEventListener('click', function () {
      navigate(screenIndex, viewId);
      closeNav();
    });
    item.appendChild(button);
    list.appendChild(item);

    return { item: item, button: button };
  }

  function buildScreenList() {
    clear(el.screenList);
    navEntries = [];

    data.screens.forEach(function (screen, index) {
      if (!isSelectableScreen(screen)) {
        addInvalidItem(el.screenList, screenLabel(screen, index) + '：資料缺漏：' + missingScreenFields(screen).join('、') + '。');
        return;
      }

      if (!hasViews(screen)) {
        var single = addNavButton(el.screenList, screen.name, index, '');
        navEntries.push({ screenIndex: index, viewId: '', item: single.item, button: single.button });
        return;
      }

      var views = validViews(screen);
      var group = addNavButton(el.screenList, screen.name, index, views.length > 0 ? views[0].id : '');
      var sublist = document.createElement('ul');
      sublist.className = 'shell-nav-list shell-nav-sublist';
      group.button.disabled = views.length === 0;
      group.item.appendChild(sublist);

      screen.views.forEach(function (view, viewIndex) {
        var missing = missingViewFields(screen, view, viewIndex);

        if (missing.length > 0) {
          addInvalidItem(sublist, '第 ' + (viewIndex + 1) + ' 筆子頁：資料缺漏：' + missing.join('、') + '。');
          return;
        }

        var leaf = addNavButton(sublist, view.name, index, view.id);
        navEntries.push({ screenIndex: index, viewId: view.id, item: leaf.item, button: leaf.button });
      });
    });
  }

  function markActiveNavItem() {
    navEntries.forEach(function (entry) {
      if (entry.screenIndex === position.screenIndex && entry.viewId === position.viewId) {
        entry.item.classList.add('shell-nav-item-active');
        entry.button.setAttribute('aria-current', 'page');
      } else {
        entry.item.classList.remove('shell-nav-item-active');
        entry.button.removeAttribute('aria-current');
      }
    });
  }

  // 2. 與畫面的訊息收發
  function frameWindow() {
    return el.frame.contentWindow;
  }

  function post(type, payload) {
    var target = frameWindow();
    var message = { source: SHELL_SOURCE, type: type };

    Object.keys(payload).forEach(function (key) {
      message[key] = payload[key];
    });

    // 送往 file: 文件時 targetOrigin 只能用 '*'
    if (target) {
      target.postMessage(message, '*');
    }
  }

  function currentDialog() {
    return registered && position.dialogId ? findDialog(currentScreen(), position.dialogId) : null;
  }

  // 說明文字的位置：畫面、子頁或彈窗在 DemoText 內的路徑；沒有識別字時回傳 null
  function pagePath() {
    var screen = currentScreen();

    if (!screen || !hasText(screen.id)) {
      return null;
    }

    if (!hasViews(screen)) {
      return [screen.id];
    }

    return position.viewId ? [screen.id, 'views', position.viewId] : null;
  }

  // 彈窗開啟時只顯示該彈窗的畫面解說
  function notesTarget() {
    if (!registered) {
      return null;
    }

    if (position.dialogId) {
      var dialog = currentDialog();
      var screen = currentScreen();

      return dialog ? { path: hasText(screen.id) ? [screen.id, 'dialogs', position.dialogId] : null, source: dialog } : null;
    }

    var page = currentPage();
    return page ? { path: pagePath(), source: page } : null;
  }

  function recordAt(root, path) {
    var node = root && root.screens;

    for (var i = 0; node && path && i < path.length; i++) {
      node = isObject(node) && hasOwn(node, path[i]) ? node[path[i]] : null;
    }

    return path && isObject(node) ? node : null;
  }

  // DemoText 有這個欄位時以它為準（含空陣列），否則讀 DemoData 的原欄位
  function textField(path, source, field) {
    var record = recordAt(savedText, path);

    return record && hasOwn(record, field) ? record[field] : source[field];
  }

  function draftAt(path) {
    return path ? drafts[JSON.stringify(path)] : undefined;
  }

  // 編輯中刪除的項目以 null 佔位，讓其他項目的追蹤鍵維持不變
  function currentAnnotations() {
    var target = notesTarget();

    if (!target) {
      return [];
    }

    var draft = draftAt(target.path);

    if (editing && draft && draft.annotations) {
      return draft.annotations.map(function (item) {
        return item.deleted ? null : withText(item);
      });
    }

    return toArray(textField(target.path, target.source, 'annotations'));
  }

  function anchorSelector(anchor) {
    return '[data-anchor="' + String(anchor).replace(/["\\]/g, '\\$&') + '"]';
  }

  // 目前位置要追蹤的標記：開啟中的畫面解說，加上屬於此位置的標註
  function trackedMarks() {
    var marks = [];
    var context = getContext();

    if (!context) {
      return marks;
    }

    if (annotationOn) {
      currentAnnotations().forEach(function (note, index) {
        if (note && hasText(note.anchor)) {
          marks.push({
            key: 'a:' + index,
            selector: anchorSelector(note.anchor),
            tagName: '',
            label: String(note.no),
            title: '畫面解說 ' + note.no,
            text: note.text || '',
            annotation: true
          });
        }
      });
    }

    markers.forEach(function (marker) {
      // 彈窗開啟時，後方子頁的標註仍看得到，因此一併顯示
      if (marker.screenId === context.screenId && marker.viewId === context.viewId &&
          (!marker.dialogId || marker.dialogId === context.dialogId)) {
        marks.push({
          key: 'm:' + marker.key,
          markerKey: marker.key,
          selector: marker.selector,
          tagName: marker.tagName,
          label: marker.label,
          color: marker.color,
          title: marker.title,
          text: marker.text,
          annotation: false
        });
      }
    });

    return marks;
  }

  function trackedItems() {
    return trackedMarks().map(function (mark) {
      return { key: mark.key, selector: mark.selector, tagName: mark.tagName };
    });
  }

  function clamp(value, min, max) {
    return Math.max(min, Math.min(value, max));
  }

  // 疊層本身不縮放，回報座標乘上比例，編號維持原尺寸
  function renderOverlay() {
    clear(el.overlay);

    var width = el.overlay.clientWidth;
    var height = el.overlay.clientHeight;
    var half = MARK_SIZE / 2;
    var used = {};
    placed = [];
    linkNodes = [];

    trackedMarks().forEach(function (mark) {
      var rect = rects[mark.key];

      if (!rect || rect.status !== 'visible') {
        return;
      }

      var side = (mark.annotation ? 'left:' : 'right:') + Math.round(rect.x) + ',' + Math.round(rect.y) + ',' + Math.round(rect.width);
      var node = document.createElement('div');
      node.className = mark.annotation ? 'shell-bubble' : 'shell-bubble shell-marker';
      node.textContent = mark.label;

      if (mark.color) {
        node.style.background = mark.color;
      }

      el.overlay.appendChild(node);
      placed.push({ mark: mark, rect: rect, node: node, side: side });
    });

    // 先一次讀完寬度再寫入位置，避免每個編號各觸發一次版面計算
    placed.forEach(function (item) {
      item.width = item.node.offsetWidth;
    });

    placed.forEach(function (item) {
      var mark = item.mark;
      var rect = item.rect;
      var side = item.side;

      // 帶清單代號的標記較寬，依實際寬度定位與錯開；一般編號維持原位置
      var size = Math.max(item.width || MARK_SIZE, MARK_SIZE);
      var halfWidth = size / 2;
      var offset = used[side] || 0;
      used[side] = offset + size + MARK_STEP - MARK_SIZE;

      var centerX = mark.annotation
        ? rect.x * scale + offset + halfWidth - half
        : (rect.x + rect.width) * scale - offset - halfWidth + half;
      item.halfWidth = halfWidth;
      item.left = clamp(centerX, halfWidth, Math.max(halfWidth, width - halfWidth));
      item.top = clamp(rect.y * scale, half, Math.max(half, height - half));
      item.node.style.left = item.left + 'px';
      item.node.style.top = item.top + 'px';
    });

    // 沒有編號時畫面端不回報離開，不保留舊位置
    if (trackedMarks().length === 0) {
      pointer = null;
    }

    renderLink();
  }

  // 編號不接收指標事件，由畫面端回報的位置判斷指到哪一個；重疊時取最上層
  function findPointed() {
    if (!pointer) {
      return null;
    }

    return placed.filter(function (item) {
      return Math.abs(pointer.x * scale - item.left) <= item.halfWidth &&
        Math.abs(pointer.y * scale - item.top) <= MARK_SIZE / 2;
    }).pop() || null;
  }

  function renderLink() {
    var pointed = findPointed();
    var listKey = hoverKey || focusKey;
    var active = pointed || placed.filter(function (item) {
      return item.mark.key === listKey;
    })[0];

    setPointed(pointed ? pointed.mark.key : '');
    linkNodes.forEach(function (node) {
      el.overlay.removeChild(node);
    });
    linkNodes = [];
    placed.forEach(function (item) {
      item.node.classList.toggle('shell-bubble-active', item === active);
    });

    if (!active) {
      return;
    }

    // 編輯標註時指標用於選取元素，指到編號只標示清單列
    if (pointed && inspectOn) {
      return;
    }

    var outline = document.createElement('div');
    outline.className = 'shell-mark-outline';
    outline.style.left = active.rect.x * scale + 'px';
    outline.style.top = active.rect.y * scale + 'px';
    outline.style.width = active.rect.width * scale + 'px';
    outline.style.height = active.rect.height * scale + 'px';

    if (active.mark.color) {
      outline.style.borderColor = active.mark.color;
    }

    el.overlay.insertBefore(outline, el.overlay.firstChild);
    linkNodes.push(outline);

    if (pointed) {
      renderMarkTip(pointed, el.overlay.clientWidth, el.overlay.clientHeight);
    }
  }

  function renderMarkTip(item, width, height) {
    var tip = document.createElement('div');
    tip.className = 'shell-mark-tip';
    addElement(tip, 'div', item.mark.title, 'shell-mark-tip-title');
    addElement(tip, 'div', item.mark.text, 'shell-mark-tip-text');
    el.overlay.appendChild(tip);
    linkNodes.push(tip);

    // 依下方、上方、右側、左側的順序，選蓋住最少編號的位置；放不下的位置會被推回而蓋住自己的編號
    var gap = MARK_SIZE / 2 + 6;
    var side = item.halfWidth + 6;
    var tipWidth = tip.offsetWidth;
    var tipHeight = tip.offsetHeight;
    var best = null;

    [
      [item.left - item.halfWidth, item.top + gap],
      [item.left - item.halfWidth, item.top - gap - tipHeight],
      [item.left + side, item.top - MARK_SIZE / 2],
      [item.left - side - tipWidth, item.top - MARK_SIZE / 2]
    ].forEach(function (place) {
      var left = clamp(place[0], 0, Math.max(0, width - tipWidth));
      var top = clamp(place[1], 0, Math.max(0, height - tipHeight));
      var covered = placed.reduce(function (total, other) {
        var hit = other.left + other.halfWidth > left && other.left - other.halfWidth < left + tipWidth &&
          other.top + MARK_SIZE / 2 > top && other.top - MARK_SIZE / 2 < top + tipHeight;
        return total + (!hit ? 0 : other === item ? placed.length : 1);
      }, 0);

      if (!best || covered < best.covered) {
        best = { left: left, top: top, covered: covered };
      }
    });

    tip.style.left = best.left + 'px';
    tip.style.top = best.top + 'px';
  }

  function setPointed(key) {
    if (key === pointedKey) {
      return;
    }

    pointedKey = key;
    markPointedLine();
    emit('demo-shell:mark-pointed', { key: key.indexOf('m:') === 0 ? key.slice(2) : '' });
  }

  function markPointedLine() {
    Object.keys(annotationLines).forEach(function (key) {
      annotationLines[key].classList.toggle('shell-linked', key === pointedKey);
    });
  }

  // 滑過或以鍵盤、點選聚焦清單列時，標示畫面上對應的元素
  function linkLine(node, key) {
    node.tabIndex = 0;
    node.classList.add('shell-linkable');
    node.addEventListener('mouseenter', function () {
      hoverKey = key;
      pointer = null;
      renderLink();
    });
    node.addEventListener('mouseleave', function () {
      hoverKey = '';
      renderLink();
    });
    node.addEventListener('focusin', function () {
      focusKey = key;
      renderLink();
    });
    node.addEventListener('focusout', function () {
      focusKey = '';
      renderLink();
    });
  }

  function onPointer(message) {
    pointer = typeof message.x === 'number' && typeof message.y === 'number' ? { x: message.x, y: message.y } : null;

    var pointed = findPointed();

    // 指到的編號沒有改變時不重畫
    if ((pointed ? pointed.mark.key : '') !== pointedKey) {
      renderLink();
    }
  }

  function clearMissingTimer(key) {
    if (missingTimers[key]) {
      window.clearTimeout(missingTimers[key]);
      delete missingTimers[key];
    }
  }

  function resetMarkState() {
    Object.keys(missingTimers).forEach(clearMissingTimer);
    rects = {};
    missingKeys = {};
    pointer = null;
    placed = [];
    linkNodes = [];
  }

  function setMissing(mark, missing) {
    if (!!missingKeys[mark.key] === missing) {
      return;
    }

    if (missing) {
      missingKeys[mark.key] = true;
    } else {
      delete missingKeys[mark.key];
    }

    if (mark.annotation) {
      renderAnnotationList();
    } else if (missing) {
      emit('demo-shell:marker-status', { key: mark.markerKey, missing: true });
    }
  }

  // missing 持續一段時間才視為找不到，避免畫面重繪期間誤判
  function onRects(message) {
    var tracked = {};

    trackedMarks().forEach(function (mark) {
      tracked[mark.key] = mark;
    });

    message.items.forEach(function (item) {
      if (!item || !tracked[item.key]) {
        return;
      }

      var mark = tracked[item.key];
      rects[item.key] = item;

      if (item.status !== 'missing') {
        clearMissingTimer(item.key);
        setMissing(mark, false);

        if (!mark.annotation) {
          emit('demo-shell:marker-status', { key: mark.markerKey, missing: false });
        }
      } else if (!missingTimers[item.key] && !missingKeys[item.key]) {
        missingTimers[item.key] = window.setTimeout(function () {
          delete missingTimers[item.key];
          setMissing(mark, true);
          renderLink();
        }, MISSING_MS);
      }
    });

    renderOverlay();
  }

  // 每次送完整狀態；畫面重新載入後由 screen:ready 觸發重送。
  function sendState() {
    if (currentDocId) {
      post('shell:state', { inspect: inspectOn, items: trackedItems() });
    }
  }

  function getContext() {
    var screen = currentScreen();

    if (!screen || !registered) {
      return null;
    }

    var view = hasViews(screen) ? findView(screen, position.viewId) : null;
    var dialog = findDialog(screen, position.dialogId);

    return {
      screenId: screen.id,
      screenName: screen.name,
      viewId: position.viewId,
      viewName: view ? view.name : '',
      dialogId: position.dialogId,
      dialogName: dialog && dialog.name ? dialog.name : ''
    };
  }

  function emit(name, detail) {
    document.dispatchEvent(new CustomEvent(name, { detail: detail }));
  }

  // 位置或畫面文件改變時更新清單、說明面板與畫面解說，並通知外框的其他功能。
  function refresh() {
    var key = [currentDocId, position.screenIndex, position.viewId, position.dialogId, registered].join('|');

    el.unregisteredNotice.hidden = registered || !currentDocId;
    el.resetDemo.disabled = !currentScreen();
    markActiveNavItem();
    renderPanel(currentPage() || {}, currentScreen() || {});
    renderAnnotationList();

    if (key !== contextKey) {
      contextKey = key;
      resetMarkState();
      renderAnnotationList();
      emit('demo-shell:context-change', getContext());
    }

    renderOverlay();
    sendState();
  }

  function setFrameSrc(file) {
    staleDocId = currentDocId || staleDocId;
    currentDocId = null;
    loadedFile = file;
    currentSrc = file;
    readySinceLoad = false;
    clearLegacyTimer();
    el.legacyNotice.hidden = true;
    resetMarkState();
    clear(el.overlay);
    loadCount += 1;

    var parts = file.split('#');
    parts[0] += (parts[0].indexOf('?') < 0 ? '?' : '&') + 'shell-load=' + loadCount;
    el.frame.setAttribute('src', parts.join('#'));
  }

  function navigate(screenIndex, viewId) {
    var screen = data.screens[screenIndex];

    if (!isSelectableScreen(screen)) {
      return;
    }

    var view = hasViews(screen) ? findView(screen, viewId) : null;

    if (hasViews(screen) && !view) {
      return;
    }

    var file = view && view.file ? view.file : screen.file;

    pending = { screenIndex: screenIndex, viewId: viewId, file: file, name: view ? view.name : screen.name };
    position = { screenIndex: screenIndex, viewId: viewId, dialogId: '' };
    registered = true;
    restoring = false;
    hideRestoreNotice();

    if (file !== loadedFile) {
      setFrameSrc(file);
    } else if (currentDocId) {
      post('view:show', { viewId: viewId });
    }

    refresh();
  }

  function applyReport(message) {
    var found = lookup(message.screenId, message.viewId);
    var dialogIds = toArray(message.dialogIds);

    if (found) {
      position = {
        screenIndex: found.screenIndex,
        viewId: found.viewId,
        dialogId: dialogIds.length > 0 ? String(dialogIds[dialogIds.length - 1]) : ''
      };
      loadedFile = found.file;
      registered = true;
    } else {
      // 保留清單選取，只清除畫面解說與標記
      position = { screenIndex: position.screenIndex, viewId: position.viewId, dialogId: '' };
      loadedFile = null;
      registered = false;
    }
  }

  function onReady(message) {
    // 重複載入同一個檔案時，較早那次載入的回報不採用
    if (message.docId === staleDocId || message.load && message.load !== String(loadCount)) {
      return;
    }

    var found = lookup(message.screenId, message.viewId);

    // 已改要到另一個檔案時，較早那次載入的回報不採用
    if (pending && found && found.file !== pending.file) {
      return;
    }

    currentDocId = message.docId;
    readySinceLoad = true;
    clearLegacyTimer();
    el.legacyNotice.hidden = true;

    if (pending && (pending.viewId || message.dialogIds.length > 0)) {
      // 選取維持在目標，實際位置以 view:show 之後的回報為準
      loadedFile = pending.file;
      refresh();
      post('view:show', { viewId: pending.viewId });
    } else {
      pending = null;
      applyReport(message);
      refresh();
    }

    if (restoring) {
      restoring = false;
      showRestoreNotice();
    }
  }

  function onState(message) {
    var failed = message.showFailed === true && pending ? pending.name : '';

    pending = null;
    applyReport(message);
    refresh();

    if (failed) {
      showStatus('無法直接開啟「' + failed + '」。');
    }
  }

  function isReport(message) {
    return typeof message.screenId === 'string' && typeof message.viewId === 'string' && Array.isArray(message.dialogIds);
  }

  function onMessage(event) {
    var message = event.data;

    if (event.source !== frameWindow() || !message || message.source !== AGENT_SOURCE ||
        typeof message.type !== 'string' || typeof message.docId !== 'string') {
      return;
    }

    if (message.type === 'screen:ready') {
      if (isReport(message)) {
        onReady(message);
      }
      return;
    }

    if (message.docId !== currentDocId) {
      return;
    }

    if (message.type === 'screen:state' && isReport(message)) {
      onState(message);
    } else if (message.type === 'marks:rects' && Array.isArray(message.items)) {
      onRects(message);
    } else if (message.type === 'marks:pointer') {
      onPointer(message);
    } else if (message.type === 'annotate:pick' && inspectOn && message.pick && typeof message.pick === 'object') {
      onPick(message);
    } else if (message.type === 'annotate:cancel') {
      emit('demo-shell:inspect-cancel', null);
    }
  }

  function onPick(message) {
    var context = getContext();

    if (!context) {
      return;
    }

    var screen = currentScreen();
    var dialogId = typeof message.dialogId === 'string' ? message.dialogId : '';
    var dialog = findDialog(screen, dialogId);

    context.dialogId = dialogId;
    context.dialogName = dialog && dialog.name ? dialog.name : '';
    context.pick = message.pick;
    emit('demo-shell:pick', context);
  }

  function clearLegacyTimer() {
    if (legacyTimer !== null) {
      window.clearTimeout(legacyTimer);
      legacyTimer = null;
    }
  }

  function onFrameLoad() {
    if (!currentSrc) {
      return;
    }

    clearLegacyTimer();

    if (!readySinceLoad) {
      legacyTimer = window.setTimeout(function () {
        legacyTimer = null;
        el.legacyNotice.hidden = false;
      }, READY_TIMEOUT_MS);
    }

    readySinceLoad = false;
  }

  function hideRestoreNotice() {
    if (noticeTimer !== null) {
      window.clearTimeout(noticeTimer);
      noticeTimer = null;
    }

    if (el.restoreNotice) {
      el.restoreNotice.textContent = '';
    }
  }

  function showStatus(text) {
    hideRestoreNotice();

    if (!el.restoreNotice) {
      return;
    }

    el.restoreNotice.textContent = text;
    noticeTimer = window.setTimeout(hideRestoreNotice, NOTICE_MS);
  }

  function showRestoreNotice() {
    showStatus('已還原畫面資料。');
  }

  // 表格資料為空時輸出一列單一儲存格，colSpan 等於欄數
  function renderTable(tbody, items, columnCount, emptyText, toCells) {
    if (!tbody) {
      return;
    }

    clear(tbody);

    if (items.length === 0) {
      var emptyRow = document.createElement('tr');
      var emptyCell = document.createElement('td');
      emptyCell.colSpan = columnCount;
      emptyCell.textContent = emptyText;
      emptyRow.appendChild(emptyCell);
      tbody.appendChild(emptyRow);
      return;
    }

    items.forEach(function (item) {
      var row = document.createElement('tr');
      var source = item && typeof item === 'object' ? item : {};

      toCells(source).forEach(function (value) {
        var cell = document.createElement('td');
        cell.textContent = value || '';
        row.appendChild(cell);
      });

      tbody.appendChild(row);
    });
  }

  // 清單資料為空時輸出一個 li，文字為「無」；項目不是字串時輸出格式提示，不顯示物件內容
  function renderList(list, items) {
    if (!list) {
      return;
    }

    clear(list);

    if (items.length === 0) {
      var empty = document.createElement('li');
      empty.textContent = '無';
      list.appendChild(empty);
      return;
    }

    items.forEach(function (text) {
      var item = document.createElement('li');
      item.textContent = typeof text === 'string' ? text : '（此項資料格式不正確，應為一句文字）';
      list.appendChild(item);
    });
  }

  // 依據文字：每筆「依據：<doc>，<location>：「<excerpt>」」，接「性質：<nature>」，
  // nature 為「推論」時接「（推論來源：<inferredFrom>）」。bases 不是非空陣列時回傳「未附依據」。
  function formatBasis(item) {
    var source = item && typeof item === 'object' ? item : {};
    var bases = Array.isArray(source.bases) ? source.bases : [];

    if (bases.length === 0) {
      return '未附依據';
    }

    var lines = bases.map(function (basis) {
      var entry = basis && typeof basis === 'object' ? basis : {};

      if (!entry.location && !entry.excerpt) {
        return '依據：' + (entry.doc || '');
      }

      return '依據：' + (entry.doc || '') + '，' + (entry.location || '') + '：「' + (entry.excerpt || '') + '」';
    });
    var nature = '性質：' + (source.nature || '');

    if (source.nature === '推論') {
      nature += '（推論來源：' + (source.inferredFrom || '') + '）';
    }

    lines.push(nature);

    return lines.join('\n');
  }

  function appendBasisLine(parent, text) {
    var line = document.createElement('div');
    line.className = 'shell-basis';
    line.textContent = text;
    parent.appendChild(line);
  }

  // 字串項目照舊顯示為一句文字；物件項目顯示問題文字、提問原因與依據；其餘輸出格式提示，不顯示內容
  function renderBusinessQuestions(items) {
    var list = el.businessList;

    if (!list) {
      return;
    }

    clear(list);

    if (items.length === 0) {
      var empty = document.createElement('li');
      empty.textContent = '無';
      list.appendChild(empty);
      return;
    }

    items.forEach(function (question) {
      var item = document.createElement('li');

      if (typeof question === 'string') {
        item.textContent = question;
      } else if (question && typeof question === 'object') {
        var text = document.createElement('div');
        text.textContent = typeof question.text === 'string' ? question.text : '（此項資料格式不正確，應為一句文字）';
        item.appendChild(text);

        appendQuestionSource(item, question);
      } else {
        item.textContent = '（此項資料格式不正確，應為一句文字）';
      }

      list.appendChild(item);
    });
  }

  // 使用者自行新增的問題沒有文件依據，不顯示提問原因與依據
  function appendQuestionSource(parent, question) {
    if (question.addedByUser === true) {
      appendBasisLine(parent, '自行新增');
      return;
    }

    var why = question.why && typeof question.why === 'object' ? question.why : null;
    appendBasisLine(parent, why ? '提問原因：' + (why.kind || '') + '。' + (why.detail || '') : '提問原因：未附');
    appendBasisLine(parent, formatBasis(question));
  }

  function renderLayers(screen) {
    var layers = toArray(screen.layers);

    renderTable(el.layerRows, layers, 4, '無', function (layer) {
      return [layer.block, layer.level, layer.reason, formatBasis(layer)];
    });

    if (el.layerRows && layers.length > 0) {
      Array.prototype.forEach.call(el.layerRows.rows, function (row) {
        if (row.cells.length >= 4) {
          row.cells[3].className = 'shell-basis';
        }
      });
    }
  }

  function renderDesignPending(screen) {
    renderTable(el.designPendingRows, toArray(screen.designPending), 2, '無', function (item) {
      var candidates = toArray(item.candidates);

      return [item.text, candidates.length === 0 ? '無候選值' : candidates.join('、')];
    });
  }

  function renderSubstitutes(screen) {
    renderTable(el.substituteRows, toArray(screen.substitutes), 3, '無替身', function (substitute) {
      return [substitute.component, substitute.differences, substitute.contractSource];
    });
  }

  function renderPatternSources(page, screen) {
    var patternSources = hasViews(screen) ? page.patternSources : (screen.interaction || {}).patternSources;

    renderTable(el.patternRows, toArray(patternSources), 2, '無', function (pattern) {
      return [pattern.operation, pattern.source];
    });
  }

  function renderTechChecks(screen) {
    renderList(el.techCheckList, toArray(screen.techChecks));
  }

  // 兩版皆顯示畫面用途與待確認業務問題；其餘區塊只在開發版渲染
  function renderPanel(page, screen) {
    if (editing) {
      renderEditors();
    } else {
      var path = pagePath();

      if (el.summary) {
        el.summary.textContent = textField(path, page, 'summary') || '';
      }

      renderBusinessQuestions(toArray(textField(path, page, 'businessQuestions')));
    }

    if (edition !== 'dev') {
      return;
    }

    renderLayers(page);
    renderDesignPending(page);
    renderTechChecks(page);
    renderSubstitutes(page);
    renderPatternSources(page, screen);
  }

  // 3. 畫面解說：開關只由使用者切換；關閉時移除編號與清單 DOM，不使用隱藏樣式
  // 清單沒有內容時說明原因，避免只剩標題
  function renderAnnotationHint() {
    var count = currentAnnotations().filter(Boolean).length;

    if (!el.annotationHint) {
      el.annotationHint = document.createElement('p');
      el.annotationHint.className = 'shell-empty';
      el.annotationSection.appendChild(el.annotationHint);
    }

    el.annotationHint.hidden = annotationOn && count > 0;
    el.annotationHint.textContent = count > 0 ? '共 ' + count + ' 則，開啟「畫面解說」後顯示。' : '無';
  }

  function renderAnnotationList() {
    // 移除清單列時不一定觸發離開事件，先清掉指向舊列的狀態
    hoverKey = hoverKey.indexOf('a:') === 0 ? '' : hoverKey;
    focusKey = focusKey.indexOf('a:') === 0 ? '' : focusKey;

    // 編輯中不受「畫面解說」開關影響，且不重建輸入欄
    if (editing) {
      annotationLines = {};
      renderEditors();
      return;
    }

    var dialog = currentDialog();
    var focused = Object.keys(annotationLines).filter(function (key) {
      return annotationLines[key] === document.activeElement;
    })[0];

    // 位置改變後同序號是另一個元素，不還原焦點
    var place = [currentDocId, position.screenIndex, position.viewId, position.dialogId].join('|');
    var samePlace = place === annotationPlace;

    annotationPlace = place;
    annotationLines = {};
    clear(el.annotationList);

    if (el.annotationHeading) {
      el.annotationHeading.textContent = dialog ? '畫面解說：' + (dialog.name || '') : '畫面解說';
    }

    renderAnnotationHint();

    if (!annotationOn) {
      return;
    }

    currentAnnotations().forEach(function (note, index) {
      if (!note || typeof note !== 'object') {
        return;
      }

      var line = document.createElement('li');
      line.value = note.no;

      var suffix = '';

      if (!hasText(note.anchor)) {
        suffix = '（未指定對應元素）';
      } else if (missingKeys['a:' + index]) {
        suffix = '（畫面上找不到對應元素）';
      }

      var lineText = document.createElement('div');
      lineText.textContent = (note.text || '') + suffix;
      line.appendChild(lineText);

      // 畫面解說陳述由文件推得的業務規則時附依據；沒有 bases 欄位的項目不顯示依據行
      if (Array.isArray(note.bases) && note.bases.length > 0) {
        appendBasisLine(line, formatBasis(note));
      }

      el.annotationList.appendChild(line);

      if (hasText(note.anchor)) {
        annotationLines['a:' + index] = line;
        linkLine(line, 'a:' + index);
      }
    });

    markPointedLine();

    if (samePlace && focused && annotationLines[focused]) {
      annotationLines[focused].focus({ preventScroll: true });
    }
  }

  function updateAnnotationToggle() {
    el.annotationToggle.textContent = '畫面解說：' + (annotationOn ? '開' : '關');
    el.annotationToggle.setAttribute('aria-pressed', String(annotationOn));
  }

  function toggleAnnotation() {
    annotationOn = !annotationOn;
    updateAnnotationToggle();
    Object.keys(missingTimers).forEach(function (key) {
      if (key.indexOf('a:') === 0) {
        clearMissingTimer(key);
      }
    });
    Object.keys(missingKeys).forEach(function (key) {
      if (key.indexOf('a:') === 0) {
        delete missingKeys[key];
      }
    });
    renderAnnotationList();
    renderOverlay();
    sendState();
  }

  // 6. 說明文字編輯：改動只在記憶體內，儲存時一次寫入 demo-text.js
  function textOf(value) {
    if (typeof value === 'string') {
      return value;
    }

    return isObject(value) && typeof value.text === 'string' ? value.text : '';
  }

  function withText(item) {
    if (typeof item.data === 'string') {
      return item.text;
    }

    if (item.fixed) {
      return item.data;
    }

    var copy = clone(item.data);
    copy.text = item.text;
    return copy;
  }

  // 取得編輯中的內容，第一次顯示某位置時由已儲存內容建立
  function draftFor(path, source, field) {
    var key = JSON.stringify(path);
    var draft = drafts[key] || (drafts[key] = { path: path });

    if (!draft[field]) {
      var value = textField(path, source, field);

      if (field === 'summary') {
        draft.summary = { orig: value || '', text: value || '' };
      } else {
        draft[field] = toArray(value).map(function (entry) {
          var fixed = typeof entry !== 'string' && !isObject(entry);

          return { data: entry, orig: textOf(entry), text: textOf(entry), deleted: false, fixed: fixed };
        });
      }
    }

    return draft[field];
  }

  function isItemChanged(item) {
    if (item.fixed) {
      return false;
    }

    return item.deleted ? item.orig !== null : item.orig === null || item.text !== item.orig;
  }

  function countChanges() {
    var total = 0;

    Object.keys(drafts).forEach(function (key) {
      var draft = drafts[key];

      if (draft.summary && draft.summary.text !== draft.summary.orig) {
        total += 1;
      }

      ['businessQuestions', 'annotations'].forEach(function (field) {
        total += toArray(draft[field]).filter(isItemChanged).length;
      });
    });

    return total;
  }

  function placeName(path) {
    var screen = data.screens[findScreenIndex(path[0])];
    var names = [screen.name];

    if (path[1] === 'views') {
      var view = findView(screen, path[2]);
      names.push(view ? view.name : path[2]);
    } else if (path[1] === 'dialogs') {
      var dialog = findDialog(screen, path[2]);
      names.push('彈窗 ' + (dialog && dialog.name ? dialog.name : path[2]));
    }

    return names.join('／');
  }

  // 回傳第一個空白欄位；全部有內容時回傳 null
  function findBlank() {
    var found = null;

    Object.keys(drafts).forEach(function (key) {
      var draft = drafts[key];

      if (found) {
        return;
      }

      if (draft.summary && draft.summary.text !== draft.summary.orig && !draft.summary.text.trim()) {
        found = { place: placeName(draft.path), field: '畫面用途', item: draft.summary };
        return;
      }

      [['businessQuestions', '待確認業務問題'], ['annotations', '畫面解說']].forEach(function (pair) {
        toArray(draft[pair[0]]).forEach(function (item, index) {
          if (!found && !item.deleted && isItemChanged(item) && !item.text.trim()) {
            found = { place: placeName(draft.path), field: '第 ' + (index + 1) + ' 筆' + pair[1], item: item };
          }
        });
      });
    });

    return found;
  }

  // 以已儲存內容為底套上改動，並記下送出的值，寫入成功後據此更新基準
  function buildText() {
    var next = savedText ? clone(savedText) : { demoId: data.id, screens: {} };

    function recordFor(path) {
      var node = next.screens;

      path.forEach(function (step) {
        if (!hasOwn(node, step) || !isObject(node[step])) {
          node[step] = {};
        }

        node = node[step];
      });

      return node;
    }

    Object.keys(drafts).forEach(function (key) {
      var draft = drafts[key];

      // 清掉前次未完成的送出紀錄
      if (draft.summary) {
        delete draft.summary.sent;
      }

      ['businessQuestions', 'annotations'].forEach(function (field) {
        toArray(draft[field]).forEach(function (item) {
          delete item.sent;
        });
      });

      if (draft.summary && draft.summary.text !== draft.summary.orig) {
        draft.summary.sent = draft.summary.text;
        recordFor(draft.path).summary = draft.summary.text;
      }

      ['businessQuestions', 'annotations'].forEach(function (field) {
        var items = toArray(draft[field]);

        if (!items.some(isItemChanged)) {
          return;
        }

        var written = [];
        items.forEach(function (item) {
          item.sent = item.deleted ? null : item.text;

          if (!item.deleted) {
            written.push(withText(item));
          }
        });
        recordFor(draft.path)[field] = written;
      });
    });

    return next;
  }

  // 寫入期間又改的內容與新增的項目維持未儲存
  function commitSent(next) {
    savedText = next;
    Object.keys(drafts).forEach(function (key) {
      var draft = drafts[key];

      if (draft.summary && draft.summary.sent !== undefined) {
        draft.summary.orig = draft.summary.sent;
        delete draft.summary.sent;
      }

      ['businessQuestions', 'annotations'].forEach(function (field) {
        if (!draft[field]) {
          return;
        }

        draft[field].forEach(function (item) {
          if (item.sent !== undefined) {
            item.orig = item.sent;
            delete item.sent;
          }
        });
        draft[field] = draft[field].filter(function (item) {
          return !item.deleted || item.orig !== null;
        });
      });
    });
  }

  // 檔案內容為指定全域變數的一段 JSON
  function serializeText(value) {
    return 'window.DemoText = ' + JSON.stringify(value, null, 2)
      .replace(/</g, '\\u003c').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029') + ';\n';
  }

  // 無法解析時回傳 null；只以 JSON 解析，不執行檔案內容
  function parseText(content) {
    var match = /^window\.DemoText\s*=\s*([\s\S]*?);?$/.exec(String(content).replace(/^\uFEFF/, '').trim());

    if (!match) {
      return null;
    }

    try {
      var value = JSON.parse(match[1]);
      return isObject(value) && isObject(value.screens) ? value : null;
    } catch (error) {
      return null;
    }
  }

  function addElement(parent, tag, text, className) {
    var node = document.createElement(tag);
    node.textContent = text;

    if (className) {
      node.className = className;
    }

    parent.appendChild(node);
    return node;
  }

  function addAction(parent, text, handler) {
    var button = addElement(parent, 'button', text, 'shell-btn');
    button.type = 'button';
    button.addEventListener('click', handler);
    return button;
  }

  function setTextMessage(text) {
    textUi.message.textContent = text || '';
    textUi.message.hidden = !text;
  }

  // 固定列內的詢問；選項在點擊事件內直接執行，開啟選檔視窗需要使用者操作
  function textAsk(text, options) {
    clear(textUi.ask);
    textUi.ask.hidden = !text;

    if (!text) {
      return;
    }

    addElement(textUi.ask, 'p', text, 'shell-text-line');
    var actions = addElement(textUi.ask, 'div', '', 'shell-text-actions');
    var buttons = options.map(function (option) {
      return addAction(actions, option.label, function () {
        textAsk(null);

        if (option.run) {
          option.run();
        }
      });
    });
    buttons[0].focus();
  }

  function updateTextBar() {
    var changes = editing ? countChanges() : 0;

    el.tabs.info.textContent = changes > 0 ? '畫面說明（未儲存）' : '畫面說明';

    if (!textUi.start) {
      return;
    }

    textUi.start.hidden = editing || !textSource || textSource.demoId !== data.id;
    textUi.editRow.hidden = !editing;
    textUi.dirty.hidden = changes === 0;
    textUi.save.disabled = saving || changes === 0;
    textUi.cancel.disabled = saving;
  }

  function buildTextBar() {
    var bar = document.getElementById('textBar');

    if (!bar) {
      return;
    }

    textUi.start = addAction(bar, '編輯說明', function () {
      setEditing(true);
      textUi.cancel.focus();
    });
    textUi.editRow = addElement(bar, 'div', '', 'shell-text-actions');
    addElement(textUi.editRow, 'strong', '編輯說明中');
    textUi.dirty = addElement(textUi.editRow, 'span', '未儲存', 'shell-text-dirty');
    textUi.cancel = addAction(textUi.editRow, '取消', cancelEditing);
    textUi.save = addAction(textUi.editRow, '儲存說明', saveText);
    textUi.ask = addElement(bar, 'div', '', 'shell-text-confirm');
    textUi.ask.hidden = true;
    textUi.message = addElement(bar, 'p', '', 'shell-text-message');
    textUi.message.setAttribute('role', 'status');
    textUi.message.hidden = true;
    updateTextBar();
  }

  function setEditing(on) {
    editing = on;
    drafts = {};
    editorKey = '';
    textAsk(null);
    setTextMessage('');
    el.panel.classList.toggle('shell-panel-editing', on);

    if (!on) {
      removeSummaryInput();
      removeAddQuestion();
    }

    emit('demo-shell:text-editing', { editing: on });
    refresh();
    updateTextBar();
  }

  function cancelEditing() {
    var changes = countChanges();

    if (changes === 0) {
      setEditing(false);
      textUi.start.focus();
      return;
    }

    setTextMessage('');
    textAsk('有 ' + changes + ' 處修改尚未儲存，取消後會放棄這些修改。', [{
      label: '放棄修改',
      run: function () {
        setEditing(false);
        textUi.start.focus();
      }
    }, { label: '繼續編輯' }]);
  }

  function removeSummaryInput() {
    if (el.summaryInput) {
      el.summaryInput.parentNode.removeChild(el.summaryInput);
      el.summaryInput = null;
    }

    el.summary.hidden = false;
  }

  function removeAddQuestion() {
    if (el.addQuestion) {
      el.addQuestion.parentNode.removeChild(el.addQuestion);
      el.addQuestion = null;
    }

    if (el.annotationNotice) {
      el.annotationNotice.parentNode.removeChild(el.annotationNotice);
      el.annotationNotice = null;
    }
  }

  function createInput(item, label) {
    var input = document.createElement('textarea');
    input.className = 'shell-text-input';
    input.rows = 2;
    input.value = item.text;
    input.setAttribute('aria-label', label);
    input.addEventListener('input', function () {
      item.text = input.value;
      updateTextBar();
      renderOverlay();
    });
    item.input = input;
    return input;
  }

  // 結構改變時重建輸入欄並把焦點放到指定項目
  function rebuildEditors(focusItem) {
    editorKey = '';
    renderEditors();
    renderOverlay();
    sendState();
    updateTextBar();

    if (focusItem) {
      (focusItem.deleted ? focusItem.restore : focusItem.input).focus();
    }
  }

  function addEditorItem(list, items, item, label) {
    var row = document.createElement('li');
    list.appendChild(row);

    if (item.fixed) {
      row.textContent = '（此項資料格式不正確，應為一句文字）';
      return row;
    }

    if (item.deleted) {
      addElement(row, 'del', item.text);
      addElement(row, 'div', item.orig === null ? '已刪除，不會存檔' : '已刪除，儲存後移除', 'shell-basis');
      item.restore = addAction(row, '復原', function () {
        item.deleted = false;
        rebuildEditors(item);
      });
      return row;
    }

    row.appendChild(createInput(item, label));
    var remove = addAction(row, '刪除', function () {
      item.deleted = true;

      // 尚未存檔的空白新增項目直接移除；正在儲存的項目保留到寫入完成
      if (item.orig === null && item.sent === undefined && !item.text.trim()) {
        items.splice(items.indexOf(item), 1);
        rebuildEditors(null);
        el.addQuestion.focus();
        return;
      }

      rebuildEditors(item);
    });
    remove.setAttribute('aria-label', '刪除' + label);
    return row;
  }

  function renderPageEditors() {
    var path = pagePath();
    var page = currentPage();
    var list = el.businessList;

    removeSummaryInput();

    if (el.addQuestion) {
      el.addQuestion.parentNode.removeChild(el.addQuestion);
      el.addQuestion = null;
    }

    clear(list);

    if (!path || !page) {
      el.summary.textContent = (page && page.summary) || '';
      return;
    }

    var summary = draftFor(path, page, 'summary');
    el.summary.hidden = true;
    el.summaryInput = createInput(summary, '畫面用途');
    el.summary.parentNode.appendChild(el.summaryInput);

    var questions = draftFor(path, page, 'businessQuestions');
    questions.forEach(function (item, index) {
      var row = addEditorItem(list, questions, item, '第 ' + (index + 1) + ' 筆待確認業務問題');

      if (!item.fixed && !item.deleted && isObject(item.data)) {
        appendQuestionSource(row, item.data);
      }
    });

    el.addQuestion = addAction(list.parentNode, '新增待確認問題', function () {
      var item = { data: { text: '', addedByUser: true }, orig: null, text: '', deleted: false };
      draftFor(path, page, 'businessQuestions').push(item);
      rebuildEditors(item);
    });
  }

  function renderNoteEditors() {
    var target = notesTarget();
    var dialog = currentDialog();

    clear(el.annotationList);

    if (el.annotationHeading) {
      el.annotationHeading.textContent = dialog ? '畫面解說：' + (dialog.name || '') : '畫面解說';
    }

    if (el.annotationHint) {
      el.annotationHint.hidden = true;
    }

    if (!el.annotationNotice) {
      el.annotationNotice = addElement(el.annotationSection, 'p', '要新增解說，請 AI 調整畫面。', 'shell-empty');
    }

    if (!target || !target.path) {
      return;
    }

    var notes = draftFor(target.path, target.source, 'annotations');
    notes.forEach(function (item) {
      var number = isObject(item.data) ? item.data.no : '';
      var row = addEditorItem(el.annotationList, notes, item, '畫面解說 ' + number);
      row.value = number;

      if (!item.fixed && !item.deleted && isObject(item.data) && toArray(item.data.bases).length > 0) {
        appendBasisLine(row, formatBasis(item.data));
      }
    });
  }

  // 位置沒有改變時不重建，保住輸入中的游標
  function renderEditors() {
    var key = [position.screenIndex, position.viewId, position.dialogId, registered].join('|');

    if (key === editorKey) {
      return;
    }

    editorKey = key;
    renderPageEditors();
    renderNoteEditors();
  }

  // 有空白欄位時說明位置並回傳 false
  function checkBlank() {
    var blank = findBlank();

    if (!blank) {
      return true;
    }

    setTextMessage('「' + blank.place + '」的' + blank.field + '是空白，填寫後才能儲存。');

    if (blank.item.input) {
      blank.item.input.focus();
    }

    return false;
  }

  function saveText() {
    if (saving) {
      return;
    }

    textAsk(null);
    setTextMessage('');

    if (!checkBlank()) {
      return;
    }

    if (folderHandle) {
      saveToFolder();
    } else if (!window.showOpenFilePicker) {
      downloadText('這個瀏覽器不能直接存檔，已下載 demo-text.js。請用它取代 Demo 資料夾裡的同名檔案，再重新整理。');
    } else if (fileHandle) {
      writeText(fileHandle);
    } else {
      textAsk('請在接下來的視窗選取這個 Demo 資料夾裡的 demo-text.js，瀏覽器詢問時按「儲存變更」。重新整理網頁前，之後會直接儲存。', [
        { label: '選取檔案', run: pickTextFile },
        { label: '改為下載', run: downloadInstead }
      ].concat(folderUi ? [{
        label: '連接 Demo 資料夾',
        run: function () {
          connectFolder(saveToFolder, function () {
            showNotSaved(saveText);
          });
        }
      }] : [], [{ label: '取消' }]));
    }
  }

  // 下載後視為已處理；資料夾裡的檔案沒有改變，因此不更新 fileText
  function downloadFile(content) {
    var url = window.URL.createObjectURL(new window.Blob([content], { type: 'text/javascript' }));
    var link = document.createElement('a');
    link.href = url;
    link.download = TEXT_FILE;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    window.setTimeout(function () {
      window.URL.revokeObjectURL(url);
    }, 1000);
  }

  function finishSave(next, message) {
    commitSent(next);

    if (countChanges() === 0) {
      setEditing(false);
      setTextMessage(message);
      textUi.start.focus();
      return;
    }

    setTextMessage(message + '儲存期間的修改尚未儲存。');
    rebuildEditors(null);
  }

  function downloadText(message) {
    if (!checkBlank()) {
      return;
    }

    var next = buildText();
    downloadFile(serializeText(next));
    downloadedText = JSON.stringify(next);
    finishSave(next, message);
  }

  function downloadInstead() {
    downloadText('已下載 demo-text.js。資料夾裡的檔案還沒更新，請用它取代同名檔案，再重新整理。');
  }

  function showNotSaved(retry) {
    textAsk('說明還沒存檔。可能是沒有選檔，或瀏覽器不允許寫入這個資料夾。', [
      { label: '再試一次', run: retry },
      { label: '改為下載', run: downloadInstead },
      { label: '取消' }
    ]);
  }

  function showWrongFile(reason) {
    textAsk(reason + '沒有寫入任何檔案。', [
      { label: '重新選取', run: pickTextFile },
      { label: '改為下載', run: downloadInstead },
      { label: '取消' }
    ]);
  }

  function readHandle(handle) {
    return handle.getFile().then(function (file) {
      return file.text();
    });
  }

  function pickTextFile() {
    var picking;

    try {
      picking = window.showOpenFilePicker({
        types: [{ description: TEXT_FILE, accept: { 'text/javascript': ['.js'] } }],
        multiple: false
      });
    } catch (error) {
      picking = Promise.reject(error);
    }

    picking.then(function (handles) {
      var handle = handles[0];

      if (handle.name !== TEXT_FILE) {
        showWrongFile('選到的是「' + handle.name + '」，請選 demo-text.js。');
        return null;
      }

      return readHandle(handle).then(function (content) {
        var picked = parseText(content);

        if (!picked) {
          showWrongFile('選到的 demo-text.js 內容無法讀取。');
        } else if (picked.demoId !== data.id) {
          showWrongFile('選到的 demo-text.js 屬於另一個 Demo。');
        } else {
          fileHandle = handle;
          writeText(handle);
        }
      });
    }).catch(function () {
      showNotSaved(pickTextFile);
    });
  }

  // accepted 為使用者確認可以蓋掉的檔案內容，只有檔案仍是這份內容時才蓋掉
  function writeText(handle, accepted) {
    if (saving || !editing || !checkBlank()) {
      return;
    }

    // 讀檔期間又改的內容留到下次儲存
    var next = buildText();
    var content = serializeText(next);

    saving = true;
    updateTextBar();
    // 瀏覽器寫入檔案需要數秒
    setTextMessage('儲存中…');

    readHandle(handle).then(function (current) {
      var parsed = parseText(current);
      var value = parsed ? JSON.stringify(parsed) : '';

      if (current !== accepted && (!parsed || value !== fileText && value !== downloadedText)) {
        saving = false;
        updateTextBar();
        setTextMessage('');
        showConflict(handle, current);
        return null;
      }

      return handle.createWritable().then(function (stream) {
        return stream.write(content).then(function () {
          return stream.close();
        });
      }).then(function () {
        return readHandle(handle);
      }).then(function (written) {
        if (written !== content) {
          throw new Error('content mismatch');
        }

        saving = false;
        fileText = JSON.stringify(next);
        downloadedText = '';
        finishSave(next, '已存到 demo-text.js。');
      });
    }).catch(function (error) {
      saving = false;
      updateTextBar();
      setTextMessage('');
      showSaveFailure(error);
    });
  }

  function showSaveFailure(error) {
    if (folderHandle && error && (error.name === 'NotFoundError' || error.name === 'NotAllowedError')) {
      setFolderError('找不到已連接的資料夾，或寫入授權已失效。', null, error);
    }

    // 重試時重新比對檔案，不沿用先前的確認
    showNotSaved(saveText);
  }

  function showConflict(handle, current) {
    textAsk(current === '' ? 'demo-text.js 是空的，可能是上次沒有存完，或被別人清空。'
      : '檔案已被改過，直接儲存會蓋掉那些修改。', [
      {
        label: '先下載我的版本',
        run: function () {
          if (!checkBlank()) {
            return;
          }

          downloadFile(serializeText(buildText()));
          setTextMessage('已下載 demo-text.js，Demo 資料夾裡的檔案沒有變更。');
          showConflict(handle, current);
        }
      },
      {
        label: '仍要儲存',
        run: function () {
          writeText(handle, current);
        }
      },
      { label: '取消' }
    ]);
  }

  // 7. 連接 Demo 資料夾：標註寫入 annotations/，說明文字直接寫入 demo-text.js
  function folderSeenKey() {
    var demo = getDemo();
    return 'ui-demo-folder-seen:v1:' + (demo.idValid ? demo.id : 'path:' + demo.baseUrl);
  }

  // 只記「曾經連接過」，不保存任何可寫入資料夾的資料
  function folderSeen(mark) {
    try {
      if (mark) {
        window.localStorage.setItem(folderSeenKey(), '1');
      }

      return window.localStorage.getItem(folderSeenKey()) === '1';
    } catch (error) {
      return false;
    }
  }

  function pathSegment(fromEnd) {
    var parts = String(location.pathname || '').split('/');
    var part = parts[parts.length - 1 - fromEnd] || '';

    try {
      return decodeURIComponent(part);
    } catch (error) {
      return part;
    }
  }

  // 取出 window.DemoData 最外層的 id 字串，略過註解、其他字串與巢狀物件；只讀文字，不執行。找不到時回傳空字串
  function readDemoId(content) {
    var begin = /\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:[^"\\]|\\[\s\S])*"|'(?:[^'\\]|\\[\s\S])*'|`(?:[^`\\]|\\[\s\S])*`|window\.DemoData\s*=\s*\{/g;
    var start;

    do {
      start = begin.exec(content);
    } while (start && start[0].indexOf('window.DemoData') !== 0);

    var token = /\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:[^"\\]|\\[\s\S])*"|'(?:[^'\\]|\\[\s\S])*'|[A-Za-z_$][\w$]*|[{}\[\]:,]/g;
    var depth = 1;
    var key = '';
    var match;

    if (!start) {
      return '';
    }

    token.lastIndex = start.index + start[0].length;

    while (depth > 0 && (match = token.exec(content))) {
      var text = match[0];

      if (/^\/[*\/]/.test(text)) {
        continue;
      }

      if (text === '{' || text === '[') {
        depth += 1;
      } else if (text === '}' || text === ']') {
        depth -= 1;
      } else if (depth === 1 && text === ',') {
        key = '';
      } else if (depth === 1 && text !== ':') {
        if (key === 'id') {
          return /^["']/.test(text) ? text.slice(1, -1) : '';
        }

        key = key || text.replace(/^["']|["']$/g, '');
      }
    }

    return '';
  }

  // 資料夾內要有目前的入口檔與識別碼相同的 demo-data.js
  function verifyFolder(handle) {
    var entry = pathSegment(0) || edition + '.html';
    var id = typeof data.id === 'string' ? data.id : '';

    return handle.getFileHandle(entry).then(function () {
      return handle.getFileHandle('demo-data.js');
    }).then(readHandle).then(function (content) {
      return !!id && readDemoId(content) === id;
    }).catch(function (error) {
      if (error && error.name === 'NotFoundError') {
        return false;
      }

      throw error;
    });
  }

  // 雙擊開啟時，取得 Demo 資料夾在系統選擇視窗可用的路徑；由網站開啟時沒有對應的本機路徑，回傳空字串
  function folderPath() {
    var path = (location.pathname || '').replace(/\/[^/]*$/, '');

    if (location.protocol !== 'file:') {
      return '';
    }

    try {
      path = decodeURIComponent(path);
    } catch (error) {
      return '';
    }

    if (location.host) {
      return '\\\\' + location.host + path.replace(/\//g, '\\');
    }

    return /^\/[A-Za-z]:/.test(path) ? (path.slice(1) + (path.length === 3 ? '/' : '')).replace(/\//g, '\\') : path || '/';
  }

  function copyFolderPath() {
    function done() {
      folderUi.copied.textContent = '已複製。按「' + folderUi.button.textContent + '」後，貼到選擇視窗的資料夾欄位。';
      folderUi.copied.hidden = false;
    }

    function fallback() {
      var copied = false;
      folderUi.path.focus();
      folderUi.path.select();

      try {
        copied = document.execCommand('copy');
      } catch (error) {
        copied = false;
      }

      if (copied) {
        done();
        return;
      }

      folderUi.copied.textContent = '無法自動複製。路徑已選取，請按 Ctrl+C。';
      folderUi.copied.hidden = false;
    }

    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      navigator.clipboard.writeText(folderUi.path.value).then(done, fallback);
      return;
    }

    fallback();
  }

  // 選取資料夾需在點擊事件內直接呼叫
  function connectFolder(done, fail) {
    var picking;

    try {
      picking = window.showDirectoryPicker({ mode: 'readwrite' });
    } catch (error) {
      picking = Promise.reject(error);
    }

    function stop(message) {
      folderUi.message.textContent = message;
      folderUi.message.hidden = false;

      if (fail) {
        fail();
      }
    }

    folderUi.message.hidden = true;
    picking.then(function (handle) {
      return verifyFolder(handle).then(function (matched) {
        if (!matched) {
          var name = pathSegment(1);
          stop('選到的不是這個 Demo 的資料夾' + (name ? '，請選取「' + name + '」' : '') + '。沒有寫入任何檔案。');
          return;
        }

        folderHandle = handle;
        folderBroken = false;
        folderSeen(true);
        setFolderError('', null);
        renderFolderBar();
        emit('demo-shell:folder-change', null);

        if (done) {
          done();
        }
      });
    }).catch(function () {
      stop('沒有連接資料夾。可能是沒有選取，或瀏覽器不允許存取這個位置。標註仍存在瀏覽器，可改用匯出。');
    });
  }

  function renderFolderBar() {
    if (!folderUi) {
      return;
    }

    var seen = folderSeen(false);

    folderUi.status.textContent = folderHandle ? '已連接資料夾「' + folderHandle.name + '」。'
      : seen ? '重新連接 Demo 資料夾，標註才會寫入資料夾。' : '';
    folderUi.status.hidden = !folderUi.status.textContent;
    folderUi.button.textContent = folderHandle || seen ? '重新連接 Demo 資料夾' : '連接 Demo 資料夾';
    folderUi.button.hidden = !!folderHandle && !folderBroken;
    folderUi.reminder.hidden = !folderHandle;
    folderUi.pathRow.hidden = folderUi.button.hidden || !folderUi.path.value;
    folderUi.copied.hidden = folderUi.copied.hidden || folderUi.pathRow.hidden;
  }

  // 寫入失敗的說明與重試；資料夾移動或授權失效時一併提供重新連接
  function setFolderError(text, retry, error) {
    if (!folderUi) {
      return;
    }

    if (error && (error.name === 'NotFoundError' || error.name === 'NotAllowedError')) {
      folderBroken = true;
    }

    folderUi.error.textContent = text;
    folderUi.error.hidden = !text;
    folderUi.retry.hidden = !retry;
    folderUi.onRetry = retry;
    renderFolderBar();
  }

  function buildFolderBar() {
    var bar = document.getElementById('folderBar');

    // 沒有有效識別碼時無法確認選到的資料夾，不提供連接
    if (!bar || !window.showDirectoryPicker || !getDemo().idValid) {
      return;
    }

    folderUi = { onRetry: null };
    folderUi.status = addElement(bar, 'p', '', 'shell-text-line');
    folderUi.status.setAttribute('role', 'status');
    folderUi.button = addAction(bar, '連接 Demo 資料夾', function () {
      connectFolder();
    });
    folderUi.pathRow = addElement(bar, 'div', '', 'shell-folder-path');
    folderUi.path = addElement(folderUi.pathRow, 'input', '', '');
    folderUi.path.type = 'text';
    folderUi.path.readOnly = true;
    folderUi.path.value = folderPath();
    folderUi.path.title = folderUi.path.value;
    folderUi.path.setAttribute('aria-label', 'Demo 資料夾路徑');
    addAction(folderUi.pathRow, '複製路徑', copyFolderPath);
    folderUi.copied = addElement(bar, 'p', '', 'shell-folder-note');
    folderUi.copied.setAttribute('role', 'status');
    folderUi.copied.hidden = true;
    folderUi.reminder = addElement(bar, 'p', '寄出 Demo 前，請檢查 annotations 資料夾的標註是否適合對方閱讀。', 'shell-folder-note');
    folderUi.error = addElement(bar, 'p', '', 'shell-text-message');
    folderUi.error.setAttribute('role', 'alert');
    folderUi.error.hidden = true;
    folderUi.retry = addAction(bar, '重試', function () {
      var retry = folderUi.onRetry;
      setFolderError('', null);

      if (retry) {
        retry();
      }
    });
    folderUi.retry.hidden = true;
    folderUi.message = addElement(bar, 'p', '', 'shell-text-message');
    folderUi.message.setAttribute('role', 'status');
    folderUi.message.hidden = true;
    bar.hidden = false;
    renderFolderBar();
  }

  // 已連接時直接寫入資料夾內的 demo-text.js，衝突檢查照舊
  function saveToFolder() {
    folderHandle.getFileHandle(TEXT_FILE).then(function (handle) {
      writeText(handle);
    }, function (error) {
      if (!error || error.name !== 'NotFoundError') {
        throw error;
      }

      // 剛建立的檔案是空的，不需確認
      return folderHandle.getFileHandle(TEXT_FILE, { create: true }).then(function (handle) {
        writeText(handle, '');
      });
    }).catch(showSaveFailure);
  }

  // 還原畫面資料：重新載入目前子頁的檔案，到達後停在同一子頁。
  function restoreScreen() {
    var screen = currentScreen();

    if (!screen) {
      return;
    }

    var view = hasViews(screen) ? findView(screen, position.viewId) : null;
    var file = view && view.file ? view.file : screen.file;

    pending = { screenIndex: position.screenIndex, viewId: position.viewId, file: file, name: view ? view.name : screen.name };
    position.dialogId = '';
    registered = true;
    restoring = true;
    hideRestoreNotice();
    setFrameSrc(file);
    refresh();
  }

  function addNavMessage(text) {
    var message = document.createElement('p');
    message.className = 'shell-empty';
    message.textContent = text;
    el.screenList.parentNode.appendChild(message);

    return message;
  }

  function isValidDevice(device) {
    return !!device && typeof device === 'object' && hasText(device.label) &&
      typeof device.width === 'number' && isFinite(device.width) &&
      Math.floor(device.width) === device.width && device.width > 0;
  }

  function removeViewportGroup() {
    if (el.viewportGroup && el.viewportGroup.parentNode) {
      el.viewportGroup.parentNode.removeChild(el.viewportGroup);
    }

    el.viewportGroup = null;
  }

  // 4. 預覽大小：畫面以實際寬高呈現，放不下時等比縮小
  function layoutPreview() {
    var stageStyle = window.getComputedStyle(el.stage);
    var wrapStyle = window.getComputedStyle(el.frameWrap);
    var availableWidth = el.stage.clientWidth - parseFloat(stageStyle.paddingLeft) - parseFloat(stageStyle.paddingRight) -
      parseFloat(wrapStyle.borderLeftWidth) - parseFloat(wrapStyle.borderRightWidth);
    var availableHeight = el.stage.clientHeight - parseFloat(stageStyle.paddingTop) - parseFloat(stageStyle.paddingBottom) -
      parseFloat(wrapStyle.borderTopWidth) - parseFloat(wrapStyle.borderBottomWidth);

    if (!(availableWidth > 0 && availableHeight > 0)) {
      return;
    }

    var width = preview.width === null ? Math.floor(availableWidth) : preview.width;
    var height = preview.height;

    scale = Math.min(1, availableWidth / width);

    if (height === null) {
      height = Math.floor(availableHeight / scale);
    } else {
      scale = Math.min(scale, availableHeight / height);
    }

    frameSize = { width: width, height: height };
    el.frame.style.width = width + 'px';
    el.frame.style.height = height + 'px';
    el.frame.style.transform = scale < 1 ? 'scale(' + scale + ')' : '';
    el.frameWrap.style.width = (width * scale) + 'px';
    el.frameWrap.style.height = (height * scale) + 'px';

    var sizeText = width + ' × ' + height + '，縮放 ' + Math.round(scale * 100) + '%';

    if (sizeTip && !sizeTip.hidden) {
      sizeTip.textContent = sizeText;
    }

    deviceButtons.forEach(function (entry) {
      entry.button.classList.toggle('shell-btn-active', preview.height === null && preview.width === entry.width);
      entry.button.setAttribute('title', entry.label + '。目前 ' + sizeText);
    });

    if (deviceSelect) {
      var active = deviceButtons.filter(function (entry) {
        return preview.height === null && preview.width === entry.width;
      })[0];

      customOption.hidden = !!active;
      deviceSelect.value = active ? String(active.width) : '';
      deviceSelect.setAttribute('title', '目前 ' + sizeText);
    }

    // 預覽的寬度、縮放或所在位置改變後，畫面端先前回報的指標位置不再對應同一處
    var frameRect = el.frame.getBoundingClientRect();
    var place = [width, scale, frameRect.left, frameRect.top].join('|');

    if (place !== framePlace) {
      framePlace = place;
      pointer = null;
    }

    renderOverlay();
  }

  // 寬度限制在支援裝置的最小與最大寬度；只有一種寬度時不可調整寬度
  function resizePreview(width, height) {
    if (width !== null && widthRange) {
      preview.width = Math.round(clamp(width, widthRange.min, widthRange.max));
    }

    if (height !== null) {
      preview.height = Math.round(clamp(height, MIN_HEIGHT, MAX_HEIGHT));
    }

    layoutPreview();
    showSizeTip();
  }

  function clearSizeTipTimer() {
    if (sizeTipTimer !== null) {
      window.clearTimeout(sizeTipTimer);
      sizeTipTimer = null;
    }
  }

  function hideSizeTip() {
    clearSizeTipTimer();
    sizeTip.hidden = true;
    sizeTip.textContent = '';
  }

  // 拖拉期間持續顯示，停止後短暫停留再消失
  function showSizeTip() {
    clearSizeTipTimer();
    sizeTip.hidden = false;
    sizeTip.textContent = frameSize.width + ' × ' + frameSize.height + '，縮放 ' + Math.round(scale * 100) + '%';

    if (!drag) {
      sizeTipTimer = window.setTimeout(hideSizeTip, SIZE_TIP_MS);
    }
  }

  function endDrag(event) {
    if (!drag || event.pointerId !== drag.pointerId) {
      return;
    }

    drag = null;
    el.frame.style.pointerEvents = '';

    if (!sizeTip.hidden) {
      showSizeTip();
    }
  }

  // axis：x 調整寬度、y 調整高度、xy 兩者
  function addHandle(axis, className, label) {
    var handle = document.createElement('button');
    handle.type = 'button';
    handle.className = 'shell-handle ' + className;
    handle.setAttribute('aria-label', label);

    handle.addEventListener('pointerdown', function (event) {
      if (drag || event.button !== 0) {
        return;
      }

      event.preventDefault();
      handle.focus();
      drag = {
        pointerId: event.pointerId,
        startX: event.clientX,
        startY: event.clientY,
        width: frameSize.width,
        height: frameSize.height,
        scale: scale
      };
      handle.setPointerCapture(event.pointerId);
      el.frame.style.pointerEvents = 'none';
    });

    handle.addEventListener('pointermove', function (event) {
      if (!drag || event.pointerId !== drag.pointerId) {
        return;
      }

      // 預覽框水平置中，寬度變化是指標水平位移的兩倍
      resizePreview(
        axis.indexOf('x') >= 0 ? drag.width + (event.clientX - drag.startX) * 2 / drag.scale : null,
        axis.indexOf('y') >= 0 ? drag.height + (event.clientY - drag.startY) / drag.scale : null);
    });

    handle.addEventListener('pointerup', endDrag);
    handle.addEventListener('pointercancel', endDrag);
    handle.addEventListener('lostpointercapture', endDrag);

    handle.addEventListener('keydown', function (event) {
      var step = event.shiftKey ? KEY_STEP_LARGE : KEY_STEP;
      var width = null;
      var height = null;

      if (axis.indexOf('x') >= 0 && (event.key === 'ArrowLeft' || event.key === 'ArrowRight')) {
        width = frameSize.width + (event.key === 'ArrowRight' ? step : -step);
      } else if (axis.indexOf('y') >= 0 && (event.key === 'ArrowUp' || event.key === 'ArrowDown')) {
        height = frameSize.height + (event.key === 'ArrowDown' ? step : -step);
      } else {
        return;
      }

      event.preventDefault();
      resizePreview(width, height);
    });

    el.frameWrap.appendChild(handle);
  }

  function buildHandles() {
    sizeTip = document.createElement('div');
    sizeTip.className = 'shell-size-tip';
    sizeTip.setAttribute('role', 'status');
    sizeTip.hidden = true;
    el.frameWrap.appendChild(sizeTip);

    if (widthRange) {
      addHandle('x', 'shell-handle-right', '調整預覽寬度');
    }

    addHandle('y', 'shell-handle-bottom', '調整預覽高度');
    addHandle(widthRange ? 'xy' : 'y', 'shell-handle-corner', widthRange ? '調整預覽寬度與高度' : '調整預覽高度');
  }

  function useDevice(width) {
    preview.width = width;
    preview.height = null;
    hideSizeTip();
    layoutPreview();
  }

  // 窄視窗以下拉選單取代寬度按鈕，兩者由 shell.css 擇一顯示
  function buildViewportSelect() {
    deviceSelect = document.createElement('select');
    deviceSelect.className = 'shell-btn shell-viewport-select';
    deviceSelect.setAttribute('aria-label', '預覽寬度');

    deviceButtons.forEach(function (entry) {
      var option = document.createElement('option');
      option.value = String(entry.width);
      option.textContent = entry.label;
      deviceSelect.appendChild(option);
    });

    customOption = document.createElement('option');
    customOption.value = '';
    customOption.textContent = '自訂大小';
    deviceSelect.appendChild(customOption);
    deviceSelect.addEventListener('change', function () {
      if (deviceSelect.value) {
        useDevice(Number(deviceSelect.value));
      }
    });
    el.viewportGroup.parentNode.insertBefore(deviceSelect, el.viewportGroup.nextSibling);
  }

  // 窄視窗的畫面清單抽屜。寬視窗時清單固定顯示，開合狀態不影響版面
  function setNavOpen(open) {
    navOpen = open;
    el.nav.classList.toggle('shell-nav-open', open);
    el.navBackdrop.hidden = !open;
    el.navToggle.setAttribute('aria-expanded', String(open));
  }

  function closeNav() {
    if (!navOpen) {
      return;
    }

    setNavOpen(false);
    el.navToggle.focus();
  }

  function buildNavDrawer() {
    var narrow = window.matchMedia(NARROW_QUERY);

    el.navToggle.addEventListener('click', function () {
      if (navOpen) {
        closeNav();
        return;
      }

      setNavOpen(true);
      var target = el.nav.querySelector('[aria-current="page"]') || el.nav.querySelector('button:not(:disabled)');

      if (target) {
        target.focus();
      }
    });
    // 預覽區是 iframe，點擊不會傳到外框，以遮罩接收清單以外的點擊
    el.navBackdrop.addEventListener('click', closeNav);
    // 工具列不在遮罩範圍內；點到其他按鈕時焦點留給該按鈕
    document.addEventListener('click', function (event) {
      if (navOpen && !el.nav.contains(event.target) && !el.navToggle.contains(event.target)) {
        if (event.target.closest('button, select')) {
          setNavOpen(false);
        } else {
          closeNav();
        }
      }
    });
    // 捕捉階段攔截，避免同一個 Esc 一併結束標註編輯
    window.addEventListener('keydown', function (event) {
      if (navOpen && event.key === 'Escape' && !event.isComposing) {
        event.preventDefault();
        event.stopPropagation();
        closeNav();
      }
    }, true);
    narrow.addEventListener('change', function () {
      setNavOpen(false);
    });
  }

  // 寬度按鈕由 demo-data.js 的 devices 決定：2 項以上建立按鈕，1 項只套用寬度，0 項填滿可用寬度
  function buildViewportButtons() {
    var valid = [];
    var invalidNumbers = [];

    toArray(data.devices).forEach(function (device, index) {
      if (isValidDevice(device)) {
        valid.push(device);
      } else {
        invalidNumbers.push(index + 1);
      }
    });

    var group = el.viewportGroup;

    if (valid.length >= 1) {
      var widths = valid.map(function (device) {
        return device.width;
      });
      var min = Math.min.apply(Math, widths);
      var max = Math.max.apply(Math, widths);

      widthRange = min < max ? { min: min, max: max } : null;
      preview.width = valid[0].width;
    } else {
      addNavMessage('尚未於 demo-data.js 登記支援裝置。');
    }

    if (valid.length >= 2 && group) {
      clear(group);

      valid.forEach(function (device) {
        var button = document.createElement('button');
        button.type = 'button';
        button.className = 'shell-btn';
        button.setAttribute('data-width', String(device.width));
        button.textContent = device.label + ' ' + device.width;
        button.addEventListener('click', function () {
          useDevice(device.width);
        });
        deviceButtons.push({ button: button, width: device.width, label: device.label + ' ' + device.width });
        group.appendChild(button);
      });
      buildViewportSelect();
    } else {
      removeViewportGroup();
    }

    if (invalidNumbers.length > 0) {
      addNavMessage('支援裝置資料不完整，已略過第 ' + invalidNumbers.join('、') + ' 筆。');
    }
  }

  // 5. 右側面板：分頁切換與收合。各分頁的捲動位置在隱藏前記下、顯示後還原
  function saveTabScroll() {
    if (!panelCollapsed) {
      tabScroll[activeTab] = el.tabPanels[activeTab].scrollTop || 0;
    }
  }

  function restoreTabScroll() {
    if (!panelCollapsed) {
      el.tabPanels[activeTab].scrollTop = tabScroll[activeTab];
    }
  }

  function selectTab(name) {
    if (name === activeTab) {
      return;
    }

    saveTabScroll();
    activeTab = name;
    TAB_NAMES.forEach(function (key) {
      var selected = key === name;
      el.tabs[key].setAttribute('aria-selected', String(selected));
      el.tabs[key].setAttribute('tabindex', selected ? '0' : '-1');
      el.tabPanels[key].hidden = !selected;
    });
    restoreTabScroll();
  }

  // 使用者自行切到標註分頁時通知標註功能；程式切換不通知
  function chooseTab(name) {
    selectTab(name);

    if (name === 'notes') {
      emit('demo-shell:notes-tab', null);
    }
  }

  function onTabKey(event) {
    var index = TAB_NAMES.indexOf(activeTab);
    var next;

    if (event.key === 'ArrowRight') {
      next = (index + 1) % TAB_NAMES.length;
    } else if (event.key === 'ArrowLeft') {
      next = (index + TAB_NAMES.length - 1) % TAB_NAMES.length;
    } else if (event.key === 'Home') {
      next = 0;
    } else if (event.key === 'End') {
      next = TAB_NAMES.length - 1;
    } else {
      return;
    }

    event.preventDefault();
    chooseTab(TAB_NAMES[next]);
    el.tabs[TAB_NAMES[next]].focus();
  }

  function buildTabs() {
    TAB_NAMES.forEach(function (name) {
      el.tabs[name].addEventListener('click', function () {
        chooseTab(name);
      });
      el.tabs[name].addEventListener('keydown', onTabKey);
    });
  }

  // 收合後畫面容器佔滿可用寬度
  function setPanelCollapsed(collapsed) {
    if (collapsed === panelCollapsed) {
      return;
    }

    saveTabScroll();
    panelCollapsed = collapsed;
    el.panel.classList.toggle('shell-panel-collapsed', collapsed);
    el.panelToggle.textContent = collapsed ? '展開面板' : '收合面板';
    el.panelToggle.setAttribute('aria-expanded', String(!collapsed));
    restoreTabScroll();

    if (collapsed) {
      emit('demo-shell:panel-collapsed', null);
    }
  }

  function togglePanel() {
    setPanelCollapsed(!panelCollapsed);
  }

  function init() {
    el.title.textContent = data.title || 'UI Demo';
    // 標題過長時截斷，完整文字放在提示
    el.title.setAttribute('title', data.title || 'UI Demo');

    buildScreenList();
    el.unregisteredNotice = addNavMessage('目前畫面未登記在畫面清單。');
    el.unregisteredNotice.hidden = true;
    el.legacyNotice = addNavMessage('此畫面以舊版範本產生，無法同步子頁、編號與標註。');
    el.legacyNotice.hidden = true;

    if (!editionKnown) {
      addNavMessage('外框版本未設定，只顯示客戶版內容。');
    }

    if (textSource && textSource.demoId !== data.id) {
      addNavMessage('demo-text.js 的識別碼與這個 Demo 不同，無法編輯說明。');
    }

    buildTabs();
    buildTextBar();
    buildFolderBar();
    buildNavDrawer();
    buildViewportButtons();
    buildHandles();
    new window.ResizeObserver(layoutPreview).observe(el.stage);
    layoutPreview();

    window.addEventListener('message', onMessage);
    window.addEventListener('beforeunload', function (event) {
      if (editing && (saving || countChanges() > 0)) {
        event.preventDefault();
        event.returnValue = '';
      }
    });
    el.frame.addEventListener('load', onFrameLoad);
    el.annotationToggle.addEventListener('click', toggleAnnotation);
    el.panelToggle.addEventListener('click', togglePanel);
    el.resetDemo.addEventListener('click', restoreScreen);
    el.resetDemo.disabled = true;
    updateAnnotationToggle();

    if (navEntries.length > 0) {
      navigate(navEntries[0].screenIndex, navEntries[0].viewId);
    } else if (data.screens.length === 0) {
      var empty = document.createElement('p');
      empty.className = 'shell-empty';
      empty.textContent = '尚未於 demo-data.js 登記任何畫面。';
      el.screenList.appendChild(empty);
    }
  }

  function getDemo() {
    var id = typeof data.id === 'string' ? data.id : '';

    return {
      id: id,
      idValid: id.length >= 8 && id.length <= 80 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(id),
      title: data.title || 'UI Demo',
      baseUrl: location.href.split('#')[0].split('?')[0].replace(/[^/]*$/, '')
    };
  }

  // 提供外框以外的檔案（annotate.js）操作外框，不暴露內部狀態。
  window.DemoShell = {
    getDemo: getDemo,
    getFolder: function () {
      return folderHandle;
    },
    setFolderError: setFolderError,
    getContext: getContext,
    hasLocation: function (screenId, viewId, dialogId) {
      var found = lookup(screenId, viewId);

      return !!found && (!dialogId || !!findDialog(data.screens[found.screenIndex], dialogId));
    },
    getPreview: function () {
      return { width: frameSize.width, height: frameSize.height, scale: scale };
    },
    showNotes: function () {
      setPanelCollapsed(false);
      selectTab('notes');
    },
    // 只切換分頁，不展開收合中的面板
    showInfo: function () {
      selectTab('info');
    },
    setInspect: function (on) {
      inspectOn = !!on;
      renderLink();
      sendState();
    },
    // 標註清單列與畫面標記的對照，key 與 setMarkers 的 key 相同
    linkMarker: function (node, key) {
      linkLine(node, 'm:' + key);
    },
    setMarkers: function (list) {
      markers = toArray(list).slice();

      var keys = {};
      markers.forEach(function (marker) {
        keys['m:' + marker.key] = true;
      });
      hoverKey = hoverKey.indexOf('m:') === 0 && !keys[hoverKey] ? '' : hoverKey;
      focusKey = focusKey.indexOf('m:') === 0 && !keys[focusKey] ? '' : focusKey;
      Object.keys(missingTimers).concat(Object.keys(missingKeys)).forEach(function (key) {
        if (key.indexOf('m:') === 0 && !keys[key]) {
          clearMissingTimer(key);
          delete missingKeys[key];
        }
      });

      renderOverlay();
      sendState();
    }
  };

  // 觸控點選編號後文字會留著，點外框任一處時收起
  document.addEventListener('pointerdown', function () {
    if (pointer) {
      pointer = null;
      renderOverlay();
    }
  }, true);

  document.addEventListener('DOMContentLoaded', init);
})();
