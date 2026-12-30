/*
 * Demo 外框行為。
 * 僅使用原生 DOM API，不引入任何框架、CDN 資源、fetch 或 XHR。
 * 資料來源為 demo-data.js 掛載的 window.DemoData，確保 file:// 協定下可直接雙擊開啟。
 * file:// 下外框讀不到 iframe 的文件，本檔是唯一以 window.postMessage 與畫面收發訊息的外框程式。
 * 外框送 { source: 'demo-shell', type: 'shell:state' | 'view:show' }；
 * 畫面端送 { source: 'demo-annotate-agent', type: 'screen:ready' | 'screen:state' | 'marks:rects' |
 * 'annotate:pick' | 'annotate:cancel' }，每則帶該次載入的 docId。
 */
(function () {
  'use strict';

  var data = window.DemoData || { title: 'UI Demo', screens: [] };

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
  var scale = 1;
  // width 為 null 時填滿可用寬度，height 為 null 時填滿可用高度
  var preview = { width: null, height: null };
  // 實際套用中的畫面寬高
  var frameSize = { width: 0, height: 0 };
  var widthRange = null;
  var deviceButtons = [];
  var drag = null;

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
    restoreNotice: document.getElementById('restoreNotice'),
    stage: document.getElementById('frameWrap').parentNode,
    previewSize: document.getElementById('previewSize'),
    unregisteredNotice: null,
    legacyNotice: null
  };

  function hasText(value) {
    return typeof value === 'string' && value.trim().length > 0;
  }

  function toArray(value) {
    return Array.isArray(value) ? value : [];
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

  // 彈窗開啟時只顯示該彈窗的註解
  function currentAnnotations() {
    if (!registered) {
      return [];
    }

    if (position.dialogId) {
      var dialog = currentDialog();
      return dialog ? toArray(dialog.annotations) : [];
    }

    var page = currentPage();
    return page ? toArray(page.annotations) : [];
  }

  function anchorSelector(anchor) {
    return '[data-anchor="' + String(anchor).replace(/["\\]/g, '\\$&') + '"]';
  }

  // 目前位置要追蹤的標記：開啟中的註解，加上屬於此位置的標註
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

    trackedMarks().forEach(function (mark) {
      var rect = rects[mark.key];

      if (!rect || rect.status !== 'visible') {
        return;
      }

      var side = (mark.annotation ? 'left:' : 'right:') + Math.round(rect.x) + ',' + Math.round(rect.y) + ',' + Math.round(rect.width);
      var offset = (used[side] || 0) * MARK_STEP;
      used[side] = (used[side] || 0) + 1;

      var centerX = mark.annotation ? rect.x * scale + offset : (rect.x + rect.width) * scale - offset;
      var node = document.createElement('div');
      node.className = mark.annotation ? 'shell-bubble' : 'shell-bubble shell-marker';
      node.textContent = mark.label;
      node.style.left = clamp(centerX, half, Math.max(half, width - half)) + 'px';
      node.style.top = clamp(rect.y * scale, half, Math.max(half, height - half)) + 'px';

      if (mark.color) {
        node.style.background = mark.color;
      }

      el.overlay.appendChild(node);
    });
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

  // 位置或畫面文件改變時更新清單、說明面板與註解，並通知外框的其他功能。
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
      // 保留清單選取，只清除註解與標記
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
  function renderBusinessQuestions(screen) {
    var list = el.businessList;
    var items = toArray(screen.businessQuestions);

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

        var why = question.why && typeof question.why === 'object' ? question.why : null;
        appendBasisLine(item, why ? '提問原因：' + (why.kind || '') + '。' + (why.detail || '') : '提問原因：未附');
        appendBasisLine(item, formatBasis(question));
      } else {
        item.textContent = '（此項資料格式不正確，應為一句文字）';
      }

      list.appendChild(item);
    });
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
    if (el.summary) {
      el.summary.textContent = page.summary || '';
    }

    renderBusinessQuestions(page);

    if (edition !== 'dev') {
      return;
    }

    renderLayers(page);
    renderDesignPending(page);
    renderTechChecks(page);
    renderSubstitutes(page);
    renderPatternSources(page, screen);
  }

  // 3. 註解：開關只由使用者切換；關閉時移除編號與清單 DOM，不使用隱藏樣式
  // 清單沒有內容時說明原因，避免只剩標題
  function renderAnnotationHint() {
    var count = registered ? currentAnnotations().length : 0;

    if (!el.annotationHint) {
      el.annotationHint = document.createElement('p');
      el.annotationHint.className = 'shell-empty';
      el.annotationSection.appendChild(el.annotationHint);
    }

    el.annotationHint.hidden = annotationOn && count > 0;
    el.annotationHint.textContent = count > 0 ? '共 ' + count + ' 則，開啟「註解模式」後顯示。' : '無';
  }

  function renderAnnotationList() {
    var dialog = currentDialog();

    clear(el.annotationList);

    if (el.annotationHeading) {
      el.annotationHeading.textContent = dialog ? '註解：' + (dialog.name || '') : '註解';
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

      // 註解陳述由文件推得的業務規則時附依據；沒有 bases 欄位的註解不顯示依據行
      if (Array.isArray(note.bases) && note.bases.length > 0) {
        appendBasisLine(line, formatBasis(note));
      }

      el.annotationList.appendChild(line);
    });
  }

  function updateAnnotationToggle() {
    el.annotationToggle.textContent = '註解模式：' + (annotationOn ? '開' : '關');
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

    if (el.previewSize) {
      el.previewSize.textContent = width + ' × ' + height + '，縮放 ' + Math.round(scale * 100) + '%';
    }

    deviceButtons.forEach(function (entry) {
      entry.button.classList.toggle('shell-btn-active', preview.height === null && preview.width === entry.width);
    });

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
  }

  function endDrag(event) {
    if (!drag || event.pointerId !== drag.pointerId) {
      return;
    }

    drag = null;
    el.frame.style.pointerEvents = '';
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
    if (widthRange) {
      addHandle('x', 'shell-handle-right', '調整預覽寬度');
    }

    addHandle('y', 'shell-handle-bottom', '調整預覽高度');
    addHandle(widthRange ? 'xy' : 'y', 'shell-handle-corner', widthRange ? '調整預覽寬度與高度' : '調整預覽高度');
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
          preview.width = device.width;
          preview.height = null;
          layoutPreview();
        });
        deviceButtons.push({ button: button, width: device.width });
        group.appendChild(button);
      });
    } else {
      removeViewportGroup();
    }

    if (invalidNumbers.length > 0) {
      addNavMessage('支援裝置資料不完整，已略過第 ' + invalidNumbers.join('、') + ' 筆。');
    }
  }

  // 5. 說明面板收合：收合後畫面容器佔滿可用寬度
  function togglePanel() {
    var collapsed = el.panel.classList.toggle('shell-panel-collapsed');
    el.panelToggle.textContent = collapsed ? '展開說明' : '收合說明';
  }

  function init() {
    el.title.textContent = data.title || 'UI Demo';

    buildScreenList();
    el.unregisteredNotice = addNavMessage('目前畫面未登記在畫面清單。');
    el.unregisteredNotice.hidden = true;
    el.legacyNotice = addNavMessage('此畫面以舊版範本產生，無法同步子頁、編號與標註。');
    el.legacyNotice.hidden = true;

    if (!editionKnown) {
      addNavMessage('外框版本未設定，只顯示客戶版內容。');
    }

    buildViewportButtons();
    buildHandles();
    new window.ResizeObserver(layoutPreview).observe(el.stage);
    layoutPreview();

    window.addEventListener('message', onMessage);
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
    getContext: getContext,
    hasLocation: function (screenId, viewId, dialogId) {
      var found = lookup(screenId, viewId);

      return !!found && (!dialogId || !!findDialog(data.screens[found.screenIndex], dialogId));
    },
    getPreview: function () {
      return { width: frameSize.width, height: frameSize.height, scale: scale };
    },
    setInspect: function (on) {
      inspectOn = !!on;
      sendState();
    },
    setMarkers: function (list) {
      markers = toArray(list).slice();

      var keys = {};
      markers.forEach(function (marker) {
        keys['m:' + marker.key] = true;
      });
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

  document.addEventListener('DOMContentLoaded', init);
})();
